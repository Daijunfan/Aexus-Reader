use super::*;
use aexus_core::preferences::PreferenceDef;
use rusqlite::{params, OptionalExtension, TransactionBehavior};
use serde_json::Value;
use std::io::{IsTerminal, Read};

#[derive(clap::Args)]
pub(super) struct Rename {
    study: String,
    #[arg(conflicts_with = "title")]
    name: Vec<String>,
    #[arg(long,aliases=["name","to"])]
    title: Option<String>,
}

pub(super) fn rename(db: &AexusDatabase, out: &Output, args: Rename) -> Result<()> {
    let study = study_set(db, &args.study, false)?;
    let title = args.title.unwrap_or_else(|| args.name.join(" "));
    let title = nonempty(&title, "study title")?;
    // A native legacy node forest is materialized before taking this write lock.
    // The actual title comparison and workbook revision are read inside the lock.
    db.get_study_workbook(&study.id)?;
    let updated=db.with_conn(|conn|{
        let tx=conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let (old,raw):(String,String)=tx.query_row("SELECT title,payload_json FROM study_sets WHERE id=?1 AND is_trashed=0",[&study.id],|r|Ok((r.get(0)?,r.get(1)?)))?;
        anyhow::ensure!(old==study.title,"study was renamed concurrently; reload and retry");
        let mut value:Value=serde_json::from_str(&raw)?;
        if old!=title {
            let now=now_millis();
            value["title"]=json!(title);value["updatedAt"]=json!(now);
            tx.execute("UPDATE study_sets SET title=?2,updated_at=?3,payload_json=?4 WHERE id=?1",params![study.id,title,now,value.to_string()])?;
            let row:Option<(i64,String)>=tx.query_row("SELECT revision,payload_json FROM study_mind_maps WHERE study_set_id=?1",[&study.id],|r|Ok((r.get(0)?,r.get(1)?))).optional()?;
            if let Some((rev,encoded))=row{
                let mut wb:Workbook=serde_json::from_str(&encoded)?;
                if let Some(sheet)=wb.sheets.iter_mut().find(|sh|sh.root.title==old){
                    let root=sheet.root.id.clone();sheet.root.title=title.to_owned();
                    aexus_core::db::write_workbook(&tx,&study.id,&wb,Some(rev))?;
                    tx.execute("UPDATE mindmap_nodes SET updated_at=?3,payload_json=json_set(payload_json,'$.title',?2,'$.updatedAt',?3) WHERE id=?1 AND study_set_id=?4 AND json_extract(payload_json,'$.title')=?5",params![root,title,now,study.id,old])?;
                }
            }
        }
        tx.commit()?;Ok(value)
    })?;
    out.emit(&updated, || format!("{}  {title}", study.id))
}

#[derive(Subcommand)]
pub(super) enum Tags {
    #[command(visible_alias = "tags")]
    Tag(TagArgs),
    TagAdd(TagArgs),
    TagRemove(TagArgs),
    TagSet(TagArgs),
    TagClear(TagArgs),
}
#[derive(clap::Args)]
pub(super) struct TagArgs {
    id: String,
    #[arg(value_delimiter = ',')]
    words: Vec<String>,
    #[arg(long,visible_aliases=["tag","tags"],value_delimiter=',')]
    add: Vec<String>,
    #[arg(long,aliases=["rm","delete"],value_delimiter=',')]
    remove: Vec<String>,
    #[arg(long, value_delimiter = ',')]
    set: Vec<String>,
    #[arg(long)]
    clear: bool,
}

fn normalized(tags: impl IntoIterator<Item = String>) -> Vec<String> {
    let mut seen = HashSet::new();
    tags.into_iter()
        .map(|s| s.trim().trim_start_matches('#').trim().to_owned())
        .filter(|s| !s.is_empty() && seen.insert(s.clone()))
        .collect()
}

impl Tags {
    pub(super) fn mutates(&self) -> bool {
        match self {
            Self::Tag(a) => {
                if a.clear || !a.add.is_empty() || !a.remove.is_empty() || !a.set.is_empty() {
                    return true;
                }
                match a.words.first() {
                    None => false,
                    Some(first) => !matches!(first.to_ascii_lowercase().as_str(), "list" | "ls"),
                }
            }
            Self::TagAdd(_) | Self::TagRemove(_) | Self::TagSet(_) | Self::TagClear(_) => true,
        }
    }

