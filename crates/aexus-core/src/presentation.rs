//! Request a production UI surface on the running desktop instance of this library.
//! The listener sleeps in accept(). A request only succeeds after its UI owner replies.
mod named;
mod workspace;
pub use workspace::SnapshotSize;

use crate::AexusDatabase;
use anyhow::{anyhow, ensure, Context, Result};
use chrono::Utc;
use rusqlite::{params, OptionalExtension};
use serde::{de::DeserializeOwned, Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::io::{Read, Write};
use std::net::{Ipv4Addr, SocketAddr, TcpListener, TcpStream};
use std::sync::{atomic::{AtomicBool, Ordering}, mpsc, Arc, Mutex};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};
use uuid::Uuid;

pub const SURFACES: &[&str] = &[
    "library-new-folder", "library-rename-folder", "library-move", "library-new-studyset",
    "library-document-info", "library-studyset-info", "library-sort", "library-filter",
    "appearance", "omni-search", "reader-pen-box", "study-navigator", "mindmap-style",
    "mindmap-filter", "card-editor", "review-settings", "review-statistics", "review-export",
];
const MAX_FRAME: usize = 1024 * 1024;
const FRAME_PREFIX: usize = std::mem::size_of::<u32>();
const FRAME_LIMIT_ERROR: &str = "live message exceeds the 1 MiB encoded frame limit; for workbooks use file exec or study exec";
pub const CONTROL_COMMANDS: &[&str] = &[
    "app.ping", "app.status", "app.viewport", "app.inspect", "app.list-controls", "app.click",
    "app.drag", "app.wheel", "app.key",
    "app.reader-tabs", "app.select-reader-doc", "app.close-reader-doc", "app.reload", "app.set-theme",
    "app.search", "app.library-select", "app.snapshot-prepare", "reader.jump", "reader.goto", "reader.focus",
    "app.cursor", "app.open", "reader.viewport", "reader.status", "mind.source-locations", "reader.page", "reader.seek", "reader.scroll",
    "reader.zoom", "reader.mode", "reader.tool", "reader.history", "reader.tabs-reorder", "reader.tab-reorder",
    "reader.epub-font-size", "reader.epub-line-height", "reader.epub-column", "reader.epub-theme",
    "reader.epub-font", "reader.epub-layout", "reader.epub-style", "reader.epub-chapter", "reader.epub-toc",
    "reader.highlight", "reader.excerpt-create", "reader.excerpt-recolor", "reader.excerpt-delete",
    "mind.exec-snapshot", "mind.exec-apply", "mind.exec-apply-file", "mind.snapshot-file",
    "study.reload-layout", "study.reload-workspace",
    "mind.child", "mind.sibling", "mind.parent", "mind.rename", "mind.delete", "mind.sheet", "mind.sheet-add",
    "mind.callout", "mind.relationship", "mind.boundary", "mind.summary", "mind.skeleton", "mind.map-skeleton",
    "mind.branch-skeleton", "mind.theme", "mind.merge-sources", "mind.child-map", "mind.minimap", "mind.details",
    "mind.home", "mind.resume-document", "mind.close-document", "mind.next-document", "mind.previous-document",
    "mind.open", "mind.save", "mind.new", "mind.showcase", "mind.template", "mind.template-sheet",
    "mind.gesture", "mind.snapshot-scene", "mind.bench-render", "mind.bench-layout",
    "mind.inspector", "mind.find", "mind.query", "mind.marker", "mind.insert", "mind.close-insert",
    "mind.templates", "mind.close-templates", "mind.close-mode", "mind.notes", "mind.media", "mind.equation",
    "mind.links", "mind.task", "mind.outline", "mind.tasks", "mind.code", "mind.zen", "mind.pitch",
    "mind.status", "mind.zoom", "mind.fit", "mind.center", "mind.select", "mind.focus", "mind.clear",
    "mind.collapse", "mind.expand", "mind.mode", "mind.undo", "mind.redo", "mind.undo-status",
    "app.screenshot", "app.controls", "app.scroll", "app.highlight", "app.recolor", "app.delete-highlight",
    "app.undo", "app.redo", "app.undo-status", "app.verify-linkage",
    "reader.epub-line-spacing", "reader.epub-paragraph-spacing", "reader.epub-margin", "reader.epub-justified",
    "reader.progress", "reader.immersive", "reader.annotations", "reader.brightness", "reader.sidebar",
    "reader.inspector", "reader.library", "reader.tabs", "reader.link-mode", "reader.crop", "reader.research",
    "reader.browser", "undo-status", "undo", "redo", "verify-linkage",
    "tab-reorder", "tabs-reorder", "tabs", "study-auto-add", "link-mode", "research",
    "highlight", "excerpt-create", "excerpt-recolor", "excerpt-delete", "inspect-window", "viewport",
];

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PresentationRequest {
    pub id: String,
    pub surface: String,
    pub is_presented: bool,
    #[serde(rename = "studySetID", default, skip_serializing_if = "Option::is_none")]
    pub study_set_id: Option<String>,
    #[serde(rename = "documentID", default, skip_serializing_if = "Option::is_none")]
    pub document_id: Option<String>,
    #[serde(rename = "nodeID", default, skip_serializing_if = "Option::is_none")]
    pub node_id: Option<String>,
    #[serde(rename = "folderID", default, skip_serializing_if = "Option::is_none")]
    pub folder_id: Option<String>,
}

