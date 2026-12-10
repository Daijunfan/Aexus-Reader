//! Desktop presentation and persisted reader settings command contracts.
use super::{
    document, find_folder, live, native_socket, resolve_topic, route_cli, selected_study,
    study_set, verify_linkage, AexusDatabase, Output, PreferenceCatalog,
};
use anyhow::{Context, Result};
use clap::Subcommand;
use serde_json::json;
use std::collections::BTreeMap;

#[derive(Subcommand)]
pub(super) enum UiAction {
    #[command(flatten)]
    Extended(route_cli::Action),
    #[command(flatten)]
    Live(live::UiCommands),
    Present(PresentationTarget),
    #[command(alias = "close")]
    Dismiss(PresentationTarget),
}

#[derive(clap::Args)]
pub(super) struct PresentationTarget {
    surface: String,
    #[arg(long)]
    studyset: Option<String>,
    #[arg(long)]
    doc: Option<String>,
    #[arg(long)]
    node: Option<String>,
    #[arg(long)]
    folder: Option<String>,
}

#[derive(Subcommand)]
pub(super) enum SettingsAction {
    List {
        #[arg(long, visible_alias = "group")]
        category: Option<String>,
    },
    Get {
        key: String,
    },
    Set {
        key: String,
        value: Option<String>,
        #[arg(long = "value", conflicts_with = "value")]
        explicit_value: Option<String>,
    },
    Reset {
        key: Option<String>,
        #[arg(long, conflicts_with = "key")]
        all: bool,
    },
}

pub(super) fn reader_preference(
    db: &AexusDatabase,
    output: &Output,
    control: &str,
    value: Option<&str>,
    persisted: bool,
) -> Result<()> {
    let key = match control {
        "mode" => "reader.display-mode".into(),
        "tool" => "reader.tool-mode".into(),
        "progress" => "reader.shows-progress".into(),
        "annotations" => "reader.shows-annotations".into(),
        "sidebar" => "reader.navigator-visible".into(),
        "inspector" => "reader.inspector-visible".into(),
        "library" => "reader.library-visible".into(),
        "tabs" => "reader.shows-tabs".into(),
        "link-mode" => "study.link-mode".into(),
        other => format!("reader.{other}"),
    };
    let default = PreferenceCatalog::default_for(&key).context("unknown reader preference")?;
    if let Some(raw) = value {
        anyhow::ensure!(
            persisted,
            "use --persisted to change the library preference"
        );
        let changes = db.with_conn(|c| {
            let tx = c.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
            let mut changes = BTreeMap::new();
            let input = raw.trim();
            let lower = input.to_ascii_lowercase();
            let tab = (control == "sidebar")
                .then(|| PreferenceCatalog::validate("reader.navigator-tab", input).ok())
                .flatten();
            let updated = if let Some(tab) = tab {
                let tab = PreferenceCatalog::set_in(&tx, "reader.navigator-tab", &tab)?;
                changes.insert("reader.navigator-tab".to_owned(), tab);
                "true".to_owned()
            } else if matches!(default, "true" | "false") {
                match lower.as_str() {
                    "toggle" => {
                        let before = PreferenceCatalog::get_in(&tx, &key)?
                            .context("reader preference unavailable")?;
                        (!before.parse::<bool>()?).to_string()
                    }
                    "show" | "visible" | "enable" | "enabled" => "true".into(),
                    "hide" | "hidden" | "disable" | "disabled" => "false".into(),
                    _ => PreferenceCatalog::validate(&key, input)?,
                }
            } else {
                PreferenceCatalog::validate(&key, input)?
            };
            let updated = PreferenceCatalog::set_in(&tx, &key, &updated)?;
            changes.insert(key.clone(), updated);
            tx.commit()?;
            Ok(changes)
        })?;
        let result = changes
            .get(&key)
            .context("reader preference was not saved")?;
        output.emit(&json!({"key":key,"value":result,"source":"persisted","command":control,"preferences":changes,"ipcSynced":false}),||result.clone())
    } else {
        let value = PreferenceCatalog::get(db, &key)?.unwrap_or_else(|| default.to_owned());
        output.emit(
            &json!({"key":key,"value":value,"source":"persisted"}),
            || value.clone(),
        )
    }
}

pub(super) fn present_surface(
    db: &AexusDatabase,
    output: &Output,
    action: UiAction,
    offline: bool,
) -> Result<()> {
    use aexus_core::presentation::PresentationRequest;
    use native_socket::request_presentation;
    let (target, visible) = match action {
        UiAction::Extended(action) => return route_cli::ui(db, output, action, offline),
        UiAction::Live(live::UiCommands::Status) => {
            let result = live::status(db, offline)?;
            return output.emit(&result, || result.to_string());
        }
        UiAction::Live(live::UiCommands::VerifyLinkage { studyset }) if offline => {
            let study = selected_study(db, studyset.as_deref())?;
            return verify_linkage(db, output, &study);
        }
        UiAction::Live(action) => {
            let result = live::ui(db, action)?;
            return output.emit(&result, || result.to_string());
        }
        UiAction::Present(target) => (target, true),
        UiAction::Dismiss(target) => (target, false),
    };
    let mut request = PresentationRequest::new(&target.surface, visible)?;
    request.study_set_id = target
        .studyset
        .as_deref()
        .map(|s| study_set(db, s, false).map(|s| s.id))
        .transpose()?;
    request.document_id = target
        .doc
        .as_deref()
        .map(|s| document(db, s, false).map(|d| d.id))
        .transpose()?;
    request.folder_id = target
        .folder
        .as_deref()
        .map(|s| find_folder(db, s).map(|f| f.id))
        .transpose()?;
    request.node_id = if let (Some(study), Some(node)) =
        (request.study_set_id.as_deref(), target.node.as_deref())
    {
        let (_, wb) = db.load_or_create_workbook(study)?;
        Some(resolve_topic(&wb, node)?.1)
    } else {
        target.node
    };
    let ack = request_presentation(db, &request, std::time::Duration::from_secs(5))?;
    output.emit(&ack, || {
        format!(
            "{} {}",
            if visible { "Opened" } else { "Dismissed" },
            target.surface
        )
    })
}
