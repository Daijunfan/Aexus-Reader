use aexus_mind::{templates as shared, MindMapColorTheme, Skeleton, Workbook, MIND_MAP_THEMES};
pub(super) use aexus_mind::templates::{markers,styles};
use anyhow::{ensure,Context,Result};
use chrono::{Duration,Local};
#[cfg(not(target_os="macos"))] use rusqlite::OptionalExtension;
use rusqlite::{params,Connection,TransactionBehavior};
use serde_json::Value;
use std::path::PathBuf;

pub(super) fn theme(name: &str) -> Option<&'static MindMapColorTheme> {
    MIND_MAP_THEMES.iter().find(|theme| {
        theme.id.eq_ignore_ascii_case(name)
            || theme.name_zh == name
            || theme.name_en.eq_ignore_ascii_case(name)
    })
}

pub(super) fn template(id:&str)->Result<(Value,Workbook)>{
    let today=Local::now().date_naive();
    shared::make(id,&|offset|today.checked_add_signed(Duration::days(offset)).map(|d|d.format("%Y-%m-%d").to_string()))
}
pub(super) fn templates(category:Option<&str>,query:Option<&str>,skeleton:Option<Skeleton>,recent:bool)->Result<Vec<Value>>{
    let history=recent.then(load_history).transpose()?;
    shared::list(category,query,skeleton,history.as_deref())
}

#[cfg(target_os = "macos")]
const RECENT_KEY: &str = "recentTemplateIDs";
fn history_domain() -> Result<String> {
    let domain = std::env::var("AEXUS_TEMPLATE_HISTORY_DOMAIN")
        .unwrap_or_else(|_| "org.aexus.mindmap.template-history".into());
    ensure!(
        !domain.is_empty()
            && !domain.starts_with('-')
            && domain
                .chars()
                .all(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | '-' | '_')),
        "invalid template history domain"
    );
    Ok(domain)
}
fn history_file() -> Result<PathBuf> {
    Ok(dirs::data_local_dir()
        .context("missing local application data directory")?
        .join("Aexus Reader")
        .join("template-history.sqlite3"))
}
fn distinct_valid(ids: Vec<String>) -> Vec<String> {
    let mut seen = std::collections::HashSet::new();
    ids.into_iter()
        .filter_map(|key| shared::canonical_id(&key).map(str::to_owned))
        .filter(|id| seen.insert(id.clone()))
        .take(12)
        .collect()
}
#[cfg(target_os = "macos")]
fn mac_history(domain: &str) -> Result<Vec<String>> {
    // Apple defaults speaks the same CFPreferences domain as the native Swift gallery.
    // Only stable ASCII template IDs are relevant; other preference keys are never read.
    let result = std::process::Command::new("/usr/bin/defaults")
        .args(["read", domain, RECENT_KEY])
        .output()?;
    if !result.status.success() {
        let error = String::from_utf8_lossy(&result.stderr);
        if error.contains("does not exist") || result.status.code() == Some(1) {
            return Ok(Vec::new());
        }
        anyhow::bail!("cannot read template history: {error}");
    }
    let value = std::str::from_utf8(&result.stdout)?.trim();
    let list = value
        .strip_prefix('(')
        .and_then(|s| s.strip_suffix(')'))
        .context("invalid template history preference")?;
    Ok(distinct_valid(
        list.split(',')
            .map(|s| s.trim().trim_matches('"').to_owned())
            .collect(),
    ))
}

fn load_history() -> Result<Vec<String>> {
    let domain = history_domain()?;
    #[cfg(target_os = "macos")]
    {
        mac_history(&domain)
    }
    #[cfg(not(target_os = "macos"))]
    {
        let file = history_file()?;
        if !file.exists() {
            return Ok(Vec::new());
        }
        let conn = Connection::open_with_flags(file, rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY)?;
        conn.busy_timeout(std::time::Duration::from_secs(5))?;
        history_in(&conn, &domain)
    }
}
#[cfg(not(target_os = "macos"))]
fn history_in(conn: &Connection, domain: &str) -> Result<Vec<String>> {
    let raw: Option<String> = conn
        .query_row(
            "SELECT ids FROM recent_templates WHERE domain=?1",
            [domain],
            |r| r.get(0),
        )
        .optional()?;
    Ok(distinct_valid(match raw {
        Some(raw) => serde_json::from_str(&raw)?,
        None => Vec::new(),
    }))
}

/// Called only after a workbook creation or sheet insertion has been saved successfully.
/// The immediate transaction serializes updates by concurrent CLI processes.
pub(super) fn record_use(id: &str) -> Result<()> {
    let template = shared::canonical_id(id).with_context(|| format!("unknown template {id}"))?;
    let domain = history_domain()?;
    let path = history_file()?;
    std::fs::create_dir_all(path.parent().context("missing template history folder")?)?;
    let mut conn = Connection::open(path)?;
    conn.busy_timeout(std::time::Duration::from_secs(5))?;
    conn.execute(
        "CREATE TABLE IF NOT EXISTS recent_templates(domain TEXT PRIMARY KEY,ids TEXT NOT NULL)",
        [],
    )?;
    let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
    #[cfg(target_os = "macos")]
    let mut ids = mac_history(&domain)?;
    #[cfg(not(target_os = "macos"))]
    let mut ids = history_in(&tx, &domain)?;
    ids.retain(|s| s != template);
    ids.insert(0, template.to_owned());
    ids.truncate(12);
    #[cfg(target_os = "macos")]
    {
        let output = std::process::Command::new("/usr/bin/defaults")
            .args(["write", domain.as_str(), RECENT_KEY, "-array"])
            .args(&ids)
            .output()?;
        ensure!(
            output.status.success(),
            "cannot save template history: {}",
            String::from_utf8_lossy(&output.stderr)
        );
    }
    tx.execute("INSERT INTO recent_templates(domain,ids) VALUES(?1,?2) ON CONFLICT(domain) DO UPDATE SET ids=excluded.ids",
        params![domain,serde_json::to_string(&ids)?])?;
    tx.commit()?;
    Ok(())
}
