use super::{normalize_sidebar_tag,sidebar_category_parents,AexusDatabase};
use crate::models::now_millis;
use anyhow::{bail,ensure,Context,Result};
use rusqlite::{params,Connection,OptionalExtension};
use serde::{Deserialize,Serialize};
use serde_json::{json,Value};
use std::cmp::Ordering;
use std::collections::{BTreeMap,BTreeSet,HashSet};

const KEY:&str="library.category-catalog.v1";

#[derive(Clone,Serialize,Deserialize)]
#[serde(rename_all="camelCase")]
pub struct LibraryCategory {
    pub name:String,
    #[serde(default,skip_serializing_if="Option::is_none")]
    pub parent_name:Option<String>,
}

fn validated(raw:&str)->Result<String>{
    let name=normalize_sidebar_tag(raw);
    ensure!(!name.is_empty()&&!name.chars().any(char::is_control),"分类名称不能为空，也不能包含换行或控制字符。");
    Ok(name)
}

fn name_order(a:&str,b:&str)->Ordering{
    let (left,right)=(a.to_lowercase(),b.to_lowercase());
    let (mut l,mut r)=(left.as_str(),right.as_str());
    while !l.is_empty()&&!r.is_empty(){
        if l.as_bytes()[0].is_ascii_digit()&&r.as_bytes()[0].is_ascii_digit(){
            let len=l.bytes().take_while(u8::is_ascii_digit).count();
            let ren=r.bytes().take_while(u8::is_ascii_digit).count();
            let (ln,rest_l)=l.split_at(len);let (rn,rest_r)=r.split_at(ren);
            let (ln,rn)=(ln.trim_start_matches('0'),rn.trim_start_matches('0'));
            let ord=ln.len().cmp(&rn.len()).then_with(||ln.cmp(rn));
            if ord!=Ordering::Equal{return ord;}l=rest_l;r=rest_r;
        }else{
            let (lc,rc)=(l.chars().next().unwrap(),r.chars().next().unwrap());
            if lc!=rc{return lc.cmp(&rc);}l=&l[lc.len_utf8()..];r=&r[rc.len_utf8()..];
        }
    }
    l.len().cmp(&r.len()).then_with(||a.cmp(b))
}

