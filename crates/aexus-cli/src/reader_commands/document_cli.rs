//! Document command arguments and persisted document dispatch.
use super::{
    annotations, check_page, collections, destination, document, document_import, documents,
    generate_blank_notebook_pdf, library_ops, nonempty, notes, patch_document, pdf_commands,
    run_offline_ocr, search, toc_view, AexusDatabase, Output,
};
use anyhow::{anyhow, Result};
use clap::Subcommand;
use serde_json::json;
use std::path::PathBuf;

#[derive(Subcommand)]
pub(super) enum DocAction {
    Formats,
    Convert {
        source: PathBuf,
        #[arg(short, long, visible_alias = "output")]
        out: PathBuf,
    },
    #[command(flatten)]
    Tags(library_ops::Tags),
    #[command(flatten)]
    Pdf(pdf_commands::Doc),
    #[command(alias = "find")]
    Search(search::Args),
    Note {
        #[arg(long, global = true)]
        studyset: Option<String>,
        #[arg(long, global = true)]
        if_revision: Option<i32>,
        #[command(subcommand)]
        action: notes::Action,
    },
    Annotation {
        #[arg(long, global = true)]
        studyset: Option<String>,
        #[command(subcommand)]
        action: annotations::AnnotationAction,
    },
    Fold {
        #[command(subcommand)]
        action: documents::FoldAction,
    },
    Reorg {
        #[command(subcommand)]
        action: documents::ReorgAction,
    },
    TocAdd {
        id: String,
        #[arg(long)]
        title: String,
        #[arg(long)]
        page: i32,
        #[arg(long)]
        parent: Option<String>,
    },
    TocRename {
        id: String,
        item: String,
        #[arg(long)]
        title: String,
    },
    TocDelete {
        id: String,
        item: String,
    },
    TocIndent {
        id: String,
        item: String,
    },
    TocOutdent {
        id: String,
        item: String,
    },
    TocReset {
        id: String,
    },
    TocReplace {
        id: String,
        #[arg(long)]
        items: Option<String>,
        #[arg(long)]
        one_based: bool,
    },
    Bookmarks {
        id: String,
    },
    Bookmark {
        id: String,
        #[arg(long)]
        page: Option<i32>,
        #[arg(long)]
        remove: bool,
        #[arg(long)]
        note: Option<String>,
    },
    Toc {
        id: String,
        #[arg(long, visible_alias = "import-map", requires = "studyset")]
        import_to_mindmap: bool,
        #[arg(long)]
        studyset: Option<String>,
    },
    Rename {
        id: String,
        #[arg(
            required_unless_present = "explicit_title",
            conflicts_with = "explicit_title"
        )]
        title: Option<String>,
        #[arg(long = "title", alias = "name")]
        explicit_title: Option<String>,
    },
    Pin {
        id: String,
        #[arg(long, alias = "pinned")]
        pin: Option<bool>,
        #[arg(long, conflicts_with = "pin")]
        toggle: bool,
    },
    Unpin {
        id: String,
    },
    #[command(alias = "crop")]
    SmartCrop {
        id: String,
        #[arg(long, alias = "enabled")]
        enable: Option<bool>,
        #[arg(long, conflicts_with = "enable")]
        toggle: bool,
    },
    Move {
        id: String,
        #[arg(long)]
        to: String,
    },
    Restore {
        id: String,
    },
    #[command(visible_alias = "add")]
    Import(document_import::Args),
    List(collections::DocumentList),
    Info {
        id: String,
    },
    Notebook {
        #[arg(long)]
        title: String,
        #[arg(long)]
        folder: Option<String>,
        #[arg(long, value_delimiter = ',')]
        tags: Vec<String>,
        #[arg(long, default_value = "ruled")]
        paper: String,
        #[arg(long, default_value_t = 12)]
        pages: usize,
    },
    #[command(name = "ocr-image")]
    Ocr {
        image: PathBuf,
    },
    Delete {
        id: String,
        #[arg(long, alias = "direct")]
        permanent: bool,
    },
}


