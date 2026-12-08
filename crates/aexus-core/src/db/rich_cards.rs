pub(super) mod mirror;
use super::{read_study,read_workbook,review_sync,write_card,AexusDatabase};
use crate::models::{Excerpt,StudySet};
use aexus_mind::Topic;
use aexus_review::cloze::has_cloze_markup;
use aexus_review::{Flashcard,FlashcardQuestionMode};
use anyhow::{ensure,Context,Result};
use base64::{engine::general_purpose::STANDARD,Engine};
use rusqlite::{params,Connection,OptionalExtension};
use serde_json::Value;
use std::io::{Cursor,Write};
use std::path::Path;

const DETAILS:&str="aexus.margin.nodeDetails";
const LEGACY_ID:&str="aexus.margin.legacyNodeID";

fn legacy_id(topic:&Topic)->Option<&str>{
    topic.extras.get(LEGACY_ID).and_then(Value::as_str)
}
fn checked_node(conn:&Connection,study_id:&str,node_id:&str,revision:i64)->Result<(StudySet,Topic)>{
    ensure!(!node_id.trim().is_empty(),"missing card node");
    let study=read_study(conn,study_id)?.filter(|s|!s.is_trashed).context("学习集已移除或在回收站中")?;
    let (actual,book)=read_workbook(conn,study_id)?.context("工作簿尚未载入")?;
    ensure!(actual==revision,"revision conflict: expected {revision}, actual {actual}");
    let mut matched=None;
    for sheet in &book.sheets{
        let mut pending=vec![&sheet.root];pending.extend(&sheet.floating);
        while let Some(topic)=pending.pop(){
            if topic.id==node_id || legacy_id(topic)==Some(node_id) {
                ensure!(matched.is_none(),"节点标识不唯一，请重新载入工作簿");
                matched=Some(topic.clone());
            }
            pending.extend(&topic.children);
        }
    }
    Ok((study,matched.context("节点已不在当前工作簿")?))
}
fn linked(conn:&Connection,study:&StudySet,topic:&Topic)->Result<Vec<Flashcard>>{
    let mut q=conn.prepare("SELECT f.payload_json FROM flashcards f
        WHERE f.study_set_id=?1 AND json_extract(f.payload_json,'$.sourceNodeID') IN (?2,?3)
        ORDER BY f.due_at, f.rowid")?;
    let rows=q.query_map(params![study.id,topic.id,legacy_id(topic)],|r|r.get::<_,String>(0))?;
    let mut cards=vec![];for raw in rows{cards.push(serde_json::from_str(&raw?)?);}Ok(cards)
}
fn join(a:&str,b:&str,separator:&str)->String{
    [a,b].into_iter().filter(|s|!s.is_empty()).collect::<Vec<_>>().join(separator)
}
fn synchronize(conn:&Connection,study:&StudySet,topic:&Topic,cards:&[Flashcard])->Result<()>{
    let details=topic.extras.get(DETAILS);
    let field=|key:&str|details.and_then(|d|d.get(key));
    let mut body=field("bodyText").and_then(Value::as_str).unwrap_or(&topic.notes).to_owned();
    let excerpt_id=topic.excerpt_id().or_else(||field("excerptID").and_then(Value::as_str));
    if let Some(excerpt_id)=excerpt_id.filter(|_|!has_cloze_markup(&body)){
        let raw:Option<String>=conn.query_row("SELECT payload_json FROM excerpts WHERE study_set_id=? AND id=?",
            params![study.id,excerpt_id],|r|r.get(0)).optional()?;
        if let Some(raw)=raw {
            let ex:Excerpt=serde_json::from_str(&raw)?;
            if ex.text==body && !ex.cloze_spans.is_empty(){body=ex.effective_cloze_markup();}
        }
    }
    let comments=field("comments").and_then(Value::as_array).into_iter().flatten()
        .filter_map(|c|c.get("content")?.as_str()).filter(|s|!s.is_empty()).collect::<Vec<_>>().join("\n\n");
    let title=&topic.title;
    let cloze=has_cloze_markup(title)||has_cloze_markup(&body);
    let mode=if cloze{FlashcardQuestionMode::Cloze}else if !comments.is_empty()&&!body.is_empty(){FlashcardQuestionMode::ExcerptToComment}else{FlashcardQuestionMode::TitleToContent};
    let plain_title=review_sync::preview(title,false);
    let plain_body=review_sync::preview(&body,false);
    let mut card=cards.first().cloned().unwrap_or_else(||Flashcard::new(&study.id,&study.title,"","",""));
    if cards.is_empty(){card.source_excerpt_id=excerpt_id.map(str::to_owned);}
    if card.source_node_id.as_deref().is_some_and(|old|old!=topic.id.as_str()){
        conn.execute("INSERT OR IGNORE INTO card_link_origins(card_id,study_set_id,original_node_id) VALUES(?,?,?)",
            params![card.id,study.id,card.source_node_id])?;
    }
    card.source_node_id=Some(topic.id.clone());
    if card.is_question_manually_edited!=Some(true){
        card.question_mode=mode;
        let masked_title=review_sync::preview(title,true);
        card.front_title=if masked_title.is_empty(){"重点卡片".into()}else{masked_title.clone()};
        card.front_prompt=match mode{
            FlashcardQuestionMode::Cloze=>join(&masked_title,&review_sync::preview(&body,true),"\n"),
            FlashcardQuestionMode::ExcerptToComment=>plain_body.clone(),
            _ if plain_title.is_empty()=>plain_body.clone(),_=>plain_title.clone(),
        };
        if cloze&&card.front_prompt.is_empty(){card.front_prompt="重点卡片".into();}
        card.cloze_markup=if cloze{join(title,&body,"\n")}else{String::new()};
    }
    let back=join(&plain_body,&review_sync::preview(&comments,false),"\n\n");
    card.back_content=if back.is_empty(){plain_title}else{back};
    card.image_path=field("imagePath").and_then(Value::as_str).map(str::to_owned);
    card.tags=topic.labels.clone();
    card.color_index=topic.color_index().or_else(||field("colorIndex").and_then(Value::as_i64).and_then(|v|i32::try_from(v).ok())).unwrap_or(0);
    card.document_id=topic.document_id().or_else(||field("documentID").and_then(Value::as_str)).map(str::to_owned);
    card.page_index=topic.page_index().or_else(||field("pageIndex").and_then(Value::as_i64).and_then(|v|i32::try_from(v).ok()));
    card.highlight_rect=field("highlightRect").filter(|v|!v.is_null()).map(|v|serde_json::from_value(v.clone())).transpose()?;
    write_card(conn,&card)
}

impl AexusDatabase{
    pub fn set_node_review_membership(&self,study_set_id:&str,node_id:&str,expected_revision:i64,action:&str)->Result<Vec<Flashcard>>{
        ensure!(matches!(action,"sync"|"remove"),"unknown review membership action");
        self.with_transaction(|conn|{
            let (study,topic)=checked_node(conn,study_set_id,node_id,expected_revision)?;
            let cards=linked(conn,&study,&topic)?;
            if action=="sync"{synchronize(conn,&study,&topic,&cards)?;}
            else{
                for card in cards{
                    conn.execute("DELETE FROM review_undo WHERE card_id=?",[&card.id])?;
                    conn.execute("DELETE FROM card_link_origins WHERE study_set_id=? AND card_id=?",params![study.id,card.id])?;
                    conn.execute("DELETE FROM native_geometry WHERE table_name='flashcards' AND row_id=?",[&card.id])?;
                    conn.execute("DELETE FROM aexus_fts WHERE entity_kind='flashcard' AND entity_id=?",[&card.id])?;
                    conn.execute("DELETE FROM flashcards WHERE study_set_id=? AND id=?",params![study.id,card.id])?;
                }
            }
            linked(conn,&study,&topic)
        })
    }

    pub fn store_card_comment_image(&self,study_set_id:&str,node_id:&str,expected_revision:i64,png_base64:&str)->Result<String>{
        ensure!(self.db_path!=Path::new(":memory:"),"comment media requires a persistent library");
        ensure!(png_base64.len()<=48*1024*1024,"PNG data exceeds 36 MiB");
        let bytes=STANDARD.decode(png_base64).context("无效 PNG Base64 编码")?;
        ensure!(bytes.starts_with(b"\x89PNG\r\n\x1a\n"),"批注图片必须为 PNG");
        let reader=image::ImageReader::with_format(Cursor::new(&bytes),image::ImageFormat::Png);
        let (w,h)=reader.into_dimensions()?;
        ensure!(w>0 && h>0 && u64::from(w)*u64::from(h)<=32*1024*1024,"批注图片像素尺寸过大或无效");
        // Decode the entire PNG (including compressed pixel data) before storing an immutable revision.
        image::load_from_memory_with_format(&bytes,image::ImageFormat::Png).context("PNG 图像解码失败")?;
        let path=self.with_transaction(|conn|{
            checked_node(conn,study_set_id,node_id,expected_revision)?;
            let root=self.storage_root().canonicalize()?;
            let media=self.media_dir().canonicalize()?;
            ensure!(media.parent()==Some(root.as_path()) && media.is_dir(),"媒体目录不属于当前资料库");
            let mut staged=tempfile::Builder::new().prefix("comment_img_").suffix(".png").rand_bytes(20).tempfile_in(media)?;
            staged.write_all(&bytes)?;staged.as_file().sync_all()?;
            Ok(staged.into_temp_path())
        })?;
        // A failed transaction drops the staged path. Once returned, undo snapshots and archives may reference it.
        let name=path.to_str().context("media path is not representable in UTF-8")?.to_owned();
        path.keep().map_err(|e|e.error)?;
        Ok(name)
    }
}
