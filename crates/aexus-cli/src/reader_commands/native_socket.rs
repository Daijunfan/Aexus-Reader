//! Select the desktop instance for Reader live commands. The selector is an
//! opaque v4 host name on both platforms. Offline commands never open it.
use aexus_core::{
    presentation::{self, NamedEndpoint, PresentationAck, PresentationRequest},
    AexusDatabase,
};
use anyhow::{anyhow, ensure, Context, Result};
use serde_json::Value;
use std::{path::PathBuf, sync::OnceLock, time::Duration};

static SELECTED: OnceLock<Option<PathBuf>> = OnceLock::new();
static PINNED: OnceLock<std::result::Result<NamedEndpoint, String>> = OnceLock::new();

pub(super) fn configure(explicit: Option<PathBuf>) -> Result<()> {
    let selected = explicit.or_else(|| {
        std::env::var_os("AEXUS_READER_SOCK")
            .filter(|name| !name.is_empty())
            .map(PathBuf::from)
    });
    SELECTED
        .set(selected)
        .map_err(|_| anyhow!("reader host selection was initialized twice"))
}

pub(super) fn is_explicit() -> bool {
    SELECTED.get().is_some_and(Option::is_some)
}

fn endpoint() -> Result<Option<&'static NamedEndpoint>> {
    SELECTED
        .get()
        .and_then(Option::as_deref)
        .map(|path| {
            let name = path.to_str().context("the reader host name must be UTF-8")?;
            ensure!(!name.trim().is_empty(), "empty reader host name");
            PINNED.get_or_init(|| {
                NamedEndpoint::resolve(name).map_err(|e| format!("selected reader host {name:?}: {e:#}"))
            }).as_ref().map_err(|message| anyhow!("{message}"))
        })
        .transpose()
}

pub(super) fn database_path() -> Result<PathBuf> {
    let host = endpoint()?.context("no explicit reader endpoint")?;
    Ok(host.database_path().to_path_buf())
}

pub(super) fn request_control(
    db: &AexusDatabase,
    command: &str,
    args: Value,
    timeout: Duration,
) -> Result<Value> {
    match endpoint()? {
        Some(host) => host.request_control(command, args, timeout).context("selected reader host"),
        None => presentation::request_control(db, command, args, timeout),
    }
}

pub(super) fn request_presentation(
    db: &AexusDatabase,
    request: &PresentationRequest,
    timeout: Duration,
) -> Result<PresentationAck> {
    match endpoint()? {
        Some(host) => host.request_presentation(request, timeout).context("selected reader host"),
        None => presentation::request_presentation(db, request, timeout),
    }
}