    fn parts(self) -> (&'static str, TagArgs) {
        match self {
            Self::Tag(a) => ("tag", a),
            Self::TagAdd(a) => ("add", a),
            Self::TagRemove(a) => ("remove", a),
            Self::TagSet(a) => ("set", a),
            Self::TagClear(a) => ("clear", a),
        }
    }
}
pub(super) fn tags(db: &AexusDatabase, out: &Output, is_study: bool, action: Tags) -> Result<()> {
    let mutates = action.mutates();
    let (op, a) = action.parts();
    let id = if is_study {
        study_set(db, &a.id, false)?.id
    } else {
        let doc = document(db, &a.id, false)?;
        if mutates {
            super::ai_guard::check_document_allowed(&doc.id)?;
        }
        doc.id
    };
    let table = if is_study { "study_sets" } else { "documents" };
    let result = db.with_conn(|conn| {
        let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let raw: String = tx.query_row(
            &format!("SELECT payload_json FROM {table} WHERE id=?1 AND is_trashed=0"),
            [&id],
            |r| r.get(0),
        )?;
        let mut doc: Value = serde_json::from_str(&raw)?;
        let old: Vec<String> = doc
            .get("tags")
            .and_then(Value::as_array)
            .map(|a| {
                a.iter()
                    .filter_map(Value::as_str)
                    .map(str::to_owned)
                    .collect()
            })
            .unwrap_or_default();
        let mut tags = if a.clear || op == "clear" {
            vec![]
        } else {
            old.clone()
        };
        let mut words = a.words;
        let verb = if op == "tag" {
            words.first().map(|s| s.to_lowercase()).filter(|s| {
                matches!(
                    s.as_str(),
                    "clear" | "list" | "ls" | "set" | "remove" | "rm" | "del" | "add"
                )
            })
        } else {
            None
        };
        if verb.is_some() {
            words.remove(0);
        }
        if !a.set.is_empty() || op == "set" {
            tags = normalized(if !a.set.is_empty() { a.set } else { words });
        } else {
            match verb.as_deref() {
                Some("clear") => tags.clear(),
                Some("list" | "ls") => {}
                Some("set") => tags = normalized(words),
                _ => {
                    let mut add = a.add;
                    let mut remove = a.remove;
                    if matches!(verb.as_deref(), Some("remove" | "rm" | "del")) || op == "remove" {
                        remove.extend(words);
                    } else {
                        add.extend(words);
                    }
                    let drop: HashSet<_> = normalized(remove).into_iter().collect();
                    tags.retain(|t| !drop.contains(t));
                    tags.extend(add);
                    tags = normalized(tags);
                }
            }
        }
        if tags != old {
            super::categories::register(&tx, old.iter().chain(&tags))?;
            let now = now_millis();
            doc["tags"] = json!(tags);
            doc["updatedAt"] = json!(now);
            tx.execute(
                &format!("UPDATE {table} SET updated_at=?2,payload_json=?3 WHERE id=?1"),
                params![id, now, doc.to_string()],
            )?;
        }
        tx.commit()?;
        Ok(doc)
    })?;
    if out.quiet {
        let tags = result["tags"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(Value::as_str)
            .collect::<Vec<_>>()
            .join(",");
        return out.emit(&tags, || tags.clone());
    }
    if is_study {
        return out.emit(&result, || format!("{}  {}", id, result["tags"]));
    }
    let record = json!({"documentID":id,"title":result["title"],"tags":result["tags"]});
    out.emit(&record, || format!("{}  {}", id, result["tags"]))
}

fn definition(key: &str) -> Result<&'static PreferenceDef> {
    let key = key.trim();
    PreferenceCatalog::ALL
        .iter()
        .find(|d| {
            d.key.eq_ignore_ascii_case(key)
                || PreferenceCatalog::storage_key(d.key)
                    .is_some_and(|s| s.eq_ignore_ascii_case(key))
        })
        .ok_or_else(|| anyhow!("unknown preference: {key}"))
}
/// Preserve the earlier string fields alongside Swift's typed preference record.
fn preference_rows(records: Vec<Value>) -> Result<Vec<Value>> {
    records
        .into_iter()
        .map(|mut row| {
            let def = definition(row["key"].as_str().context("missing preference key")?)?;
            let legacy = row["storedValue"]
                .as_str()
                .and_then(|raw| PreferenceCatalog::validate(def.key, raw).ok())
                .or_else(|| PreferenceCatalog::validate(def.key, &scalar_text(&row["value"])).ok())
                .unwrap_or_else(|| def.default_value.to_owned());
            row["legacyValue"] = json!(legacy);
            row["default"] = json!(def.default_value);
            row["description"] = json!(def.description);
            Ok(row)
        })
        .collect()
}

fn scalar_text(value: &Value) -> String {
    value
        .as_str()
        .map(str::to_owned)
        .unwrap_or_else(|| value.to_string())
}

fn preference_table(rows: &[Value]) -> String {
    let mut lines = vec!["KEY\tTYPE\tVALUE\tDEFAULT\tSOURCE".to_owned()];
    for row in rows {
        let columns =
            ["key", "type", "value", "defaultValue", "source"].map(|key| scalar_text(&row[key]));
        lines.push(columns.join("\t"));
    }
    lines.join("\n")
}

