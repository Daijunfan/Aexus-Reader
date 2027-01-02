use super::{
    annotations, categories, command_line::Commands, document_cli::DocAction, documents,
    graph_args::*, library_cli::{FolderAction, LibraryAction}, notes,
    pdf_commands, review_cli, study_cli::StudyAction, ui_cli::SettingsAction,
};
use aexus_core::{
    ai_policy::{AiCapability, AiPermissionPolicy, AiPolicyEnvelope},
    models::TocItem,
};
use anyhow::Result;
use std::sync::OnceLock;

pub(super) const POLICY_EXIT_CODE: i32 = 3;

#[derive(Debug)]
pub(super) struct PolicyDenied(pub(super) String);

impl std::fmt::Display for PolicyDenied {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "POLICY_DENIED: {}", self.0)
    }
}

impl std::error::Error for PolicyDenied {}

static ACTIVE_POLICY: OnceLock<Option<AiPermissionPolicy>> = OnceLock::new();

pub(super) fn init_from_env() -> Result<()> {
    let policy = load_policy_from_env()?;
    let _ = ACTIVE_POLICY.set(policy);
    Ok(())
}

fn load_policy_from_env() -> Result<Option<AiPermissionPolicy>> {
    let key = std::env::var("AEXUS_AI_POLICY_KEY")
        .ok()
        .filter(|s| !s.is_empty());
    let raw = if let Ok(path) = std::env::var("AEXUS_AI_POLICY_FILE") {
        let trimmed = path.trim();
        if trimmed.is_empty() {
            None
        } else {
            let content = std::fs::read_to_string(trimmed).map_err(|err| {
                anyhow::Error::new(PolicyDenied(format!(
                    "failed to read policy file: {err}"
                )))
            })?;
            Some(content)
        }
    } else {
        std::env::var("AEXUS_AI_POLICY")
            .ok()
            .filter(|s| !s.trim().is_empty())
    };

    let Some(raw) = raw else {
        if key.is_some() {
            return Err(PolicyDenied("missing policy payload for signed policy key".into()).into());
        }
        return Ok(None);
    };

    parse_policy_payload(&raw, key.as_deref()).map(Some)
}

pub(super) fn parse_policy_payload(raw: &str, key: Option<&str>) -> Result<AiPermissionPolicy> {
    if let Some(key) = key {
        let envelope: AiPolicyEnvelope = serde_json::from_str(raw).map_err(|err| {
            anyhow::Error::new(PolicyDenied(format!(
                "invalid signed policy envelope: {err}"
            )))
        })?;
        envelope
            .verify(key.as_bytes())
            .map_err(|err| anyhow::Error::new(PolicyDenied(err)))?;
        envelope
            .policy
            .validate()
            .map_err(|err| anyhow::Error::new(PolicyDenied(err)))?;
        return Ok(envelope.policy);
    }

    if let Ok(envelope) = serde_json::from_str::<AiPolicyEnvelope>(raw) {
        envelope
            .policy
            .validate()
            .map_err(|err| anyhow::Error::new(PolicyDenied(err)))?;
        return Ok(envelope.policy);
    }

    let policy: AiPermissionPolicy = serde_json::from_str(raw).map_err(|err| {
        anyhow::Error::new(PolicyDenied(format!("invalid AEXUS_AI_POLICY JSON: {err}")))
    })?;
    policy
        .validate()
        .map_err(|err| anyhow::Error::new(PolicyDenied(err)))?;
    Ok(policy)
}

pub(super) fn active_policy() -> Option<&'static AiPermissionPolicy> {
    ACTIVE_POLICY.get().and_then(Option::as_ref)
}

pub(super) fn should_redact_paths() -> bool {
    active_policy().is_some_and(|p| !p.is_full())
}

pub(super) fn is_page_restricted() -> bool {
    active_policy().is_some_and(AiPermissionPolicy::is_page_restricted)
}

pub(super) fn deny_if_restricted(reason: &str) -> Result<()> {
    if should_redact_paths() {
        return Err(PolicyDenied(reason.to_owned()).into());
    }
    Ok(())
}

