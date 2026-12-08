use super::*;
use aexus_mind::{Sheet, Topic};
use serde_json::{json, Value};

const DETAILS: &str = "aexus.margin.nodeDetails";
const LEGACY_ID: &str = "aexus.margin.legacyNodeID";

pub(super) fn row_id(topic: &Topic) -> &str {
    topic.extras.get(LEGACY_ID).and_then(Value::as_str).unwrap_or(&topic.id)
}

fn linked_topic(book: &Workbook, ex: &Excerpt) -> Option<(usize,String)> {
    let mut by_source = None;
    for (index,sheet) in book.sheets.iter().enumerate() {
        let mut todo = vec![&sheet.root];
        todo.extend(&sheet.floating);
        while let Some(topic) = todo.pop() {
            if ex.linked_node_id.as_deref().is_some_and(|id| [topic.id.as_str(),row_id(topic)]
                .iter().any(|alias| alias.eq_ignore_ascii_case(id)) || topic.foreign_id.as_deref()==Some(id)) {
                return Some((index,topic.id.clone()));
            }
            let has_source = topic.excerpt_id()==Some(ex.id.as_str()) ||
                ["aexus.margin.excerptIDs", "aexusMergedExcerptIDs", "aexusSources"].iter().any(|key|
                    topic.extras.get(*key).and_then(Value::as_array).into_iter().flatten().any(|v|
                        v.as_str().or_else(||v["excerptID"].as_str())==Some(ex.id.as_str())));
            if by_source.is_none() && has_source { by_source=Some((index,topic.id.clone())); }
            todo.extend(topic.children.iter().rev());
        }
    }
    by_source
}

// An imported node can have a non-UUID native ID. Keep native parent IDs and
// create only the missing ancestor rows needed to open this card in v3.
pub(super) fn path_to<'a>(sheet: &'a Sheet, id: &str) -> Result<Vec<(&'a Topic,usize)>> {
    let mut nodes: Vec<(&Topic,Option<usize>,usize)> = vec![(&sheet.root,None,0)];
    nodes.extend(sheet.floating.iter().enumerate().map(|(order,t)|(t,None,order)));
    let mut index = 0usize;
    while index < nodes.len() {
        let (t,_,_) = nodes[index];
        if t.id == id {
            let mut result = Vec::new();
            let mut next = Some(index);
            while let Some(i)=next {
                let (t,parent,order)=nodes[i];
                result.push((t,order));
                next=parent;
            }
            result.reverse();
            return Ok(result);
        }
        nodes.extend(t.children.iter().enumerate().map(|(order,t)|(t,Some(index),order)));
        index+=1;
    }
    Err(anyhow!("linked card not found in workbook"))
}

pub(super) fn project_node(conn:&Connection, study:&str, topic:&Topic, parent:Option<&str>, owner:Option<&str>, order:usize, time:f64) -> Result<Value> {
    let id=row_id(topic);
    let existing:Option<(String,String)>=conn.query_row("SELECT study_set_id,payload_json FROM mindmap_nodes WHERE id=?",
        [id],|row|Ok((row.get(0)?,row.get(1)?))).optional()?;
    if let Some((scope,raw))=existing {
        anyhow::ensure!(scope==study,"node belongs to another study set");
        return Ok(serde_json::from_str(&raw)?);
    }
    let pos=topic.position.as_ref();
    let x=pos.map_or(if parent.is_none(){80.}else{370.},|p|p.x);
    let y=pos.map_or(140.+116.*order as f64,|p|p.y);
    let mut row=json!({"id":id,"studySetID":study,"parentID":parent,"childMindMapOwnerID":owner,"hasChildMindMap":false,
        "title":topic.title,"bodyText":topic.notes,"excerptID":topic.excerpt_id(),"mergedExcerptIDs":[],
        "documentID":topic.document_id(),"pageIndex":topic.page_index(),"comments":[],"tags":topic.labels,
        "colorIndex":topic.color_index().unwrap_or(0),"x":x,"y":y,"width":236.0,"height":92.0,
        "isCollapsed":topic.collapsed,"sortOrder":order,"linkedNodeIDs":[],"createdAt":time,"updatedAt":time});
    if let Some(details)=topic.extras.get(DETAILS).and_then(Value::as_object) {
        row.as_object_mut().expect("literal object").extend(details.clone());
    }
    row["id"]=json!(id);
    row["studySetID"]=json!(study);
    conn.execute("INSERT INTO mindmap_nodes(id,study_set_id,parent_id,sort_order,x,y,width,height,updated_at,payload_json)
        VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9,?10)",params![id,study,row["parentID"].as_str(),row["sortOrder"].as_i64().unwrap_or(order as i64),
            row["x"].as_f64().unwrap_or(x),row["y"].as_f64().unwrap_or(y),row["width"].as_f64().unwrap_or(236.),
            row["height"].as_f64().unwrap_or(92.),time,serde_json::to_string(&row)?])?;
    Ok(row)
}

