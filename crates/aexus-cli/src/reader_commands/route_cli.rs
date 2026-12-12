use super::{document, excerpt, live, native_socket, study_layout, study_set, Output};
use aexus_core::{AexusDatabase, CodableRect, DocumentFormat, ThemePreset};
use anyhow::{bail, ensure, Context, Result};
use clap::{Args, Subcommand};
use serde_json::{json, Value};
use std::{path::Path, time::Duration};

#[derive(Args)]
pub(super) struct Jump {
    target: Option<String>,
    #[arg(long, alias = "document", short = 'd')]
    doc: Option<String>,
    #[arg(long, aliases=["studyset-id","study-set"], short='s')]
    studyset: Option<String>,
    #[arg(long, alias = "page-index", short = 'p')]
    page: Option<u32>,
    #[arg(long)]
    excerpt: Option<String>,
    #[arg(long)]
    node: Option<String>,
    #[arg(long, alias = "bounds", allow_hyphen_values = true)]
    rect: Option<String>,
    #[arg(long)]
    pulse: bool,
}

#[derive(Args)]
pub(super) struct DocumentTarget {
    #[arg(required_unless_present = "explicit", conflicts_with = "explicit")]
    id: Option<String>,
    #[arg(long="doc",aliases=["id","document"])]
    explicit: Option<String>,
}
impl DocumentTarget {
    fn id(self) -> Result<String> {
        self.id.or(self.explicit).context("supply a document ID")
    }
}

