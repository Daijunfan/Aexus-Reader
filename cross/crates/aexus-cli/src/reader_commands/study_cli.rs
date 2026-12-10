//! Study command contracts and orchestration over core repositories.
use super::{
    destination, document, library_ops, move_item, nonempty, patch_study, select,
    selected_study, study_copy, study_layout, study_set, study_workspace, verify_linkage,
    AexusDatabase, MindMapLayoutStyle, Output, Sheet, StudySet, Topic, Workbook,
};
use anyhow::Result;
use clap::Subcommand;
use serde_json::json;
use std::collections::HashSet;

#[derive(Subcommand)]
pub(super) enum StudyAction {
    #[command(flatten)]
    Workspace(study_workspace::Action),
    #[command(flatten)]
    Tags(library_ops::Tags),
    #[command(visible_alias = "set-title")]
    Rename(library_ops::Rename),
    Layout(study_layout::Args),
    #[command(alias = "duplicate")]
    Clone {
        studyset: String,
        #[arg(long, alias = "name")]
        title: Option<String>,
    },
    Merge {
        studies: Vec<String>,
        #[arg(long, aliases = ["studysets", "studyset"], value_delimiter = ',')]
        sources: Vec<String>,
        #[arg(long, alias = "name")]
        title: Option<String>,
    },
    AutoAdd {
        id: Option<String>,
        value: Option<String>,
        #[arg(long, alias = "studyset-id")]
        studyset: Option<String>,
    },
    VerifyLinkage {
        #[arg(long)]
        studyset: Option<String>,
    },
    Restore {
        id: String,
    },
    AttachDoc {
        id: String,
        #[arg(long = "doc", aliases = ["docs", "document"], required = true, value_delimiter = ',')]
        docs: Vec<String>,
        #[arg(long)]
        active: Option<String>,
    },
    DetachDoc {
        id: String,
        #[arg(long = "doc", aliases = ["docs", "document"], required = true, value_delimiter = ',')]
        docs: Vec<String>,
    },
    Move {
        id: String,
        #[arg(long)]
        to: String,
    },
    List {
        #[arg(long)]
        folder: Option<String>,
        #[arg(long, alias = "trashed")]
        trash: bool,
    },
    Create {
        #[arg(long)]
        title: String,
        #[arg(long = "doc", alias = "docs", value_delimiter = ',')]
        docs: Vec<String>,
        #[arg(long)]
        folder: Option<String>,
        #[arg(long)]
        layout: Option<String>,
    },
    Info {
        id: String,
    },
    Delete {
        id: String,
        #[arg(long, alias = "direct")]
        permanent: bool,
    },
}


