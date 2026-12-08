//! Import a legacy-compatible Anki collection and its managed media into a new study set.
mod archive;
mod fields;
mod schedules;

pub(crate) use archive::{open_collection,AnkiCollection};
use archive::StagedMedia;
use fields::{Fields,Note};
use crate::{db,models::*,AexusDatabase};
use aexus_mind::{compute_sheet_layout,Sheet,Skeleton,Topic};
use anyhow::{ensure,Context,Result};
use rusqlite::{params,Connection,OptionalExtension};
use serde::Serialize;
use serde_json::Value;
use std::collections::{BTreeMap,HashMap,HashSet};
use std::path::Path;
use uuid::Uuid;

#[derive(Debug,Clone,Serialize)]
#[serde(rename_all="camelCase")]
pub struct AnkiImportSummary {
    #[serde(rename="studySetID")] pub study_set_id:String,
    pub study_set_title:String,
    pub deck_name:String,
    pub imported_node_count:usize,
    pub imported_card_count:usize,
    pub imported_revlog_count:usize,
    pub imported_media_count:usize,
}

struct Metadata {
    created:i64,
    decks:BTreeMap<i64,String>,
    cloze_models:HashSet<i64>,
}

fn metadata(conn:&Connection)->Result<Metadata> {
    let (created,models,decks):(i64,String,String)=conn.query_row(
        "SELECT crt,models,decks FROM col LIMIT 1",[],|r|Ok((r.get(0)?,r.get(1)?,r.get(2)?)))?;
    let parse=|s:&str|->Result<Value>{ if s.trim().is_empty(){Ok(Value::Null)}else{Ok(serde_json::from_str(s)?)} };
    let models=parse(&models)?;
    let decks=parse(&decks)?;
    let mut cloze_models=HashSet::from([1_709_880_101_002i64,1_700_000_000_102i64]);
    for (key,model) in models.as_object().into_iter().flatten() {
        if model["type"].as_i64()==Some(1) {
            if let Ok(id)=key.parse::<i64>() {cloze_models.insert(id);}
        }
    }
    let mut names=BTreeMap::new();
    for (key,deck) in decks.as_object().into_iter().flatten() {
        if let (Ok(id),Some(name))=(key.parse::<i64>(),deck["name"].as_str().filter(|s|!s.trim().is_empty())) {
            names.insert(id,name.trim().to_owned());
        }
    }
    // Anki's newer uncompressed schema can store deck names in a table. Nested deck
    // components there are separated by U+001F rather than the presentation form "::".
    if names.is_empty() && table_exists(conn,"decks")? {
        let mut stmt=conn.prepare("SELECT id,name FROM decks ORDER BY id")?;
        let mut rows=stmt.query([])?;
        while let Some(row)=rows.next()? {
            let name:String=row.get(1)?;
            if !name.trim().is_empty() {names.insert(row.get::<_,i64>(0)?,name.replace('\u{1f}',"::"));}
        }
    }
    Ok(Metadata{created,decks:names,cloze_models})
}

fn table_exists(conn:&Connection,name:&str)->Result<bool> {
    Ok(conn.query_row("SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type='table' AND name=?1)",[name],|r|r.get(0))?)
}

fn uid()->String { Uuid::new_v4().to_string().to_uppercase() }

fn node(study:&str,parent:Option<&str>,title:&str,body:&str,index:i32,now:f64)->MindMapNode{
    MindMapNode{id:uid(),study_set_id:study.to_owned(),parent_id:parent.map(str::to_owned),child_mind_map_owner_id:None,
        has_child_mind_map:false,title:title.to_owned(),body_text:body.to_owned(),excerpt_id:None,merged_excerpt_ids:vec![],
        document_id:None,page_index:None,highlight_rect:None,image_path:None,comments:vec![],tags:vec![],color_index:2,
        x:80.,y:120.,width:236.,height:92.,is_collapsed:false,sort_order:index,linked_node_ids:vec![],created_at:now,updated_at:now}
}

struct LinkedNote {node_id:String, content:Note}