pub(super) fn allows_page(document_id: Option<&str>, page_index: i32) -> bool {
    active_policy().is_none_or(|p| p.allows_page(document_id, page_index))
}

pub(super) fn allows_optional_page(document_id: Option<&str>, page_index: Option<i32>) -> bool {
    let Some(policy) = active_policy() else {
        return true;
    };
    if !policy.is_page_restricted() {
        return true;
    }
    match page_index {
        Some(page) => policy.allows_page(document_id, page),
        None => {
            if let Some(doc_id) = document_id {
                if let Some(scoped) = policy
                    .page_scope
                    .document_id
                    .as_deref()
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                {
                    if policy.page_scope.mode
                        == aexus_core::ai_policy::AiPageScopeMode::AllowOnly
                        && !doc_id.eq_ignore_ascii_case(scoped)
                    {
                        return false;
                    }
                }
            }
            policy.page_scope.mode != aexus_core::ai_policy::AiPageScopeMode::AllowOnly
        }
    }
}

pub(super) fn check_page(document_id: &str, page_index: i32) -> Result<()> {
    if let Some(policy) = active_policy() {
        check_page_with_policy(policy, document_id, page_index)?;
    }
    Ok(())
}

pub(super) fn allows_capability(cap: AiCapability) -> bool {
    active_policy().is_none_or(|p| p.allows_capability(cap))
}

pub(super) fn check_capability(cap: AiCapability, action_name: &str) -> Result<()> {
    if let Some(policy) = active_policy() {
        require_cap(policy, cap, action_name)?;
    }
    Ok(())
}

pub(super) fn check_document_allowed_with_policy(
    policy: &AiPermissionPolicy,
    document_id: &str,
) -> Result<()> {
    if policy.page_scope.mode == aexus_core::ai_policy::AiPageScopeMode::AllowOnly {
        if let Some(scoped) = policy
            .page_scope
            .document_id
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
        {
            if !document_id.eq_ignore_ascii_case(scoped) {
                return Err(PolicyDenied(format!(
                    "document {document_id} is outside the allowed AI document scope"
                ))
                .into());
            }
        }
    }
    Ok(())
}

pub(super) fn check_document_allowed(document_id: &str) -> Result<()> {
    if let Some(policy) = active_policy() {
        check_document_allowed_with_policy(policy, document_id)?;
    }
    Ok(())
}

pub(super) fn check_optional_page(document_id: Option<&str>, page_index: Option<i32>) -> Result<()> {
    if !allows_optional_page(document_id, page_index) {
        let page_desc = page_index
            .map(|p| format!("page {}", p + 1))
            .unwrap_or_else(|| "unscoped page".into());
        return Err(PolicyDenied(format!(
            "{page_desc} is outside the allowed AI page scope"
        ))
        .into());
    }
    Ok(())
}

pub(super) fn check_toc_tree(document_id: &str, items: &[TocItem]) -> Result<()> {
    for item in items {
        check_page(document_id, item.page_index)?;
        check_toc_tree(document_id, &item.children)?;
    }
    Ok(())
}

pub(super) fn sanitize_document(doc: &mut aexus_core::models::AexusDocument) {
    if let Some(policy) = active_policy() {
        policy.sanitize_document(doc);
    }
}

pub(super) fn topic_allowed(
    topic: &aexus_mind::Topic,
    caps: Option<&super::excerpt_merge::Captures>,
) -> bool {
    if !is_page_restricted() {
        return true;
    }
    if let Some(page) = topic.page_index() {
        if !allows_page(topic.document_id(), page) {
            return false;
        }
    } else if topic.document_id().is_some() && !allows_optional_page(topic.document_id(), None) {
        return false;
    }
    if let Some(caps) = caps {
        for sid in super::excerpt_merge::source_ids(topic) {
            if let Some((ex, _)) = caps.get(&sid) {
                if !allows_page(Some(&ex.document_id), ex.page_index) {
                    return false;
                }
            }
        }
    }
    true
}

