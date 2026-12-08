use super::*;
use rusqlite::{Connection, OptionalExtension, TransactionBehavior};
use serde::{Deserialize, Serialize};
use std::collections::BTreeSet;

const KEY: &str = "library.category-catalog.v1";

#[derive(Subcommand)]
pub(super) enum Action {
    List,
    Create {
        name: String,
        #[arg(long)]
        parent: Option<String>,
    },
    Rename {
        name: String,
        #[arg(long = "name")]
        new_name: String,
    },
    Move {
        name: String,
        #[arg(long, conflicts_with = "root", required_unless_present = "root")]
        parent: Option<String>,
        #[arg(long)]
        root: bool,
    },
    Delete {
        name: String,
        #[arg(long)]
        recursive: bool,
    },
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct Category {
    name: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    parent_name: Option<String>,
}

#[derive(Serialize, Deserialize)]
struct Catalog {
    version: u32,
    categories: Vec<Category>,
}

fn normalize(raw: &str) -> String {
    raw.trim().trim_matches('#').replace(' ', "_")
}

fn valid_name(raw: &str) -> Result<String> {
    let name = normalize(raw);
    anyhow::ensure!(
        !name.is_empty() && !name.chars().any(char::is_control),
        "invalid category name"
    );
    Ok(name)
}

type Tree = BTreeMap<String, Option<String>>;

fn validate(tree: &Tree) -> Result<()> {
    for name in tree.keys() {
        let mut seen = HashSet::new();
        let mut cursor = Some(name);
        while let Some(key) = cursor {
            anyhow::ensure!(seen.insert(key), "category hierarchy contains a cycle");
            cursor = tree
                .get(key)
                .ok_or_else(|| anyhow!("category parent is missing: {key}"))?
                .as_ref();
        }
    }
    Ok(())
}

fn load(conn: &Connection) -> Result<Tree> {
    let mut tree = Tree::new();
    let raw: Option<String> = conn
        .query_row("SELECT value FROM app_kv WHERE key=?1", [KEY], |r| r.get(0))
        .optional()?;
    if let Some(raw) = raw {
        let catalog: Catalog = serde_json::from_str(&raw)?;
        anyhow::ensure!(catalog.version == 1, "unsupported category catalog version");
        for c in catalog.categories {
            anyhow::ensure!(
                valid_name(&c.name)? == c.name && tree.insert(c.name, c.parent_name).is_none(),
                "invalid category catalog"
            );
        }
        validate(&tree)?;
    }
    for table in [
        "documents",
        "study_sets",
        "excerpts",
        "flashcards",
        "mindmap_nodes",
    ] {
        let sql=format!("SELECT DISTINCT j.value FROM {table}, json_each({table}.payload_json,'$.tags') j WHERE j.type='text'");
        let mut query = conn.prepare(&sql)?;
        for value in query.query_map([], |r| r.get::<_, String>(0))? {
            if let Ok(name) = valid_name(&value?) {
                tree.entry(name).or_default();
            }
        }
    }
    let mut stmt = conn.prepare("SELECT payload_json FROM study_mind_maps")?;
    for row in stmt.query_map([], |r| r.get::<_, String>(0))? {
        let wb: Workbook = serde_json::from_str(&row?)?;
        for (_, topic) in all_topics(&wb) {
            for label in &topic.labels {
                if let Ok(name) = valid_name(label) {
                    tree.entry(name).or_default();
                }
            }
        }
    }
    Ok(tree)
}

fn rows(tree: &Tree) -> Vec<Category> {
    tree.iter()
        .map(|(name, parent_name)| Category {
            name: name.clone(),
            parent_name: parent_name.clone(),
        })
        .collect()
}

// Apply only to arrays that actually contain affected labels. Unknown payload
// fields, asset paths and the scheduling state of review cards are preserved.
fn replace_tags(
    tags: &mut serde_json::Value,
    affected: &BTreeSet<String>,
    replacement: Option<&str>,
) -> bool {
    let Some(items) = tags.as_array() else {
        return false;
    };
    if !items
        .iter()
        .filter_map(|v| v.as_str())
        .any(|tag| affected.contains(&normalize(tag)))
    {
        return false;
    }
    let mut set = BTreeSet::new();
    for item in items {
        if let Some(s) = item.as_str() {
            let tag = normalize(s);
            if affected.contains(&tag) {
                if let Some(new) = replacement {
                    set.insert(new.to_owned());
                }
            } else {
                set.insert(tag);
            }
        }
    }
    *tags = json!(set);
    true
}

fn patch_topics(
    topic: &mut serde_json::Value,
    changed: &mut BTreeMap<String, String>,
    affected: &BTreeSet<String>,
    replacement: Option<&str>,
) {
    if let Some(tags) = topic.get_mut("labels") {
        if replace_tags(tags, affected, replacement) {
            let text = tags
                .as_array()
                .into_iter()
                .flatten()
                .filter_map(|s| s.as_str())
                .collect::<Vec<_>>()
                .join(" ");
            if let Some(id) = topic.get("id").and_then(|s| s.as_str()) {
                changed.insert(id.to_owned(), text);
            }
        }
    }
    if let Some(children) = topic.get_mut("children").and_then(|v| v.as_array_mut()) {
        for child in children {
            patch_topics(child, changed, affected, replacement);
        }
    }
}

fn rewrite_assignments(
    conn: &Connection,
    affected: &BTreeSet<String>,
    replacement: Option<&str>,
) -> Result<()> {
    for (table, kind) in [
        ("documents", ""),
        ("study_sets", ""),
        ("excerpts", "excerpt"),
        ("flashcards", "flashcard"),
        ("mindmap_nodes", "mindMapNode"),
    ] {
        let mut stmt = conn.prepare(&format!(
            "SELECT id,payload_json FROM {table} WHERE json_array_length(payload_json,'$.tags')>0"
        ))?;
        let records = stmt
            .query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)))?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        drop(stmt);
        let sql = format!("UPDATE {table} SET payload_json=?2 WHERE id=?1");
        for (id, raw) in records {
            let mut value: serde_json::Value = serde_json::from_str(&raw)?;
            if replace_tags(&mut value["tags"], affected, replacement) {
                conn.execute(&sql, rusqlite::params![id, serde_json::to_string(&value)?])?;
                if !kind.is_empty() {
                    let tags = value["tags"]
                        .as_array()
                        .into_iter()
                        .flatten()
                        .filter_map(|v| v.as_str())
                        .collect::<Vec<_>>()
                        .join(" ");
                    conn.execute(
                        "UPDATE aexus_fts SET tags=?3 WHERE entity_id=?1 AND entity_kind=?2",
                        rusqlite::params![id, kind, tags],
                    )?;
                }
            }
        }
    }
    let mut stmt = conn.prepare("SELECT study_set_id,payload_json FROM study_mind_maps")?;
    let books = stmt
        .query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)))?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    drop(stmt);
    for (owner, raw) in books {
        let mut value: serde_json::Value = serde_json::from_str(&raw)?;
        let mut changed = BTreeMap::new();
        for sheet in value
            .get_mut("sheets")
            .and_then(|v| v.as_array_mut())
            .into_iter()
            .flatten()
        {
            if let Some(root) = sheet.get_mut("root") {
                patch_topics(root, &mut changed, affected, replacement);
            }
            for topic in sheet
                .get_mut("floating")
                .and_then(|v| v.as_array_mut())
                .into_iter()
                .flatten()
            {
                patch_topics(topic, &mut changed, affected, replacement);
            }
        }
        if !changed.is_empty() {
            conn.execute("UPDATE study_mind_maps SET payload_json=?2,revision=revision+1 WHERE study_set_id=?1",rusqlite::params![owner,serde_json::to_string(&value)?])?;
            for (id, tags) in changed {
                conn.execute("UPDATE aexus_fts SET tags=?3 WHERE study_set_id=?1 AND entity_id=?2 AND entity_kind='mindMapNode'",rusqlite::params![owner,id,tags])?;
            }
        }
    }
    Ok(())
}

