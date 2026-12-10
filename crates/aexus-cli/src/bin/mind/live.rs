use super::{workbook_commands::Edit, BoundCommand};
use aexus_core::AexusDatabase;
use aexus_mind::Workbook;
use anyhow::{ensure, Context, Result};
use clap::{Args, Subcommand};
use serde_json::{json, Value};
use std::{path::PathBuf, time::Duration};

#[derive(Args)]
pub(super) struct Session {
    #[arg(long, global = true)]
    db: Option<PathBuf>,
    #[arg(long, global = true)]
    studyset: Option<String>,
    #[arg(long, alias = "socket", global = true)]
    sock: Option<String>,
    #[command(subcommand)]
    action: Action,
}

#[derive(Args)]
struct TopicTarget {
    /// Full ID, external ID, or a unique exact title.
    #[arg(conflicts_with = "id")]
    topic: Option<String>,
    #[arg(long)]
    id: Option<String>,
}

impl TopicTarget {
    fn args(self) -> Result<Value> {
        if let Some(id) = self.id {
            ensure!(!id.trim().is_empty(), "empty topic ID");
            Ok(json!({"nodeID":id}))
        } else {
            let Some(topic) = self.topic else {
                return Ok(json!({}));
            };
            ensure!(!topic.trim().is_empty(), "empty topic selector");
            Ok(json!({"topic":topic}))
        }
    }
}

#[derive(Subcommand)]
enum Action {
    #[command(alias = "ping")]
    Status,
    #[command(flatten)]
    Native(Native),
    /// Execute one workbook operation on the mounted editor.
    Exec {
        #[command(subcommand)]
        command: BoundCommand,
    },
    Select(TopicTarget),
    #[command(visible_alias = "focus-branch")]
    Focus(TopicTarget),
    Clear,
    Collapse(TopicTarget),
    Expand(TopicTarget),
    Zoom {
        scale: String,
    },
    Fit,
    Center,
    #[command(visible_aliases = ["set-view","view"])]
    Mode {
        value: String,
    },
    Undo,
    Redo,
    UndoStatus,
}