pub(super) fn check_topic_allowed(
    topic: &aexus_mind::Topic,
    caps: Option<&super::excerpt_merge::Captures>,
) -> Result<()> {
    if !topic_allowed(topic, caps) {
        return Err(PolicyDenied(format!(
            "topic '{}' references a page outside the allowed AI page scope",
            topic.id
        ))
        .into());
    }
    Ok(())
}

pub(super) fn check_page_with_policy(
    policy: &AiPermissionPolicy,
    document_id: &str,
    page_index: i32,
) -> Result<()> {
    if !policy.allows_page(Some(document_id), page_index) {
        return Err(PolicyDenied(format!(
            "page {} of document {document_id} is outside the allowed AI page scope",
            page_index + 1
        ))
        .into());
    }
    Ok(())
}

pub(super) fn filter_toc_items(document_id: &str, items: Vec<TocItem>) -> Vec<TocItem> {
    let Some(policy) = active_policy() else {
        return items;
    };
    if !policy.is_page_restricted() {
        return items;
    }
    aexus_core::ai_policy::filter_toc_items_by_policy(policy, document_id, items)
}

pub(super) fn check_command(command: &Commands) -> Result<()> {
    let Some(policy) = active_policy() else {
        return Ok(());
    };
    check_command_with_policy(policy, command)
}

fn require_cap(policy: &AiPermissionPolicy, cap: AiCapability, action_name: &str) -> Result<()> {
    if !policy.allows_capability(cap) {
        return Err(PolicyDenied(format!(
            "capability '{}' is disabled for command '{}'",
            cap.as_str(),
            action_name
        ))
        .into());
    }
    Ok(())
}

fn deny_restricted(policy: &AiPermissionPolicy, action_name: &str) -> Result<()> {
    if !policy.is_full() {
        return Err(PolicyDenied(format!(
            "command '{action_name}' is blocked under restricted AI policy"
        ))
        .into());
    }
    Ok(())
}

