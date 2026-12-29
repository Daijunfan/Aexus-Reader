use crate::models::{CodablePoint,CodableRect,PdfExtendedNote};
use crate::pdf_engine::{native_anchor_from_viewport,normalize_native_pdf_rects};
use anyhow::{ensure,Context,Result};
use rusqlite::{params,Connection,OptionalExtension};
use serde_json::{json,Value};
use std::collections::{BTreeMap,HashMap};
use std::path::{Path,PathBuf};

// Replacing or purging a notebook removes its revision rows, including deletion
// markers. Retain the same high-water mark as the Swift store across recreation.
pub(crate) fn remember_paper_revisions(
    prior: &Connection,
    live: &Connection,
    study: Option<&str>,
    document: Option<&str>,
) -> Result<()> {
    let highest: i32 = prior.query_row(
        "SELECT max(coalesce(max(revision),0),
            coalesce((SELECT CAST(value AS INTEGER) FROM app_kv WHERE key='notebook.purged-paper-revision'),0))
         FROM pdf_extended_notes WHERE (?1 IS NULL OR study_set_id=?1) AND (?2 IS NULL OR document_id=?2)",
        params![study,document], |r| r.get(0),
    )?;
    if highest > 0 {
        live.execute(
            "INSERT INTO app_kv(key,value) VALUES('notebook.purged-paper-revision',?1)
             ON CONFLICT(key) DO UPDATE SET value=excluded.value WHERE CAST(value AS INTEGER)<?1",
            [highest],
        )?;
    }
    Ok(())
}

pub(crate) fn advance_paper_revisions(
    conn: &Connection,
    study: Option<&str>,
    document: Option<&str>,
) -> Result<()> {
    let prior: i32 = conn.query_row(
        "SELECT coalesce((SELECT CAST(value AS INTEGER) FROM app_kv WHERE key='notebook.purged-paper-revision'),0)",
        [], |r| r.get(0),
    )?;
    let mut update = conn.prepare(
        "UPDATE pdf_extended_notes SET revision=max(revision,?3)+1,
         payload_json=json_set(payload_json,'$.revision',max(revision,?3)+1)
         WHERE (?1 IS NULL OR study_set_id=?1) AND (?2 IS NULL OR document_id=?2)
         RETURNING revision",
    )?;
    let mut rows = update.query(params![study, document, prior])?;
    while let Some(row) = rows.next()? {
        row.get::<_, i32>(0).context("扩展笔记版本号溢出")?;
    }
    Ok(())
}