#[derive(Subcommand)]
pub(super) enum Action {
    Route {
        route: Option<String>,
        destination: Option<String>,
        #[arg(long, short = 'p')]
        page: Option<u32>,
    },
    #[command(visible_alias = "home")]
    Library {
        #[arg(conflicts_with = "section_flag")]
        section: Option<String>,
        #[arg(long="section",aliases=["mode","tab"])]
        section_flag: Option<String>,
    },
    CloseStudyset,
    #[command(aliases=["study-set","studyset","study"])]
    OpenStudyset {
        #[arg(required_unless_present = "explicit", conflicts_with = "explicit")]
        id: Option<String>,
        #[arg(long="studyset",aliases=["id","studyset-id"])]
        explicit: Option<String>,
    },
    #[command(aliases=["open-document","document-reader","reader","document"])]
    OpenDoc {
        #[command(flatten)]
        target: DocumentTarget,
        #[arg(long, short = 'p')]
        page: Option<u32>,
    },
    #[command(aliases=["open-review-deck","review-deck","review"])]
    OpenReview {
        #[arg(required_unless_present = "explicit", conflicts_with = "explicit")]
        id: Option<String>,
        #[arg(long="studyset",aliases=["id","deck-id"])]
        explicit: Option<String>,
    },
    #[command(visible_alias = "tabs")]
    ReaderTabs,
    #[command(visible_alias = "select-reader-document")]
    SelectReaderDoc(DocumentTarget),
    #[command(visible_alias = "close-reader-document")]
    CloseReaderDoc(DocumentTarget),
    Reload,
    Search {
        query: String,
    },
    #[command(visible_alias = "theme")]
    SetTheme {
        #[arg(required_unless_present = "explicit", conflicts_with = "explicit")]
        theme: Option<String>,
        #[arg(long = "theme", alias = "preset")]
        explicit: Option<String>,
    },
    #[command(visible_aliases=["jump","jump-pdf"])]
    Goto(Jump),
    #[command(visible_alias = "focus")]
    FocusNode {
        #[arg(required_unless_present = "node_flag", conflicts_with = "node_flag")]
        node: Option<String>,
        #[arg(long = "node", alias = "id")]
        node_flag: Option<String>,
        #[arg(long)]
        studyset: Option<String>,
        #[arg(long)]
        pulse: bool,
    },
    #[command(visible_alias = "view-mode")]
    Mode {
        #[arg(required_unless_present = "mode_flag", conflicts_with = "mode_flag")]
        mode: Option<String>,
        #[arg(long = "mode", alias = "view-mode")]
        mode_flag: Option<String>,
        #[arg(long)]
        studyset: Option<String>,
    },
    Split {
        #[arg(conflicts_with = "mode")]
        preset: Option<String>,
        #[arg(long, alias = "view-mode")]
        mode: Option<String>,
        #[arg(long,aliases=["ori","dir"])]
        orientation: Option<String>,
        #[arg(long)]
        ratio: Option<f64>,
        #[arg(long)]
        studyset: Option<String>,
    },
    ReaderResearch {
        text: String,
    },
    ReaderBrowser {
        #[arg(long, global = true)]
        wait: Option<f64>,
        #[command(subcommand)]
        action: live::BrowserAction,
    },
    #[command(visible_alias = "reader-settings")]
    ReaderStatus,
    ReaderMode {
        value: Option<String>,
    },
    ReaderSidebar {
        value: Option<String>,
    },
    ReaderInspector {
        value: Option<String>,
    },
    ReaderProgress {
        value: Option<String>,
    },
    ReaderImmersive {
        value: Option<String>,
    },
    ReaderPage {
        value: Option<String>,
    },
    ReaderSeek {
        value: Option<String>,
    },
    ReaderHistory {
        value: Option<String>,
    },
    ReaderTool {
        value: Option<String>,
    },
    ReaderZoom {
        value: Option<String>,
    },
    ReaderBrightness {
        value: Option<String>,
    },
    ReaderAnnotations {
        value: Option<String>,
    },
    ReaderLinkMode {
        value: Option<String>,
    },
    ReaderLibrary {
        value: Option<String>,
    },
    ReaderTabsVisible {
        value: Option<String>,
    },
    ReaderEpubFont {
        value: Option<String>,
    },
    ReaderEpubFontSize {
        value: Option<String>,
    },
    ReaderEpubLineSpacing {
        value: Option<String>,
    },
    ReaderEpubParagraphSpacing {
        value: Option<String>,
    },
    ReaderEpubMargin {
        value: Option<String>,
    },
    ReaderEpubJustified {
        value: Option<String>,
    },
}
fn control(db: &AexusDatabase, name: &str, mut args: Value) -> Result<Value> {
    if let Some(fields) = args.as_object_mut() {
        fields.retain(|_, v| !v.is_null());
    }
    native_socket::request_control(db, name, args, Duration::from_secs(8))
}
fn section(raw: &str) -> Result<&'static str> {
    Ok(match raw.to_lowercase().as_str() {
        "documents" | "document" | "docs" | "文档" => "documents",
        "studysets" | "studyset" | "study-sets" | "studies" | "mindmap" | "mindmaps" | "脑图"
        | "学习集" => "studySets",
        "review" | "reviewdecks" | "cards" | "flashcards" | "复习" => "review",
        "trash" => "trash",
        "backup" => "backup",
        "versions" => "versions",
        _ => bail!("unknown library section {raw}"),
    })
}
fn routed(db: &AexusDatabase, route: &str, id: &str, page: Option<u32>) -> Result<Value> {
    let args = match route {
        "library" => json!({"section":section(id)?}),
        "document-reader" | "document" | "doc" | "reader" | "open-doc" | "open-document" => {
            json!({"documentID":document(db,id,false)?.id,"page":page})
        }
        "study-set" | "studyset" | "study" | "open-studyset" => {
            json!({"studySetID":study_set(db,id,false)?.id})
        }
        "review-deck" | "review" | "open-review-deck" | "open-review" => {
            json!({"reviewID":study_set(db,id,false)?.id})
        }
        _ => bail!("unknown route {route}"),
    };
    let reply = control(db, "app.open", args)?;
    ensure!(
        reply["activeRoute"].is_object(),
        "renderer did not confirm the destination route"
    );
    Ok(reply)
}
#[allow(clippy::too_many_arguments)]
pub(super) fn jump(
    db: &AexusDatabase,
    doc: Option<&str>,
    study: Option<&str>,
    page: Option<u32>,
    excerpt_id: Option<&str>,
    node: Option<&str>,
    rect: Option<&str>,
    pulse: bool,
) -> Result<Value> {
    let standalone = doc.is_some() && study.is_none() && excerpt_id.is_none() && node.is_none();
    let explicit_study = study.map(|s| study_set(db, s, false)).transpose()?;
    let ex = excerpt_id
        .map(|token| -> Result<_> {
            if let Some(owner) = &explicit_study {
                let mut rows = db.list_excerpts(Some(&owner.id), None)?;
                let index = super::select(
                    token,
                    rows.iter().map(|e| (e.id.as_str(), e.text.as_str())),
                    "excerpt",
                )?;
                return Ok(rows.swap_remove(index));
            }
            excerpt(db, token)
        })
        .transpose()?;
    let node_target = node
        .map(|s| {
            super::graph_actions::source_node(db, explicit_study.as_ref().map(|s| s.id.as_str()), s)
        })
        .transpose()?;
    let inferred = node_target.as_ref().map(|n| n.0.as_str()).or_else(|| {
        ex.as_ref()
            .map(|e| e.study_set_id.as_str())
            .filter(|id| !id.is_empty())
    });
    let study = match explicit_study {
        Some(s) => Some(s),
        None => inferred.map(|s| study_set(db, s, false)).transpose()?,
    };
    let node = node_target.as_ref().map(|n| n.1.as_str());
    let mut doc = doc.map(|s| document(db, s, false)).transpose()?;
    if let Some(ex) = &ex {
        ensure!(
            doc.as_ref().is_none_or(|d| d.id == ex.document_id),
            "excerpt belongs to a different document"
        );
        ensure!(
            study.as_ref().is_none_or(|s| s.id == ex.study_set_id),
            "excerpt belongs to another study"
        );
        if doc.is_none() {
            doc = Some(document(db, &ex.document_id, false)?);
        }
    }
    if let Some(study) = &study {
        if doc.is_none() && node.is_none() {
            for id in study
                .active_document_id
                .iter()
                .filter(|id| study.document_ids.contains(id))
                .chain(study.document_ids.iter())
            {
                if let Some(d) = db.get_document(id)?.filter(|d| !d.is_trashed) {
                    doc = Some(d);
                    break;
                }
            }
            ensure!(doc.is_some(), "study has no mounted document");
        }
        ensure!(
            doc.as_ref()
                .is_none_or(|d| study.document_ids.contains(&d.id)),
            "document is not bound to this study"
        );
    }
    if doc.is_none() && node.is_none() {
        let state = control(db, "app.status", json!({}))?;
        let id = state["activeDocumentID"]
            .as_str()
            .context("no active document")?;
        doc = Some(document(db, id, false)?);
    }
    let mut page = page
        .or_else(|| ex.as_ref().and_then(|e| u32::try_from(e.page_index).ok()))
        .or_else(|| {
            doc.as_ref()
                .filter(|_| node.is_none())
                .map(|d| d.current_page.max(0) as u32)
        })
        .map(|p| {
            doc.as_ref()
                .map_or(p, |d| p.min(d.page_count.saturating_sub(1).max(0) as u32))
        });
    // Only fixed-layout sources can reuse capture-time coordinates. An explicit
    // --rect below still refers to the current layout supplied by the caller.
    let mut region = ex
        .as_ref()
        .filter(|_| doc.as_ref().is_some_and(|d| fixed_layout(d.format)))
        .and_then(|e| e.rects.first().copied());
    if let Some(raw) = rect {
        if let Some((owner, node)) = &node_target {
            let locations = node_sources(db, owner, node)?;
            let selected = locations
                .iter()
                .filter(|loc| {
                    doc.as_ref().is_none_or(|d| loc["documentID"] == d.id)
                        && page.is_none_or(|p| loc["pageIndex"].as_u64() == Some(u64::from(p)))
                        && ex.as_ref().is_none_or(|e| loc["excerptID"] == e.id)
                })
                .collect::<Vec<_>>();
            ensure!(
                selected.len() == 1,
                "node rectangle requires one matching source; qualify its document and page"
            );
            let src = selected[0];
            let id = src["documentID"]
                .as_str()
                .context("node source lacks its document")?;
            doc = Some(document(db, id, false)?);
            page = Some(u32::try_from(
                src["pageIndex"]
                    .as_u64()
                    .context("node source lacks its page")?,
            )?);
        }
        let doc = doc
            .as_ref()
            .context("a source rectangle requires a document")?;
        let values = raw
            .split(',')
            .map(|v| v.trim().parse::<f64>())
            .collect::<std::result::Result<Vec<_>, _>>()?;
        ensure!(
            values.len() == 4
                && values.iter().all(|v| v.is_finite())
                && values[2] > 0.0
                && values[3] > 0.0,
            "invalid source rectangle"
        );
        let native = CodableRect {
            x: values[0],
            y: values[1],
            width: values[2],
            height: values[3],
            is_normalized: values.iter().all(|v| (0.0..=1.0).contains(v)),
        };
        let ipage = match page {
            Some(p) => i32::try_from(p)?,
            None => {
                let reply = control(db, "reader.viewport", json!({}))?;
                ensure!(
                    reply["viewport"]["documentID"] == doc.id,
                    "supply the source page"
                );
                i32::try_from(
                    reply["viewport"]["pageIndex"]
                        .as_u64()
                        .context("no actual page")?,
                )?
            }
        };
        region = Some(if doc.format == DocumentFormat::Pdf {
            let path = Path::new(&doc.file_path);
            let path = if path.is_absolute() {
                path.to_owned()
            } else {
                db.storage_root().join(path)
            };
            aexus_core::pdf_engine::normalize_native_pdf_rect(&path, ipage, native)?
        } else {
            native
        });
    }
    send_jump(
        db,
        doc.as_ref().map(|d| d.id.as_str()),
        study.as_ref().map(|s| s.id.as_str()),
        page,
        ex.as_ref().map(|e| e.id.as_str()),
        node,
        region.as_ref(),
        pulse,
        standalone,
    )
}
pub(super) fn fixed_layout(format: DocumentFormat) -> bool {
    matches!(format, DocumentFormat::Pdf | DocumentFormat::Image)
}