pub(super) fn check_command_with_policy(
    policy: &AiPermissionPolicy,
    command: &Commands,
) -> Result<()> {
    match command {
        Commands::Version => Ok(()),
        Commands::Backup { .. } => deny_restricted(policy, "backup"),
        Commands::Versions { .. } => deny_restricted(policy, "versions"),
        Commands::Import(_) => deny_restricted(policy, "import"),
        Commands::Export { .. } => deny_restricted(policy, "export"),
        Commands::Ui { .. } => deny_restricted(policy, "ui"),
        Commands::UiSnapshot(_) => deny_restricted(policy, "ui-snapshot"),
        Commands::Bench(_) => deny_restricted(policy, "bench"),
        Commands::Selftest(_) => deny_restricted(policy, "selftest"),
        Commands::Completion { .. } | Commands::Complete { .. } => {
            deny_restricted(policy, "completion")
        }
        Commands::Reader(_) => deny_restricted(policy, "reader"),
        Commands::Settings { action } => match action {
            SettingsAction::Get { .. } | SettingsAction::List { .. } => {
                require_cap(policy, AiCapability::Read, "settings get/list")
            }
            SettingsAction::Set { .. } | SettingsAction::Reset { .. } => {
                deny_restricted(policy, "settings set/reset")
            }
        },
        Commands::Undo | Commands::Redo => {
            if policy.is_page_restricted() {
                return deny_restricted(policy, "undo/redo");
            }
            if !policy.capabilities.any_write() {
                return Err(PolicyDenied("undo/redo requires write capability".into()).into());
            }
            Ok(())
        }
        Commands::UndoStatus => require_cap(policy, AiCapability::Read, "undo-status"),
        Commands::Library { action } => match action {
            LibraryAction::Stats
            | LibraryAction::Trash
            | LibraryAction::Search(_)
            | LibraryAction::List(_)
            | LibraryAction::Folders { .. }
            | LibraryAction::Studysets { .. }
            | LibraryAction::Tags => require_cap(policy, AiCapability::Read, "library read"),
            LibraryAction::EmptyTrash { .. } | LibraryAction::SeedDemo => {
                deny_restricted(policy, "library empty-trash/seed-demo")
            }
            LibraryAction::RestoreTrash { .. } => {
                if policy.is_page_restricted() {
                    return deny_restricted(policy, "library restore-trash");
                }
                require_cap(policy, AiCapability::Studyset, "library restore-trash")
            }
        },
        Commands::Folder { action } => match action {
            FolderAction::List { .. } => require_cap(policy, AiCapability::Read, "folder list"),
            FolderAction::Delete { .. } if policy.is_page_restricted() => {
                deny_restricted(policy, "folder delete")
            }
            _ => require_cap(policy, AiCapability::Studyset, "folder mutate"),
        },
        Commands::Category { action } => match action {
            categories::Action::List => require_cap(policy, AiCapability::Read, "category list"),
            categories::Action::Delete {
                recursive: true, ..
            } if policy.is_page_restricted() => {
                deny_restricted(policy, "category delete --recursive")
            }
            _ => require_cap(policy, AiCapability::Studyset, "category mutate"),
        },
        Commands::Search(_) => require_cap(policy, AiCapability::Read, "search"),
        Commands::Doc { action } => check_doc_action(policy, action),
        Commands::Study { action } => check_study_action(policy, action),
        Commands::Excerpt { action } => check_excerpt_action(policy, action),
        Commands::Mindmap { action } => check_mindmap_action(policy, action),
        Commands::Outline { action, .. } => check_outline_action(policy, action),
        Commands::Frame { action, .. } => match action {
            FrameAction::List => require_cap(policy, AiCapability::Read, "frame list"),
            FrameAction::Create(_) | FrameAction::Update(_) | FrameAction::Delete { .. } => {
                require_cap(policy, AiCapability::Mindmap, "frame mutate")
            }
        },
        Commands::Link { action, .. } => match action {
            LinkAction::List => require_cap(policy, AiCapability::Read, "link list"),
            LinkAction::Create(_) | LinkAction::Update(_) | LinkAction::Delete { .. } => {
                require_cap(policy, AiCapability::Mindmap, "link mutate")
            }
        },
        Commands::Review { action } => match action {
            review_cli::Action::Create { .. } if policy.is_page_restricted() => {
                deny_restricted(policy, "review create")
            }
            _ if action.mutates_history() => {
                require_cap(policy, AiCapability::Mindmap, "review mutate")
            }
            _ => require_cap(policy, AiCapability::Read, "review read"),
        },
    }
}

