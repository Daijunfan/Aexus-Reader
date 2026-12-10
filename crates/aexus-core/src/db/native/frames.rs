use super::{source_rows,topic_id};
use crate::db::{excerpt_comments::row_id, GraphAnnotationEdit};
use crate::models::{now_millis,CodableRect,MindMapFrame};
use aexus_mind::{Boundary,Sheet,Workbook};
use anyhow::{ensure,Context,Result};
use rusqlite::{params,Connection,OptionalExtension};
use serde_json::{json,Value};
use std::collections::{HashMap,HashSet};

const COLOR:&str="aexus.margin.colorIndex";
const RECT:&str="aexus.margin.frameRect";
const ROW:&str="aexus.margin.legacyFrameID";
const PROJECTED:&str="aexus.margin.frameProjectionVersion";

fn row_key(boundary:&Boundary)->&str{
    boundary.native_fields.get(ROW).and_then(Value::as_str).unwrap_or(&boundary.id)
}
fn native_rect(rect:&CodableRect)->Value{
    json!({"x":rect.x,"y":rect.y,"width":rect.width,"height":rect.height})
}
pub(super) fn load(conn:&Connection,study:&str)->Result<Vec<(MindMapFrame,Value)>>{
    let raw:Vec<Value>=source_rows(conn,"SELECT payload_json FROM mindmap_frames WHERE study_set_id=? ORDER BY rowid",study)?;
    raw.into_iter().map(|v|{
        Ok((serde_json::from_value(v.clone())?, v))
    }).collect()
}
pub(super) fn boundary(frame:&MindMapFrame,topics:Vec<String>,raw:&Value)->Boundary{
    let mut b=Boundary::new(topics,&frame.title);
    b.id=topic_id(&frame.id);
    if b.id!=frame.id{b.native_fields.insert(ROW.into(),json!(frame.id));}
    b.native_fields.insert(COLOR.into(), json!(frame.color_index));
    let field = |name: &str| raw.get(name).and_then(Value::as_str).map(str::to_owned);
    b.fill_color = field("fillColor");
    b.border_color = field("borderColor");
    b.line_style = field("lineStyle");
    b.shape = field("shape");
    b.border_width = raw["borderWidth"].as_f64();
    let pinned = raw.get(RECT).filter(|v| v.is_object());
    if b.topics.is_empty()||pinned.is_some(){
        b.native_fields.insert(RECT.into(),pinned.cloned().unwrap_or_else(||native_rect(&frame.rect)));
        if b.fixed_rect().is_none(){
            // Swift's free-frame layout supplies these bounds for an absent/degenerate native box.
            b.native_fields.insert(RECT.into(),json!({"x":40,"y":40,"width":320,"height":200}));
        }
    }
    b
}
pub(super) fn mark(book:&mut Workbook){book.metadata.insert(PROJECTED.into(),json!(2));}

