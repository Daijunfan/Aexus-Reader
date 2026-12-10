//! Version history command contract and dispatch.
use super::{
    compact_versions, document, list_versions, preview_version_restore,
    restore_version_if_current, study_set, version_ops, AexusDatabase, Output, PreferenceCatalog,
};
use anyhow::Result;
use clap::Subcommand;
use serde_json::json;

#[derive(Subcommand)]
pub(super) enum VersionsAction {
    Auto {
        value: Option<String>,
    },
    List {
        #[arg(long, conflicts_with = "doc")]
        studyset: Option<String>,
        #[arg(long)]
        doc: Option<String>,
    },
    #[command(visible_alias = "create")]
    Save {
        #[command(flatten)]
        owner: version_ops::Owner,
        #[arg(long, visible_alias = "label", default_value = "")]
        note: String,
    },
    Preview {
        version_id: String,
    },
    Restore {
        version_id: String,
        #[arg(long)]
        if_current: Option<String>,
    },
    #[command(visible_aliases=["remove","clear"])]
    Delete {
        #[command(flatten)]
        owner: version_ops::Owner,
        #[arg(required_unless_present = "all", conflicts_with = "all")]
        version_ids: Vec<String>,
        #[arg(long)]
        all: bool,
    },
    #[command(visible_alias = "usage")]
    Storage(version_ops::Owner),
    Compact,
}


pub(super) fn run(db: &AexusDatabase, output: &Output, action: VersionsAction) -> Result<()> {
    match action {
        VersionsAction::Auto { value } => {
            let key = "history.auto-versions";
            if let Some(value) = value {
                let normalized = match value.as_str() {
                    "on" | "true" => "true",
                    "off" | "false" => "false",
                    _ => anyhow::bail!("auto accepts on or off"),
                };
                PreferenceCatalog::set(db, key, normalized)?;
            }
            let val = PreferenceCatalog::get(db, key)?.unwrap_or_else(|| {
                PreferenceCatalog::default_for(key).unwrap_or("true").into()
            });
            output.emit(&json!({"key":key,"value":val}), || val.clone())?;
        }
        VersionsAction::List { studyset, doc } => {
            let owner = if let Some(d) = doc {
                Some(document(db, &d, true)?.id)
            } else {
                studyset
                    .map(|s| study_set(db, &s, true).map(|s| s.id))
                    .transpose()?
            };
            let list = list_versions(db, owner.as_deref())?;
            output.emit_rows(&list, |v| {
                format!("{}  [{}] {} — {}", v.id, v.reason, v.owner_title, v.note)
            })?;
        }
        VersionsAction::Save { owner, note } => version_ops::save(db, output, owner, &note)?,
        VersionsAction::Preview { version_id } => {
            let diff = preview_version_restore(db, &version_id)?;
            output.emit(&diff, || diff.summary.clone())?;
        }
        VersionsAction::Restore {
            version_id,
            if_current,
        } => {
            let info = restore_version_if_current(db, &version_id, if_current.as_deref())?;
            output.emit(&info, || format!("Restored version {}", info.id))?;
        }
        VersionsAction::Delete {
            owner,
            version_ids,
            all,
        } => version_ops::remove(db, output, owner, &version_ids, all)?,
        VersionsAction::Storage(owner) => version_ops::storage(db, output, owner)?,
        VersionsAction::Compact => {
            let st = compact_versions(db)?;
            output.emit(&st, || {
                format!(
                    "Compacted: {} unique objects · {} bytes",
                    st.unique_object_count, st.deduped_bytes
                )
            })?;
        }
    }
    Ok(())
}