// Keep the original catalog object, including unrecognized category metadata.
// Discovery uses exactly the native library owners, including items in Trash.
struct Catalog {
    raw:Value,
    names:BTreeSet<String>,
}
impl Catalog {
    fn read(conn:&Connection)->Result<Self>{
        let stored:Option<String>=conn.query_row("SELECT value FROM app_kv WHERE key=?", [KEY],|r|r.get(0)).optional()?;
        let (raw,names)=if let Some(saved)=stored {
            let names=sidebar_category_parents(&saved).context("分类目录无法读取；原始记录已保留。")?;
            (serde_json::from_str(&saved)?,names.into_keys().collect())
        }else{(json!({"version":1,"categories":[]}),BTreeSet::new())};
        let mut cat=Self{raw,names};
        let mut q=conn.prepare("WITH owners(payload) AS (SELECT payload_json FROM documents UNION ALL
          SELECT payload_json FROM study_sets UNION ALL SELECT f.payload_json FROM flashcards f
          JOIN study_sets s ON s.id=f.study_set_id) SELECT DISTINCT tag.value FROM owners,
          json_each(owners.payload,'$.tags') tag WHERE tag.type='text'")?;
        for row in q.query_map([],|r|r.get::<_,String>(0))?{
            if let Ok(name)=validated(&row?){cat.add(&name,None)?;}
        }
        Ok(cat)
    }
    fn add(&mut self,name:&str,parent:Option<&str>)->Result<()>{
        if self.names.insert(name.to_owned()){
            let mut row=json!({"name":name});
            if let Some(parent)=parent{row["parentName"]=json!(parent);}
            self.raw["categories"].as_array_mut().context("invalid category list")?.push(row);
        }
        Ok(())
    }
    fn save(&mut self,conn:&Connection)->Result<()>{
        let rows=self.raw["categories"].as_array_mut().context("invalid category list")?;
        rows.sort_by(|a,b|name_order(a["name"].as_str().unwrap_or(""),b["name"].as_str().unwrap_or("")));
        let data=serde_json::to_string(&self.raw)?;
        sidebar_category_parents(&data).context("invalid category catalog; changes rolled back")?;
        conn.execute("INSERT INTO app_kv(key,value) VALUES(?1,?2) ON CONFLICT(key) DO UPDATE SET value=excluded.value
          WHERE value IS NOT excluded.value",params![KEY,data])?;
        Ok(())
    }
}

pub enum CategoryEdit<'a> {
    Rename(&'a str),
    Move(Option<&'a str>),
    Delete { recursive: bool },
}

// CLI catalog edits also discover tags on excerpts, detached cards, native nodes
// and workbook topics. Ordinary shelf listing keeps the native owner set.
fn editable_catalog(conn: &Connection) -> Result<Catalog> {
    let mut catalog = Catalog::read(conn)?;
    let mut stmt = conn.prepare_cached("WITH owners(payload) AS (
        SELECT payload_json FROM excerpts UNION ALL SELECT payload_json FROM mindmap_nodes
        UNION ALL SELECT payload_json FROM flashcards WHERE study_set_id NOT IN (SELECT id FROM study_sets))
        SELECT DISTINCT tag.value FROM owners, json_each(owners.payload,'$.tags') tag WHERE tag.type='text'")?;
    for row in stmt.query_map([], |r| r.get::<_, String>(0))? {
        if let Ok(name) = validated(&row?) { catalog.add(&name, None)?; }
    }
    let mut stmt = conn.prepare_cached("SELECT payload_json FROM study_mind_maps")?;
    let mut rows = stmt.query([])?;
    while let Some(row) = rows.next()? {
        let book: aexus_mind::Workbook = serde_json::from_str(row.get_ref(0)?.as_str()?)?;
        for (_, topic) in book.topics() {
            for label in &topic.labels {
                if let Ok(name) = validated(label) { catalog.add(&name, None)?; }
            }
        }
    }
    Ok(catalog)
}

pub fn register_all_categories<'a>(conn: &Connection, tags: impl IntoIterator<Item = &'a String>) -> Result<()> {
    let mut catalog = editable_catalog(conn)?;
    for tag in tags { catalog.add(&validated(tag)?, None)?; }
    catalog.save(conn)
}

fn tag_text(tags: &Value) -> String {
    tags.as_array().into_iter().flatten().filter_map(Value::as_str).collect::<Vec<_>>().join(" ")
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
        .any(|tag| affected.contains(&normalize_sidebar_tag(tag)))
    {
        return false;
    }
    let mut set = BTreeSet::new();
    for item in items {
        if let Some(s) = item.as_str() {
            let tag = normalize_sidebar_tag(s);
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
    affected: &BTreeSet<String>,
    replacement: Option<&str>,
) -> bool {
    let mut touched = false;
    for path in ["/labels", "/extras/aexus.margin.nodeDetails/tags", "/tags"] {
        if let Some(tags) = topic.pointer_mut(path) {
            touched |= replace_tags(tags, affected, replacement);
        }
    }
    if let Some(children) = topic.get_mut("children").and_then(|v| v.as_array_mut()) {
        for child in children {
            touched |= patch_topics(child, affected, replacement);
        }
    }
    touched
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
        let mut stmt = conn.prepare_cached(&format!(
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
                    let tags_raw = tag_text(&value["tags"]);
                    let tags = crate::search::space_cjk_latin_boundaries(&tags_raw);
                    conn.execute(
                        "UPDATE aexus_fts SET tags=?3 WHERE entity_id=?1 AND entity_kind=?2",
                        rusqlite::params![id, kind, tags.as_ref()],
                    )?;
                }
            }
        }
    }
    let mut stmt = conn.prepare_cached("SELECT study_set_id,payload_json FROM study_mind_maps")?;
    let books = stmt
        .query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)))?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    drop(stmt);
    for (owner, raw) in books {
        let mut value: serde_json::Value = serde_json::from_str(&raw)?;
        let mut changed = false;
        for sheet in value
            .get_mut("sheets")
            .and_then(|v| v.as_array_mut())
            .into_iter()
            .flatten()
        {
            if let Some(root) = sheet.get_mut("root") {
                changed |= patch_topics(root, affected, replacement);
            }
            for topic in sheet
                .get_mut("floating")
                .and_then(|v| v.as_array_mut())
                .into_iter()
                .flatten()
            {
                changed |= patch_topics(topic, affected, replacement);
            }
        }
        if changed {
            conn.execute("UPDATE study_mind_maps SET payload_json=?2,revision=revision+1 WHERE study_set_id=?1",rusqlite::params![owner,serde_json::to_string(&value)?])?;
            let book: aexus_mind::Workbook = serde_json::from_value(value)?;
            super::topic_index::sync(conn, &owner, &book)?;
        }
    }
    Ok(())
}