impl PresentationRequest {
    pub fn new(surface: &str, is_presented: bool) -> Result<Self> {
        let request = Self { id: Uuid::new_v4().to_string(), surface: surface.to_owned(), is_presented,
            study_set_id: None, document_id: None, node_id: None, folder_id: None };
        request.validate()?;
        Ok(request)
    }

    fn validate(&self) -> Result<()> {
        ensure!(SURFACES.contains(&self.surface.as_str()), "unknown presentation surface: {}", self.surface);
        for id in std::iter::once(Some(&self.id))
            .chain([self.study_set_id.as_ref(), self.document_id.as_ref(), self.node_id.as_ref(), self.folder_id.as_ref()])
            .flatten() {
            ensure!(!id.trim().is_empty() && id.len() <= 256 && !id.chars().any(char::is_control), "invalid presentation identifier");
        }
        Ok(())
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PresentationAck {
    pub id: String,
    pub surface: String,
    pub is_presented: bool,
    pub status: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ControlRequest {
    pub id: String,
    pub command: String,
    pub args: serde_json::Value,
}

impl ControlRequest {
    fn validate(&self) -> Result<()> {
        Uuid::parse_str(&self.id).context("invalid live command request id")?;
        ensure!(CONTROL_COMMANDS.contains(&self.command.as_str()), "unknown live command: {}", self.command);
        let fields = self.args.as_object().context("control arguments must be a JSON object")?;
        match self.command.as_str() {
            "mind.gesture" => {
                ensure!(fields.len() == 1, "mind.gesture requires only argvJSON");
                let raw = fields.get("argvJSON").and_then(serde_json::Value::as_str).context("expected gesture argvJSON string")?;
                ensure!(raw.len() <= 16 * 1024, "gesture arguments too large");
                let args: Vec<String> = serde_json::from_str(raw).context("gesture must be an array of strings")?;
                ensure!((1..=32).contains(&args.len()) && args.iter().all(|s| s.len() <= 8192 && !s.contains('\0')), "invalid gesture arguments");
                ensure!(matches!(args[0].as_str(), "key" | "type" | "click" | "drag" | "click-point" | "click-relative" | "drag-point"), "unknown canvas gesture");
                return Ok(());
            }
            "mind.minimap" | "mind.details" => {
                ensure!(fields.is_empty(), "this canvas control takes no arguments");
                return Ok(());
            }
            "study.reload-layout" | "study.reload-workspace" => {
                ensure!(fields.len() == 1, "{} requires only studySetID", self.command);
                let id = fields.get("studySetID").and_then(serde_json::Value::as_str).context("studySetID must be a string")?;
                ensure!(!id.trim().is_empty() && id.len() <= 256 && !id.chars().any(char::is_control), "invalid studySetID");
                return Ok(());
            }
            "mind.exec-snapshot" => {
                ensure!(fields.is_empty() || (fields.len()==1 && fields.get("leaseOnly").is_some_and(serde_json::Value::is_boolean)),
                    "mind.exec-snapshot accepts only an optional boolean leaseOnly");
                return Ok(());
            }
            "mind.exec-apply" => {
                ensure!(fields.len()==2, "mind.exec-apply requires token and workbookJSON");
                let token = fields.get("token").and_then(serde_json::Value::as_str).context("missing workbook token")?;
                ensure!(!token.trim().is_empty() && token.len()<=256 && !token.chars().any(char::is_control), "invalid workbook token");
                let workbook = fields.get("workbookJSON").and_then(serde_json::Value::as_str).context("workbookJSON must be a JSON string")?;
                ensure!(workbook.len()<=MAX_FRAME, "{FRAME_LIMIT_ERROR}");
                ensure!(serde_json::from_str::<serde_json::Value>(workbook).context("invalid workbook JSON")?.is_object(), "workbookJSON must encode a workbook object");
                return Ok(());
            }
            _ => {}
        }
        ensure!(fields.len() <= 64, "too many live command arguments");
        let encoded_size = serde_json::to_vec(fields)?.len();
        if self.command == "mind.snapshot-scene" {
            ensure!(encoded_size <= SNAPSHOT_FRAME - FRAME_PREFIX, "snapshot arguments exceed the 16 MiB encoded limit");
        } else {
            ensure!(encoded_size <= 16 * 1024, "live command arguments too large");
        }
        for (key, value) in fields {
            ensure!(!key.is_empty() && key.len() <= 64 && key.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_'),
                "invalid live argument name");
            ensure!(value.is_string() || value.is_number() || value.is_boolean() || value.is_null(), "invalid value for {key}");
        }
        if self.command == "reader.browser" { self.validate_browser()?; }
        workspace::validate(&self.command, &self.args, fields)
    }

    fn validate_browser(&self) -> Result<()> {
        let fields = self.args.as_object().context("browser arguments must be an object")?;
        ensure!(fields.keys().all(|key| matches!(key.as_str(), "action" | "query" | "value" | "out" | "outputPath" | "wait" | "documentID" | "studySetID")),
            "unknown research browser argument");
        let action = self.args["action"].as_str().context("research browser action is required")?;
        ensure!(matches!(action,"search" | "back" | "forward" | "reload" | "stop" | "status" | "print" | "save-pdf"),"unsupported research browser action");
        if let Some(wait) = fields.get("wait") {
            let seconds = wait.as_f64().or_else(|| wait.as_str()?.parse().ok()).context("invalid browser wait")?;
            ensure!((0.0..=10.0).contains(&seconds),"invalid browser wait");
        }
        let query = fields.get("query").or_else(|| fields.get("value"));
        if action == "search" {
            let query = query.and_then(|v|v.as_str()).map(str::trim).filter(|s|!s.is_empty()).context("research search requires a query")?;
            let lowered = query.to_ascii_lowercase();
            let local = std::path::Path::new(query).is_absolute() || query.starts_with("~/") || query.starts_with("\\\\")
                || (query.as_bytes().get(1) == Some(&b':') && query.as_bytes().get(2).is_some_and(|b| matches!(*b,b'\\' | b'/')));
            ensure!(!local && !["file:","javascript:","data:","tauri:","asset:","about:","blob:"].iter().any(|s| lowered.starts_with(*s)),
                "research search requires a public HTTP(S) address or a search term");
        } else { ensure!(query.is_none(),"only research search accepts a query"); }
        let output = fields.get("outputPath").or_else(||fields.get("out"));
        if action == "save-pdf" {
            let path = std::path::Path::new(output.and_then(|v|v.as_str()).context("save-pdf needs an output path")?);
            ensure!(path.is_absolute() && path.extension().is_some_and(|e|e.eq_ignore_ascii_case("pdf")),"save-pdf requires an absolute PDF file");
        } else { ensure!(output.is_none(),"only save-pdf accepts an output path"); }
        Ok(())
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(untagged)]
pub enum DesktopRequest {
    Presentation(PresentationRequest),
    Control(ControlRequest),
}

/// Real document lifecycle soaks may span many native frame commits and renderer collections.
pub fn control_timeout(command: &str, args: &serde_json::Value) -> Duration {
    if command != "mind.snapshot-scene" { return Duration::from_secs(30); }
    let cycles = args.get("documentActionsJSON").and_then(serde_json::Value::as_str)
        .filter(|s| s.len() <= 2 * 1024 * 1024)
        .and_then(|s|serde_json::from_str::<serde_json::Value>(s).ok()).and_then(|doc|{
            let rows=doc.as_array().or_else(||doc["steps"].as_array()).or_else(||doc["actions"].as_array())?;
            Some(rows.iter().filter(|s|s["action"]=="lifecycle-soak").filter_map(|s|s["cycles"].as_u64())
                .filter(|n|(1..=1000).contains(n)).sum::<u64>())
        }).unwrap_or(0);
    // A single browser timer accepts a signed 32-bit millisecond delay.
    Duration::from_secs((30+12*cycles).min(2_147_000))
}

impl DesktopRequest {
    fn max_timeout(&self) -> Duration {
        match self { Self::Control(r)=>control_timeout(&r.command,&r.args), Self::Presentation(_)=>Duration::from_secs(30) }
    }
    fn id(&self) -> &str {
        match self { Self::Presentation(r) => &r.id, Self::Control(r) => &r.id }
    }
    fn is_snapshot(&self) -> bool {
        matches!(self, Self::Control(r) if r.command=="mind.snapshot-scene")
    }
    fn validate(&self) -> Result<()> {
        match self { Self::Presentation(r) => r.validate(), Self::Control(r) => r.validate() }
    }
}

#[derive(Serialize, Deserialize)]
struct Envelope {
    request: DesktopRequest,
    token: String,
    deadline_ms: i64,
}
#[derive(Serialize, Deserialize)]
enum Reply {
    Applied(PresentationAck),
    Controlled { id: String, command: String, result: serde_json::Value },
    Error(String),
}

// Ordinary workbook messages retain the original one-MiB wire format. Large
// snapshot scripts authenticate the live generation before allocating their payload.
const SNAPSHOT_FRAME: usize = 16 * 1024 * 1024;
const SNAPSHOT_MARKER: u32 = u32::MAX;

fn frame_bytes<T: Serialize>(value: &T, snapshot_token: Option<&str>) -> Result<Vec<u8>> {
    struct BoundedFrame { bytes: Vec<u8>, limit: usize }
    impl Write for BoundedFrame {
        fn write(&mut self, part: &[u8]) -> std::io::Result<usize> {
            if part.len() > self.limit - self.bytes.len() {
                let error = if self.limit == MAX_FRAME { FRAME_LIMIT_ERROR } else { "snapshot exceeds the 16 MiB encoded limit" };
                return Err(std::io::Error::other(error));
            }
            self.bytes.extend_from_slice(part);
            Ok(part.len())
        }
        fn flush(&mut self) -> std::io::Result<()> { Ok(()) }
    }
    let mut writer=BoundedFrame { bytes:vec![0;FRAME_PREFIX], limit:if snapshot_token.is_some(){SNAPSHOT_FRAME}else{MAX_FRAME} };
    serde_json::to_writer(&mut writer,value)?;
    let mut bytes=writer.bytes;
    let size=(bytes.len()-FRAME_PREFIX) as u32;
    if bytes.len()<=MAX_FRAME {
        bytes[..FRAME_PREFIX].copy_from_slice(&size.to_be_bytes());
    } else {
        let token=Uuid::parse_str(snapshot_token.context("missing snapshot session")?)?;
        let mut header=Vec::with_capacity(24);
        header.extend_from_slice(&SNAPSHOT_MARKER.to_be_bytes());
        header.extend_from_slice(token.as_bytes());
        header.extend_from_slice(&size.to_be_bytes());
        bytes.splice(..FRAME_PREFIX,header);
    }
    Ok(bytes)
}

fn frame_read<T: DeserializeOwned>(stream: &mut TcpStream,snapshot_token:Option<&str>) -> Result<(T,bool)> {
    let mut prefix=[0;4];
    let deadline=Instant::now()+stream.read_timeout()?.unwrap_or(Duration::from_secs(1));
    read_until(stream,&mut prefix,deadline)?;
    let large=u32::from_be_bytes(prefix)==SNAPSHOT_MARKER;
    let limit=if large {
        let token=Uuid::parse_str(snapshot_token.context("unexpected extended frame")?)?;
        let mut supplied=[0;16];
        read_until(stream,&mut supplied,deadline)?;
        ensure!(&supplied==token.as_bytes(),"no_live_host: stale snapshot session");
        read_until(stream,&mut prefix,deadline)?;
        SNAPSHOT_FRAME
    }else{MAX_FRAME};
    let size=u32::from_be_bytes(prefix) as usize;
    ensure!(size>0,"empty presentation frame");
    if large { ensure!(size<=limit-FRAME_PREFIX,"snapshot exceeds the 16 MiB encoded limit"); }
    else {ensure!(size<=limit-FRAME_PREFIX,"{FRAME_LIMIT_ERROR}");}
    let mut data=vec![0;size];
    read_until(stream,&mut data,deadline)?;
    Ok((serde_json::from_slice(&data)?,large))
}

fn read_until(stream: &mut TcpStream, mut output: &mut [u8], deadline: Instant) -> std::io::Result<()> {
    use std::io::{Error, ErrorKind};
    while !output.is_empty() {
        let remaining = deadline.saturating_duration_since(Instant::now());
        if remaining.is_zero() { return Err(Error::from(ErrorKind::TimedOut)); }
        stream.set_read_timeout(Some(remaining))?;
        match stream.read(output) {
            Ok(0) => return Err(Error::from(ErrorKind::UnexpectedEof)),
            Ok(n) => output = &mut output[n..],
            Err(err) if err.kind() == ErrorKind::Interrupted => continue,
            Err(err) => return Err(err),
        }
    }
    Ok(())
}

fn identity(db: &AexusDatabase) -> Result<String> {
    let path = db.db_path.canonicalize().context("no_live_host: no persistent library path")?;
    Ok(hex::encode(Sha256::digest(path.as_os_str().as_encoded_bytes())))
}

/// Stable WebView storage identity for this canonical library and selected endpoint.
pub fn browser_profile_id(db: &AexusDatabase, endpoint: Option<&str>) -> Result<[u8; 16]> {
    let path = db.db_path.canonicalize()?;
    let bytes = path.as_os_str().as_encoded_bytes();
    let mut digest = Sha256::new();
    digest.update(b"aexus.webview.profile.v1");
    digest.update((bytes.len() as u64).to_be_bytes());
    digest.update(bytes);
    match endpoint {
        Some(name) => {
            digest.update([1]);
            digest.update((name.len() as u64).to_be_bytes());
            digest.update(name.as_bytes());
        }
        None => digest.update([0]),
    }
    let mut id = [0; 16];
    id.copy_from_slice(&digest.finalize()[..16]);
    Ok(id)
}

enum Target<'a> {
    Library(&'a AexusDatabase),
    Named(&'a str),
    Pinned(&'a NamedEndpoint),
}

/// A selection pinned to one running desktop. Multi-step commands can resolve
/// objects in its library and act on that exact generation even if the name is reused.
pub struct NamedEndpoint {
    name: String,
    port: u16,
    token: String,
    path: std::path::PathBuf,
}

impl NamedEndpoint {
    pub fn resolve(name: &str) -> Result<Self> {
        let record = named::resolve(name)?;
        Ok(Self {
            name: name.to_owned(), port: record.port, token: record.token.clone(),
            path: record.library_path(),
        })
    }

    pub fn database_path(&self) -> &std::path::Path { &self.path }

    pub fn request_control(&self, command: &str, args: serde_json::Value, timeout: Duration) -> Result<serde_json::Value> {
        control_on(Target::Pinned(self), command, args, timeout)
    }

    pub fn request_presentation(&self, request: &PresentationRequest, timeout: Duration) -> Result<PresentationAck> {
        present_on(Target::Pinned(self), request, timeout)
    }
}

/// Locate the library of the live, explicitly selected host without opening a default library.
pub fn database_path_for_endpoint(endpoint: &str) -> Result<std::path::PathBuf> {
    Ok(named::resolve(endpoint)?.library_path())
}

/// A database backup opened at a new path cannot route requests to the original
/// instance. A stale registration after a crash fails connection or generation checks.
pub fn request_presentation(
    db: &AexusDatabase, request: &PresentationRequest, timeout: Duration,
) -> Result<PresentationAck> {
    present_on(Target::Library(db), request, timeout)
}

pub fn request_presentation_at(
    endpoint: &str, request: &PresentationRequest, timeout: Duration,
) -> Result<PresentationAck> {
    present_on(Target::Named(endpoint), request, timeout)
}

fn present_on(target: Target<'_>, request: &PresentationRequest, timeout: Duration) -> Result<PresentationAck> {
    match exchange(target, &DesktopRequest::Presentation(request.clone()), timeout)? {
        Reply::Applied(ack) if ack.id == request.id && ack.surface == request.surface && ack.is_presented == request.is_presented => Ok(ack),
        _ => Err(anyhow!("mismatched presentation acknowledgement")),
    }
}

/// Synchronously return the result supplied by the mounted control in this library's main window.
pub fn request_control(db: &AexusDatabase, command: &str, args: serde_json::Value, timeout: Duration) -> Result<serde_json::Value> {
    control_on(Target::Library(db), command, args, timeout)
}

pub fn request_control_at(endpoint: &str, command: &str, args: serde_json::Value, timeout: Duration) -> Result<serde_json::Value> {
    control_on(Target::Named(endpoint), command, args, timeout)
}

fn control_on(target: Target<'_>, command: &str, args: serde_json::Value, timeout: Duration) -> Result<serde_json::Value> {
    let request = ControlRequest { id: Uuid::new_v4().to_string(), command: command.into(), args };
    let id = request.id.clone();
    let reply = exchange(target, &DesktopRequest::Control(request), timeout);
    let reply = if matches!(command,"mind.exec-apply" | "mind.exec-snapshot") {
        reply.map_err(|error| {
            let message=format!("{error:#}");
            if message.contains("file exec") { anyhow!(message) }
            else { anyhow!("{message}; for an unmounted workbook use file exec or study exec") }
        })?
    } else { reply? };
    match reply {
        Reply::Controlled { id: ack, command: name, result } if ack == id && name == command => Ok(result),
        _ => Err(anyhow!("mismatched live control acknowledgement")),
    }
}

fn library_endpoint(db: &AexusDatabase) -> Result<(u16, String)> {
    let key = identity(db)?;
    db.with_conn(|conn| {
        let installed: bool = conn.query_row("SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type='table' AND name='presentation_hosts')",
            [], |r| r.get(0))?;
        if installed {
            let endpoint = conn.query_row("SELECT port,token FROM presentation_hosts WHERE library_key=?",
                [&key], |row| Ok((row.get::<_, u16>(0)?, row.get::<_, String>(1)?))).optional()?;
            if let Some(endpoint) = endpoint { return Ok(endpoint); }
        }
        Err(anyhow!("no_live_host: this library has no active desktop window"))
    })
}

fn exchange(target: Target<'_>, request: &DesktopRequest, timeout: Duration) -> Result<Reply> {
    request.validate()?;
    ensure!(!timeout.is_zero() && timeout <= request.max_timeout(), "presentation timeout is outside the command budget");
    let (port, token) = match target {
        Target::Library(db) => library_endpoint(db)?,
        Target::Named(name) => {
            let record = named::resolve(name)?;
            (record.port, record.token)
        }
        Target::Pinned(endpoint) => {
            let current = named::resolve(&endpoint.name)?;
            ensure!(current.port == endpoint.port && current.token == endpoint.token,
                "no_live_host: selected named desktop generation has changed");
            (endpoint.port, endpoint.token.clone())
        }
    };
    let address = SocketAddr::from((Ipv4Addr::LOCALHOST, port));
    let deadline_ms = Utc::now().timestamp_millis() + timeout.as_millis() as i64;
    let mut stream = TcpStream::connect_timeout(&address, timeout.min(Duration::from_secs(2)))
        .context("no_live_host: desktop endpoint is unavailable")?;
    stream.set_write_timeout(Some(timeout))?;
    stream.set_read_timeout(Some(timeout + Duration::from_millis(200)))?;
    let snapshot_token=request.is_snapshot().then_some(token.as_str());
    let frame=frame_bytes(&Envelope { request: request.clone(), token:token.clone(), deadline_ms },snapshot_token)?;
    stream.write_all(&frame)?;
    match frame_read::<Reply>(&mut stream,snapshot_token) {
        Ok((Reply::Error(message),_)) => Err(anyhow!(message)),
        Ok((ack,_)) => Ok(ack),
        Err(e) if e.downcast_ref::<std::io::Error>().is_some_and(|io|
            matches!(io.kind(), std::io::ErrorKind::TimedOut | std::io::ErrorKind::WouldBlock)) =>
            Err(anyhow!("presentation_timeout: no acknowledgement from the requested surface")),
        Err(e) => Err(e.context("no_live_host: desktop connection ended")),
    }
}

type OwnerReply = std::result::Result<serde_json::Value, String>;
struct Pending {
    id: String,
    snapshot_deadline: Option<i64>,
    mind_snapshot: Option<(i64,SnapshotSize)>,
    control: bool,
    reply: mpsc::Sender<OwnerReply>,
}
struct Shared {
    stopped: AtomicBool,
    pending: Mutex<Option<Pending>>,
}

enum Registration {
    Library(String),
    Named(Mutex<Option<named::Lease>>),
}

/// The Tauri host owns this guard until the primary window closes.
pub struct PresentationHost {
    shared: Arc<Shared>,
    db: Arc<AexusDatabase>,
    registration: Registration,
    token: String,
    address: SocketAddr,
    worker: Mutex<Option<JoinHandle<()>>>,
}

impl PresentationHost {
    pub fn start(
        db: Arc<AexusDatabase>, emit: impl Fn(&PresentationRequest) -> Result<()> + Send + 'static,
    ) -> Result<Self> {
        Self::start_desktop(db, move |request| match request {
            DesktopRequest::Presentation(r) => emit(r),
            DesktopRequest::Control(_) => Err(anyhow!("control is unavailable in this host")),
        })
    }

    pub fn start_desktop(
        db: Arc<AexusDatabase>, emit: impl Fn(&DesktopRequest) -> Result<()> + Send + 'static,
    ) -> Result<Self> {
        Self::start_with_native_controls(db, move |r| { emit(r)?; Ok(None) })
    }

    /// The worker may complete an OS-owned operation directly. UI operations await a WebView acknowledgement.
    pub fn start_with_native_controls(
        db: Arc<AexusDatabase>, emit: impl Fn(&DesktopRequest) -> Result<Option<serde_json::Value>> + Send + 'static,
    ) -> Result<Self> {
        Self::start_with_named_native_controls(db, None, emit)
    }

    /// Explicit named hosts never claim the library's default registration.
    pub fn start_with_named_native_controls(
        db: Arc<AexusDatabase>, endpoint: Option<&str>,
        emit: impl Fn(&DesktopRequest) -> Result<Option<serde_json::Value>> + Send + 'static,
    ) -> Result<Self> {
        let token = Uuid::new_v4().to_string();
        let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0))?;
        let address = listener.local_addr()?;
        let registration = match endpoint {
            Some(name) => Registration::Named(Mutex::new(Some(named::Lease::publish(name, &db.db_path, address.port(), &token)?))),
            None => Registration::Library(identity(&db)?),
        };
        let shared = Arc::new(Shared { stopped: AtomicBool::new(false), pending: Mutex::new(None) });
        let handler_state = Arc::clone(&shared);
        let generation = token.clone();
        let worker = thread::Builder::new().name("aexus-presentation".into()).spawn(move || {
            while !handler_state.stopped.load(Ordering::Acquire) {
                let Ok((mut client, _)) = listener.accept() else { break };
                if handler_state.stopped.load(Ordering::Acquire) { break; }
                if client.set_read_timeout(Some(Duration::from_secs(1))).is_err()
                    || client.set_write_timeout(Some(Duration::from_secs(1))).is_err() { continue; }
                let response = match handle_client(&mut client, &generation, &handler_state, &emit) {
                    Ok(ack) => ack,
                    Err(error) => Reply::Error(error.to_string()),
                };
                let snapshot_token=matches!(&response, Reply::Controlled{command,..} if command=="mind.snapshot-scene").then_some(generation.as_str());
                let bytes=frame_bytes(&response,snapshot_token).or_else(|error| frame_bytes(&Reply::Error(error.to_string()),None));
                if let Ok(bytes)=bytes { let _=client.write_all(&bytes); }
            }
        })?;
        let host = Self { shared, db, registration, token, address, worker: Mutex::new(Some(worker)) };
        if let Registration::Library(key) = &host.registration {
            host.db.with_transaction(|conn| {
                conn.execute_batch("CREATE TABLE IF NOT EXISTS presentation_hosts (
                    library_key TEXT PRIMARY KEY, port INTEGER NOT NULL, token TEXT NOT NULL)")?;
                conn.execute("INSERT INTO presentation_hosts(library_key,port,token) VALUES(?,?,?)
                    ON CONFLICT(library_key) DO UPDATE SET port=excluded.port, token=excluded.token",
                    params![key, host.address.port(), host.token])?;
                Ok(())
            })?;
        }
        Ok(host)
    }

    /// A review snapshot may touch its queue only while its actual native owner is still waiting.
    pub fn with_active_reader_snapshot<T>(&self,id:&str,apply:impl FnOnce(i64)->Result<T>)->Result<T>{
        let pending=self.shared.pending.lock().map_err(|_|anyhow!("snapshot state unavailable"))?;
        let deadline=pending.as_ref().filter(|p|p.id==id).and_then(|p|p.snapshot_deadline)
            .context("no matching active reader snapshot")?;
        ensure!(!self.shared.stopped.load(Ordering::Acquire) && Utc::now().timestamp_millis()<deadline,"reader snapshot expired");
        apply(deadline)
    }

    pub fn with_active_mind_snapshot<T>(&self,expected:Option<&str>,apply:impl FnOnce(&str,SnapshotSize)->Result<T>)->Result<T>{
        let pending=self.shared.pending.lock().map_err(|_|anyhow!("snapshot state unavailable"))?;
        let owner=pending.as_ref().filter(|p|expected.is_none_or(|s|s==p.id)).context("no matching standalone snapshot")?;
        let (deadline,size)=owner.mind_snapshot.context("standalone snapshot is inactive")?;
        ensure!(!self.shared.stopped.load(Ordering::Acquire) && Utc::now().timestamp_millis()<deadline,"standalone snapshot expired");
        apply(&owner.id,size)
    }

    /// Late or duplicated owner notifications do not acknowledge a subsequent call.
    pub fn acknowledge(&self, id: &str, applied: bool, error: Option<String>) -> bool {
        self.finish(id, false, applied, serde_json::Value::Null, error)
    }

    pub fn acknowledge_control(&self, id: &str, applied: bool, result: Option<serde_json::Value>, error: Option<String>) -> bool {
        let result = result.unwrap_or(serde_json::Value::Null);
        if applied && result.is_null() {
            return self.finish(id, true, false, result, Some("no result supplied by the control".into()));
        }
        // The worker checks the complete encoded reply, including the request id and command.
        // An oversized response returns a small explicit error to the waiting CLI.
        self.finish(id, true, applied, result, error)
    }

    fn finish(&self, id: &str, control: bool, applied: bool, result: serde_json::Value, error: Option<String>) -> bool {
        let Ok(mut pending) = self.shared.pending.lock() else { return false };
        if pending.as_ref().is_none_or(|p| p.id != id || p.control != control) { return false; }
        let reply = if applied { Ok(result) } else {
            Err(error.filter(|s| !s.trim().is_empty()).unwrap_or_else(|| "control or surface rejected request".into()).chars().take(2048).collect())
        };
        pending.take().is_some_and(|p| p.reply.send(reply).is_ok())
    }

    /// May be called on the native event thread. In-flight WebView getters can
    /// need that same thread, so joining belongs to a separate caller.
    pub fn begin_shutdown(&self) {
        if self.shared.stopped.swap(true, Ordering::AcqRel) { return; }
        if let Ok(mut pending) = self.shared.pending.lock() { pending.take(); }
        match &self.registration {
            Registration::Library(key) => {
                let _ = self.db.with_conn(|conn| {
                    conn.execute("DELETE FROM presentation_hosts WHERE library_key=? AND token=?", params![key, self.token])?;
                    Ok(())
                });
            }
            Registration::Named(lease) => {
                let _ = lease.lock().unwrap_or_else(|e| e.into_inner()).take();
            }
        }
        // Wake accept; the worker also observes the closed pending channel.
        let _ = TcpStream::connect_timeout(&self.address, Duration::from_millis(100));
    }

    pub fn stop(&self) {
        self.begin_shutdown();
        let handle = self.worker.lock().unwrap_or_else(|e| e.into_inner()).take();
        if let Some(handle) = handle { let _ = handle.join(); }
    }
}

impl Drop for PresentationHost {
    fn drop(&mut self) { self.begin_shutdown(); }
}

fn handle_client(
    client: &mut TcpStream, token: &str, shared: &Shared, emit: &impl Fn(&DesktopRequest) -> Result<Option<serde_json::Value>>,
) -> Result<Reply> {
    let (envelope,large): (Envelope,bool) = frame_read(client,Some(token))?;
    ensure!(envelope.token == token, "no_live_host: stale desktop session");
    ensure!(!large || envelope.request.is_snapshot(),"{FRAME_LIMIT_ERROR}");
    envelope.request.validate()?;
    let request = envelope.request;
    let current = Utc::now().timestamp_millis();
    let remaining = envelope.deadline_ms.saturating_sub(current);
    ensure!((1..=request.max_timeout().as_millis() as i64).contains(&remaining), "presentation_timeout: request expired");
    let (send, receive) = mpsc::channel();
    {
        let mut pending = shared.pending.lock().map_err(|_| anyhow!("presentation state unavailable"))?;
        ensure!(!shared.stopped.load(Ordering::Acquire), "no_live_host: window closed");
        let snapshot_deadline=matches!(&request, DesktopRequest::Control(r) if r.command=="app.snapshot-prepare").then_some(envelope.deadline_ms);
        let mind_snapshot=match &request {
            DesktopRequest::Control(r) if r.command=="mind.snapshot-scene" => Some((envelope.deadline_ms,SnapshotSize::from_args(&r.args)?)),
            _=>None,
        };
        *pending = Some(Pending { id: request.id().to_owned(), snapshot_deadline, mind_snapshot, control: matches!(&request,DesktopRequest::Control(_)), reply: send });
    }
    let deadline = Instant::now() + Duration::from_millis(remaining as u64);
    let outcome = emit(&request).and_then(|native_result| {
        let left = deadline.saturating_duration_since(Instant::now());
        ensure!(!left.is_zero(), "presentation_timeout: request expired");
        if let Some(result) = native_result {
            ensure!(matches!(&request, DesktopRequest::Control(_)), "invalid native presentation result");
            return Ok(result);
        }
        match receive.recv_timeout(left) {
            Ok(Ok(result)) => Ok(result),
            Ok(Err(reason)) => Err(anyhow!("presentation_rejected: {reason}")),
            Err(mpsc::RecvTimeoutError::Timeout) => Err(anyhow!("presentation_timeout: surface did not acknowledge delivery")),
            Err(mpsc::RecvTimeoutError::Disconnected) => Err(anyhow!("no_live_host: window closed")),
        }
    });
    if let Ok(mut pending) = shared.pending.lock() { pending.take(); }
    let result = outcome?;
    Ok(match request {
        DesktopRequest::Presentation(r) => Reply::Applied(PresentationAck { id: r.id, surface: r.surface, is_presented: r.is_presented, status: "applied".into() }),
        DesktopRequest::Control(r) => Reply::Controlled { id: r.id, command: r.command, result },
    })
}
