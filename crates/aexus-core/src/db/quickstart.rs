use super::{review_sync, write_document, write_page, write_study, AexusDatabase};
use crate::models::{AexusDocument, DocumentFormat, MindMapNode, StudySet};
use anyhow::{ensure, Result};
use rusqlite::params;
use serde_json::{json, Value};
use std::fs;
use uuid::Uuid;

const PAGES:[(&str,&str);3]=[
    ("示例文档 — 为什么看懂了不等于学会","主动精读的核心在于拆解、连接与间隔检索。通过划词摘录、离线 OCR 框选与脑图重组，将线性阅读转化为可回源的知识结构树。"),
    ("把卡片放进一棵能继续长的树","将多处相关段落拖拽至目标卡片即可无损合并；点击脑图卡片瞬间定位 PDF 原文位置并高亮显示。"),
    ("让关键点在时间里回来找你","使用重点挖空与四档记忆评分（重复 / 难 / 良好 / 易），带着原书上下文高效完成间隔复习。"),
];

impl AexusDatabase {
    pub fn import_quickstart_tutorial(&self, folder: Option<&str>) -> Result<Value> {
        ensure!(
            self.db_path != std::path::Path::new(":memory:"),
            "quickstart requires a persistent library"
        );
        let id = Uuid::new_v4().to_string().to_uppercase();
        let directory = self.managed_documents_dir().join(&id);
        fs::create_dir(&directory)?;
        let pdf = directory.join(format!("{}.pdf", PAGES[0].0));
        let cover = self.media_dir().join(format!("cover_{id}.png"));
        let result = (|| -> Result<Value> {
            crate::pdf_engine::write_quickstart(&pdf, &PAGES)?;
            let mut document = AexusDocument::new(
                PAGES[0].0,
                pdf.to_string_lossy(),
                DocumentFormat::Pdf,
                3,
                i64::try_from(fs::metadata(&pdf)?.len())?,
            );
            document.id = id.clone();
            document.original_file_path = Some(document.file_path.clone());
            document.folder_id = folder.map(str::to_owned);
            let pages = crate::import::inspect_managed_document(self, &mut document)?;
            ensure!(
                document.page_count == 3 && pages.len() == 3,
                "quickstart PDF requires three indexed text pages"
            );
            let mut study = StudySet::new("引导：你的第一个实验", vec![id.clone()]);
            study.folder_id = document.folder_id.clone();
            let root: MindMapNode = serde_json::from_value(
                json!({"id":Uuid::new_v4().to_string().to_uppercase(),"studySetID":study.id,
                "title":study.title,"bodyText":"核心知识框架根节点","documentID":id,"pageIndex":0,"colorIndex":7,
                "x":80,"y":220,"width":248,"height":86,"sortOrder":0,"createdAt":study.created_at,"updatedAt":study.updated_at}),
            )?;
            self.with_transaction(|conn|{
                if let Some(folder)=folder {
                    let valid:bool=conn.query_row("SELECT EXISTS(SELECT 1 FROM folders WHERE id=?)",[folder],|row|row.get(0))?;
                    ensure!(valid,"目标文件夹已移除");
                }
                write_document(conn,&document)?;
                for (page,title,text) in &pages {write_page(conn,&id,*page,title,text,"")?;}
                write_study(conn,&study)?;
                conn.execute("INSERT INTO mindmap_nodes(id,study_set_id,parent_id,sort_order,x,y,width,height,updated_at,payload_json)
                    VALUES(?,?,NULL,?,?,?,?,?,?,?)",params![root.id,study.id,root.sort_order,root.x,root.y,root.width,root.height,root.updated_at,serde_json::to_string(&root)?])?;
                review_sync::sync(conn,&study.id)?;
                Ok(json!({"documentId":id,"studySetId":study.id}))
            })
        })();
        if result.is_err() {
            let _ = fs::remove_file(cover);
            let _ = fs::remove_dir_all(directory);
        }
        result
    }
}
