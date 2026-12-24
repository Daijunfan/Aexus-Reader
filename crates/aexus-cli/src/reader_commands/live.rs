use super::Output;
use aexus_core::AexusDatabase;
use anyhow::{anyhow, ensure, Result};
use clap::{Args, Subcommand};
use serde_json::Value;
use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

type Arguments = BTreeMap<String, String>;

#[derive(Args, Default)]
pub(super) struct Target {
    #[arg(long, global = true)]
    doc: Option<String>,
    #[arg(long, global = true)]
    studyset: Option<String>,
}

#[derive(Args)]
struct ValueArg {
    #[arg(conflicts_with = "explicit_value")]
    value: Option<String>,
    #[arg(long = "value", value_name = "VALUE")]
    explicit_value: Option<String>,
}

impl ValueArg {
    fn take(self) -> Option<String> {
        self.value.or(self.explicit_value)
    }
}

#[derive(Args)]
pub(super) struct Scroll {
    /// up, down, top, bottom, previous, next, first, or last.
    direction: Option<String>,
    #[arg(long, alias = "dy", allow_hyphen_values = true)]
    delta: Option<f64>,
    #[arg(long, alias = "progress")]
    fraction: Option<String>,
    #[arg(long)]
    page: Option<u32>,
    #[arg(long, alias = "section")]
    chapter: Option<u32>,
}

impl Scroll {
    fn args(self) -> Result<Arguments> {
        let mut args = Arguments::new();
        if let Some(d) = self.direction {
            ensure!(
                matches!(
                    d.as_str(),
                    "up" | "down"
                        | "top"
                        | "bottom"
                        | "prev"
                        | "previous"
                        | "next"
                        | "first"
                        | "last"
                ),
                "unknown scroll direction {d}"
            );
            args.insert("direction".into(), d);
        }
        if let Some(delta) = self.delta {
            ensure!(delta.is_finite(), "--delta must be finite");
            args.insert("deltaY".into(), delta.to_string());
        }
        if let Some(fraction) = self.fraction {
            args.insert("fraction".into(), ratio(&fraction, 0.0, 1.0)?.to_string());
        }
        if let Some(page) = self.page {
            args.insert("page".into(), page.to_string());
        }
        if let Some(chapter) = self.chapter {
            args.insert("chapter".into(), chapter.to_string());
        }
        ensure!(
            args.len() == 1,
            "choose one scroll direction, delta, fraction, page, or chapter"
        );
        Ok(args)
    }
}

#[derive(Subcommand)]
pub(super) enum UiCommands {
    Status,
    Ping,
    Inspect,
    Cursor,
    Viewport,
    Open {
        /// A document, study set or named presentation surface.
        surface: Option<String>,
        #[arg(long, alias = "document")]
        doc: Option<String>,
        #[arg(long, alias = "studyset-id")]
        studyset: Option<String>,
        #[arg(long,aliases=["deck","deck-id"])]
        review: Option<String>,
        #[arg(long)]
        node: Option<String>,
        #[arg(long)]
        folder: Option<String>,
        #[arg(long)]
        page: Option<u32>,
    },
    ListControls {
        #[arg(long, alias = "query")]
        filter: Option<String>,
    },
    Click {
        #[arg(long,alias="control",conflicts_with_all=["x","y"],required_unless_present="x")]
        id: Option<String>,
        #[arg(long, requires = "y", allow_hyphen_values = true)]
        x: Option<f64>,
        #[arg(long, requires = "x", allow_hyphen_values = true)]
        y: Option<f64>,
    },
    /// Drag in a headless macOS webview. As with ui click, use logical points from the bottom left.
    Drag {
        #[arg(long)]
        from_x: f64,
        #[arg(long)]
        from_y: f64,
        #[arg(long)]
        to_x: f64,
        #[arg(long)]
        to_y: f64,
        #[arg(long, default_value_t = 12)]
        steps: u16,
        #[arg(long, default_value_t = 240)]
        duration_ms: u64,
    },
    /// Scroll a headless macOS webview. Positive deltas go right/down. Points start at bottom left.
    Wheel {
        #[arg(long, allow_negative_numbers = true)]
        dx: f64,
        #[arg(long, allow_negative_numbers = true)]
        dy: f64,
        #[arg(long, requires = "y")]
        x: Option<f64>,
        #[arg(long, requires = "x")]
        y: Option<f64>,
        /// Use pixels (true) or wheel notches (false). The default target is the view center.
        #[arg(long, default_value_t = true, action = clap::ArgAction::Set)]
        precise: bool,
    },
    /// Press a key in a headless macOS webview, e.g. ArrowRight, PageDown, Space, Escape or f.
    Key {
        #[arg(long, allow_hyphen_values = true)]
        key: String,
        #[arg(long)]
        shift: bool,
        #[arg(long)]
        meta: bool,
        #[arg(long)]
        ctrl: bool,
        #[arg(long)]
        alt: bool,
    },
    Screenshot {
        output: PathBuf,
    },
    Scroll(Scroll),
    Highlight {
        #[arg(long)]
        text: String,
        #[arg(long)]
        doc: Option<String>,
        #[arg(long)]
        page: Option<u32>,
        #[arg(long)]
        rect: Option<String>,
        #[arg(long,value_parser=clap::value_parser!(u8).range(0..=15))]
        color: Option<u8>,
        #[arg(long)]
        auto_add: Option<bool>,
    },
    Recolor {
        excerpt: String,
        #[arg(value_parser=clap::value_parser!(u8).range(0..=15))]
        color: u8,
    },
    DeleteHighlight {
        excerpt: String,
    },
    Undo,
    Redo,
    UndoStatus,
    VerifyLinkage {
        #[arg(long)]
        studyset: Option<String>,
    },
}