fn card_title(ex:&Excerpt) -> String {
    let title=shortened_title(&ex.text,76);
    if title.is_empty(){format!("摘录 · P.{}",ex.page_index+1)}else{title}
}

pub(super) fn shortened_title(raw:&str,limit:usize)->String {
    let text=raw.lines().map(str::trim).filter(|s|!s.is_empty()).collect::<Vec<_>>().join(" ");
    let chars:Vec<char>=text.chars().collect();
    if chars.len()<=limit { return text; }
    let mut ranges=Vec::new();
    let mut i=0;
    while i<chars.len() {
        if chars[i]=='\\' {i+=2;continue;}
        let (end,n)=match chars[i] {
            '{' if chars.get(i+1)==Some(&'{') => ('}',2),
            '$' => ('$',if chars.get(i+1)==Some(&'$'){2}else{1}),
            _=>{i+=1;continue;}
        };
        let mut j=i+n;
        while j+n<=chars.len() {
            if chars[j]=='\\' && end=='$' {j+=2;continue;}
            if chars[j..j+n].iter().all(|c|*c==end){break;}
            j+=1;
        }
        if j+n<=chars.len(){ranges.push((i,j+n));i=j+n;} else {i+=n;}
    }
    let mut cut=limit;
    if let Some(&(a,b))=ranges.iter().find(|&&(a,b)|a<cut&&cut<b) {
        cut=if a==0 || b<=limit+if a<6{48}else{28} {b}else{a};
    }
    if cut>=chars.len(){return text;}
    if cut>0 && chars[cut-1].is_ascii_alphanumeric() && chars[cut].is_ascii_alphanumeric() {
        if let Some(back)=(limit/2+1..cut).rev().find(|&n|chars[n].is_whitespace() && !ranges.iter().any(|&(a,b)|a<n&&n<b)) {cut=back;}
    }
    let mut prefix:String=chars[..cut].iter().collect();
    prefix=prefix.trim_end_matches(|ch:char| ch.is_whitespace() || "，,、:：;-—(".contains(ch)).to_owned();
    if prefix.ends_with('$') && !ranges.iter().any(|&(_,b)|b==prefix.chars().count()) {prefix.truncate(prefix.trim_end_matches('$').len());}
    if prefix.is_empty(){text}else{format!("{}…",prefix.trim_end())}
}