#[derive(Subcommand)]
enum Native {
    Snapshot,
    #[command(alias = "show-home")]
    Home,
    ResumeDocument,
    CloseDocument,
    NextDocument,
    PreviousDocument,
    Open {
        path: PathBuf,
    },
    Save {
        path: Option<PathBuf>,
    },
    New {
        title: Option<String>,
    },
    Showcase,
    Templates,
    CloseTemplates,
    Template {
        id: String,
    },
    TemplateSheet {
        id: String,
    },
    Child {
        title: Option<String>,
    },
    Sibling {
        title: Option<String>,
    },
    Parent,
    Rename {
        title: String,
    },
    Delete {
        topics: Vec<String>,
    },
    Sheet {
        index: usize,
    },
    SheetAdd {
        title: Option<String>,
    },
    Callout {
        text: Option<String>,
    },
    Relationship {
        #[arg(requires = "target")]
        source: Option<String>,
        #[arg(requires = "source")]
        target: Option<String>,
        #[arg(requires = "target")]
        title: Option<String>,
    },
    Boundary {
        topics: Vec<String>,
    },
    Summary {
        topics: Vec<String>,
    },
    MergeSources {
        topics: Vec<String>,
    },
    ChildMap {
        topic: Option<String>,
    },
    Skeleton {
        structure: String,
    },
    MapSkeleton {
        structure: String,
    },
    BranchSkeleton {
        structure: String,
    },
    Theme {
        value: String,
    },
    Query {
        text: Option<String>,
    },
    Outline,
    Tasks,
    Pitch,
    Zen,
    Code,
    CloseMode,
    Minimap,
    Inspector,
    Find,
    Details,
    Marker,
    Insert,
    CloseInsert,
    Gesture {
        #[arg(num_args=1..=6,allow_hyphen_values=true)]
        args: Vec<String>,
    },
    Capture {
        path: PathBuf,
    },
}
fn absolute_output(path: &std::path::Path) -> Result<PathBuf> {
    let name = path.file_name().context("missing output filename")?;
    let parent = path
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or(std::path::Path::new("."));
    Ok(parent.canonicalize()?.join(name))
}
impl Native {
    fn run(self, host: &Host, study: Option<&str>) -> Result<Value> {
        use Native::*;
        if let Some(expected) = study {
            let status = host.request("mind.status", json!({}), Duration::from_secs(5))?;
            ensure!(
                status["studySetID"].as_str() == Some(expected),
                "mounted editor belongs to another study"
            );
        }
        let val = |value: Option<String>| value.map_or_else(|| json!({}), |v| json!({"value":v}));
        let selection = |topics: Vec<String>| -> Result<Value> {
            Ok(if topics.is_empty() {
                json!({})
            } else {
                json!({"topics":serde_json::to_string(&topics)?})
            })
        };
        let (cmd, args) = match self {
            Snapshot => {
                let mut v = begin_snapshot(host)?;
                if let Some(expected) = study {
                    ensure!(
                        v["studySetID"].as_str() == Some(expected),
                        "the snapshot belongs to another study"
                    );
                }
                complete_snapshot(host, &mut v)?;
                return Ok(v);
            }
            Home => ("mind.home", json!({})),
            ResumeDocument => ("mind.resume-document", json!({})),
            CloseDocument => ("mind.close-document", json!({})),
            NextDocument => ("mind.next-document", json!({})),
            PreviousDocument => ("mind.previous-document", json!({})),
            Open { path } => ("mind.open", json!({"path":path.canonicalize()?})),
            Save { path } => (
                "mind.save",
                match path {
                    Some(p) => json!({"path":absolute_output(&p)?}),
                    None => json!({}),
                },
            ),
            New { title } => ("mind.new", val(title)),
            Showcase => ("mind.showcase", json!({})),
            Templates => ("mind.templates", json!({})),
            CloseTemplates => ("mind.close-templates", json!({})),
            Template { id } => ("mind.template", val(Some(id))),
            TemplateSheet { id } => ("mind.template-sheet", val(Some(id))),
            Child { title } => ("mind.child", val(title)),
            Sibling { title } => ("mind.sibling", val(title)),
            Parent => ("mind.parent", json!({})),
            Rename { title } => ("mind.rename", val(Some(title))),
            Delete { topics } => ("mind.delete", selection(topics)?),
            Sheet { index } => ("mind.sheet", val(Some(index.to_string()))),
            SheetAdd { title } => ("mind.sheet-add", val(title)),
            Callout { text } => ("mind.callout", val(text)),
            Relationship {
                source,
                target,
                title,
            } => {
                let mut v = json!({});
                for (k, vv) in [("source", source), ("target", target), ("title", title)] {
                    if let Some(vv) = vv {
                        v[k] = json!(vv);
                    }
                }
                ("mind.relationship", v)
            }
            Boundary { topics } => ("mind.boundary", selection(topics)?),
            Summary { topics } => ("mind.summary", selection(topics)?),
            MergeSources { topics } => ("mind.merge-sources", selection(topics)?),
            ChildMap { topic } => ("mind.child-map", val(topic)),
            Skeleton { structure } => ("mind.skeleton", val(Some(structure))),
            MapSkeleton { structure } => ("mind.map-skeleton", val(Some(structure))),
            BranchSkeleton { structure } => ("mind.branch-skeleton", val(Some(structure))),
            Theme { value } => ("mind.theme", val(Some(value))),
            Query { text } => ("mind.query", val(text)),
            Outline => ("mind.outline", json!({})),
            Tasks => ("mind.tasks", json!({})),
            Pitch => ("mind.pitch", json!({})),
            Zen => ("mind.zen", json!({})),
            Code => ("mind.code", json!({})),
            CloseMode => ("mind.close-mode", json!({})),
            Minimap => ("mind.minimap", json!({})),
            Inspector => ("mind.inspector", json!({})),
            Find => ("mind.find", json!({})),
            Details => ("mind.details", json!({})),
            Marker => ("mind.marker", json!({})),
            Insert => ("mind.insert", json!({})),
            CloseInsert => ("mind.close-insert", json!({})),
            Gesture { args } => (
                "mind.gesture",
                json!({"argvJSON":serde_json::to_string(&args)?}),
            ),
            Capture { path } => (
                "app.screenshot",
                json!({"outputPath":absolute_output(&path)?,"captureScope":"content"}),
            ),
        };
        host.request(cmd, args, Duration::from_secs(12))
    }
}