pub(super) fn run(db: &AexusDatabase, output: &Output, action: DocAction, stdin: bool) -> Result<()> {
    match action {
        DocAction::Formats | DocAction::Convert { .. } => unreachable!(),
        DocAction::Tags(action) => library_ops::tags(db, output, false, action)?,
        DocAction::Pdf(action) => pdf_commands::doc(db, output, action)?,
        DocAction::Search(args) => search::run(db, output, args)?,
        DocAction::Note {
            studyset,
            if_revision,
            action,
        } => notes::run(db, output, studyset.as_deref(), if_revision, action)?,
        DocAction::Annotation { studyset, action } => {
            annotations::run(db, output, studyset.as_deref(), action)?
        }
        DocAction::Fold { action } => documents::fold(db, output, action)?,
        DocAction::Reorg { action } => documents::reorg(db, output, action, stdin)?,
        DocAction::TocAdd {
            id,
            title,
            page,
            parent,
        } => documents::toc(
            db,
            output,
            &id,
            documents::TocEdit::Add {
                title,
                page,
                parent,
            },
        )?,
        DocAction::TocRename { id, item, title } => documents::toc(
            db,
            output,
            &id,
            documents::TocEdit::Rename { item, title },
        )?,
        DocAction::TocDelete { id, item } => {
            documents::toc(db, output, &id, documents::TocEdit::Delete(item))?
        }
        DocAction::TocIndent { id, item } => {
            documents::toc(db, output, &id, documents::TocEdit::Indent(item))?
        }
        DocAction::TocOutdent { id, item } => {
            documents::toc(db, output, &id, documents::TocEdit::Outdent(item))?
        }
        DocAction::TocReset { id } => {
            documents::toc(db, output, &id, documents::TocEdit::Reset)?
        }
        DocAction::TocReplace {
            id,
            items,
            one_based,
        } => documents::toc_replace(db, output, &id, items, stdin, one_based)?,
        DocAction::Bookmarks { id } => {
            let doc = document(db, &id, false)?;
            let mut pages = doc.bookmarks.clone();
            pages.retain(|&p| super::ai_guard::allows_page(Some(&doc.id), p));
            pages.sort_unstable();
            let items: Vec<_> = pages
                .iter()
                .map(|p| {
                    let note = db.bookmark_note(&doc.id, *p).ok().flatten();
                    json!({"documentID":doc.id,"pageIndex":p,"pageNumber":p+1,"note":note})
                })
                .collect();
            output.emit(&items, || {
                pages
                    .iter()
                    .map(i32::to_string)
                    .collect::<Vec<_>>()
                    .join("\n")
            })?;
        }
        DocAction::Bookmark {
            id,
            page,
            remove,
            note,
        } => {
            let doc = document(db, &id, false)?;
            let page = page.unwrap_or(doc.current_page);
            check_page(&doc, page)?;
            super::ai_guard::check_page(&doc.id, page)?;
            let mut pages = doc.bookmarks.clone();
            if remove {
                pages.retain(|p| *p != page);
            } else if !pages.contains(&page) {
                pages.push(page);
                pages.sort_unstable();
            }
            let changed = pages != doc.bookmarks;
            if changed {
                patch_document(db, &doc, json!({"bookmarks":pages}))?;
            }
            if !remove {
                if let Some(ref note_text) = note {
                    db.set_bookmark_note(&doc.id, page, note_text)?;
                }
            }
            let mut updated = db
                .get_document(&doc.id)?
                .ok_or_else(|| anyhow!("document disappeared"))?;
            super::ai_guard::sanitize_document(&mut updated);
            let visible_pages: Vec<i32> = pages
                .into_iter()
                .filter(|&p| super::ai_guard::allows_page(Some(&doc.id), p))
                .collect();
            if let Some(note_text) = note.filter(|_| !remove) {
                let mut value = serde_json::to_value(&updated)?;
                value["bookmarkPageIndex"] = json!(page);
                value["bookmarkNote"] = json!(note_text);
                output.emit(&value, || format!("{}: {visible_pages:?}", doc.title))?;
            } else {
                output.emit(&updated, || format!("{}: {visible_pages:?}", doc.title))?;
            }
        }
        DocAction::Toc {
            id,
            import_to_mindmap,
            studyset,
        } => toc_view::run(
            db,
            output,
            &id,
            studyset.as_deref().filter(|_| import_to_mindmap),
        )?,
        DocAction::Pin { id, pin, toggle } => {
            let doc = document(db, &id, false)?;
            super::ai_guard::check_document_allowed(&doc.id)?;
            let pin = if toggle {
                !doc.is_pinned
            } else {
                pin.unwrap_or(true)
            };
            patch_document(db, &doc, json!({"isPinned":pin}))?;
            let mut updated = db.get_document(&doc.id)?;
            if let Some(ref mut d) = updated {
                super::ai_guard::sanitize_document(d);
            }
            output.emit(&updated, || {
                format!("{} pinned={pin}", doc.title)
            })?;
        }
        DocAction::Unpin { id } => {
            let doc = document(db, &id, false)?;
            super::ai_guard::check_document_allowed(&doc.id)?;
            patch_document(db, &doc, json!({"isPinned":false}))?;
            let mut updated = db.get_document(&doc.id)?;
            if let Some(ref mut d) = updated {
                super::ai_guard::sanitize_document(d);
            }
            output.emit(&updated, || {
                format!("{} unpinned", doc.title)
            })?;
        }
        DocAction::SmartCrop { id, enable, toggle } => {
            let doc = document(db, &id, false)?;
            super::ai_guard::check_document_allowed(&doc.id)?;
            let enabled = if toggle {
                !doc.smart_crop_enabled
            } else {
                enable.unwrap_or(true)
            };
            patch_document(db, &doc, json!({"smartCropEnabled":enabled}))?;
            let mut updated = db.get_document(&doc.id)?;
            if let Some(ref mut d) = updated {
                super::ai_guard::sanitize_document(d);
            }
            output.emit(&updated, || {
                format!("Smart crop {enabled}")
            })?;
        }
        DocAction::Rename {
            id,
            title,
            explicit_title,
        } => {
            let doc = document(db, &id, false)?;
            super::ai_guard::check_document_allowed(&doc.id)?;
            let value = explicit_title.or(title).unwrap_or_default();
            let title = nonempty(&value, "title")?;
            patch_document(db, &doc, json!({"title":title}))?;
            output.emit(&json!({"id":doc.id, "title":title}), || title.to_string())?;
        }
        DocAction::Move { id, to } => {
            let doc = document(db, &id, false)?;
            super::ai_guard::check_document_allowed(&doc.id)?;
            let dest = destination(db, &to)?;
            patch_document(db, &doc, json!({"folderID":dest}))?;
            output.emit(&json!({"id":doc.id, "folderID":dest}), || doc.title.clone())?;
        }
        DocAction::Restore { id } => {
            let doc = document(db, &id, true)?;
            super::ai_guard::check_document_allowed(&doc.id)?;
            anyhow::ensure!(doc.is_trashed, "document is not in trash");
            patch_document(db, &doc, json!({"isTrashed":false}))?;
            output.emit(&json!({"id":doc.id,"restored":true}), || doc.title.clone())?;
        }
        DocAction::Import(a) => document_import::run(db, output, a)?,
        DocAction::List(args) => {
            let mut docs = collections::documents(db, &args)?;
            for doc in &mut docs {
                super::ai_guard::sanitize_document(doc);
            }
            output.emit_rows(&docs, |d| {
                format!("{}  [{}]  {}", d.id, d.format.as_str(), d.title)
            })?;
        }
        DocAction::Info { id } => {
            let mut doc = document(db, &id, true)?;
            super::ai_guard::check_document_allowed(&doc.id)?;
            super::ai_guard::sanitize_document(&mut doc);
            output.emit(&doc, || {
                format!("{} ({}) · {} pages", doc.title, doc.id, doc.page_count)
            })?;
        }
        DocAction::Notebook {
            title,
            folder,
            tags,
            paper,
            pages,
        } => {
            nonempty(&title, "title")?;
            anyhow::ensure!(
                matches!(paper.as_str(), "blank" | "dotted" | "grid" | "ruled"),
                "unknown paper style: {paper}"
            );
            anyhow::ensure!((1..=500).contains(&pages), "pages must be 1..=500");
            let staging = tempfile::tempdir()?;
            let tmp = staging.path().join("notebook.pdf");
            generate_blank_notebook_pdf(&tmp, &paper, pages)?;
            let folder = folder
                .as_deref()
                .map(|id| destination(db, id))
                .transpose()?
                .flatten();
            let mut doc = aexus_core::import::import_local_document_with_options(
                db,
                &tmp,
                folder,
                Some(&title),
                &tags,
                None,
            )?;
            super::ai_guard::sanitize_document(&mut doc);
            output.emit(&doc, || {
                format!(
                    "Created notebook '{}' ({}) [{} pages]",
                    doc.title, doc.id, doc.page_count
                )
            })?;
        }
        DocAction::Ocr { image } => {
            let res = run_offline_ocr(&image)?;
            output.emit(&res, || res.text.clone())?;
        }
        DocAction::Delete { id, permanent } => {
            let doc = document(db, &id, true)?;
            super::ai_guard::check_document_allowed(&doc.id)?;
            let id = doc.id.clone();
            if permanent {
                db.delete_document_permanently(&id)?;
            } else {
                patch_document(db, &doc, json!({"isTrashed":true}))?;
            }
            output.emit(
                &json!({ "ok": true, "id": id, "permanent": permanent }),
                || format!("Deleted document {id}"),
            )?;
        }
    }
    Ok(())
}
