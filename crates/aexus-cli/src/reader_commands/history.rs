use super::*;

pub(super) fn edit_label(command: &Commands) -> Option<&'static str> {
    match command {
        Commands::Bench(a) if a.mutates_history() => Some("Create benchmark study"),
        Commands::Doc { action } => match action {
            DocAction::Toc {
                import_to_mindmap: true,
                ..
            } => Some("Import document outline into study"),
            DocAction::Import(_) | DocAction::Notebook { .. } => Some("Import document"),
            DocAction::Pdf(action) if action.mutates_history() => {
                Some("Edit document cover or text index")
            }
            DocAction::Pin { .. } | DocAction::Unpin { .. } | DocAction::SmartCrop { .. } => {
                Some("Edit document options")
            }
            DocAction::Tags(tags) if tags.mutates() => Some("Edit document tags"),
            DocAction::Rename { .. } => Some("Rename document"),
            DocAction::Move { .. } => Some("Move document"),
            DocAction::Delete {
                permanent: false, ..
            } => Some("Move document to trash"),
            DocAction::Restore { .. } => Some("Restore document"),
            DocAction::Bookmark { .. } => Some("Edit bookmark"),
            DocAction::TocAdd { .. }
            | DocAction::TocRename { .. }
            | DocAction::TocDelete { .. }
            | DocAction::TocIndent { .. }
            | DocAction::TocOutdent { .. }
            | DocAction::TocReset { .. }
            | DocAction::TocReplace { .. } => Some("Edit document outline"),
            DocAction::Fold { action }
                if !matches!(
                    action,
                    documents::FoldAction::List { .. } | documents::FoldAction::Export(_)
                ) =>
            {
                Some("Edit page fold")
            }
            DocAction::Reorg { action } if action.mutates_history() => {
                Some("Edit virtual PDF pages")
            }
            DocAction::Annotation { action, .. }
                if !matches!(
                    action,
                    annotations::AnnotationAction::List { .. }
                        | annotations::AnnotationAction::Get { .. }
                ) =>
            {
                Some("Edit PDF annotation")
            }
            DocAction::Note { action, .. }
                if !matches!(
                    action,
                    notes::Action::List { .. }
                        | notes::Action::Get { .. }
                        | notes::Action::Export { .. }
                ) =>
            {
                Some("Edit extended note")
            }
            _ => None,
        },
        Commands::Library {
            action: LibraryAction::RestoreTrash { .. },
        } => Some("Restore items from trash"),
        Commands::Folder { action } => match action {
            FolderAction::List { .. } => None,
            _ => Some("Edit library folders"),
        },
        Commands::Category { action } => match action {
            categories::Action::List => None,
            _ => Some("Edit library categories"),
        },
        Commands::Study { action } => match action {
            StudyAction::Layout(args) if args.mutates_history() => Some("Change study layout"),
            StudyAction::Clone { .. } | StudyAction::Merge { .. } => Some("Copy study sets"),
            StudyAction::Workspace(action) if action.mutates() => {
                Some("Edit active study or theme")
            }
            StudyAction::Tags(tags) if tags.mutates() => Some("Edit study tags"),
            StudyAction::Rename(_) => Some("Rename study"),
            StudyAction::Create { .. } => Some("Create study set"),
            StudyAction::AttachDoc { .. } | StudyAction::DetachDoc { .. } => {
                Some("Change mounted documents")
            }
            StudyAction::Move { .. } => Some("Move study set"),
            StudyAction::AutoAdd { id, value, .. }
                if StudyAction::auto_add_mutates(id.as_deref(), value.as_deref()) =>
            {
                Some("Change study auto-add")
            }
            StudyAction::Delete {
                permanent: false, ..
            } => Some("Move study set to trash"),
            StudyAction::Restore { .. } => Some("Restore study set"),
            _ => None,
        },
        Commands::Excerpt { action } => match action {
            ExcerptAction::Pdf(action) if action.mutates_history() => Some("Edit PDF excerpt"),
            ExcerptAction::Create { .. } | ExcerptAction::CreateClip { .. } => {
                Some("Create excerpt")
            }
            ExcerptAction::Update { .. } => Some("Edit excerpt"),
            ExcerptAction::Attach { .. } => Some("Attach excerpt to mind map"),
            ExcerptAction::Color { .. } => Some("Recolor excerpt"),
            ExcerptAction::CommentAdd(_) => Some("Append excerpt comment"),
            ExcerptAction::Merge(_) => Some("Merge study excerpts"),
            ExcerptAction::Cloze(_) => Some("Add cloze"),
            ExcerptAction::Delete { .. } => Some("Delete excerpt"),
            _ => None,
        },
        Commands::Mindmap { action } => match action {
            MindmapAction::Annotation(a) if a.mutates() => Some("Edit study frame or cross-link"),
            MindmapAction::Extended(a) if a.mutates_history() => Some("Edit mind map"),
            MindmapAction::LayoutMode(a) if a.mutates_history() => Some("Change map layout"),
            MindmapAction::Rename { .. }
            | MindmapAction::Collapse { .. }
            | MindmapAction::Expand { .. } => Some("Edit mind map"),
            _ => None,
        },
        Commands::Outline {
            action: OutlineAction::Extended(a),
            ..
        } => a.mutates_history().then_some("Edit study outline"),
        Commands::Outline { action, .. } if !matches!(action, OutlineAction::Get { .. }) => {
            Some("Edit study outline")
        }
        Commands::Frame { action, .. } if !matches!(action, FrameAction::List) => {
            Some("Edit study boundary")
        }
        Commands::Link { action, .. } if !matches!(action, LinkAction::List) => {
            Some("Edit cross-link")
        }
        Commands::Review { action } if action.mutates_history() => Some("Edit flashcards"),
        _ => None,
    }
}

pub(super) fn step(db: &AexusDatabase, out: &Output, action: &str, offline: bool) -> Result<()> {
    if !offline {
        let result = super::native_socket::request_control(
            db,
            action,
            json!({}),
            std::time::Duration::from_secs(5),
        );
        match result {
            Ok(value) => return out.emit(&value, || value.to_string()),
            // Both conditions occur before the request is sent. A reply lost afterwards
            // may already have changed the live stack, so that error must reach the caller.
            Err(ref error)
                if !super::native_socket::is_explicit()
                    && matches!(
                        error.to_string().as_str(),
                        "no_live_host: this library has no active desktop window"
                            | "no_live_host: desktop endpoint is unavailable"
                    ) => {}
            Err(error) => return Err(error),
        }
    }
    let result = match action {
        "undo" => db.undo_offline()?,
        "redo" => db.redo_offline()?,
        "undo-status" => db.offline_history_status()?,
        _ => anyhow::bail!("unknown history action {action}"),
    };
    if action != "undo-status" {
        anyhow::ensure!(
            result["applied"].as_bool() == Some(true),
            "nothing to {action} in offline history"
        );
    }
    out.emit(&result, || result.to_string())
}
