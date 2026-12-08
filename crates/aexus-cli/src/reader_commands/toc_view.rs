use super::*;
use aexus_core::models::TocItem;
use rusqlite::{params, Connection};
use std::path::Path;

fn pdf(doc: &AexusDocument, path: &Path) -> Result<Vec<TocItem>> {
    let file = lopdf::Document::load(path)?;
    let numbers: std::collections::HashMap<_, _> = file
        .get_pages()
        .into_iter()
        .map(|(n, id)| (id, n - 1))
        .collect();
    fn walk(
        outlines: &[lopdf::Outline],
        doc: &str,
        prefix: &str,
        depth: i32,
        pages: &std::collections::HashMap<lopdf::ObjectId, u32>,
    ) -> Result<Vec<TocItem>> {
        anyhow::ensure!(depth <= 256, "PDF outline is nested too deeply");
        let mut items: Vec<TocItem> = Vec::new();
        for entry in outlines {
            match entry {
                lopdf::Outline::Destination(dest) => {
                    let Some(page) = dest
                        .page()
                        .and_then(|o| o.as_reference().ok())
                        .and_then(|k| pages.get(&k))
                    else {
                        continue;
                    };
                    let label = dest
                        .title()
                        .map(lopdf::decode_text_string)
                        .transpose()?
                        .unwrap_or_default();
                    let index = items.len();
                    let key = if prefix.is_empty() {
                        index.to_string()
                    } else {
                        format!("{prefix}.{index}")
                    };
                    items.push(TocItem {
                        id: format!("source-toc:{doc}:{key}"),
                        title: if label.trim().is_empty() {
                            format!("Section {}", index + 1)
                        } else {
                            label
                        },
                        page_index: i32::try_from(*page)?,
                        level: depth,
                        children: vec![],
                    });
                }
                lopdf::Outline::SubOutlines(children) => {
                    if let Some(parent) = items.last_mut() {
                        let key = parent.id.rsplit(':').next().unwrap_or("");
                        parent.children = walk(children, doc, key, depth + 1, pages)?;
                    } else {
                        items.extend(walk(children, doc, prefix, depth, pages)?);
                    }
                }
            }
        }
        Ok(items)
    }
    match file.get_outlines(None, None, &mut Default::default()) {
        Ok(Some(outline)) => walk(&outline, &doc.id, "", 0, &numbers),
        Ok(None) | Err(lopdf::Error::NoOutlines) => Ok(Vec::new()),
        Err(_) => Ok(aexus_core::pdf_engine::inspect_pdf(path)?.2),
    }
}
pub(super) fn effective(doc: &AexusDocument) -> Result<Vec<TocItem>> {
    if let Some(toc) = &doc.custom_toc {
        return Ok(toc.clone());
    }
    let path = Path::new(&doc.file_path);
    let item = |n: usize, title: String, page_index: i32, level: i32| TocItem {
        id: format!("source-toc:{}:{n}", doc.id),
        title,
        page_index,
        level,
        children: vec![],
    };
    match doc.format {
        DocumentFormat::Pdf => pdf(doc, path),
        DocumentFormat::Epub => {
            let book = aexus_core::epub_engine::parse_epub(path)?;
            if !book.toc.is_empty() {
                return Ok(book.toc);
            }
            Ok(book
                .chapters
                .into_iter()
                .enumerate()
                .map(|(i, c)| item(i, c.title, c.index, 0))
                .collect())
        }
        DocumentFormat::Markdown => {
            let text = aexus_core::import::read_office_or_text(
                path,
                path.extension().and_then(|s| s.to_str()).unwrap_or("txt"),
            )?;
            let mut result = Vec::new();
            let mut fence = None;
            for (i, line) in text.lines().enumerate() {
                let line = line.trim();
                if let Some(c @ ('`' | '~')) = line.chars().next() {
                    let n = line.chars().take_while(|a| *a == c).count();
                    if n >= 3 {
                        match fence {
                            None => fence = Some((c, n)),
                            Some((open, size))
                                if open == c && n >= size && line[n..].trim().is_empty() =>
                            {
                                fence = None
                            }
                            _ => {}
                        }
                        continue;
                    }
                }
                if fence.is_some() {
                    continue;
                }
                let n = line.bytes().take_while(|c| *c == b'#').count();
                if (1..=6).contains(&n)
                    && line[n..].starts_with(char::is_whitespace)
                    && !line[n..].trim().is_empty()
                {
                    result.push(item(i, line[n..].trim().to_owned(), 0, n as i32 - 1));
                }
            }
            Ok(result)
        }
        DocumentFormat::Image => Ok(vec![item(0, doc.title.clone(), 0, 0)]),
        DocumentFormat::Media => Ok(vec![]),
    }
}
struct Builder<'a> {
    connection: &'a Connection,
    study: &'a str,
    doc: &'a str,
    count: usize,
    now: f64,
}
impl Builder<'_> {
    fn branch(&mut self, items: &[TocItem], parent: &str, depth: usize) -> Result<Vec<Topic>> {
        anyhow::ensure!(depth <= 256, "document outline is nested too deeply");
        let mut nodes = Vec::new();
        for (index, entry) in items.iter().enumerate() {
            let mut topic = Topic::new(&entry.title);
            let color = ((depth * 2 + index) % 16) as i32;
            topic.notes = format!("目录章节 · P.{}", entry.page_index + 1);
            topic.set_source_metadata(None, Some(self.doc), Some(entry.page_index), Some(color));
            let x = (120 + depth * 290) as f64;
            let y = (100 + self.count * 104) as f64;
            topic.position = Some(aexus_mind::Point2D::new(x, y));
            let row = json!({"id":topic.id,"studySetID":self.study,"parentID":parent,"title":entry.title,"bodyText":topic.notes,"documentID":self.doc,"pageIndex":entry.page_index,"colorIndex":color,"x":x,"y":y,"width":242.0,"height":78.0,"sortOrder":index,"createdAt":self.now,"updatedAt":self.now});
            self.connection.execute("INSERT INTO mindmap_nodes(id,study_set_id,parent_id,sort_order,x,y,width,height,updated_at,payload_json) VALUES(?,?,?,?,?,?,242,78,?,?)",params![topic.id,self.study,parent,index,x,y,self.now,row.to_string()])?;
            topic.extras.insert("aexus.margin.nodeDetails".into(), row);
            self.count += 1;
            topic.children = self.branch(&entry.children, &topic.id, depth + 1)?;
            nodes.push(topic);
        }
        Ok(nodes)
    }
}
pub(super) fn run(db: &AexusDatabase, out: &Output, id: &str, target: Option<&str>) -> Result<()> {
    let doc = document(db, id, false)?;
    let items = effective(&doc)?;
    if let Some(target) = target {
        let study = study_set(db, target, false)?;
        db.with_conn(|c|{
            let tx=c.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
            let raw:String=tx.query_row("SELECT payload_json FROM documents WHERE id=? AND is_trashed=0",[&doc.id],|r|r.get(0))?;
            let latest:AexusDocument=serde_json::from_str(&raw)?;
            anyhow::ensure!(doc.updated_at==latest.updated_at && doc.custom_toc==latest.custom_toc && doc.file_path==latest.file_path,"document outline changed during import");
            let raw:String=tx.query_row("SELECT payload_json FROM study_sets WHERE id=? AND is_trashed=0",[&study.id],|r|r.get(0))?;
            let live:StudySet=serde_json::from_str(&raw)?;
            let mut wb=aexus_core::db::snapshot_study_workbook(&tx,&live)?;
            let revision:i64=tx.query_row("SELECT coalesce((SELECT revision FROM study_mind_maps WHERE study_set_id=?),0)",[&study.id],|r|r.get(0))?;
            let root=&mut wb.sheets.first_mut().context("empty workbook")?.root;
            let parent=excerpt_merge::row_key(root).to_owned();let now=now_millis();
            let mut b=Builder{connection:&tx,study:&study.id,doc:&doc.id,count:0,now};
            root.children.extend(b.branch(&items,&parent,1)?);
            if !live.document_ids.contains(&doc.id){let mut ids=live.document_ids;ids.push(doc.id.clone());tx.execute("UPDATE study_sets SET updated_at=?2,payload_json=json_set(payload_json,'$.documentIDs',json(?3),'$.updatedAt',?2) WHERE id=?1",params![study.id,now,json!(ids).to_string()])?;}
            if !items.is_empty(){aexus_core::db::write_workbook(&tx,&study.id,&wb,Some(revision))?;}
            tx.commit()?;Ok(())
        })?;
    }
    fn flatten<'a>(items: &'a [TocItem], flat: &mut Vec<&'a TocItem>) {
        for row in items {
            flat.push(row);
            flatten(&row.children, flat);
        }
    }
    let mut rows = Vec::new();
    flatten(&items, &mut rows);
    if out.quiet {
        return out.emit(
            &rows.iter().map(|r| r.id.as_str()).collect::<Vec<_>>(),
            String::new,
        );
    }
    out.emit(&items, || {
        rows.iter()
            .map(|r| format!("{}  p.{}  {}", r.id, r.page_index + 1, r.title))
            .collect::<Vec<_>>()
            .join("\n")
    })
}