pub(super) fn settings(
    db: &AexusDatabase,
    out: &Output,
    action: SettingsAction,
    stdin: bool,
) -> Result<()> {
    anyhow::ensure!(
        !stdin || matches!(&action, SettingsAction::Set { .. }),
        "--stdin is supported by settings set only"
    );
    match action {
        SettingsAction::List { category } => {
            let mut rows = preference_rows(PreferenceCatalog::records(db)?)?;
            if let Some(raw) = category {
                let category = raw.trim();
                anyhow::ensure!(
                    PreferenceCatalog::ALL
                        .iter()
                        .any(|d| d.category.eq_ignore_ascii_case(category)),
                    "unknown preference category {category}"
                );
                rows.retain(|r| {
                    r["category"]
                        .as_str()
                        .is_some_and(|s| s.eq_ignore_ascii_case(category))
                });
            }
            out.emit(&rows, || preference_table(&rows))
        }
        SettingsAction::Get { key } => {
            let def = definition(&key)?;
            let row = preference_rows(PreferenceCatalog::records(db)?)?
                .into_iter()
                .find(|r| r["key"] == def.key)
                .context("preference missing from catalog")?;
            let text = scalar_text(&row["value"]);
            if out.quiet {
                out.emit(&text, || text.clone())
            } else {
                out.emit(&row, || text.clone())
            }
        }
        SettingsAction::Set {
            key,
            value,
            explicit_value,
        } => {
            let def = definition(&key)?;
            let input = setting_input(def.key, value, explicit_value, stdin)?;
            let row = db.with_transaction(|conn| {
                let applied = PreferenceCatalog::set_in(conn, def.key, &input)?;
                let mut row = preference_rows(PreferenceCatalog::records_in(conn)?)?
                    .into_iter()
                    .find(|r| r["key"] == def.key)
                    .context("preference missing from catalog")?;
                row["ok"] = json!(true);
                row["appliedValue"] = json!(applied);
                Ok(row)
            })?;
            out.emit(&row, || {
                format!("{} = {}", def.key, scalar_text(&row["value"]))
            })
        }
        SettingsAction::Reset { key, all } => {
            anyhow::ensure!(all != key.is_some(), "choose one preference or --all");
            let key = key
                .as_deref()
                .map(definition)
                .transpose()?
                .map(|def| def.key);
            let rows = db.with_transaction(|conn| {
                for def in PreferenceCatalog::ALL
                    .iter()
                    .filter(|d| key.is_none_or(|k| k == d.key))
                {
                    PreferenceCatalog::set_in(conn, def.key, def.default_value)?;
                }
                preference_rows(PreferenceCatalog::records_in(conn)?)
            })?;
            if let Some(key) = key {
                let row = rows
                    .into_iter()
                    .find(|r| r["key"] == key)
                    .context("preference missing from catalog")?;
                out.emit(&row, || format!("{key} = {}", scalar_text(&row["value"])))
            } else {
                out.emit(&rows, || preference_table(&rows))
            }
        }
    }
}

pub(super) fn setting_input(
    key: &str,
    pos: Option<String>,
    flag: Option<String>,
    stdin: bool,
) -> Result<String> {
    anyhow::ensure!(
        usize::from(pos.is_some()) + usize::from(flag.is_some()) + usize::from(stdin) == 1,
        "supply exactly one of positional value, --value or --stdin"
    );
    if let Some(value) = pos.or(flag) {
        return Ok(value);
    }
    anyhow::ensure!(
        !io::stdin().is_terminal(),
        "expected a value on standard input"
    );
    let mut text = String::new();
    io::stdin().take(65537).read_to_string(&mut text)?;
    anyhow::ensure!(
        text.len() <= 65536,
        "standard input exceeds the preference size limit"
    );
    let text = nonempty(&text, "preference input")?;
    let value = if text.starts_with('{') {
        let mut data: Value = serde_json::from_str(text)?;
        if let Some(given) = data.get("key") {
            anyhow::ensure!(
                definition(
                    given
                        .as_str()
                        .ok_or_else(|| anyhow!("invalid preference input key"))?
                )?
                .key == definition(key)?.key,
                "input key does not match preference"
            );
        }
        data["value"].take()
    } else if text.starts_with(['[', '"']) || text == "null" {
        serde_json::from_str(text)?
    } else {
        return Ok(text.to_owned());
    };
    match value {
        Value::String(s) => Ok(s),
        Value::Number(n) => Ok(n.to_string()),
        Value::Bool(b) => Ok(b.to_string()),
        _ => anyhow::bail!("expected one non-null scalar preference value"),
    }
}