pub(super) fn status(db: &AexusDatabase, offline: bool) -> Result<Value> {
    if let Some(reply) =
        super::study_workspace::optional_live(db, offline, "app.status", serde_json::json!({}))?
    {
        return Ok(reply);
    }
    let theme = super::PreferenceCatalog::get(db, "theme")?.unwrap_or_else(|| "lightWhite".into());
    Ok(
        serde_json::json!({"ok": true, "activeTheme":theme, "pid":0, "ipcSynced":false,
        "activeRoute":null, "message":"GUI offline. Reporting the library's saved theme."}),
    )
}

pub(super) fn ui(db: &AexusDatabase, action: UiCommands) -> Result<Value> {
    let mut args = Arguments::new();
    let mut target = Target::default();
    let name = match action {
        UiCommands::Status => "app.status",
        UiCommands::Ping => "app.ping",
        UiCommands::Inspect => "app.inspect",
        UiCommands::Cursor => "app.cursor",
        UiCommands::Viewport => "app.viewport",
        UiCommands::Open {
            surface,
            doc,
            studyset,
            review,
            node,
            folder,
            page,
        } => {
            if let Some(surface) = surface {
                if !aexus_core::presentation::SURFACES.contains(&surface.as_str()) {
                    ensure!(
                        doc.is_none()
                            && studyset.is_none()
                            && review.is_none()
                            && node.is_none()
                            && folder.is_none(),
                        "multiple workspace targets"
                    );
                    let lookup = |result: Result<String>, kind: &str| -> Result<Option<String>> {
                        match result {
                            Ok(id) => Ok(Some(id)),
                            Err(error)
                                if error.to_string().starts_with(&format!("{kind} not found:")) =>
                            {
                                Ok(None)
                            }
                            Err(error) => Err(error),
                        }
                    };
                    let doc = lookup(
                        super::document(db, &surface, false).map(|d| d.id),
                        "document",
                    )?;
                    let study = lookup(
                        super::study_set(db, &surface, false).map(|s| s.id),
                        "study set",
                    )?;
                    ensure!(doc.is_some()!=study.is_some(),"target must identify one document or study. Use ui open-doc or ui open-studyset");
                    ensure!(
                        page.is_none() || doc.is_some(),
                        "--page requires a document"
                    );
                    let mut arguments = Arguments::new();
                    insert(&mut arguments, "page", page.map(|p| p.to_string()));
                    return request(
                        db,
                        "app.open",
                        arguments,
                        Target {
                            doc,
                            studyset: study,
                        },
                    );
                }
                ensure!(
                    review.is_none() && page.is_none(),
                    "--review and --page apply to workspace routes"
                );
                use super::native_socket::request_presentation;
                use aexus_core::presentation::PresentationRequest;
                let mut request = PresentationRequest::new(&surface, true)?;
                request.document_id = doc;
                request.study_set_id = studyset;
                request.node_id = node;
                request.folder_id = folder;
                let ack = request_presentation(db, &request, std::time::Duration::from_secs(5))?;
                return Ok(serde_json::to_value(ack)?);
            }
            ensure!(
                node.is_none() && folder.is_none(),
                "--node and --folder require a presentation surface"
            );
            ensure!(
                usize::from(doc.is_some())
                    + usize::from(studyset.is_some())
                    + usize::from(review.is_some())
                    <= 1,
                "choose one target workspace"
            );
            ensure!(page.is_none() || doc.is_some(), "--page requires --doc");
            if let Some(page) = page {
                args.insert("page".into(), page.to_string());
            }
            if let Some(id) = review {
                args.insert("reviewID".into(), super::study_set(db, &id, false)?.id);
            }
            target.doc = doc
                .as_deref()
                .map(|id| super::document(db, id, false).map(|d| d.id))
                .transpose()?;
            target.studyset = studyset
                .as_deref()
                .map(|id| super::study_set(db, id, false).map(|s| s.id))
                .transpose()?;
            "app.open"
        }
        UiCommands::ListControls { filter } => {
            insert(&mut args, "filter", filter);
            "app.list-controls"
        }
        UiCommands::Click { id, x, y } => {
            if let Some(id) = id {
                ensure!(!id.trim().is_empty(), "empty control ID");
                args.insert("id".into(), id);
            }
            if let (Some(x), Some(y)) = (x, y) {
                ensure!(
                    x.is_finite() && y.is_finite(),
                    "click coordinates must be finite"
                );
                args.insert("x".into(), x.to_string());
                args.insert("y".into(), y.to_string());
            }
            "app.click"
        }
        UiCommands::Drag { from_x, from_y, to_x, to_y, steps, duration_ms } => {
            return send(db, "app.drag", serde_json::json!({
                "fromX": from_x, "fromY": from_y, "toX": to_x, "toY": to_y,
                "steps": steps, "durationMs": duration_ms
            }));
        }
        UiCommands::Wheel { dx, dy, x, y, precise } => {
            return send(db, "app.wheel", serde_json::json!({
                "dx": dx, "dy": dy, "x": x, "y": y, "precise": precise
            }));
        }
        UiCommands::Key { key, shift, meta, ctrl, alt } => {
            return send(db, "app.key", serde_json::json!({
                "key": key, "shift": shift, "meta": meta, "ctrl": ctrl, "alt": alt
            }));
        }
        UiCommands::Screenshot { output } => {
            let path = absolute(&output)?;
            ensure!(
                path.extension()
                    .is_some_and(|x| x.eq_ignore_ascii_case("png")),
                "expected a PNG destination"
            );
            args.insert("outputPath".into(), utf8_path(&path)?);
            args.insert("captureScope".into(), "window".into());
            "app.screenshot"
        }
        UiCommands::Scroll(scroll) => {
            args = scroll.args()?;
            "reader.scroll"
        }
        UiCommands::Highlight {
            text,
            doc,
            page,
            rect,
            color,
            auto_add,
        } => {
            ensure!(!text.trim().is_empty(), "empty highlight text");
            args.insert("text".into(), text);
            target.doc = doc;
            if let Some(page) = page {
                args.insert("page".into(), page.to_string());
            }
            if let Some(color) = color {
                args.insert("color".into(), color.to_string());
            }
            if let Some(enabled) = auto_add {
                args.insert("autoAdd".into(), enabled.to_string());
            }
            if let Some(rect) = rect {
                let values = rect
                    .split(',')
                    .map(|s| s.trim().parse::<f64>())
                    .collect::<std::result::Result<Vec<_>, _>>()?;
                ensure!(
                    values.len() == 4
                        && values.iter().all(|n| n.is_finite())
                        && values[2] > 0.0
                        && values[3] > 0.0,
                    "expected --rect x,y,width,height"
                );
                args.insert("rect".into(), rect);
            }
            "reader.highlight"
        }
        UiCommands::Recolor { excerpt, color } => {
            args.insert("excerptID".into(), excerpt);
            args.insert("color".into(), color.to_string());
            "reader.excerpt-recolor"
        }
        UiCommands::DeleteHighlight { excerpt } => {
            args.insert("excerptID".into(), excerpt);
            "reader.excerpt-delete"
        }
        UiCommands::Undo => "undo",
        UiCommands::Redo => "redo",
        UiCommands::UndoStatus => "undo-status",
        UiCommands::VerifyLinkage { studyset } => {
            target.studyset = studyset;
            "verify-linkage"
        }
    };
    request(db, name, args, target)
}