fn persist(conn: &Connection, tree: &Tree) -> Result<()> {
    validate(tree)?;
    let catalog = Catalog {
        version: 1,
        categories: rows(tree),
    };
    conn.execute("INSERT INTO app_kv(key,value) VALUES(?1,?2) ON CONFLICT(key) DO UPDATE SET value=excluded.value",rusqlite::params![KEY,serde_json::to_string(&catalog)?])?;
    Ok(())
}

pub(super) fn register<'a>(
    conn: &Connection,
    tags: impl IntoIterator<Item = &'a String>,
) -> Result<()> {
    let mut tree = load(conn)?;
    for tag in tags {
        tree.entry(valid_name(tag)?).or_default();
    }
    persist(conn, &tree)
}

pub(super) fn run(db: &AexusDatabase, output: &Output, action: Action) -> Result<()> {
    match &action {
        Action::List => {
            let entries = db.list_library_categories()?;
            return output.emit(&entries, || {
                entries
                    .iter()
                    .map(|c| c.name.clone())
                    .collect::<Vec<_>>()
                    .join("\n")
            });
        }
        Action::Create { name, parent } => {
            let category = db.create_library_category(name, parent.as_deref())?;
            let value = json!({"operation":"create","id":category.name,"name":category.name,"parentName":category.parent_name,"category":category,"deletedNames":[]});
            return output.emit(&value, || {
                value["id"].as_str().unwrap_or_default().to_owned()
            });
        }
        _ => {}
    }
    let result=db.with_conn(|conn| {
        let tx=conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let mut tree=load(&tx)?;
        let mut removed=BTreeSet::new();
        let mut entry=None;
        let operation=match action {
            Action::List|Action::Create{..}=>unreachable!(),
            Action::Rename{name,new_name}=>{
                let name=valid_name(&name)?;
                let new_name=valid_name(&new_name)?;
                let parent=tree.remove(&name).ok_or_else(||anyhow!("category not found: {name}"))?;
                anyhow::ensure!(!tree.contains_key(&new_name),"category already exists: {new_name}");
                for p in tree.values_mut() {if p.as_deref()==Some(&name){*p=Some(new_name.clone());}}
                tree.insert(new_name.clone(),parent);
                if name!=new_name { rewrite_assignments(&tx,&BTreeSet::from([name]),Some(&new_name))?; }
                entry=Some(new_name);
                "rename"
            }
            Action::Move{name,parent,root:_}=>{
                let name=valid_name(&name)?;
                *tree.get_mut(&name).ok_or_else(||anyhow!("category not found: {name}"))?=parent.map(|s|valid_name(&s)).transpose()?;
                entry=Some(name);
                "move"
            }
            Action::Delete{name,recursive}=>{
                let name=valid_name(&name)?;
                let parent=tree.get(&name).ok_or_else(||anyhow!("category not found: {name}"))?.clone();
                removed.insert(name.clone());
                if recursive {
                    loop {
                        let next:Vec<_>=tree.iter().filter(|(k,p)|!removed.contains(*k) && p.as_ref().is_some_and(|p|removed.contains(p))).map(|(k,_)|k.clone()).collect();
                        if next.is_empty(){break;} removed.extend(next);
                    }
                }
                tree.retain(|key,_|!removed.contains(key));
                for p in tree.values_mut(){if p.as_deref()==Some(&name){*p=parent.clone();}}
                rewrite_assignments(&tx,&removed,None)?;
                "delete"
            }
        };
        persist(&tx,&tree)?;
        let category=entry.as_ref().map(|name|json!({"name":name,"parentName":tree.get(name).and_then(|p|p.as_ref())}));
        let value=json!({"operation":operation,"id":entry.as_ref().or_else(||removed.first()),"category":category,"deletedNames":removed});
        tx.commit()?;
        Ok(value)
    })?;
    output.emit(&result, || result.to_string())
}