impl AexusDatabase {
    /// Update the existing catalog JSON in the same transaction as tag assignments.
    pub fn edit_library_category(&self, name: &str, edit: CategoryEdit<'_>) -> Result<Value> {
        let name = validated(name)?;
        self.with_transaction(|conn| {
            let mut catalog = editable_catalog(conn)?;
            let rows = catalog.raw["categories"].as_array_mut().context("invalid category list")?;
            let index = rows.iter().position(|row| row["name"] == name).with_context(|| format!("category not found: {name}"))?;
            let mut deleted = BTreeSet::new();
            let (operation, entry) = match edit {
                CategoryEdit::Rename(raw) => {
                    let next = validated(raw)?;
                    if next != name {
                        ensure!(!catalog.names.contains(&next), "category already exists: {next}");
                        rows[index]["name"] = json!(next);
                        for row in rows.iter_mut().filter(|row| row["parentName"] == name) {
                            row["parentName"] = json!(next);
                        }
                        rewrite_assignments(conn, &BTreeSet::from([name.clone()]), Some(&next))?;
                    }
                    ("rename", Some(next))
                }
                CategoryEdit::Move(raw) => {
                    let parent = raw.map(validated).transpose()?;
                    set_parent(&mut rows[index], parent.as_deref());
                    ("move", Some(name.clone()))
                }
                CategoryEdit::Delete { recursive } => {
                    let parent = rows[index]["parentName"].as_str().map(str::to_owned);
                    deleted.insert(name.clone());
                    if recursive {
                        let mut children = BTreeMap::<String, Vec<String>>::new();
                        for row in rows.iter() {
                            if let (Some(p), Some(id)) = (row["parentName"].as_str(), row["name"].as_str()) {
                                children.entry(p.into()).or_default().push(id.into());
                            }
                        }
                        let mut pending = vec![name.clone()];
                        while let Some(id) = pending.pop() {
                            for child in children.remove(&id).unwrap_or_default() {
                                if deleted.insert(child.clone()) { pending.push(child); }
                            }
                        }
                    }
                    rows.retain(|row| row["name"].as_str().is_none_or(|id| !deleted.contains(id)));
                    for row in rows.iter_mut().filter(|row| row["parentName"] == name) {
                        set_parent(row, parent.as_deref());
                    }
                    rewrite_assignments(conn, &deleted, None)?;
                    ("delete", None)
                }
            };
            let category = entry.as_ref().and_then(|id| rows.iter().find(|r| r["name"].as_str() == Some(id.as_str())))
                .map(|r| json!({"name":r["name"],"parentName":r["parentName"]}));
            catalog.save(conn)?;
            Ok(json!({"operation":operation,"id":entry.as_ref().or_else(||deleted.first()),"category":category,"deletedNames":deleted}))
        })
    }
}

fn set_parent(row: &mut Value, parent: Option<&str>) {
    if let Some(value) = parent {
        row["parentName"] = json!(value);
    } else if let Some(obj) = row.as_object_mut() {
        obj.remove("parentName");
    }
}

pub(super) fn register(conn:&Connection,tags:&[String])->Result<()>{
    let mut catalog=Catalog::read(conn)?;
    for tag in tags{catalog.add(&validated(tag)?,None)?;}
    catalog.save(conn)
}

/// Keep the local parent for duplicate names, including names discovered on local items.
pub(crate) fn merge(source: &Connection, destination: &Connection) -> Result<()> {
    let incoming = Catalog::read(source)?;
    let mut local = Catalog::read(destination)?;
    let rows = local.raw["categories"].as_array_mut().context("invalid category list")?;
    let before = rows.len();
    for row in incoming.raw["categories"].as_array().context("invalid category list")? {
        let name = row["name"].as_str().context("invalid category name")?;
        if local.names.insert(name.to_owned()) {
            rows.push(row.clone());
        }
    }
    if rows.len() != before {
        local.save(destination)?;
    }
    Ok(())
}