fn check_doc_action(policy: &AiPermissionPolicy, action: &DocAction) -> Result<()> {
    match action {
        DocAction::Formats => Ok(()),
        DocAction::Convert { .. } | DocAction::Import(_) | DocAction::Ocr { .. } => {
            deny_restricted(policy, "doc import/convert/ocr-image")
        }
        DocAction::Delete {
            permanent: true, ..
        } => deny_restricted(policy, "doc delete --permanent"),
        DocAction::Delete {
            permanent: false, ..
        }
        | DocAction::Restore { .. }
            if policy.is_page_restricted() =>
        {
            deny_restricted(policy, "doc delete/restore")
        }
        DocAction::Tags(tags) if !tags.mutates() => {
            require_cap(policy, AiCapability::Read, "doc tags list")
        }
        DocAction::Delete {
            permanent: false, ..
        }
        | DocAction::Rename { .. }
        | DocAction::Move { .. }
        | DocAction::Pin { .. }
        | DocAction::Unpin { .. }
        | DocAction::SmartCrop { .. }
        | DocAction::Restore { .. }
        | DocAction::Tags(_)
        | DocAction::Notebook { .. } => require_cap(policy, AiCapability::Studyset, "doc manage"),
        DocAction::List(_) | DocAction::Info { .. } | DocAction::Bookmarks { .. } => {
            require_cap(policy, AiCapability::Read, "doc info/list/bookmarks")
        }
        DocAction::Search(_) => require_cap(policy, AiCapability::Read, "doc search"),
        DocAction::Bookmark { .. } => require_cap(policy, AiCapability::Excerpt, "doc bookmark"),
        DocAction::Toc {
            import_to_mindmap: false,
            ..
        } => require_cap(policy, AiCapability::Read, "doc toc"),
        DocAction::Toc {
            import_to_mindmap: true,
            ..
        } => {
            require_cap(policy, AiCapability::Read, "doc toc --import-to-mindmap")?;
            require_cap(policy, AiCapability::Mindmap, "doc toc --import-to-mindmap")
        }
        DocAction::TocAdd { .. }
        | DocAction::TocRename { .. }
        | DocAction::TocDelete { .. }
        | DocAction::TocIndent { .. }
        | DocAction::TocOutdent { .. }
        | DocAction::TocReset { .. }
        | DocAction::TocReplace { .. } => {
            require_cap(policy, AiCapability::Outline, "doc toc edit")
        }
        DocAction::Pdf(pdf) => match pdf {
            pdf_commands::Doc::PageText { .. }
            | pdf_commands::Doc::RenderPage { .. }
            | pdf_commands::Doc::Ocr { .. } => {
                require_cap(policy, AiCapability::Read, "doc page-text/render/ocr")
            }
            pdf_commands::Doc::Cover { .. } => deny_restricted(policy, "doc cover"),
        },
        DocAction::Annotation { action, .. } => match action {
            annotations::AnnotationAction::List { .. }
            | annotations::AnnotationAction::Get { .. } => {
                require_cap(policy, AiCapability::Read, "doc annotation read")
            }
            annotations::AnnotationAction::Add { .. }
            | annotations::AnnotationAction::Update { .. }
            | annotations::AnnotationAction::Remove { .. } => {
                require_cap(policy, AiCapability::Excerpt, "doc annotation write")
            }
        },
        DocAction::Note { action, .. } => match action {
            notes::Action::Export { .. } => deny_restricted(policy, "doc note export"),
            notes::Action::List { .. } | notes::Action::Get { .. } => {
                require_cap(policy, AiCapability::Read, "doc note read")
            }
            _ => require_cap(policy, AiCapability::Excerpt, "doc note write"),
        },
        DocAction::Fold { action } => match action {
            documents::FoldAction::Export(_) => deny_restricted(policy, "doc fold export"),
            documents::FoldAction::List { .. } => {
                require_cap(policy, AiCapability::Read, "doc fold list")
            }
            _ => require_cap(policy, AiCapability::Outline, "doc fold edit"),
        },
        DocAction::Reorg { action } if !action.mutates_history() => {
            if policy.is_page_restricted() {
                deny_restricted(policy, "doc reorg read")
            } else {
                require_cap(policy, AiCapability::Read, "doc reorg list/source")
            }
        }
        DocAction::Reorg { .. } => deny_restricted(policy, "doc reorg"),
    }
}

fn check_study_action(policy: &AiPermissionPolicy, action: &StudyAction) -> Result<()> {
    match action {
        StudyAction::List { .. }
        | StudyAction::Info { .. }
        | StudyAction::VerifyLinkage { .. } => {
            require_cap(policy, AiCapability::Read, "study read")
        }
        StudyAction::Tags(tags) if !tags.mutates() => {
            require_cap(policy, AiCapability::Read, "study tags list")
        }
        StudyAction::Layout(args) if !args.mutates_history() => {
            require_cap(policy, AiCapability::Read, "study layout read")
        }
        StudyAction::AutoAdd { id, value, .. }
            if !StudyAction::auto_add_mutates(id.as_deref(), value.as_deref()) =>
        {
            require_cap(policy, AiCapability::Read, "study auto-add read")
        }
        StudyAction::Clone { .. } | StudyAction::Merge { .. } if policy.is_page_restricted() => {
            deny_restricted(policy, "study clone/merge")
        }
        StudyAction::Delete {
            permanent: true, ..
        } => deny_restricted(policy, "study delete --permanent"),
        StudyAction::Delete {
            permanent: false, ..
        }
        | StudyAction::Restore { .. }
        | StudyAction::DetachDoc { .. }
            if policy.is_page_restricted() =>
        {
            deny_restricted(policy, "study delete/restore/detach-doc")
        }
        StudyAction::Workspace(ws) if !ws.mutates() => {
            require_cap(policy, AiCapability::Read, "study state")
        }
        _ => require_cap(policy, AiCapability::Studyset, "study mutate"),
    }
}