#[allow(clippy::too_many_arguments)]
pub(super) fn jump_resolved(
    db: &AexusDatabase,
    doc: &str,
    study: Option<&str>,
    page: u32,
    excerpt: Option<&str>,
    node: Option<&str>,
    region: Option<&CodableRect>,
    pulse: bool,
) -> Result<Value> {
    send_jump(
        db,
        Some(doc),
        study,
        Some(page),
        excerpt,
        node,
        region,
        pulse,
        false,
    )
}
#[allow(clippy::too_many_arguments)]
fn send_jump(
    db: &AexusDatabase,
    doc: Option<&str>,
    study: Option<&str>,
    page: Option<u32>,
    excerpt: Option<&str>,
    node: Option<&str>,
    region: Option<&CodableRect>,
    pulse: bool,
    standalone: bool,
) -> Result<Value> {
    let rect = region.map(|r| format!("{},{},{},{}", r.x, r.y, r.width, r.height));
    let result = control(
        db,
        "reader.jump",
        json!({"documentID":doc,"studySetID":study,"pageIndex":page,"excerptID":excerpt,"nodeID":node,"rect":rect,"rectNormalized":region.map(|r|r.is_normalized),"standalone":standalone.then_some(true)}),
    )?;
    if pulse {
        ensure!(source_presented(&result), "source marker did not appear");
    }
    Ok(result)
}
fn source_presented(result: &Value) -> bool {
    // The media reader confirms a seek instead of drawing a page rectangle.
    if result.pointer("/viewport/format").and_then(Value::as_str) == Some("media") {
        return result["mediaPositionMilliseconds"].as_u64().is_some();
    }
    result.pointer("/pulse/applied") == Some(&Value::Bool(true))
}
#[test]
fn source_confirmation_distinguishes_media_time_from_page_highlights() {
    assert!(!fixed_layout(DocumentFormat::Epub));
    assert!(!fixed_layout(DocumentFormat::Markdown));
    assert!(fixed_layout(DocumentFormat::Pdf));
    let mut result = json!({"viewport":{"format":"media"},"pulse":{"applied":false}});
    assert!(!source_presented(&result));
    result["mediaPositionMilliseconds"] = json!(0);
    assert!(source_presented(&result));
    result["viewport"]["format"] = json!("epub");
    assert!(!source_presented(&result));
    result["pulse"]["applied"] = json!(true);
    assert!(source_presented(&result));
}
fn node_sources(db: &AexusDatabase, study: &str, node: &str) -> Result<Vec<Value>> {
    control(db, "app.open", json!({"studySetID":study}))?;
    let result = control(
        db,
        "mind.source-locations",
        json!({"studySetID":study,"nodeID":node}),
    )?;
    ensure!(
        result["studySetID"] == study && result["nodeID"] == node,
        "workspace returned another node"
    );
    result["sources"]
        .as_array()
        .cloned()
        .context("workspace did not return this node's source list")
}
fn change_view(
    db: &AexusDatabase,
    study: Option<String>,
    mode: Option<String>,
    ori: Option<String>,
    ratio: Option<f64>,
    offline: bool,
) -> Result<Value> {
    ensure!(
        mode.as_deref()
            .is_none_or(|m| study_layout::mode(m).is_some()),
        "unknown study view mode"
    );
    ensure!(
        ori.as_deref().is_none_or(study_layout::is_orientation),
        "unknown study split orientation"
    );
    ensure!(ratio.is_none_or(f64::is_finite), "ratio must be finite");
    let state = super::study_workspace::optional_live(db, offline, "app.ping", json!({}))?;
    let id = match study {
        Some(s) => study_set(db, &s, false)?.id,
        None => state
            .as_ref()
            .context("supply --studyset for an offline layout")?["activeStudySetID"]
            .as_str()
            .context("no active study")?
            .to_owned(),
    };
    if mode.as_deref().is_some_and(study_layout::is_review_mode) {
        ensure!(state.is_some(), "review mode requires a running workspace");
        return control(db, "app.open", json!({"reviewID":id}));
    }
    if state.as_ref().is_some_and(|v| v["activeStudySetID"] != id) {
        control(db, "app.open", json!({"studySetID":id}))?;
    }
    let report = study_layout::apply(
        db,
        study_layout::live_options(id, mode, ori, ratio),
        state.is_some(),
    )?;
    ensure!(
        state.is_none() || report["mutated"] == false || report["ipcSynced"] == true,
        "study layout saved, but the mounted workspace did not confirm applying it"
    );
    Ok(report)
}
pub(super) fn ui(db: &AexusDatabase, out: &Output, action: Action, offline: bool) -> Result<()> {
    let reply = match action {
        Action::Route {
            route,
            destination,
            page,
        } => match (route.as_deref(), destination.as_deref()) {
            (None | Some("status" | "ping"), None) if page.is_none() => {
                let reply = control(db, "app.status", json!({}))?;
                ensure!(
                    reply["activeRoute"].is_object(),
                    "renderer did not confirm its current route"
                );
                reply
            }
            (Some("reader-tabs" | "tabs"), None) if page.is_none() => {
                control(db, "app.reader-tabs", json!({}))?
            }
            (Some("library" | "home" | "close-studyset"), None) if page.is_none() => routed(
                db,
                "library",
                if route.as_deref() == Some("close-studyset") {
                    "studySets"
                } else {
                    "documents"
                },
                None,
            )?,
            (Some(route), Some(id)) => {
                ensure!(
                    page.is_none()
                        || matches!(
                            route,
                            "document-reader"
                                | "document"
                                | "doc"
                                | "reader"
                                | "open-doc"
                                | "open-document"
                        ),
                    "--page requires a document"
                );
                routed(db, route, id, page)?
            }
            _ => bail!("supply a route and its destination"),
        },
        Action::Library {
            section,
            section_flag,
        } => routed(
            db,
            "library",
            section.or(section_flag).as_deref().unwrap_or("documents"),
            None,
        )?,
        Action::CloseStudyset => routed(db, "library", "studySets", None)?,
        Action::OpenStudyset { id, explicit } => routed(
            db,
            "study-set",
            &id.or(explicit).context("supply a study ID")?,
            None,
        )?,
        Action::OpenDoc { target, page } => routed(db, "document", &target.id()?, page)?,
        Action::OpenReview { id, explicit } => routed(
            db,
            "review",
            &id.or(explicit).context("supply a deck ID")?,
            None,
        )?,
        Action::ReaderTabs => control(db, "app.reader-tabs", json!({}))?,
        Action::SelectReaderDoc(target) => control(
            db,
            "app.select-reader-doc",
            json!({"documentID":document(db,&target.id()?,false)?.id}),
        )?,
        Action::CloseReaderDoc(target) => control(
            db,
            "app.close-reader-doc",
            json!({"documentID":document(db,&target.id()?,false)?.id}),
        )?,
        Action::Reload => control(db, "app.reload", json!({}))?,
        Action::Search { query } => control(db, "app.search", json!({"query":query}))?,
        Action::SetTheme { theme, explicit } => {
            let preset =
                ThemePreset::from_str_loose(&theme.or(explicit).context("supply a theme")?)
                    .context("unknown theme")?;
            if let Some(reply) = super::study_workspace::optional_live(
                db,
                offline,
                "app.set-theme",
                json!({"theme":preset.as_str()}),
            )? {
                reply
            } else {
                let value = super::PreferenceCatalog::set(db, "theme", preset.as_str())?;
                json!({"ok":true,"activeTheme":value,"pid":0,"ipcSynced":false})
            }
        }
        Action::Goto(mut a) => {
            if let Some(target) = a.target {
                ensure!(
                    a.doc.is_none() && a.excerpt.is_none() && a.node.is_none(),
                    "specify a single positional or explicit destination"
                );
                let mut rows = db.list_excerpts(
                    a.studyset
                        .as_deref()
                        .map(|id| study_set(db, id, false))
                        .transpose()?
                        .as_ref()
                        .map(|s| s.id.as_str()),
                    None,
                )?;
                match super::select(
                    &target,
                    rows.iter().map(|e| (e.id.as_str(), e.text.as_str())),
                    "excerpt",
                ) {
                    Ok(i) => a.excerpt = Some(rows.swap_remove(i).id),
                    Err(e) if e.to_string().starts_with("excerpt not found:") => {
                        match super::graph_actions::source_node(db, a.studyset.as_deref(), &target)
                        {
                            Ok((study, node)) => {
                                a.node = Some(node);
                                a.studyset = Some(study);
                            }
                            Err(e) if e.to_string() == "study or node not found" => {
                                a.doc = Some(target)
                            }
                            Err(e) => return Err(e),
                        }
                    }
                    Err(e) => return Err(e),
                }
            }
            jump(
                db,
                a.doc.as_deref(),
                a.studyset.as_deref(),
                a.page,
                a.excerpt.as_deref(),
                a.node.as_deref(),
                a.rect.as_deref(),
                a.pulse,
            )?
        }
        Action::FocusNode {
            node,
            node_flag,
            studyset,
            pulse,
        } => {
            let token = node.or(node_flag).context("supply a node ID")?;
            let (study, node) = super::graph_actions::source_node(db, studyset.as_deref(), &token)?;
            let locations = node_sources(db, &study, &node)?;
            if locations.is_empty() {
                ensure!(!pulse, "node has no source to highlight");
                control(db, "mind.select", json!({"studySetID":study,"nodeID":node}))?
            } else {
                let result = control(
                    db,
                    "reader.focus",
                    json!({"studySetID":study,"nodeID":node}),
                )?;
                if pulse {
                    ensure!(
                        source_presented(&result),
                        "node source has no visible highlight"
                    );
                }
                result
            }
        }
        Action::Mode {
            mode,
            mode_flag,
            studyset,
        } => change_view(db, studyset, mode.or(mode_flag), None, None, offline)?,
        Action::Split {
            preset,
            mode,
            orientation,
            ratio,
            studyset,
        } => {
            let mut mode = mode.or(preset);
            let mut orientation = orientation;
            ensure!(
                mode.is_some() || orientation.is_some() || ratio.is_some(),
                "supply a view mode, orientation or ratio"
            );
            if mode.as_deref().is_some_and(study_layout::is_orientation) {
                let positional = mode.take();
                orientation = orientation.or(positional);
            }
            ensure!(
                !mode.as_deref().is_some_and(study_layout::is_review_mode),
                "review uses its independent route"
            );
            change_view(db, studyset, mode, orientation, ratio, offline)?
        }
        Action::ReaderBrowser { wait, action } => {
            return live::browser_alias(db, out, wait, action)
        }
        Action::ReaderResearch { text } => control(db, "reader.research", json!({"text":text}))?,
        Action::ReaderStatus => {
            let reply = control(db, "reader.status", json!({}))?;
            live::validate_reader_status(&reply)?;
            reply
        }
        Action::ReaderMode { value } => reader_value(db, "mode", value)?,
        Action::ReaderSidebar { value } => reader_value(db, "sidebar", value)?,
        Action::ReaderInspector { value } => reader_value(db, "inspector", value)?,
        Action::ReaderProgress { value } => reader_value(db, "progress", value)?,
        Action::ReaderImmersive { value } => reader_value(db, "immersive", value)?,
        Action::ReaderPage { value } => reader_value(db, "page", value)?,
        Action::ReaderSeek { value } => reader_value(db, "seek", value)?,
        Action::ReaderHistory { value } => reader_value(db, "history", value)?,
        Action::ReaderTool { value } => reader_value(db, "tool", value)?,
        Action::ReaderZoom { value } => reader_value(db, "zoom", value)?,
        Action::ReaderBrightness { value } => reader_value(db, "brightness", value)?,
        Action::ReaderAnnotations { value } => reader_value(db, "annotations", value)?,
        Action::ReaderLinkMode { value } => reader_value(db, "link-mode", value)?,
        Action::ReaderLibrary { value } => reader_value(db, "library", value)?,
        Action::ReaderTabsVisible { value } => reader_value(db, "tabs", value)?,
        Action::ReaderEpubFont { value } => reader_value(db, "epub-font", value)?,
        Action::ReaderEpubFontSize { value } => reader_value(db, "epub-font-size", value)?,
        Action::ReaderEpubLineSpacing { value } => reader_value(db, "epub-line-spacing", value)?,
        Action::ReaderEpubParagraphSpacing { value } => {
            reader_value(db, "epub-paragraph-spacing", value)?
        }
        Action::ReaderEpubMargin { value } => reader_value(db, "epub-margin", value)?,
        Action::ReaderEpubJustified { value } => reader_value(db, "epub-justified", value)?,
    };
    out.emit(&reply, || reply.to_string())
}
fn reader_value(db: &AexusDatabase, name: &str, value: Option<String>) -> Result<Value> {
    let value = match (name, value) {
        ("seek", Some(v)) => Some(live::ratio(&v, 0.0, 1.0)?.to_string()),
        (_, Some(v)) => Some(live::normalize_preference(name, v)?),
        (_, None) => None,
    };
    control(db, &format!("reader.{name}"), json!({"value":value}))
}
