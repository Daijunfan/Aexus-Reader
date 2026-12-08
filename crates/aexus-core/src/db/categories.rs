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
            let name=normalize_sidebar_tag(&row?);if !name.is_empty(){cat.add(&name,None)?;}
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

pub(super) fn register(conn:&Connection,tags:&[String])->Result<()>{
    let mut catalog=Catalog::read(conn)?;
    for tag in tags{catalog.add(&validated(tag)?,None)?;}
    catalog.save(conn)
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