fn read_notes(conn:&Connection,meta:&Metadata,study:&StudySet,file_name:&str,media:&BTreeMap<String,String>,now:f64)
    ->Result<(Vec<MindMapNode>,HashMap<i64,LinkedNote>)>{
    let root=node(&study.id,None,&study.title,&format!("导入自 {file_name}"),0,now);
    let root_id=root.id.clone();
    let mut nodes=vec![root];
    let mut linked=HashMap::new();
    let fields=Fields::new()?;
    let mut stmt=conn.prepare("SELECT id,mid,tags,flds FROM notes ORDER BY id")?;
    let mut rows=stmt.query([])?;
    while let Some(row)=rows.next()? {
        let nid:i64=row.get(0)?;
        let mid:i64=row.get(1)?;
        let tags:String=row.get(2)?;
        let raw:String=row.get(3)?;
        let i=linked.len();
        let own_model=matches!(mid,1_700_000_000_101 | 1_700_000_000_102);
        let note=fields.decode(&raw,&tags,meta.cloze_models.contains(&mid),own_model,i,media);
        let body=if note.cloze {&note.markup} else {&note.answer};
        let mut n=node(&study.id,Some(&root_id),&note.title,body,i32::try_from(i+1)?,now);
        n.tags=note.tags.clone();n.color_index=note.color;n.image_path=note.images.first().cloned();
        for image in note.images.iter().skip(1) {
            n.comments.push(CommentBlock{id:uid(),kind:CommentBlockKind::Image,content:String::new(),
                image_path:Some(image.clone()),drawing_strokes:Vec::new(),created_at:now});
        }
        ensure!(linked.insert(nid,LinkedNote{node_id:n.id.clone(),content:note}).is_none(),"duplicate Anki note id {nid}");
        nodes.push(n);
    }
    Ok((nodes,linked))
}

fn position_nodes(nodes:&mut [MindMapNode]) {
    let make_topic=|n:&MindMapNode| {
        let mut t=Topic::new(&n.title);
        t.id=n.id.clone(); t.labels=n.tags.clone(); t.notes=n.body_text.clone(); t
    };
    let mut root=make_topic(&nodes[0]);
    root.children=nodes[1..].iter().map(make_topic).collect();
    let mut sheet=Sheet::new(&nodes[0].title,root);
    sheet.skeleton=Skeleton::Tree;
    let layout=compute_sheet_layout(&sheet,false);
    let positions:HashMap<_,_>=layout.nodes.into_iter().map(|n|(n.id.clone(),n)).collect();
    for node in nodes {
        if let Some(n)=positions.get(&node.id) {
            node.x=n.x;node.y=n.y;node.width=n.width;node.height=n.height;
        }
    }
}

pub fn import_apkg(db:&AexusDatabase,path:&Path,folder:Option<&str>,title:Option<&str>)->Result<AnkiImportSummary> {
    let mut source:AnkiCollection=open_collection(path)?;
    let meta=metadata(&source.conn)?;
    let primary:Option<i64>=source.conn.query_row("SELECT did FROM cards GROUP BY did ORDER BY count(*) DESC,did LIMIT 1",[],|r|r.get(0)).optional()?;
    let named=primary.and_then(|id|meta.decks.get(&id)).filter(|n|*n!="Default")
        .or_else(||meta.decks.values().find(|n|*n!="Default"));
    let stem=path.file_stem().and_then(|s|s.to_str()).filter(|s|!s.is_empty()).unwrap_or("Imported Deck");
    let deck=named.map(String::as_str).unwrap_or(stem);
    let leaf=deck.rsplit("::").next().map(str::trim).filter(|s|!s.is_empty()).unwrap_or(deck);
    let name=title.map(str::trim).filter(|s|!s.is_empty()).unwrap_or(leaf);
    let mut study=StudySet::new(name,vec![]);
    study.folder_id=folder.map(str::to_owned);
    study.tags=vec!["anki-import".into()];
    let stage=StagedMedia::extract(&mut source,&db.media_dir())?;
    let now=now_millis();
    let file_name=path.file_name().and_then(|s|s.to_str()).unwrap_or(stem);
    let (mut nodes,notes)=read_notes(&source.conn,&meta,&study,file_name,&stage.paths,now)?;
    position_nodes(&mut nodes);
    let (cards,logs)=schedules::read(&source.conn,&meta,&notes,&study.id,deck,now)?;
    ensure!(!cards.is_empty(),"Anki collection contains no importable cards");
    db.with_transaction(|conn| {
        if let Some(id)=folder {
            let exists:bool=conn.query_row("SELECT EXISTS(SELECT 1 FROM folders WHERE id=?1)",[id],|r|r.get(0))?;
            ensure!(exists,"destination folder no longer exists");
        }
        db::write_study(conn,&study)?;
        for n in &nodes {
            conn.execute("INSERT INTO mindmap_nodes(id,study_set_id,parent_id,sort_order,x,y,width,height,updated_at,payload_json)
                          VALUES(?,?,?,?,?,?,?,?,?,?)",
                params![n.id,n.study_set_id,n.parent_id,n.sort_order,n.x,n.y,n.width,n.height,n.updated_at,serde_json::to_string(n)?])?;
        }
        db::materialize_workbook(conn,&study).context("materialize imported workbook and index its topics")?;
        for card in &cards { db::write_card(conn,card)?; }
        for log in &logs { db::write_log(conn,log)?; }
        Ok(())
    })?;
    let summary=AnkiImportSummary{study_set_id:study.id,study_set_title:study.title,deck_name:deck.to_owned(),
        imported_node_count:nodes.len(),imported_card_count:cards.len(),imported_revlog_count:logs.len(),imported_media_count:stage.paths.len()};
    stage.commit();
    Ok(summary)
}