#[derive(Args)]
pub(super) struct ReaderArgs {
    #[command(flatten)]
    target: Target,
    /// Address saved settings explicitly, without sending to the active reader.
    #[arg(long, global = true)]
    pub(super) persisted: bool,
    #[command(subcommand)]
    action: ReaderAction,
}

#[derive(Subcommand)]
pub(super) enum BrowserAction {
    Search {
        query: String,
    },
    Back,
    Forward,
    Reload,
    Stop,
    SavePdf {
        #[arg(long)]
        out: PathBuf,
    },
}

#[derive(Subcommand)]
enum ReaderAction {
    Status,
    Settings,
    Viewport,
    Scroll(Scroll),
    Page(ValueArg),
    Seek(ValueArg),
    History(ValueArg),
    Crop(ValueArg),
    TabsReorder {
        doc_id: String,
        #[arg(long,conflicts_with_all=["after","index"])]
        before: Option<String>,
        #[arg(long, conflicts_with = "index")]
        after: Option<String>,
        #[arg(long)]
        index: Option<usize>,
    },
    Research {
        text: String,
    },
    Browser {
        #[arg(long, global = true)]
        wait: Option<f64>,
        #[command(subcommand)]
        action: BrowserAction,
    },
    #[command(flatten)]
    Preference(PreferenceAction),
}