pub(super) fn pdf_document_path(conn: &Connection, id: &str) -> Result<Option<String>> {
    let row: Option<(String, String)> = conn
        .query_row(
            "SELECT file_path, format FROM documents WHERE id=?1",
            [id],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .optional()?;
    Ok(row.and_then(|(path, format)| format.eq_ignore_ascii_case("pdf").then_some(path)))
}

fn document_path(conn: &Connection, id: &str) -> Result<Option<PathBuf>> {
    Ok(pdf_document_path(conn, id)?
        .map(PathBuf::from)
        .filter(|p| p.is_file()))
}

fn rectangle(p:CodablePoint)->CodableRect {
    CodableRect{x:p.x,y:p.y,width:0.0,height:0.0,is_normalized:true}
}

fn project(notes:&mut [PdfExtendedNote],path:Option<&Path>)->Result<()> {
    let mut pages:BTreeMap<i32,Vec<(usize,CodableRect)>> = BTreeMap::new();
    for (index,note) in notes.iter_mut().enumerate() {
        if note.input.native_position {
            if let Some(anchor) = note.native_anchor {
                // When the original PDF is detached, retain its exact native point. The flat-page
                // projection remains usable until a crop/rotation can be read from the file.
                note.anchor_x = anchor.x;
                note.anchor_y = 1.0-anchor.y;
                pages.entry(note.page_index).or_default().push((index,rectangle(anchor)));
            }
            note.input.native_position=false;
        }
    }
    if let Some(path)=path {
        for (page,entries) in pages {
            let rects:Vec<_>=entries.iter().map(|(_,r)|*r).collect();
            for ((i,_),point) in entries.into_iter().zip(normalize_native_pdf_rects(path,page,&rects)?) {
                notes[i].anchor_x=point.x;
                notes[i].anchor_y=point.y;
            }
        }
    }
    Ok(())
}

pub(super) fn list(db:&super::AexusDatabase,study:&str,document:&str)->Result<Vec<PdfExtendedNote>> {
    let (mut notes,path)=db.with_conn(|conn| {
        let q="SELECT payload_json FROM pdf_extended_notes WHERE study_set_id=?1 AND document_id=?2 AND payload_json IS NOT NULL ORDER BY page_index,id";
        let mut stmt=conn.prepare(q)?;
        let mut notes=Vec::new();
        for row in stmt.query_map([study,document],|r|r.get::<_,String>(0))? {
            let mut note=serde_json::from_str::<PdfExtendedNote>(&row?)?;
            // The persisted MediaBox anchor remains canonical if the PDF is reattached or its crop changes.
            note.input.native_position=note.native_anchor.is_some();
            notes.push(note);
        }
        Ok((notes,document_path(conn,document)?))
    })?;
    project(&mut notes,path.as_deref())?;
    for note in &mut notes {
        note.input.missing_x=false;
        note.input.missing_height=false;
        note.input.missing_strokes=false;
    }
    Ok(notes)
}

fn same_position(a:&PdfExtendedNote,b:&PdfExtendedNote)->bool {
    a.document_id==b.document_id && a.page_index==b.page_index
        && (a.anchor_x-b.anchor_x).abs()<1e-9 && (a.anchor_y-b.anchor_y).abs()<1e-9
}

/// Preserve native anchor precision on text-only edits, including off-crop anchors clipped for display.
pub(super) fn prepare(conn:&Connection,incoming:&PdfExtendedNote)->Result<Value> {
    let path=document_path(conn,&incoming.document_id)?;
    let old:Option<String>=conn.query_row("SELECT payload_json FROM pdf_extended_notes WHERE id=?1",[&incoming.id],
        |r|r.get::<_,Option<String>>(0)).optional()?.flatten();
    prepare_with_inputs(incoming, old.as_deref(), path.as_deref())
}

pub(super) fn prepare_with_inputs(
    incoming: &PdfExtendedNote,
    old: Option<&str>,
    path: Option<&Path>,
) -> Result<Value> {
    let mut previous=old.map(serde_json::from_str::<PdfExtendedNote>).transpose()?;
    if let Some(old)=previous.as_mut() {
        old.input.native_position=old.native_anchor.is_some();
        project(std::slice::from_mut(old),path)?;
    }
    let mut note=incoming.clone();
    if let Some(old)=previous.as_ref() {
        if note.input.missing_x && !note.input.native_position {note.anchor_x=old.anchor_x;}
        if note.input.missing_height {note.minimum_height=old.minimum_height;}
        if note.input.missing_strokes {note.strokes.clone_from(&old.strokes);}
    }
    if note.input.native_position {
        project(std::slice::from_mut(&mut note),path)?;
    } else if let Some(anchor)=previous.as_ref().filter(|old|same_position(&note,old)).and_then(|old|old.native_anchor) {
        note.native_anchor=Some(anchor);
    } else if note.native_anchor.is_some() {
        // A full copy may carry a precise off-crop source anchor and a clipped UI position.
        // An existing note may instead have a stale native anchor after a WebView drag.
        if path.is_some() {
            let mut candidate=note.clone();
            candidate.input.native_position=true;
            project(std::slice::from_mut(&mut candidate),path)?;
            if !same_position(&note,&candidate) { note.native_anchor=None; }
        } else if previous.is_some() {
            note.native_anchor=None;
        }
    }
    let mut json=serde_json::to_value(&note)?;
    // Merge unknown geometry and block fields before converting legacy handwriting. The received
    // note can be a copy from another library and may therefore have no previous database row.
    for source in [note.input.source.as_deref(),previous.as_ref().and_then(|old|old.input.source.as_deref())].into_iter().flatten() {
        for key in ["anchor","blocks","strokes"] {
            if let (Some(old),Some(next))=(source.get(key),json.get_mut(key)) {
                super::rows::retain_extension_fields(old,next);
            }
        }
    }
    native_note_payload(&mut json,path)?;
    Ok(json)
}

/// Convert an older v4 row to Swift's PDFExtendedNote wire fields without discarding extension data.
/// Call before archive date conversion; the transformation itself does not parse dates.
pub(crate) fn native_note_payload(note:&mut Value,pdf_path:Option<&Path>)->Result<()> {
    ensure!(note.is_object(),"扩展笔记记录无效");
    if note["anchor"]["x"].as_f64().zip(note["anchor"]["y"].as_f64()).is_none() {
        let x=note["anchorX"].as_f64().unwrap_or(0.5);
        let y=note["anchorY"].as_f64().unwrap_or(0.5);
        ensure!(x.is_finite() && y.is_finite(),"无效的笔记位置");
        let display=CodablePoint{x:x.clamp(0.0,1.0),y:y.clamp(0.0,1.0)};
        let anchor=if let Some(path)=pdf_path.filter(|p|p.is_file()) {
            let page=note["pageIndex"].as_i64().and_then(|p|i32::try_from(p).ok()).context("无效的笔记页码")?;
            native_anchor_from_viewport(path,page,display)?
        } else { CodablePoint{x:display.x,y:1.0-display.y} };
        note["anchor"]=serde_json::to_value(anchor)?;
    }
    let mode=note["displayMode"].as_str().or_else(||note["mode"].as_str()).unwrap_or("margin").to_owned();
    if let Some(fields)=note.as_object_mut() { fields.remove("displayMode"); }
    note["mode"]=mode.into();
    if note["minimumHeight"].is_null() {note["minimumHeight"]=json!(96.0);}
    if note["strokes"].is_null() {note["strokes"]=json!([]);}
    if note["blocks"].is_null() {note["blocks"]=json!([]);}
    // v3 stores handwriting at the top level. Convert legacy v4 drawing blocks while
    // retaining any accompanying image as an image block accepted by Swift.
    let blocks=std::mem::take(note["blocks"].as_array_mut().context("笔记块格式无效")?);
    let mut originals=Vec::new();
    let strokes=note["strokes"].as_array_mut().context("笔迹格式无效")?;
    let mut positions:HashMap<String,usize>=strokes.iter().enumerate().filter_map(|(i,s)|Some((s["id"].as_str()?.to_owned(),i))).collect();
    let mut kept=Vec::new();
    for mut block in blocks {
        if block["kind"].as_str()!=Some("drawing") {kept.push(block);continue;}
        let id=block["id"].as_str().context("手绘笔记缺少标识")?;
        originals.push(block.clone());
        for (i,points) in block["drawingStrokes"].as_array().into_iter().flatten().enumerate() {
            if points.as_array().is_none_or(Vec::is_empty) {continue;}
            let mut stroke_id=format!("{id}-stroke-{i}");
            let color=block["colorIndex"].as_i64().unwrap_or(0);
            let width=block["width"].as_f64().unwrap_or(2.5);
            loop {
                match positions.get(&stroke_id) {
                    Some(&n) if strokes[n]["points"]==*points && strokes[n]["colorIndex"].as_i64()==Some(color)
                        && strokes[n]["width"].as_f64()==Some(width) => break,
                    Some(_) => stroke_id.push('_'),
                    None => {
                        positions.insert(stroke_id.clone(),strokes.len());
                        strokes.push(json!({"id":stroke_id,"points":points,"colorIndex":color,"width":width}));
                        break;
                    }
                }
            }
        }
        if block["imagePath"].as_str().is_some_and(|s|!s.is_empty()) {block["kind"]=json!("image");kept.push(block);}
        else if block["content"].as_str().is_some_and(|s|!s.is_empty()) {block["kind"]=json!("plainText");kept.push(block);}
    }
    note["blocks"]=Value::Array(kept);
    if !originals.is_empty() {
        if note["aexusDrawingBlocks"].is_null() {note["aexusDrawingBlocks"]=json!([]);}
        let archived=note["aexusDrawingBlocks"].as_array_mut().context("手绘原始块格式无效")?;
        for original in originals {
            if let Some(existing)=archived.iter_mut().find(|v|v.get("id")==original.get("id")) { *existing=original; }
            else { archived.push(original); }
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::db::AexusDatabase;
    use crate::models::{
        AexusDocument, CommentBlock, CommentBlockKind, DocumentFormat, ExtendedNoteDisplayMode,
    };

    #[test]
    fn non_pdf_documents_save_update_and_list_extended_notes_without_pdfium() -> Result<()> {
        let dir = tempfile::tempdir()?;
        let db = AexusDatabase::open_in_memory()?;

        for (name, format, body) in [
            ("knowledge_graphs.md", DocumentFormat::Markdown, b"# Knowledge Graphs\nHello\n".as_slice()),
            ("spatial_notes.epub", DocumentFormat::Epub, b"not-a-pdf-bytes".as_slice()),
        ] {
            let file_path = dir.path().join(name);
            std::fs::write(&file_path, body)?;
            let doc = AexusDocument::new(
                name,
                file_path.to_string_lossy().into_owned(),
                format,
                1,
                body.len() as i64,
            );
            db.upsert_document(&doc)?;

            let draft = PdfExtendedNote {
                id: format!("note-{name}"),
                document_id: doc.id.clone(),
                study_set_id: String::new(),
                page_index: 0,
                anchor_y: 0.25,
                anchor_x: 0.1,
                minimum_height: 112.0,
                blocks: vec![CommentBlock {
                    id: "b1".into(),
                    kind: CommentBlockKind::Markdown,
                    content: "initial inline note".into(),
                    image_path: None,
                    drawing_strokes: vec![],
                    created_at: 1.0,
                }],
                strokes: vec![],
                display_mode: ExtendedNoteDisplayMode::Margin,
                source_excerpt_id: Some(format!("ex-{name}")),
                revision: 0,
                updated_at: 1.0,
                native_anchor: None,
                extensions: Default::default(),
                input: Default::default(),
            };

            let created = db.save_extended_note_checked(draft)?;
            assert_eq!(created.revision, 1);

            let mut edited = created.clone();
            edited.blocks[0].content = "updated inline note".into();
            let updated = db.save_extended_note_checked(edited)?;
            assert_eq!(updated.revision, 2);
            assert_eq!(updated.blocks[0].content, "updated inline note");

            let listed = db.list_extended_notes("", &doc.id)?;
            assert_eq!(listed.len(), 1);
            assert_eq!(listed[0].revision, 2);
            assert_eq!(listed[0].blocks[0].content, "updated inline note");
        }
        Ok(())
    }
}