impl AexusDatabase{
    pub fn list_library_categories(&self)->Result<Vec<LibraryCategory>>{
        self.with_conn(|conn|{
            let tx=conn.transaction()?;
            let catalog=Catalog::read(&tx)?;
            let mut rows:Vec<LibraryCategory>=serde_json::from_value(catalog.raw["categories"].clone())?;
            rows.sort_by(|a,b|name_order(&a.name,&b.name));tx.commit()?;Ok(rows)
        })
    }
    pub fn create_library_category(&self,name:&str,parent_name:Option<&str>)->Result<LibraryCategory>{
        let name=validated(name)?;let parent_name=parent_name.map(validated).transpose()?;
        self.with_transaction(|conn|{
            let mut catalog=Catalog::read(conn)?;
            ensure!(!catalog.names.contains(&name),"分类「{name}」已存在，请使用其他名称。");
            if let Some(parent)=&parent_name{ensure!(catalog.names.contains(parent),"分类「{parent}」已不存在。");}
            catalog.add(&name,parent_name.as_deref())?;
            catalog.save(conn)?;
            Ok(LibraryCategory{name,parent_name})
        })
    }
    pub fn apply_library_category_assignments(&self,kind:&str,ids:&[String],changes:&BTreeMap<String,bool>)->Result<usize>{
        let table=match kind{"document"=>"documents","study"=>"study_sets",_=>bail!("unknown library category assignment target: {kind}")};
        if changes.is_empty(){return Ok(0);}
        let mut requested=BTreeMap::new();
        for (raw,enabled) in changes{
            let name=validated(raw)?;
            if let Some(previous)=requested.insert(name,*enabled){
                ensure!(previous==*enabled,"conflicting normalized category assignments");
            }
        }
        let ids:BTreeSet<_>=ids.iter().collect();
        self.with_transaction(|conn|{
            register(conn,&requested.keys().cloned().collect::<Vec<_>>())?;
            let mut fetch=conn.prepare(&format!("SELECT json_extract(payload_json,'$.tags') FROM {table} WHERE id=? AND is_trashed=0"))?;
            let mut update=conn.prepare(&format!("UPDATE {table} SET updated_at=?2,
                payload_json=json_set(payload_json,'$.tags',json(?3),'$.updatedAt',?2) WHERE id=?1 AND is_trashed=0"))?;
            let mut count=0;
            for id in ids {
                let raw:Option<String>=fetch.query_row([id],|r|r.get(0)).optional()?.with_context(||format!("{kind}「{id}」已不存在或在回收站中。"))?;
                let before:Vec<String>=raw.as_deref().map(serde_json::from_str).transpose()?.unwrap_or_default();
                let mut seen=HashSet::new();let mut after=Vec::new();
                for raw in &before{
                    let name=normalize_sidebar_tag(raw);
                    if !name.is_empty()&&requested.get(&name)!=Some(&false)&&seen.insert(name.clone()){after.push(name);}
                }
                for (name,enabled) in &requested{if *enabled&&seen.insert(name.clone()){after.push(name.clone());}}
                if before!=after{
                    let encoded=serde_json::to_string(&after)?;
                    ensure!(update.execute(params![id,now_millis(),encoded])?==1,"分类未能保存，请重试。");
                    let verified:Option<String>=fetch.query_row([id],|r|r.get(0))?;
                    ensure!(verified.as_deref()==Some(encoded.as_str()),"分类未能保存，请重试。");
                    count+=1;
                }
            }
            Ok(count)
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn invalid_discovered_tags_do_not_block_unrelated_category_edits() -> Result<()> {
        let db = AexusDatabase::open_in_memory()?;
        let mut study = crate::StudySet::new("Legacy tags", vec![]);
        study.tags = vec!["bad\nlabel".into()];
        db.upsert_study_set(&study)?;
        db.create_library_category("A", None)?;
        db.edit_library_category("A", CategoryEdit::Rename("B"))?;
        db.edit_library_category("B", CategoryEdit::Delete { recursive: false })?;
        assert!(db.list_library_categories()?.is_empty());
        assert_eq!(db.get_study_set(&study.id)?.unwrap().tags, study.tags);

        let invalid = json!({"version":1,"categories":[{"name":"bad\nlabel"}]}).to_string();
        db.set_kv(KEY, &invalid)?;
        assert!(db.create_library_category("C", None).is_err());
        assert_eq!(db.get_kv(KEY)?.as_deref(), Some(invalid.as_str()));
        Ok(())
    }

    #[test]
    fn category_edits_keep_duplicate_topic_indexes_and_raw_workbooks() -> Result<()> {
        let db = AexusDatabase::open_in_memory()?;
        let study = crate::StudySet::new("Duplicate topics", vec![]);
        db.upsert_study_set(&study)?;
        db.create_library_category("Legacy", None)?;
        let mut book = json!({"future":{"keep":[1,2]},"sheets":[
            {"id":"one","root":{"id":"dup","title":"first","labels":["A"],"future":7,
                "children":[{"id":"child","title":"child","labels":["A"]}]},
                "floating":[{"id":"free","title":"free","extras":{
                    "aexus.margin.nodeDetails":{"tags":["Legacy"],"future":true}}}]},
            {"id":"two","root":{"id":"dup","title":"second","labels":["B"]}}
        ]});
        db.with_transaction(|conn| super::super::rows::restore_workbook_record(conn, &study.id, &book))?;

        for (old, next, expected_revision, paths) in [
            ("A", "C", 2_i64, vec!["/sheets/0/root/labels", "/sheets/0/root/children/0/labels"]),
            ("Legacy", "Fresh", 3, vec!["/sheets/0/floating/0/extras/aexus.margin.nodeDetails/tags"]),
        ] {
            db.edit_library_category(old, CategoryEdit::Rename(next))?;
            for path in paths {
                *book.pointer_mut(path).unwrap() = json!([next]);
            }
            db.with_conn(|conn| {
                let (revision, raw): (i64, String) = conn.query_row(
                    "SELECT revision,payload_json FROM study_mind_maps WHERE study_set_id=?",
                    [&study.id], |r| Ok((r.get(0)?, r.get(1)?)),
                )?;
                assert_eq!(revision, expected_revision);
                assert_eq!(serde_json::from_str::<Value>(&raw)?, book);
                let entries = conn.prepare(
                    "SELECT title,tags FROM aexus_fts WHERE entity_kind='mindMapNode' AND study_set_id=? ORDER BY title",
                )?.query_map([&study.id], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)))?
                    .collect::<rusqlite::Result<Vec<_>>>()?;
                let expected = [("child", "C"), ("first", "C"), ("free", ""), ("second", "B")]
                    .map(|(title, tags)| (title.to_owned(), tags.to_owned()));
                assert_eq!(entries, expected);
                let native: i64 = conn.query_row("SELECT count(*) FROM mindmap_nodes", [], |r| r.get(0))?;
                assert_eq!(native, 0);
                Ok(())
            })?;
        }
        Ok(())
    }

    #[test]
    fn catalog_edits_preserve_unknown_fields_and_reject_cycles_atomically() -> Result<()> {
        let db = AexusDatabase::open_in_memory()?;
        db.set_kv(KEY, &json!({"version":1,"future":{"keep":[1,2]},"categories":[
            {"name":"A","icon":"cyan"},{"name":"B","parentName":"A","badge":{"v":3}},{"name":"C"}
        ]}).to_string())?;
        db.edit_library_category("A", CategoryEdit::Rename("D"))?;
        let snapshot = db.get_kv(KEY)?.unwrap();
        assert!(db.edit_library_category("D", CategoryEdit::Move(Some("B"))).is_err());
        assert_eq!(db.get_kv(KEY)?.as_deref(), Some(snapshot.as_str()));
        let v: Value = serde_json::from_str(&snapshot)?;
        let rows = v["categories"].as_array().unwrap();
        assert_eq!(rows.iter().find(|v| v["name"] == "D").unwrap()["icon"], "cyan");
        assert_eq!(rows.iter().find(|v| v["name"] == "B").unwrap()["parentName"], "D");
        db.edit_library_category("D", CategoryEdit::Move(Some("C")))?;
        db.edit_library_category("D", CategoryEdit::Delete { recursive: false })?;
        let v: Value = serde_json::from_str(&db.get_kv(KEY)?.unwrap())?;
        assert_eq!(v["future"], json!({"keep":[1,2]}));
        let child = v["categories"].as_array().unwrap().iter().find(|v| v["name"] == "B").unwrap();
        assert_eq!(child, &json!({"name":"B","parentName":"C","badge":{"v":3}}));
        Ok(())
    }
}
