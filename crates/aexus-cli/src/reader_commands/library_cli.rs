//! Library and folder command contracts with their dispatch.
use super::{
    collections, destination, find_folder, move_item, nonempty, search,
    seed_demo_workspace_if_empty, study_workspace, AexusDatabase, CategoryFolder, Output,
};
use anyhow::Result;
use clap::Subcommand;
use serde_json::json;
use std::collections::{BTreeMap, HashSet};

#[derive(Subcommand)]
pub(super) enum LibraryAction {
    #[command(alias = "find")]
    Search(search::Args),
    Stats,
    List(collections::DocumentList),
    Folders {
        #[arg(long)]
        tree: bool,
    },
    Studysets {
        #[arg(long)]
        folder: Option<String>,
        #[arg(long)]
        trash: bool,
    },
    Trash,
    #[command(visible_aliases=["purge-trash","clean-trash"])]
    EmptyTrash {
        #[arg(long = "doc", alias = "docs", value_delimiter = ',')]
        doc: Vec<String>,
        #[arg(long = "studyset", aliases = ["studysets", "study-set"], value_delimiter = ',')]
        studyset: Vec<String>,
    },
    RestoreTrash {
        #[arg(long = "doc", alias = "docs", value_delimiter = ',')]
        doc: Vec<String>,
        #[arg(long = "studyset", aliases = ["studysets", "study-set"], value_delimiter = ',')]
        studyset: Vec<String>,
    },
    SeedDemo,
    Tags,
}

#[derive(Subcommand)]
pub(super) enum FolderAction {
    Rename {
        id: String,
        #[arg(
            conflicts_with = "explicit_name",
            required_unless_present = "explicit_name"
        )]
        name: Option<String>,
        #[arg(long = "name", alias = "title")]
        explicit_name: Option<String>,
    },
    Move {
        id: String,
        #[arg(long)]
        to: String,
        #[arg(long = "type")]
        kind: Option<String>,
    },
    List {
        #[arg(long)]
        tree: bool,
    },
    Create {
        #[arg(
            conflicts_with = "explicit_name",
            required_unless_present = "explicit_name"
        )]
        name: Option<String>,
        #[arg(long = "name", alias = "title")]
        explicit_name: Option<String>,
        #[arg(long)]
        icon: Option<String>,
        #[arg(long)]
        order: Option<i32>,
        #[arg(long)]
        parent: Option<String>,
    },
    Delete {
        id: String,
    },
}