/// The original v4 projector omitted free-standing native frames. Repair those earlier
/// native-derived snapshots on read, while leaving independent XMind workbooks alone.
pub(in crate::db) fn hydrate(conn:&Connection,study:&str,book:&mut Workbook)->Result<()>{
    let version = book.metadata.get(PROJECTED).and_then(Value::as_u64).unwrap_or(0);
    if version >= 2 || !book.metadata.contains_key("aexus.margin.seenCaptures") { return Ok(()); }
    let defaults = Boundary::new(vec![], "");
    for (frame, raw) in load(conn, study)? {
        let Some(sheet) = book.sheets.iter_mut().find(|s| s.extras.get("aexus.margin.childMapID")
            .and_then(Value::as_str) == frame.child_mind_map_owner_id.as_deref()) else { continue; };
        let id = topic_id(&frame.id);
        if let Some(b) = sheet.boundaries.iter_mut().find(|b| b.id == id || row_key(b) == frame.id) {
            let projected = boundary(&frame, b.topics.clone(), &raw);
            let swatch = &crate::tokens::highlight_palette()[frame.color_index.clamp(0,15) as usize];
            let indexed = b.native_fields.get(COLOR).and_then(Value::as_i64) == Some(i64::from(frame.color_index));
            if indexed && b.border_color.as_deref() == Some(swatch.base) || !indexed && b.border_color == defaults.border_color { b.border_color = projected.border_color; }
            if indexed && b.fill_color.as_deref() == Some(swatch.card_tint_light) || !indexed && b.fill_color == defaults.fill_color { b.fill_color = projected.fill_color; }
            if b.line_style == defaults.line_style { b.line_style = projected.line_style; }
            if b.shape == defaults.shape { b.shape = projected.shape; }
            if b.border_width == defaults.border_width { b.border_width = projected.border_width; }
            for (k,v) in projected.native_fields { b.native_fields.entry(k).or_insert(v); }
        } else if version == 0 && frame.node_ids.is_empty() {
            sheet.boundaries.push(boundary(&frame, vec![], &raw));
        }
    }
    let links = super::load_links(conn, study)?;
    let defaults = aexus_mind::Relationship::new("", "", "");
    for (link, raw) in links {
        let id = topic_id(&link.id);
        let projected = super::relationship(&link, &raw);
        let Some(r) = book.sheets.iter_mut().flat_map(|s| &mut s.relationships)
            .find(|r| r.id == id && r.source == projected.source && r.target == projected.target) else { continue; };
        let swatch = &crate::tokens::highlight_palette()[link.color_index.clamp(0,15) as usize];
        let indexed = r.native_fields.get(COLOR).and_then(Value::as_i64) == Some(i64::from(link.color_index));
        if indexed && r.line_color.as_deref() == Some(swatch.base) || !indexed && r.line_color == defaults.line_color { r.line_color = projected.line_color; }
        if r.line_shape == defaults.line_shape { r.line_shape = projected.line_shape; }
        if r.line_width == defaults.line_width { r.line_width = projected.line_width; }
        if r.line_style == defaults.line_style { r.line_style = projected.line_style; }
        if r.start_arrow == defaults.start_arrow { r.start_arrow = projected.start_arrow; }
        if r.end_arrow == defaults.end_arrow { r.end_arrow = projected.end_arrow; }
        r.native_fields.entry(COLOR.to_owned()).or_insert(json!(link.color_index));
    }
    mark(book);
    Ok(())
}

fn expanded_rects(sheet: &Sheet) -> HashMap<String, [f64; 4]> {
    let mut sheet = sheet.clone();
    let mut stack = vec![&mut sheet.root];
    stack.extend(&mut sheet.floating);
    while let Some(topic) = stack.pop() {
        topic.collapsed = false;
        stack.extend(&mut topic.children);
    }
    let mut rects = HashMap::new();
    for n in aexus_mind::layout::compute_sheet_layout(&sheet, false).nodes {
        rects.entry(n.id).or_insert([n.x, n.y, n.width, n.height]);
    }
    rects
}

/// The reader uses expanded workbook layout. The CLI additionally prefers saved native coordinates.
pub fn frame_member_rect(sheet: &Sheet, ids: &[String], native: Option<(&Connection, &str)>) -> Result<CodableRect> {
    if ids.is_empty() {
        return Ok(CodableRect { x:100., y:100., width:420., height:260., is_normalized:false });
    }
    let mut query = native.map(|(conn, study)| {
        conn.prepare_cached("SELECT x,y,width,height FROM mindmap_nodes WHERE id=? AND study_set_id=?")
            .map(|statement| (statement, study))
    }).transpose()?;
    let mut layout = None;
    let mut bounds: Option<[f64; 4]> = None;
    for id in ids {
        let native = if let Some((statement, study)) = &mut query {
            let topic = sheet.find(id).context("分组框成员不在所属工作表")?;
            statement.query_row(params![row_id(topic), *study], |r| {
                Ok([r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?])
            }).optional()?
        } else { None };
        let [x, y, w, h] = match native {
            Some(rect) => rect,
            None => *layout.get_or_insert_with(|| expanded_rects(sheet)).get(id).context("分组框成员没有布局")?,
        };
        bounds = Some(match bounds {
            Some([l,t,r,b]) => [l.min(x), t.min(y), r.max(x+w), b.max(y+h)],
            None => [x, y, x+w, y+h],
        });
    }
    let [l,t,r,b] = bounds.context("空分组框缺少画布坐标")?;
    Ok(CodableRect { x:l-26., y:t-32., width:r-l+52., height:b-t+64., is_normalized:false })
}
fn tagged(b:&Boundary)->bool{[ROW,RECT,COLOR].iter().any(|key|b.native_fields.contains_key(*key))}