pub(super) enum Host {
    Named(aexus_core::presentation::NamedEndpoint),
    Library(AexusDatabase),
}

impl Host {
    pub(super) fn open(sock: Option<String>, db: Option<PathBuf>) -> Result<Self> {
        let endpoint = match sock {
            Some(value) => Some(value),
            None => std::env::var_os("AEXUS_MIND_SOCKET")
                .map(|s| {
                    s.into_string()
                        .map_err(|_| anyhow::anyhow!("AEXUS_MIND_SOCKET must be valid Unicode"))
                })
                .transpose()?,
        };
        if let Some(name) = endpoint {
            ensure!(!name.trim().is_empty(), "empty explicit mind endpoint");
            let host = aexus_core::presentation::NamedEndpoint::resolve(&name)
                .with_context(|| format!("open explicit mind endpoint {name:?}"))?;
            if let Some(path) = db {
                ensure!(
                    std::fs::canonicalize(path)? == std::fs::canonicalize(host.database_path())?,
                    "selected endpoint belongs to a different library"
                );
            }
            return Ok(Self::Named(host));
        }
        let path = db
            .or_else(|| std::env::var_os("AEXUS_READER_DB").map(PathBuf::from))
            .unwrap_or_else(AexusDatabase::default_db_path);
        ensure!(path.is_file(), "no live library at {}", path.display());
        Ok(Self::Library(AexusDatabase::open(path)?))
    }

    pub(super) fn request(&self, command: &str, args: Value, timeout: Duration) -> Result<Value> {
        match self {
            Self::Named(host) => host.request_control(command, args, timeout),
            Self::Library(db) => {
                aexus_core::presentation::request_control(db, command, args, timeout)
            }
        }
    }
}

impl Session {
    pub(super) fn run(self) -> Result<Value> {
        let host = Host::open(self.sock, self.db)?;
        let (command, mut args) = match self.action {
            Action::Native(action) => return action.run(&host, self.studyset.as_deref()),
            Action::Exec { command } => {
                return execute(&host, command, self.studyset.as_deref());
            }
            Action::Status => ("mind.status", json!({})),
            Action::Select(t) => ("mind.select", t.args()?),
            Action::Focus(t) => ("mind.focus", t.args()?),
            Action::Clear => ("mind.clear", json!({})),
            Action::Collapse(t) => ("mind.collapse", t.args()?),
            Action::Expand(t) => ("mind.expand", t.args()?),
            Action::Zoom { scale } => {
                let value = if let Some(s) = scale.strip_suffix('%') {
                    s.parse::<f64>()? / 100.0
                } else {
                    scale.parse::<f64>()?
                };
                ensure!(
                    value.is_finite() && (0.002..=4.0).contains(&value),
                    "scale must be between 0.002 and 4"
                );
                ("mind.zoom", json!({"value":value}))
            }
            Action::Fit => ("mind.fit", json!({})),
            Action::Center => ("mind.center", json!({})),
            Action::Mode { value } => {
                ensure!(
                    matches!(
                        value.as_str(),
                        "map" | "outline" | "tasks" | "code" | "pitch" | "zen"
                    ),
                    "unknown map view {value}"
                );
                ("mind.mode", json!({"value":value}))
            }
            Action::Undo => ("mind.undo", json!({"context":"mindmap"})),
            Action::Redo => ("mind.redo", json!({"context":"mindmap"})),
            Action::UndoStatus => ("mind.undo-status", json!({"context":"mindmap"})),
        };
        if let Some(id) = self.studyset {
            ensure!(!id.trim().is_empty(), "empty study ID");
            args["studySetID"] = json!(id);
        }
        host.request(command, args, Duration::from_secs(8))
    }
}