pub(super) fn library(db: &AexusDatabase, output: &Output, action: LibraryAction, offline: bool) -> Result<()> {
    match action {
        LibraryAction::Search(args) => search::run(db, output, args)?,
        LibraryAction::Stats => {
            let stats = db.library_stats()?;
            output.emit(&stats, || {
                format!(
                    "Documents: {} | StudySets: {} | Excerpts: {} | Flashcards: {} (Due: {}) | Versions: {}",
                    stats.document_count,
                    stats.study_set_count,
                    stats.excerpt_count,
                    stats.flashcard_count,
                    stats.due_flashcard_count,
                    stats.version_count
                )
            })?;
        }
        LibraryAction::EmptyTrash { doc, studyset } => {
            let selection = if !doc.is_empty() || !studyset.is_empty() {
                Some(collections::resolve_trash_selection(db, &doc, &studyset)?)
            } else {
                None
            };
            let result = db.purge_trash(selection.as_ref())?;
            let n = result.deleted_document_ids.len() + result.deleted_study_set_ids.len();
            let live = if n > 0 {
                study_workspace::optional_live(db, offline, "app.reload", json!({}))
                    .ok()
                    .flatten()
                    .is_some()
            } else {
                false
            };
            let rec = json!({
                "purgedDocumentIDs": result.deleted_document_ids,
                "purgedStudySetIDs": result.deleted_study_set_ids,
                "purgedDocumentCount": result.deleted_document_ids.len(),
                "purgedStudySetCount": result.deleted_study_set_ids.len(),
                "failedCount": result.failed_count,
                "firstFailure": result.first_failure,
                "ipcSynced": live,
            });
            if output.quiet {
                output.emit(&n, || n.to_string())?
            } else {
                output.emit(&rec, || format!("Purged {n} trashed items"))?
            }
        }
        LibraryAction::Trash => collections::trash(db, output)?,
        LibraryAction::RestoreTrash { doc, studyset } => {
            collections::restore(db, output, &doc, &studyset)?
        }
        LibraryAction::Folders { tree } => collections::folders(db, output, tree)?,
        LibraryAction::Studysets { folder, trash } => {
            let target = folder.as_deref().map(|f| destination(db, f)).transpose()?;
            let mut studies = db.list_study_sets(trash)?;
            studies.retain(|study| {
                study.is_trashed == trash
                    && target.as_ref().is_none_or(|f| &study.folder_id == f)
            });
            output.emit_rows(&studies, |s| format!("{}  {}", s.id, s.title))?;
        }
        LibraryAction::List(args) => {
            let mut docs = collections::documents(db, &args)?;
            for doc in &mut docs {
                super::ai_guard::sanitize_document(doc);
            }
            let studies = db.list_study_sets(false)?;
            output.emit(&json!({ "documents": docs, "studySets": studies }), || {
                format!("{} documents, {} study sets", docs.len(), studies.len())
            })?;
        }
        LibraryAction::Tags => {
            let docs = db.list_documents(false)?;
            let studies = db.list_study_sets(false)?;
            let doc_ids: HashSet<_> = docs.iter().map(|doc| doc.id.as_str()).collect();
            let study_ids: HashSet<_> = studies.iter().map(|study| study.id.as_str()).collect();
            let excerpts = db.list_excerpts(None, None)?;
            let live = excerpts.iter().filter(|e| {
                doc_ids.contains(e.document_id.as_str())
                    && (e.study_set_id.is_empty()
                        || study_ids.contains(e.study_set_id.as_str()))
            });
            let mut counts = BTreeMap::<&str, usize>::new();
            for tags in docs
                .iter()
                .map(|d| &d.tags)
                .chain(studies.iter().map(|s| &s.tags))
                .chain(live.map(|e| &e.tags))
            {
                for tag in tags.iter().collect::<HashSet<_>>() {
                    *counts.entry(tag.as_str()).or_default() += 1;
                }
            }
            let rows: Vec<_> = counts
                .iter()
                .map(|(tag, count)| json!({"tag":tag, "count":count}))
                .collect();
            output.emit(&rows, || {
                counts
                    .iter()
                    .map(|(tag, count)| format!("{tag}  {count}"))
                    .collect::<Vec<_>>()
                    .join("\n")
            })?;
        }
        LibraryAction::SeedDemo => {
            let seeded = seed_demo_workspace_if_empty(db)?;
            output.emit(&json!({ "seeded": seeded }), || {
                if seeded {
                    "Seeded demo workspace".into()
                } else {
                    "Database not empty; skipped demo seeding".into()
                }
            })?;
        }
    }
    Ok(())
}

pub(super) fn folder(db: &AexusDatabase, output: &Output, action: FolderAction) -> Result<()> {
    match action {
        FolderAction::Rename {
            id,
            name,
            explicit_name,
        } => {
            let name = explicit_name.or(name).unwrap_or_default();
            let mut folder = find_folder(db, &id)?;
            folder.name = nonempty(&name, "folder name")?.to_string();
            db.upsert_folder(&folder)?;
            output.emit(&folder, || folder.name.clone())?;
        }
        FolderAction::Move { id, to, kind } => {
            let moved = move_item(db, &id, &to, kind.as_deref())?;
            output.emit(&moved, || format!("Moved {}", moved["id"]))?;
        }
        FolderAction::List { tree } => collections::folders(db, output, tree)?,
        FolderAction::Create {
            name,
            explicit_name,
            icon,
            order,
            parent,
        } => {
            let name = explicit_name.or(name).unwrap_or_default();
            let parent = parent.map(|p| destination(db, &p)).transpose()?.flatten();
            let mut f = CategoryFolder::new(nonempty(&name, "folder name")?, parent);
            if let Some(icon) = icon {
                f.icon_name = nonempty(&icon, "folder icon")?.to_owned();
            }
            f.sort_order = match order {
                Some(value) => value,
                None => i32::try_from(db.list_folders()?.len())?,
            };
            db.upsert_folder(&f)?;
            output.emit(&f, || format!("Created folder '{}' ({})", f.name, f.id))?;
        }
        FolderAction::Delete { id } => {
            let id = find_folder(db, &id)?.id;
            db.delete_folder(&id)?;
            output.emit(&json!({ "ok": true, "id": id }), || {
                format!("Deleted folder {id}")
            })?;
        }
    }
    Ok(())
}