impl AexusDatabase {
    pub fn append_excerpt_comment(&self,id:&str,kind:CommentBlockKind,content:&str,image_path:Option<&str>) -> Result<Value> {
        anyhow::ensure!(!content.trim().is_empty() || image_path.is_some_and(|p|!p.trim().is_empty()),"comment has no content");
        self.with_transaction(|conn| {
            let raw:String=conn.query_row("SELECT payload_json FROM excerpts WHERE id=?",[id],|r|r.get(0)).optional()?.context("excerpt not found")?;
            let mut ex:Excerpt=serde_json::from_str(&raw)?;
            let time=now_millis().max(ex.updated_at+1.);
            ex.updated_at=time;
            if ex.study_set_id.is_empty(){
                anyhow::ensure!(image_path.is_none() && matches!(kind,CommentBlockKind::PlainText|CommentBlockKind::Markdown|CommentBlockKind::Latex),
                    "document-local comments accept text, Markdown or LaTeX");
                let active:bool=conn.query_row("SELECT EXISTS(SELECT 1 FROM documents WHERE id=? AND is_trashed=0)",[&ex.document_id],|r|r.get(0))?;
                anyhow::ensure!(active,"source document is unavailable");
                let previous=ex.comment_text.as_deref().unwrap_or_default();
                ex.comment_text=Some(if previous.trim().is_empty(){content.to_owned()}else{format!("{previous}\n\n{content}")});
                write_excerpt(conn,&ex)?;
                return Ok(json!({"excerptID":ex.id,"nodeID":null,"commentText":ex.comment_text}));
            }
            let study=read_study(conn,&ex.study_set_id)?.filter(|s|!s.is_trashed).context("study set is unavailable")?;
            let (rev,mut book)=native::materialize_workbook(conn,&study)?;
            let (si,target)=match linked_topic(&book,&ex){
                Some(found)=>found,
                None=>{
                    let sheet=book.sheets.first_mut().context("study set has no sheet")?;
                    let mut node=Topic::new(card_title(&ex));
                    node.notes=ex.effective_cloze_markup();
                    node.labels=ex.tags.clone();
                    node.set_source_metadata(Some(&ex.id),Some(&ex.document_id),Some(ex.page_index),Some(ex.color_index));
                    let color=&crate::tokens::highlight_palette()[ex.color_index.clamp(0,15) as usize];
                    node.style.fill=Some(color.card_header.to_owned());
                    node.style.border=Some(color.branch_wire.to_owned());
                    let id=node.id.clone();
                    sheet.root.children.push(node);
                    (0,id)
                }
            };
            let sheet=&mut book.sheets[si];
            let mut parent=None;
            let mut detail=Value::Null;
            let owner=sheet.extras.get("aexus.margin.childMapID").and_then(Value::as_str);
            for (node,order) in path_to(sheet,&target)? {
                detail=project_node(conn,&study.id,node,parent,owner,order,time)?;
                parent=Some(row_id(node));
            }
            let node=sheet.find_mut(&target).context("linked card was removed")?;
            let node_key=row_id(node).to_owned();
            let block=CommentBlock{id:uuid::Uuid::new_v4().to_string().to_uppercase(),kind,content:content.to_owned(),
                image_path:image_path.map(str::to_owned),drawing_strokes:Vec::new(),created_at:time};
            if let Some(current)=node.extras.get(DETAILS).and_then(|v|v.get("comments")).filter(|v|v.is_array()) {
                detail["comments"]=current.clone();
            }
            if detail["comments"].is_null(){detail["comments"]=json!([]);}
            let comments=detail["comments"].as_array_mut().context("invalid card comments")?;
            comments.push(serde_json::to_value(&block)?);
            let count=comments.len();
            detail["updatedAt"]=json!(time);
            if detail["excerptID"].as_str()==Some(&ex.id) {
                if detail["highlightRect"].is_null(){detail["highlightRect"]=json!(ex.rects.first());}
                if detail["imagePath"].is_null(){detail["imagePath"]=json!(ex.image_path);}
            }
            if !content.is_empty(){
                if !node.notes.is_empty(){node.notes.push_str("\n\n");}
                if kind==CommentBlockKind::Latex {node.notes.push('$');}
                node.notes.push_str(content);
                if kind==CommentBlockKind::Latex {node.notes.push('$');}
            }
            conn.execute("UPDATE mindmap_nodes SET payload_json=?,updated_at=? WHERE id=? AND study_set_id=?",
                params![serde_json::to_string(&detail)?,time,node_key,study.id])?;
            node.extras.insert(DETAILS.into(),detail);
            let seen=book.metadata.entry("aexus.margin.seenCaptures".to_owned()).or_insert_with(||json!([]));
            let seen=seen.as_array_mut().context("invalid captured excerpt list")?;
            if !seen.iter().any(|v|v.as_str()==Some(id)){seen.push(json!(id));}
            write_workbook(conn,&study.id,&book,Some(rev))?;
            ex.linked_node_id=Some(target.clone());
            write_excerpt(conn,&ex)?;
            Ok(json!({"excerptID":id,"nodeID":target,"comment":block,"totalComments":count}))
        })
    }
}