fn check_excerpt_action(policy: &AiPermissionPolicy, action: &ExcerptAction) -> Result<()> {
    match action {
        ExcerptAction::List { .. } | ExcerptAction::Get { .. } => {
            require_cap(policy, AiCapability::Read, "excerpt read")
        }
        ExcerptAction::ExportClip { .. } => deny_restricted(policy, "excerpt export-clip"),
        ExcerptAction::JumpSource(_) => deny_restricted(policy, "excerpt jump-source"),
        ExcerptAction::Attach { .. } => {
            require_cap(policy, AiCapability::Excerpt, "excerpt attach")?;
            require_cap(policy, AiCapability::Mindmap, "excerpt attach")
        }
        ExcerptAction::Create {
            add_to_map,
            auto_node,
            parent,
            ..
        } => {
            require_cap(policy, AiCapability::Excerpt, "excerpt create")?;
            if *add_to_map == Some(true) || *auto_node || parent.is_some() {
                require_cap(
                    policy,
                    AiCapability::Mindmap,
                    "excerpt create --add-to-map/--parent",
                )?;
            }
            Ok(())
        }
        _ => require_cap(policy, AiCapability::Excerpt, "excerpt mutate"),
    }
}

fn check_mindmap_action(policy: &AiPermissionPolicy, action: &MindmapAction) -> Result<()> {
    match action {
        MindmapAction::Get { .. } | MindmapAction::VerifyLinkage { .. } => {
            require_cap(policy, AiCapability::Read, "mindmap read")
        }
        MindmapAction::LayoutMode(args) if !args.mutates_history() => {
            require_cap(policy, AiCapability::Read, "mindmap layout read")
        }
        MindmapAction::Extended(extra) if !extra.mutates_history() => {
            require_cap(policy, AiCapability::Read, "mindmap read")
        }
        MindmapAction::Annotation(ann) if !ann.mutates() => {
            require_cap(policy, AiCapability::Read, "mindmap annotation read")
        }
        _ => require_cap(policy, AiCapability::Mindmap, "mindmap mutate"),
    }
}