fn begin_snapshot(host: &Host) -> Result<Value> {
    match host.request("mind.exec-snapshot", json!({}), Duration::from_secs(8)) {
        Ok(v) => Ok(v),
        Err(error) if format!("{error:#}").contains("exceeds 800 KiB") => {
            let v = host.request(
                "mind.exec-snapshot",
                json!({"leaseOnly":true}),
                Duration::from_secs(8),
            )?;
            ensure!(
                v["leaseOnly"] == true && v["activeSheetID"].is_string(),
                "large-workbook lease was not acknowledged"
            );
            Ok(v)
        }
        Err(error) => Err(error),
    }
}
fn apply_snapshot(host: &Host, book: &Workbook, token: &str) -> Result<Value> {
    let payload = serde_json::to_string(book)?;
    // Account for quoting inside workbookJSON as well as the outer authenticated
    // envelope. Choose the transport before dispatching the single-use write.
    if payload.len() < 1024 * 1024 {
        let args = json!({"token":token,"workbookJSON":payload});
        if serde_json::to_vec(&args)?.len() <= 1024 * 1024 - 4096 {
            return host.request("mind.exec-apply", args, Duration::from_secs(12));
        }
    }
    let dir = tempfile::Builder::new()
        .prefix("aexus-mind-update-")
        .tempdir()?;
    let path = dir.path().canonicalize()?.join("updated.json");
    aexus_core::exporters::create_workbook_file(&path, book)?;
    host.request(
        "mind.exec-apply-file",
        json!({"token":token,"inputPath":path}),
        Duration::from_secs(30),
    )
}
fn complete_snapshot(host: &Host, snapshot: &mut Value) -> Result<()> {
    if snapshot["resourcesComplete"] == true {
        return Ok(());
    }
    let token = snapshot["token"]
        .as_str()
        .filter(|s| !s.is_empty())
        .context("missing editor token")?;
    let dir = tempfile::Builder::new()
        .prefix("aexus-mind-snapshot-")
        .tempdir()?;
    let path = dir.path().canonicalize()?.join("snapshot.json");
    let ack = host
        .request(
            "mind.snapshot-file",
            json!({"token":token,"outputPath":path}),
            Duration::from_secs(30),
        )
        .context("could not obtain the complete workbook from the mounted editor")?;
    ensure!(
        ack["resourcesComplete"] == true
            && ack["token"].as_str() == Some(token)
            && ack["outputPath"].as_str().map(std::path::Path::new) == Some(path.as_path()),
        "complete snapshot receipt did not match the editor lease or output path"
    );
    let (book, digest) = aexus_core::exporters::open_workbook_file(&path)?;
    ensure!(
        ack["sha256"]
            .as_str()
            .is_some_and(|v| v.eq_ignore_ascii_case(&digest)),
        "complete workbook digest does not match the editor receipt"
    );
    snapshot["workbook"] = serde_json::to_value(book)?;
    snapshot["resourcesComplete"] = json!(true);
    Ok(())
}
fn execute(host: &Host, command: BoundCommand, expected_study: Option<&str>) -> Result<Value> {
    if let Some(study) = expected_study {
        ensure!(!study.trim().is_empty(), "empty study ID");
    }
    let mut snapshot = begin_snapshot(host)?;
    if let Some(expected) = expected_study {
        let mounted = snapshot
            .get("studySetID")
            .context("the mounted editor did not report its study ID in the live snapshot")?;
        let actual = mounted
            .as_str()
            .context("the mounted editor has no study set")?;
        ensure!(
            actual == expected,
            "expected study {expected:?}, but the mounted editor belongs to {actual:?}"
        );
    }
    let needs_complete = match &command {
        BoundCommand::Export { .. } => true,
        BoundCommand::Edit(edit) => matches!(
            edit.as_ref(),
            Edit::Dump { .. }
                | Edit::Layout { .. }
                | Edit::Geometry { .. }
                | Edit::Validate { .. }
                | Edit::Batch { .. }
        ),
    };
    if needs_complete || snapshot["leaseOnly"] == true {
        complete_snapshot(host, &mut snapshot)?;
    }
    let token = snapshot["token"]
        .as_str()
        .filter(|s| !s.is_empty())
        .context("live snapshot has no editor token")?;
    let active = snapshot["activeSheetID"]
        .as_str()
        .context("live snapshot has no active sheet")?;
    let mut book: Workbook = serde_json::from_value(snapshot["workbook"].clone())
        .context("invalid live workbook snapshot")?;
    ensure!(
        book.sheets.iter().any(|s| s.id == active),
        "live snapshot refers to a missing active sheet"
    );
    match command {
        BoundCommand::Export {
            input,
            output,
            format,
            sheet,
            branch,
            scale,
            transparent,
            dark,
        } => {
            ensure!(
                input.as_deref().is_none_or(|s| s == "@live"),
                "expected @live"
            );
            let format = format
                .unwrap_or_else(|| super::extension(&output))
                .to_ascii_lowercase();
            let index = super::select_sheet(&book, sheet.as_deref().or(Some(active)))?;
            super::export::write(
                &book,
                index,
                super::export::Options {
                    format: &format,
                    dark,
                    transparent,
                    scale,
                    all_sheets: sheet.is_none(),
                    render_code: false,
                    branch: branch.as_deref(),
                },
                super::OutputTarget::New,
                &output,
            )?;
            Ok(json!({"ok":true,"output":output,"format":format,"sheetID":book.sheets[index].id}))
        }
        BoundCommand::Edit(edit) => {
            let source = edit.source();
            ensure!(
                source
                    .path()
                    .is_none_or(|p| p == std::path::Path::new("@live")),
                "expected @live"
            );
            ensure!(source.output.is_none() && source.if_file_revision.is_none() && !source.force,
                "file output, overwrite and file revision options are unavailable on the live editor");
            let use_active = source.sheet.is_none()
                && !matches!(edit.as_ref(), Edit::Dump { .. } | Edit::Validate { .. });
            let stored = if use_active {
                book.metadata.insert("activeSheetId".into(), json!(active))
            } else {
                None
            };
            let (result, changed) = edit.apply(&mut book)?;
            if !changed {
                return Ok(result);
            }
            if use_active {
                let resulting = book.metadata.remove("activeSheetId");
                if let Some(original) = stored {
                    let removed = original.as_str().is_some_and(|id| {
                        !book.sheets.iter().any(|s| {
                            s.id.eq_ignore_ascii_case(id) || s.foreign_id.as_deref() == Some(id)
                        })
                    });
                    if removed {
                        if let Some(next) = resulting.filter(|v| {
                            v.as_str()
                                .is_some_and(|id| book.sheets.iter().any(|s| s.id == id))
                        }) {
                            book.metadata.insert("activeSheetId".into(), next);
                        }
                    } else {
                        book.metadata.insert("activeSheetId".into(), original);
                    }
                }
            }
            super::topic_fields::sync_topic_resources(&mut book)?;
            // Structural verification only. The host merges the original resources
            // with new binaries and performs its own version/identity checks.
            super::inspection::validate(&book, false)?;
            // The host merges its current resources under the same lease. Only new
            // or changed binary entries have to cross the command channel.
            if let Some(original) = snapshot["workbook"]["resources"].as_object() {
                book.resources
                    .retain(|k, v| original.get(k).and_then(Value::as_str) != Some(v.as_str()));
            }
            let ack = apply_snapshot(host, &book, token)?;
            ensure!(
                ack["applied"] == true,
                "the editor did not acknowledge applying this command"
            );
            super::record_templates(&result);
            Ok(json!({"ok":true,"result":result,"state":ack}))
        }
    }
}