pub(in crate::db) fn mirror(
    conn: &Connection, study: &str, before: Option<&Workbook>, after: &Workbook, edit: Option<GraphAnnotationEdit<'_>>,
) -> Result<()> {
    let previous:HashMap<_,_>=before.into_iter().flat_map(|w|&w.sheets).flat_map(|s|s.boundaries.iter().filter(|b|tagged(b)).map(move|b|(row_key(b),(s,b)))).collect();
    let mut retained=HashSet::new();
    for sheet in &after.sheets{
        for b in &sheet.boundaries{
            let key=row_key(b);
            if !tagged(b)&&!previous.contains_key(key){continue;}
            ensure!(retained.insert(key),"同一学习集包含重复的分组框 ID");
            let owner=sheet.extras.get("aexus.margin.childMapID").and_then(Value::as_str);
            if previous.get(key).is_some_and(|(s,old)|*old==b&&s.extras.get("aexus.margin.childMapID").and_then(Value::as_str)==owner){continue;}
            let existing:Option<(String,String)>=conn.query_row("SELECT study_set_id,payload_json FROM mindmap_frames WHERE id=?",
                [key],|r|Ok((r.get(0)?,r.get(1)?))).optional()?;
            let created_rect = match edit {
                Some(GraphAnnotationEdit::CreateFrame(id, rect)) if id == key => Some(rect),
                _ => None,
            };
            let mut payload=if let Some((existing_study,raw))=existing{
                ensure!(created_rect.is_none(), "分组框 ID 已存在");
                ensure!(existing_study==study,"分组框已属于另一个学习集");
                if before.is_none()&&after.metadata.contains_key(PROJECTED){continue;}
                serde_json::from_str(&raw)?
            }else{json!({"createdAt":now_millis()})};
            let mut members=Vec::new();
            for id in &b.topics{
                let topic=sheet.find(id).context("分组框成员不在所属工作表")?;
                members.push(row_id(topic));
            }
            let pinned=b.fixed_rect();
            ensure!(pinned.is_some()||!b.native_fields.contains_key(RECT),"分组框几何无效");
            let rect=if let Some([x,y,width,height])=pinned{CodableRect{x,y,width,height,is_normalized:false}}
                else if let Some(rect)=created_rect{rect}
                else if !members.is_empty() && payload.get("nodeIDs")==Some(&json!(members)) && payload["rect"].is_object(){
                    serde_json::from_value(payload["rect"].clone())?
                }else{frame_member_rect(sheet,&b.topics,None)?};
            let index=b.native_fields.get(COLOR).and_then(Value::as_i64).or_else(||payload.get("colorIndex").and_then(Value::as_i64)).unwrap_or(7).clamp(0,15);
            payload["id"]=json!(key);payload["studySetID"]=json!(study);payload["childMindMapOwnerID"]=json!(owner);
            payload["title"]=json!(b.title);payload["nodeIDs"]=json!(members);payload["colorIndex"]=json!(index);
            let mut rect_value=serde_json::to_value(rect)?;
            if let Some(old)=payload.get("rect"){crate::db::rows::retain_extension_fields(old,&mut rect_value);}
            if pinned.is_some()&&!members.is_empty(){payload[RECT]=b.native_fields[RECT].clone();}else if let Some(obj)=payload.as_object_mut(){obj.remove(RECT);}
            payload["rect"]=rect_value;
            conn.execute("INSERT INTO mindmap_frames(id,study_set_id,payload_json) VALUES(?,?,?)
                ON CONFLICT(id) DO UPDATE SET payload_json=excluded.payload_json WHERE study_set_id=excluded.study_set_id",
                params![key,study,serde_json::to_string(&payload)?])?;
        }
    }
    if let Some(GraphAnnotationEdit::DeleteFrame(id)) = edit {
        if !previous.contains_key(id) {
            conn.execute("DELETE FROM mindmap_frames WHERE study_set_id=? AND id=? COLLATE NOCASE", params![study,id])?;
        }
    }
    for key in previous.keys().filter(|key|!retained.contains(**key)){
        conn.execute("DELETE FROM mindmap_frames WHERE study_set_id=? AND id=?",params![study,*key])?;
    }
    Ok(())
}

#[cfg(test)]
mod tests;