fn check_outline_action(policy: &AiPermissionPolicy, action: &OutlineAction) -> Result<()> {
    match action {
        OutlineAction::Get { .. } => require_cap(policy, AiCapability::Read, "outline get"),
        OutlineAction::Extended(extra) if !extra.mutates_history() => {
            require_cap(policy, AiCapability::Read, "outline read")
        }
        _ => require_cap(policy, AiCapability::Mindmap, "outline mutate"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use aexus_core::ai_policy::{
        AiCapabilities, AiPageScope, AiPageScopeMode, AiPermissionPreset,
    };
    use clap::Parser;

    fn parse_cmd(args: &[&str]) -> Commands {
        let mut full = vec!["aexus-reader"];
        full.extend_from_slice(args);
        super::super::command_line::Cli::try_parse_from(full)
            .expect("valid CLI args")
            .command
    }

    #[test]
    fn read_only_policy_allows_reads_and_blocks_mutations_and_destructive_ops() {
        let policy = AiPermissionPolicy::read_only();
        assert!(check_command_with_policy(&policy, &parse_cmd(&["doc", "info", "d1"])).is_ok());
        assert!(
            check_command_with_policy(&policy, &parse_cmd(&["doc", "page-text", "d1", "0-2"]))
                .is_ok()
        );
        assert!(check_command_with_policy(&policy, &parse_cmd(&["search", "kernel"])).is_ok());
        assert!(
            check_command_with_policy(&policy, &parse_cmd(&["mindmap", "tree", "--studyset", "s1"]))
                .is_ok()
        );

        for blocked in [
            vec!["excerpt", "create", "--doc", "d1", "--page", "0", "--text", "hi"],
            vec!["doc", "toc-add", "d1", "--title", "Ch1", "--page", "0"],
            vec!["doc", "toc-replace", "d1", "--items", "[]"],
            vec!["mindmap", "node-create", "--studyset", "s1", "--title", "A"],
            vec!["mindmap", "import-tree", "--studyset", "s1", "--items", "[]"],
            vec!["study", "create", "--title", "S1"],
            vec!["backup", "history"],
            vec!["settings", "set", "theme", "darkBlack"],
            vec!["library", "empty-trash"],
        ] {
            let err = check_command_with_policy(&policy, &parse_cmd(&blocked))
                .expect_err(&format!("expected POLICY_DENIED for {blocked:?}"));
            assert!(err.downcast_ref::<PolicyDenied>().is_some());
        }
    }

    #[test]
    fn page_guard_and_toc_filter_enforce_allow_only_ranges() {
        let policy = AiPermissionPolicy {
            preset: AiPermissionPreset::Scoped,
            page_scope: AiPageScope {
                mode: AiPageScopeMode::AllowOnly,
                ranges: "2-3".into(),
                document_id: Some("doc-1".into()),
            },
            capabilities: AiCapabilities::all(),
        };
        assert!(check_page_with_policy(&policy, "doc-1", 0).is_err());
        assert!(check_page_with_policy(&policy, "doc-1", 1).is_ok());
        assert!(check_page_with_policy(&policy, "doc-1", 2).is_ok());
        assert!(check_page_with_policy(&policy, "doc-1", 3).is_err());

        let items = vec![TocItem {
            id: "root".into(),
            title: "Blocked Root".into(),
            page_index: 0,
            level: 0,
            anchor: None,
            children: vec![
                TocItem {
                    id: "allowed".into(),
                    title: "Allowed Child".into(),
                    page_index: 1,
                    level: 1,
                    anchor: None,
                    children: vec![],
                },
                TocItem {
                    id: "blocked2".into(),
                    title: "Blocked Child".into(),
                    page_index: 5,
                    level: 1,
                    anchor: None,
                    children: vec![],
                },
            ],
        }];
        let filtered =
            aexus_core::ai_policy::filter_toc_items_by_policy(&policy, "doc-1", items);
        assert_eq!(filtered.len(), 1);
        assert_eq!(filtered[0].id, "allowed");
    }

    #[test]
    fn signed_policy_payload_requires_valid_hmac_when_key_present() {
        let policy = AiPermissionPolicy::read_only();
        let key = "broker-secret";
        let env = AiPolicyEnvelope::sign(policy.clone(), key.as_bytes()).unwrap();
        let raw = serde_json::to_string(&env).unwrap();
        assert_eq!(parse_policy_payload(&raw, Some(key)).unwrap(), policy);
        assert!(parse_policy_payload(&raw, Some("wrong")).is_err());
        let plain = serde_json::to_string(&policy).unwrap();
        assert!(parse_policy_payload(&plain, Some(key)).is_err());
        assert_eq!(parse_policy_payload(&plain, None).unwrap(), policy);
    }

    #[test]
    fn category_mutations_blocked_in_read_only_and_read_only_queries_allowed() {
        let ro = AiPermissionPolicy::read_only();
        assert!(check_command_with_policy(&ro, &parse_cmd(&["category", "list"])).is_ok());
        for blocked in [
            vec!["category", "create", "Physics"],
            vec!["category", "rename", "Physics", "--name", "Math"],
            vec!["category", "move", "Math", "--root"],
            vec!["category", "delete", "Math", "--recursive"],
        ] {
            assert!(
                check_command_with_policy(&ro, &parse_cmd(&blocked)).is_err(),
                "ReadOnly must block {blocked:?}"
            );
        }

        // Read-only queries must NOT be falsely blocked in ReadOnly mode
        for allowed in [
            vec!["doc", "tag", "d1", "list"],
            vec!["study", "tag", "s1", "list"],
            vec!["study", "auto-add", "s1"],
            vec!["study", "layout", "s1"],
            vec!["mindmap", "layout-mode", "s1"],
            vec!["doc", "reorg", "list", "d1"],
            vec!["doc", "reorg", "source", "d1", "--page", "1"],
            vec!["review", "membership", "--studyset", "s1"],
        ] {
            assert!(
                check_command_with_policy(&ro, &parse_cmd(&allowed)).is_ok(),
                "ReadOnly must allow read query {allowed:?}"
            );
        }
    }

    #[test]
    fn scoped_page_restriction_blocks_clone_merge_undo_redo_doc_delete_restore_and_recursive_cat() {
        let scoped = AiPermissionPolicy {
            preset: AiPermissionPreset::Scoped,
            page_scope: AiPageScope {
                mode: AiPageScopeMode::AllowOnly,
                ranges: "1-5".into(),
                document_id: Some("doc-1".into()),
            },
            capabilities: AiCapabilities::all(),
        };
        for blocked in [
            vec!["study", "clone", "s1"],
            vec!["study", "merge", "s1", "s2"],
            vec!["study", "delete", "s1"],
            vec!["study", "restore", "s1"],
            vec!["study", "detach-doc", "s1", "--doc", "doc-1"],
            vec!["folder", "delete", "f1"],
            vec!["review", "create", "--studyset", "s1", "--front-title", "Q"],
            vec!["undo"],
            vec!["redo"],
            vec!["doc", "delete", "doc-1"],
            vec!["doc", "restore", "doc-1"],
            vec!["library", "restore-trash"],
            vec!["category", "delete", "Physics", "--recursive"],
        ] {
            let err = check_command_with_policy(&scoped, &parse_cmd(&blocked))
                .expect_err(&format!("Scoped must block {blocked:?}"));
            assert!(err.downcast_ref::<PolicyDenied>().is_some());
        }
        assert!(check_document_allowed_with_policy(&scoped, "doc-1").is_ok());
        assert!(check_document_allowed_with_policy(&scoped, "doc-2").is_err());
    }

    #[test]
    fn excerpt_mindmap_mutations_require_mindmap_capability() {
        let excerpt_only = AiPermissionPolicy {
            preset: AiPermissionPreset::Custom,
            page_scope: AiPageScope::default(),
            capabilities: AiCapabilities {
                read: true,
                excerpt: true,
                outline: false,
                mindmap: false,
                studyset: false,
            },
        };
        assert!(check_command_with_policy(
            &excerpt_only,
            &parse_cmd(&["excerpt", "create", "--doc", "d1", "--page", "0", "--text", "ok"])
        )
        .is_ok());
        assert!(check_command_with_policy(
            &excerpt_only,
            &parse_cmd(&[
                "excerpt",
                "create",
                "--doc",
                "d1",
                "--page",
                "0",
                "--text",
                "ok",
                "--add-to-map=false"
            ])
        )
        .is_ok());
        for blocked in [
            vec!["excerpt", "attach", "ex-1"],
            vec![
                "excerpt",
                "create",
                "--studyset",
                "s1",
                "--doc",
                "d1",
                "--page",
                "0",
                "--text",
                "x",
                "--add-to-map=true",
            ],
            vec![
                "excerpt",
                "create",
                "--studyset",
                "s1",
                "--doc",
                "d1",
                "--page",
                "0",
                "--text",
                "x",
                "--auto-node",
            ],
            vec![
                "excerpt",
                "create",
                "--studyset",
                "s1",
                "--doc",
                "d1",
                "--page",
                "0",
                "--text",
                "x",
                "--parent",
                "node-1",
            ],
        ] {
            let err = check_command_with_policy(&excerpt_only, &parse_cmd(&blocked))
                .expect_err(&format!("excerpt-only policy must block {blocked:?}"));
            assert!(err.downcast_ref::<PolicyDenied>().is_some());
        }
    }
}