pub(super) fn run(db: &AexusDatabase, output: &Output, action: StudyAction, offline: bool) -> Result<()> {
    match action {
        StudyAction::Workspace(action) => {
            study_workspace::run(db, output, action, offline)?
        }
        StudyAction::Tags(action) => library_ops::tags(db, output, true, action)?,
        StudyAction::Rename(args) => library_ops::rename(db, output, args)?,
        StudyAction::Layout(args) => study_layout::run(db, output, args, !offline)?,
        StudyAction::Clone { studyset, title } => {
            let result = study_copy::copy_studies(db, &[studyset], title.as_deref(), true)?;
            output.emit(&result, || {
                format!("Created {}", result["studySet"]["title"])
            })?;
        }
        StudyAction::Merge {
            mut studies,
            sources,
            title,
        } => {
            studies.extend(sources);
            let result = study_copy::copy_studies(db, &studies, title.as_deref(), false)?;
            output.emit(&result, || {
                format!(
                    "Merged {} source studies into {}",
                    studies.len(),
                    result["studySet"]["title"]
                )
            })?;
        }
        StudyAction::Restore { id } => {
            let study = study_set(db, &id, true)?;
            anyhow::ensure!(study.is_trashed, "study set is not in trash");
            patch_study(db, &study, json!({"isTrashed":false}))?;
            output.emit(&json!({"id":study.id,"restored":true}), || {
                study.title.clone()
            })?;
        }
        StudyAction::VerifyLinkage { studyset } => {
            verify_linkage(db, output, &selected_study(db, studyset.as_deref())?)?;
        }
        StudyAction::AutoAdd {
            id,
            mut value,
            studyset,
        } => {
            let first_is_action = id
                .as_deref()
                .is_some_and(|s| matches!(s, "toggle" | "on" | "off" | "true" | "false"));
            anyhow::ensure!(
                !(first_is_action && value.is_some()),
                "multiple auto-add states"
            );
            let positional = if first_is_action {
                value = id;
                None
            } else {
                id
            };
            anyhow::ensure!(
                positional.is_none() || studyset.is_none(),
                "choose one study set"
            );
            let study = selected_study(db, studyset.as_deref().or(positional.as_deref()))?;
            let enabled = match value.as_deref() {
                None => study.auto_add_to_mind_map,
                Some("toggle") => !study.auto_add_to_mind_map,
                Some("on" | "true") => true,
                Some("off" | "false") => false,
                Some(_) => anyhow::bail!("auto-add accepts on, off or toggle"),
            };
            if value.is_some() {
                patch_study(db, &study, json!({"autoAddToMindMap":enabled}))?;
            }
            output.emit(&json!({"id":study.id,"autoAddToMindMap":enabled}), || {
                enabled.to_string()
            })?;
        }
        StudyAction::AttachDoc { id, docs, active } => {
            let study = study_set(db, &id, false)?;
            let mut ids = study.document_ids.clone();
            for token in docs {
                let doc = document(db, &token, false)?;
                if !ids.contains(&doc.id) {
                    ids.push(doc.id);
                }
            }
            let active = match active {
                Some(token) => {
                    let doc = document(db, &token, false)?;
                    anyhow::ensure!(
                        ids.contains(&doc.id),
                        "active document must belong to the study"
                    );
                    Some(doc.id)
                }
                None => study
                    .active_document_id
                    .clone()
                    .or_else(|| ids.first().cloned()),
            };
            patch_study(
                db,
                &study,
                json!({"documentIDs":ids, "activeDocumentID":active}),
            )?;
            output.emit(&db.get_study_set(&study.id)?, || {
                format!("{} documents", ids.len())
            })?;
        }
        StudyAction::DetachDoc { id, docs } => {
            let study = study_set(db, &id, false)?;
            let documents = db.list_documents(true)?;
            let mut removed = HashSet::new();
            for token in docs {
                let index = select(
                    &token,
                    study.document_ids.iter().map(|id| {
                        let title = documents
                            .iter()
                            .find(|d| &d.id == id)
                            .map(|d| d.title.as_str())
                            .unwrap_or("");
                        (id.as_str(), title)
                    }),
                    "mounted document",
                )?;
                removed.insert(study.document_ids[index].clone());
            }
            let ids: Vec<_> = study
                .document_ids
                .iter()
                .filter(|id| !removed.contains(*id))
                .collect();
            let active = study
                .active_document_id
                .as_ref()
                .filter(|id| !removed.contains(*id))
                .or_else(|| ids.first().copied());
            patch_study(
                db,
                &study,
                json!({"documentIDs":ids, "activeDocumentID":active}),
            )?;
            output.emit(&db.get_study_set(&study.id)?, || {
                format!("{} documents", ids.len())
            })?;
        }
        StudyAction::Move { id, to } => {
            let row = move_item(db, &id, &to, Some("studyset"))?;
            output.emit(&row, || row.to_string())?;
        }
        StudyAction::List { folder, trash } => {
            let wanted_folder = folder.map(|token| destination(db, &token)).transpose()?;
            let mut list = db.list_study_sets(trash)?;
            list.retain(|s| {
                s.is_trashed == trash
                    && wanted_folder.as_ref().is_none_or(|id| &s.folder_id == id)
            });
            output.emit_rows(&list, |s| {
                format!("{}  {} ({} docs)", s.id, s.title, s.document_ids.len())
            })?;
        }
        StudyAction::Create {
            title,
            docs,
            folder,
            layout,
        } => {
            nonempty(&title, "study title")?;
            let mut ids = Vec::new();
            for token in docs {
                let id = document(db, &token, false)?.id;
                if !ids.contains(&id) {
                    ids.push(id);
                }
            }
            let mut study = StudySet::new(title.clone(), ids);
            study.folder_id = folder
                .map(|token| destination(db, &token))
                .transpose()?
                .flatten();
            if let Some(layout) = layout {
                study.layout_style = serde_json::from_value(json!(layout))?;
            }
            let mut sheet = Sheet::new(&title, Topic::new(&title));
            sheet.skeleton = match study.layout_style {
                MindMapLayoutStyle::TreeRight => aexus_mind::Skeleton::Tree,
                MindMapLayoutStyle::Framework => aexus_mind::Skeleton::Logic,
                MindMapLayoutStyle::TreeDown => aexus_mind::Skeleton::Organization,
                _ => aexus_mind::Skeleton::Mindmap,
            };
            db.create_study_with_workbook(&study, &Workbook::single_sheet(sheet))?;
            output.emit(&study, || {
                format!("Created study set '{}' ({})", study.title, study.id)
            })?;
        }
        StudyAction::Info { id } => {
            let study = study_set(db, &id, true)?;
            output.emit(&study, || {
                format!(
                    "{} ({}) · {} docs",
                    study.title,
                    study.id,
                    study.document_ids.len()
                )
            })?;
        }
        StudyAction::Delete { id, permanent } => {
            let study = study_set(db, &id, true)?;
            let id = study.id.clone();
            if permanent {
                db.delete_study_set_permanently(&id)?;
            } else {
                patch_study(db, &study, json!({"isTrashed":true}))?;
            }
            output.emit(
                &json!({ "ok": true, "id": id, "permanent": permanent }),
                || format!("Deleted study set {id}"),
            )?;
        }
    }
    Ok(())
}