macro_rules! reader_preferences {
    ($($variant:ident => $name:literal),+ $(,)?) => {
        #[derive(Subcommand)]
        enum PreferenceAction {
            $(#[command(name=$name)] $variant(ValueArg),)+
        }
        impl PreferenceAction {
            fn parts(self) -> (&'static str,Option<String>) {
                match self { $(Self::$variant(v)=>($name,v.take()),)+ }
            }
        }
    };
}
reader_preferences!(
    Mode=>"mode",Progress=>"progress",Immersive=>"immersive",Annotations=>"annotations",
    Brightness=>"brightness",Zoom=>"zoom",Tool=>"tool",Sidebar=>"sidebar",Inspector=>"inspector",
    Library=>"library",Tabs=>"tabs",LinkMode=>"link-mode",EpubFont=>"epub-font",
    EpubFontSize=>"epub-font-size",EpubLineSpacing=>"epub-line-spacing",EpubParagraphSpacing=>"epub-paragraph-spacing",
    EpubMargin=>"epub-margin",EpubJustified=>"epub-justified"
);

impl ReaderArgs {
    pub(super) fn uses_host(&self) -> bool {
        !self.persisted && !matches!(self.action, ReaderAction::Settings)
    }
}

pub(super) fn validate_reader_status(response: &Value) -> Result<()> {
    let state = &response["readerState"];
    ensure!(
        state["positionUnit"].is_string()
            && state["epub"].is_object()
            && state["count"].as_u64().is_some()
            && state["pageIndex"].as_u64().is_some()
            && state["canNavigateBack"].is_boolean()
            && state["canNavigateForward"].is_boolean(),
        "mounted workspace did not confirm the reader state"
    );
    if let Some(viewport) = response.get("viewport").filter(|v| !v.is_null()) {
        ensure!(
            viewport["source"] == "renderer"
                && viewport["documentID"] == state["documentID"]
                && viewport["pageIndex"] == state["pageIndex"],
            "rendered viewport belongs to a different reader position"
        );
    }
    Ok(())
}
fn reader_settings(db: &AexusDatabase, command: &str) -> Result<Value> {
    let mut preferences = super::PreferenceCatalog::records(db)?;
    preferences.retain(|row| row["category"] == "reader" || row["key"] == "study.link-mode");
    Ok(
        serde_json::json!({"ok":true,"live":false,"command":command,"preferences":preferences,
        "message":"Saved reader preferences from this library."}),
    )
}

pub(super) fn reader(
    db: &AexusDatabase,
    output: &Output,
    opts: ReaderArgs,
    offline: bool,
) -> Result<()> {
    let mut args = Arguments::new();
    let mut target = opts.target;
    let name = match opts.action {
        operation @ (ReaderAction::Status | ReaderAction::Settings) => {
            let settings = matches!(operation, ReaderAction::Settings);
            let saved = offline || opts.persisted || settings;
            ensure!(
                !saved || (target.doc.is_none() && target.studyset.is_none()),
                "saved reader preferences apply to the library"
            );
            let (doc, study) = if saved {
                (None, None)
            } else {
                (
                    target
                        .doc
                        .as_deref()
                        .map(|t| super::document(db, t, false).map(|d| d.id))
                        .transpose()?,
                    target
                        .studyset
                        .as_deref()
                        .map(|t| super::study_set(db, t, false).map(|s| s.id))
                        .transpose()?,
                )
            };
            let mut context = serde_json::Map::new();
            if let Some(id) = doc {
                context.insert("documentID".into(), id.into());
            }
            if let Some(id) = study {
                context.insert("studySetID".into(), id.into());
            }
            let live = super::study_workspace::optional_live(
                db,
                saved,
                "reader.status",
                Value::Object(context),
            )?;
            let data = if let Some(mut response) = live {
                validate_reader_status(&response)?;
                response["live"] = true.into();
                response["ok"] = true.into();
                response["command"] = "status".into();
                response
            } else {
                reader_settings(db, if settings { "settings" } else { "status" })?
            };
            return output.emit(&data, || {
                serde_json::to_string_pretty(&data).unwrap_or_default()
            });
        }
        ReaderAction::Preference(pref) => {
            let (name, value) = pref.parts();
            let value = value.map(|v| normalize_preference(name, v)).transpose()?;
            if opts.persisted || offline {
                ensure!(
                    target.doc.is_none() && target.studyset.is_none(),
                    "a persisted preference is library-wide"
                );
                return super::reader_preference(
                    db,
                    output,
                    name,
                    value.as_deref(),
                    opts.persisted,
                );
            }
            insert(&mut args, "value", value);
            name
        }
        ReaderAction::Viewport => "viewport",
        ReaderAction::Scroll(scroll) => {
            args = scroll.args()?;
            "scroll"
        }
        ReaderAction::Page(v) => {
            if let Some(v) = v.take() {
                let v = match v.as_str() {
                    "previous" => "prev".into(),
                    "prev" | "next" | "first" | "last" => v,
                    _ => v.parse::<u32>()?.to_string(),
                };
                args.insert("value".into(), v);
            }
            "page"
        }
        ReaderAction::Seek(v) => {
            let v = v
                .take()
                .ok_or_else(|| anyhow!("seek requires a fraction"))?;
            args.insert("value".into(), ratio(&v, 0.0, 1.0)?.to_string());
            "seek"
        }
        ReaderAction::History(v) => {
            let v = v.take().unwrap_or_default();
            ensure!(
                matches!(v.as_str(), "back" | "forward"),
                "history expects back or forward"
            );
            args.insert("value".into(), v);
            "history"
        }
        ReaderAction::Crop(v) => {
            insert(&mut args, "value", v.take());
            "crop"
        }
        ReaderAction::TabsReorder {
            doc_id,
            before,
            after,
            index,
        } => {
            ensure!(
                before.is_some() || after.is_some() || index.is_some(),
                "choose --before, --after, or --index"
            );
            target.doc = Some(doc_id);
            insert(&mut args, "before", before);
            insert(&mut args, "after", after);
            insert(&mut args, "index", index.map(|n| n.to_string()));
            "tabs-reorder"
        }
        ReaderAction::Research { text } => {
            ensure!(!text.trim().is_empty(), "empty research text");
            args.insert("text".into(), text);
            "research"
        }
        ReaderAction::Browser { wait, action } => {
            if let Some(w) = wait {
                ensure!(
                    w.is_finite() && (0.0..=10.0).contains(&w),
                    "--wait must be between 0 and 10 seconds"
                );
                args.insert("wait".into(), w.to_string());
            }
            let action = match action {
                BrowserAction::Search { query } => {
                    ensure!(!query.trim().is_empty(), "empty search query");
                    args.insert("query".into(), query);
                    "search"
                }
                BrowserAction::SavePdf { out } => {
                    ensure!(
                        out.is_absolute()
                            && out
                                .extension()
                                .is_some_and(|x| x.eq_ignore_ascii_case("pdf")),
                        "expected absolute PDF destination"
                    );
                    args.insert("outputPath".into(), utf8_path(&out)?);
                    "save-pdf"
                }
                BrowserAction::Back => "back",
                BrowserAction::Forward => "forward",
                BrowserAction::Reload => "reload",
                BrowserAction::Stop => "stop",
            };
            args.insert("action".into(), action.into());
            "browser"
        }
    };
    ensure!(
        !offline && !opts.persisted,
        "reader {name} needs a mounted window"
    );
    let command = if matches!(name, "link-mode" | "tabs" | "research") {
        name.to_owned()
    } else {
        format!("reader.{name}")
    };
    let value = request(db, &command, args, target)?;
    output.emit(&value, || value.to_string())
}

pub(super) fn normalize_preference(name: &str, v: String) -> Result<String> {
    Ok(match (name, v.as_str()) {
        ("mode", "vertical") => "continuous".into(),
        ("mode", "horizontal") => "singlePage".into(),
        ("zoom", "reset") => "1".into(),
        ("zoom", _) => ratio(&v, 0.25, 5.0)?.to_string(),
        ("brightness", _) => ratio(&v, 0.25, 1.0)?.to_string(),
        _ => v,
    })
}

pub(super) fn ratio(raw: &str, min: f64, max: f64) -> Result<f64> {
    let n = if let Some(s) = raw.strip_suffix('%') {
        s.parse::<f64>()? / 100.0
    } else {
        raw.parse::<f64>()?
    };
    ensure!(
        n.is_finite() && (min..=max).contains(&n),
        "value must be between {min} and {max}"
    );
    Ok(n)
}

fn absolute(path: &Path) -> Result<PathBuf> {
    if path.is_absolute() {
        Ok(path.to_owned())
    } else {
        Ok(std::env::current_dir()?.join(path))
    }
}
fn utf8_path(path: &Path) -> Result<String> {
    path.to_str()
        .map(str::to_owned)
        .ok_or_else(|| anyhow!("path cannot be represented by the desktop IPC"))
}
fn insert(args: &mut Arguments, key: &str, value: Option<String>) {
    if let Some(value) = value {
        args.insert(key.to_owned(), value);
    }
}

fn request(db: &AexusDatabase, name: &str, args: Arguments, target: Target) -> Result<Value> {
    let mut payload = serde_json::Map::new();
    for (key, v) in args {
        let value = match key.as_str() {
            "page" | "chapter" | "index" | "color" => Value::from(v.parse::<u64>()?),
            "x" | "y" | "deltaY" | "fraction" | "wait" => Value::from(v.parse::<f64>()?),
            "autoAdd" => Value::from(v.parse::<bool>()?),
            "value" if name == "reader.page" => v
                .parse::<u32>()
                .map(Value::from)
                .unwrap_or_else(|_| Value::String(v)),
            "value"
                if matches!(
                    name,
                    "reader.seek"
                        | "reader.zoom"
                        | "reader.brightness"
                        | "reader.epub-font-size"
                        | "reader.epub-line-spacing"
                        | "reader.epub-paragraph-spacing"
                        | "reader.epub-margin"
                ) =>
            {
                let n = v.parse::<f64>()?;
                ensure!(n.is_finite(), "expected a finite numeric value");
                Value::from(n)
            }
            _ => Value::String(v),
        };
        payload.insert(key, value);
    }
    if let Some(id) = target.doc {
        ensure!(!id.trim().is_empty(), "empty document ID");
        payload.insert("documentID".into(), id.into());
    }
    if let Some(id) = target.studyset {
        ensure!(!id.trim().is_empty(), "empty study ID");
        payload.insert("studySetID".into(), id.into());
    }
    send(db, name, Value::Object(payload))
}

fn send(db: &AexusDatabase, name: &str, payload: Value) -> Result<Value> {
    super::native_socket::request_control(db, name, payload, std::time::Duration::from_secs(12))
}

pub(super) fn browser_alias(
    db: &AexusDatabase,
    out: &Output,
    wait: Option<f64>,
    action: BrowserAction,
) -> Result<()> {
    reader(
        db,
        out,
        ReaderArgs {
            target: Target::default(),
            persisted: false,
            action: ReaderAction::Browser { wait, action },
        },
        false,
    )
}
