use aexus_core::ai_policy::AiPermissionPolicy;
use aexus_core::{AexusDatabase, PreferenceCatalog};
use anyhow::{anyhow, ensure, Result};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::ffi::{OsStr, OsString};
use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::time::Duration;
use tokio::process::Command;

#[cfg(target_os = "windows")]
const PROBE_TIMEOUT: Duration = Duration::from_secs(5);
#[cfg(not(target_os = "windows"))]
const PROBE_TIMEOUT: Duration = Duration::from_millis(2500);

#[cfg(target_os = "windows")]
pub(crate) const CREATE_NO_WINDOW: u32 = 0x0800_0000;
#[cfg(target_os = "windows")]
pub(crate) const CREATE_NEW_PROCESS_GROUP: u32 = 0x0000_0200;

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AiEngineInfo {
    pub id: String,
    pub name: String,
    pub kind: String,
    pub binary_path: Option<String>,
    pub status: String,
    pub version: Option<String>,
    pub health_error: Option<String>,
    pub supports_resume: bool,
    pub supports_streaming: bool,
    pub is_custom: bool,
    pub default_models: Vec<String>,
    #[serde(rename = "customProfile", skip_serializing_if = "Option::is_none")]
    pub custom_profile: Option<AiCustomEngineProfile>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AiCustomEngineProfile {
    pub id: String,
    pub name: String,
    pub command: String,
    #[serde(default)]
    pub args: Vec<String>,
    #[serde(default = "default_prompt_arg_mode")]
    pub prompt_arg_mode: String,
    #[serde(default)]
    pub env: HashMap<String, String>,
}

fn default_prompt_arg_mode() -> String {
    "arg".into()
}

pub(crate) struct BuiltInEngineSpec {
    pub id: &'static str,
    pub name: &'static str,
    pub kind: &'static str,
    pub binaries: &'static [&'static str],
    pub default_models: &'static [&'static str],
}

pub(crate) const BUILTIN_ENGINES: &[BuiltInEngineSpec] = &[
    BuiltInEngineSpec {
        id: "codex",
        name: "Codex",
        kind: "codex",
        binaries: &["codex"],
        default_models: &["gpt-5.4", "gpt-5.3-codex", "o3"],
    },
    BuiltInEngineSpec {
        id: "claude",
        name: "Claude Code",
        kind: "claude",
        binaries: &["claude"],
        default_models: &["sonnet", "opus", "haiku"],
    },
    BuiltInEngineSpec {
        id: "agy",
        name: "Antigravity (agy)",
        kind: "agy",
        binaries: &["agy", "antigravity"],
        default_models: &["gemini-2.5-pro", "gemini-2.5-flash"],
    },
    BuiltInEngineSpec {
        id: "deepseekharness",
        name: "DeepSeek Harness",
        kind: "deepseekharness",
        binaries: &["dsh", "deepseekharness"],
        default_models: &["deepseek-reasoner", "deepseek-chat"],
    },
    BuiltInEngineSpec {
        id: "pi",
        name: "Pi",
        kind: "pi",
        binaries: &["pi"],
        default_models: &["anthropic/claude-sonnet-4-5", "openai/gpt-5"],
    },
    BuiltInEngineSpec {
        id: "cline",
        name: "Cline",
        kind: "cline",
        binaries: &["cline"],
        default_models: &["claude-sonnet-4-5", "gpt-5"],
    },
    BuiltInEngineSpec {
        id: "kilocode",
        name: "Kilo Code",
        kind: "kilocode",
        binaries: &["kilo", "kilocode"],
        default_models: &["anthropic/claude-sonnet-4-5", "openai/gpt-5"],
    },
];

pub(crate) struct EngineInvocation {
    pub program: PathBuf,
    pub args: Vec<String>,
    pub stdin_payload: Option<String>,
    pub env: HashMap<String, String>,
    pub kind: String,
}

enum BinaryLookup {
    Found(PathBuf),
    BrokenSymlink(PathBuf, String),
    Missing,
}

pub(crate) fn load_custom_engines(db: &AexusDatabase) -> Result<Vec<AiCustomEngineProfile>> {
    let raw = PreferenceCatalog::get(db, "ai.custom-engines")?.unwrap_or_else(|| "[]".into());
    let profiles: Vec<AiCustomEngineProfile> =
        serde_json::from_str(&raw).unwrap_or_default();
    Ok(profiles)
}

pub(crate) fn save_custom_engine(
    db: &AexusDatabase,
    mut profile: AiCustomEngineProfile,
) -> Result<Vec<AiCustomEngineProfile>> {
    profile.name = profile.name.trim().to_owned();
    profile.command = profile.command.trim().to_owned();
    ensure!(!profile.name.is_empty(), "自定义引擎名称不能为空");
    ensure!(!profile.command.is_empty(), "自定义引擎命令不能为空");
    if profile.prompt_arg_mode != "stdin" && profile.prompt_arg_mode != "arg" {
        profile.prompt_arg_mode = "arg".into();
    }
    profile.id = profile.id.trim().to_owned();
    if profile.id.is_empty() {
        profile.id = format!("custom-{}", uuid::Uuid::new_v4().simple());
    }
    ensure!(
        !BUILTIN_ENGINES.iter().any(|e| e.id == profile.id),
        "自定义引擎 ID 不能与内置引擎冲突"
    );

    let mut list = load_custom_engines(db)?;
    if let Some(existing) = list.iter_mut().find(|item| item.id == profile.id) {
        *existing = profile;
    } else {
        list.push(profile);
    }
    let serialized = serde_json::to_string(&list)?;
    PreferenceCatalog::set(db, "ai.custom-engines", &serialized)?;
    Ok(list)
}

pub(crate) fn delete_custom_engine(
    db: &AexusDatabase,
    id: &str,
) -> Result<Vec<AiCustomEngineProfile>> {
    let mut list = load_custom_engines(db)?;
    list.retain(|item| item.id != id);
    let serialized = serde_json::to_string(&list)?;
    PreferenceCatalog::set(db, "ai.custom-engines", &serialized)?;
    Ok(list)
}

pub(crate) async fn probe_all_engines(customs: Vec<AiCustomEngineProfile>) -> Vec<AiEngineInfo> {
    let mut handles = Vec::with_capacity(BUILTIN_ENGINES.len() + customs.len());
    for spec in BUILTIN_ENGINES {
        handles.push(tokio::spawn(async move { probe_builtin(spec).await }));
    }
    for profile in customs {
        handles.push(tokio::spawn(async move { probe_custom(&profile).await }));
    }
    let mut results = Vec::with_capacity(handles.len());
    for handle in handles {
        if let Ok(info) = handle.await {
            results.push(info);
        }
    }
    results
}

pub(crate) async fn probe_single_engine(
    engine_id: &str,
    customs: &[AiCustomEngineProfile],
) -> Result<AiEngineInfo> {
    if let Some(spec) = BUILTIN_ENGINES.iter().find(|s| s.id == engine_id) {
        return Ok(probe_builtin(spec).await);
    }
    if let Some(profile) = customs.iter().find(|p| p.id == engine_id) {
        return Ok(probe_custom(profile).await);
    }
    Err(anyhow!("未知的 AI 引擎: {engine_id}"))
}

async fn probe_builtin(spec: &BuiltInEngineSpec) -> AiEngineInfo {
    let mut broken_candidate: Option<(PathBuf, String)> = None;
    for bin in spec.binaries {
        match lookup_binary(bin) {
            BinaryLookup::Found(path) => {
                let (status, version, health_error) = probe_binary_version(&path).await;
                return AiEngineInfo {
                    id: spec.id.into(),
                    name: spec.name.into(),
                    kind: spec.kind.into(),
                    binary_path: Some(path.display().to_string()),
                    status,
                    version,
                    health_error,
                    supports_resume: true,
                    supports_streaming: true,
                    is_custom: false,
                    default_models: spec.default_models.iter().map(|s| (*s).to_owned()).collect(),
                    custom_profile: None,
                };
            }
            BinaryLookup::BrokenSymlink(path, reason) => {
                if broken_candidate.is_none() {
                    broken_candidate = Some((path, reason));
                }
            }
            BinaryLookup::Missing => {}
        }
    }
    if let Some((path, reason)) = broken_candidate {
        return AiEngineInfo {
            id: spec.id.into(),
            name: spec.name.into(),
            kind: spec.kind.into(),
            binary_path: Some(path.display().to_string()),
            status: "broken".into(),
            version: None,
            health_error: Some(reason),
            supports_resume: true,
            supports_streaming: true,
            is_custom: false,
            default_models: spec.default_models.iter().map(|s| (*s).to_owned()).collect(),
            custom_profile: None,
        };
    }
    AiEngineInfo {
        id: spec.id.into(),
        name: spec.name.into(),
        kind: spec.kind.into(),
        binary_path: None,
        status: "missing".into(),
        version: None,
        health_error: None,
        supports_resume: true,
        supports_streaming: true,
        is_custom: false,
        default_models: spec.default_models.iter().map(|s| (*s).to_owned()).collect(),
        custom_profile: None,
    }
}

async fn probe_custom(profile: &AiCustomEngineProfile) -> AiEngineInfo {
    match lookup_binary(&profile.command) {
        BinaryLookup::Found(path) => {
            let (status, version, health_error) = probe_binary_version(&path).await;
            AiEngineInfo {
                id: profile.id.clone(),
                name: profile.name.clone(),
                kind: "custom".into(),
                binary_path: Some(path.display().to_string()),
                status,
                version,
                health_error,
                supports_resume: false,
                supports_streaming: true,
                is_custom: true,
                default_models: Vec::new(),
                custom_profile: Some(profile.clone()),
            }
        }
        BinaryLookup::BrokenSymlink(path, reason) => AiEngineInfo {
            id: profile.id.clone(),
            name: profile.name.clone(),
            kind: "custom".into(),
            binary_path: Some(path.display().to_string()),
            status: "broken".into(),
            version: None,
            health_error: Some(reason),
            supports_resume: false,
            supports_streaming: true,
            is_custom: true,
            default_models: Vec::new(),
            custom_profile: Some(profile.clone()),
        },
        BinaryLookup::Missing => AiEngineInfo {
            id: profile.id.clone(),
            name: profile.name.clone(),
            kind: "custom".into(),
            binary_path: None,
            status: "missing".into(),
            version: None,
            health_error: Some(format!("未找到可执行文件: {}", profile.command)),
            supports_resume: false,
            supports_streaming: true,
            is_custom: true,
            default_models: Vec::new(),
            custom_profile: Some(profile.clone()),
        },
    }
}

async fn probe_binary_version(path: &Path) -> (String, Option<String>, Option<String>) {
    let (program, args) = unwrap_platform_shim(path.to_path_buf(), vec!["--version".into()]);
    let mut cmd = Command::new(&program);
    cmd.args(&args)
        .env("PATH", augmented_path(None))
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .kill_on_drop(true);
    #[cfg(target_os = "windows")]
    {
        cmd.creation_flags(CREATE_NO_WINDOW);
    }
    let child = match cmd.spawn() {
        Ok(child) => child,
        Err(err) => {
            return (
                "broken".into(),
                None,
                Some(format!("无法启动进程: {err}")),
            );
        }
    };
    match tokio::time::timeout(PROBE_TIMEOUT, child.wait_with_output()).await {
        Ok(Ok(output)) => {
            let stdout = String::from_utf8_lossy(&output.stdout);
            let stderr = String::from_utf8_lossy(&output.stderr);
            if output.status.success() {
                let version = parse_version(&stdout).or_else(|| parse_version(&stderr));
                ("ready".into(), version, None)
            } else {
                let detail = first_nonempty_line(&stderr)
                    .or_else(|| first_nonempty_line(&stdout))
                    .map(|s| truncate_chars(s, 180))
                    .unwrap_or_else(|| format!("退出码 {:?}", output.status.code()));
                ("broken".into(), None, Some(detail))
            }
        }
        Ok(Err(err)) => ("broken".into(), None, Some(format!("探测失败: {err}"))),
        Err(_) => (
            "broken".into(),
            None,
            Some(format!(
                "健康检查超时 (--version > {:.1}s)",
                PROBE_TIMEOUT.as_secs_f32()
            )),
        ),
    }
}

fn first_nonempty_line(text: &str) -> Option<&str> {
    text.lines().map(str::trim).find(|line| !line.is_empty())
}

pub(crate) fn parse_version(text: &str) -> Option<String> {
    for line in text.lines().take(5) {
        for raw_token in line.split(|c: char| c.is_whitespace() || matches!(c, '(' | ')' | ',' | '[' | ']' | ';')) {
            let trimmed = raw_token.trim_matches(|c: char| matches!(c, '"' | '\'' | ':' | '.'));
            let candidate = trimmed
                .strip_prefix('v')
                .or_else(|| trimmed.strip_prefix('V'))
                .unwrap_or(trimmed);
            if is_clean_semver(candidate) {
                return Some(candidate.to_owned());
            }
        }
    }
    None
}

fn is_clean_semver(candidate: &str) -> bool {
    let core = candidate
        .split_once(['-', '+'])
        .map(|(head, _)| head)
        .unwrap_or(candidate);
    let mut parts = core.split('.');
    let (Some(major), Some(minor), Some(patch)) = (parts.next(), parts.next(), parts.next()) else {
        return false;
    };
    if parts.next().is_some() {
        return false;
    }
    let digits_ok = [major, minor, patch]
        .iter()
        .all(|p| !p.is_empty() && p.len() <= 8 && p.bytes().all(|b| b.is_ascii_digit()));
    if !digits_ok {
        return false;
    }
    candidate
        .bytes()
        .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'.' | b'-' | b'+'))
}

fn truncate_chars(s: &str, max_chars: usize) -> String {
    let mut out: String = s.chars().take(max_chars).collect();
    if s.chars().count() > max_chars {
        out.push('…');
    }
    out
}

fn extra_search_directories() -> Vec<PathBuf> {
    let mut dirs = Vec::new();
    if let Some(home) = dirs::home_dir() {
        #[cfg(not(target_os = "windows"))]
        {
            for rel in [
                ".local/bin",
                ".local/node-current/bin",
                ".npm-global/bin",
                ".cargo/bin",
                ".volta/bin",
                ".bun/bin",
                ".local/share/mise/shims",
                ".mise/shims",
                ".local/share/fnm/aliases/default/bin",
                ".fnm/aliases/default/bin",
                ".nvm/current/bin",
            ] {
                dirs.push(home.join(rel));
            }
            let nvm_nodes = home.join(".nvm").join("versions").join("node");
            if let Ok(entries) = std::fs::read_dir(&nvm_nodes) {
                let mut versions: Vec<PathBuf> = entries
                    .flatten()
                    .map(|e| e.path().join("bin"))
                    .filter(|p| p.is_dir())
                    .collect();
                versions.sort();
                versions.reverse();
                dirs.extend(versions);
            }
            for sys in ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"] {
                dirs.push(PathBuf::from(sys));
            }
        }
        #[cfg(target_os = "windows")]
        {
            dirs.push(home.join(".local").join("bin"));
            dirs.push(home.join(".local").join("node-current").join("bin"));
            dirs.push(home.join(".cargo").join("bin"));
            dirs.push(home.join(".volta").join("bin"));
            dirs.push(home.join(".bun").join("bin"));
            dirs.push(home.join(".local").join("share").join("mise").join("shims"));
            if let Ok(appdata) = std::env::var("APPDATA") {
                dirs.push(PathBuf::from(&appdata).join("npm"));
                dirs.push(PathBuf::from(&appdata).join("nvm"));
                dirs.push(
                    PathBuf::from(&appdata)
                        .join("fnm")
                        .join("aliases")
                        .join("default"),
                );
            }
            if let Ok(local) = std::env::var("LOCALAPPDATA") {
                dirs.push(PathBuf::from(&local).join("Programs"));
                dirs.push(PathBuf::from(&local).join("mise").join("shims"));
            }
            if let Ok(pf) = std::env::var("ProgramFiles") {
                dirs.push(PathBuf::from(pf).join("nodejs"));
            }
        }
    }
    dirs
}

fn search_directories() -> Vec<PathBuf> {
    let mut dirs = Vec::new();
    if let Some(path_os) = std::env::var_os("PATH") {
        dirs.extend(std::env::split_paths(&path_os));
    }
    dirs.extend(extra_search_directories());
    dedup_paths(dirs)
}

fn dedup_paths(dirs: Vec<PathBuf>) -> Vec<PathBuf> {
    let mut deduped = Vec::with_capacity(dirs.len());
    for dir in dirs {
        if !dir.as_os_str().is_empty() && !deduped.contains(&dir) {
            deduped.push(dir);
        }
    }
    deduped
}

fn augmented_path_from(prepend_dir: Option<&Path>, existing_path: Option<&OsStr>) -> OsString {
    let mut dirs = Vec::new();
    if let Some(dir) = prepend_dir {
        dirs.push(dir.to_path_buf());
    }
    if let Some(existing) = existing_path {
        dirs.extend(std::env::split_paths(existing));
    }
    dirs.extend(extra_search_directories());
    let deduped = dedup_paths(dirs);
    std::env::join_paths(&deduped).unwrap_or_else(|_| {
        prepend_dir
            .map(|d| d.as_os_str().to_os_string())
            .or_else(|| existing_path.map(OsStr::to_os_string))
            .unwrap_or_default()
    })
}

pub(crate) fn augmented_path(prepend_dir: Option<&Path>) -> OsString {
    let existing = std::env::var_os("PATH");
    augmented_path_from(prepend_dir, existing.as_deref())
}

fn lookup_binary(name: &str) -> BinaryLookup {
    let direct = PathBuf::from(name);
    if direct.components().count() > 1 {
        return inspect_candidate(&direct);
    }
    let mut broken: Option<(PathBuf, String)> = None;
    let candidates_names: Vec<String> = {
        #[cfg(target_os = "windows")]
        {
            if name.contains('.') {
                vec![name.to_owned()]
            } else {
                vec![
                    format!("{name}.exe"),
                    format!("{name}.cmd"),
                    format!("{name}.bat"),
                    name.to_owned(),
                ]
            }
        }
        #[cfg(not(target_os = "windows"))]
        {
            vec![name.to_owned()]
        }
    };

    for dir in search_directories() {
        for cand_name in &candidates_names {
            let candidate = dir.join(cand_name);
            match inspect_candidate(&candidate) {
                BinaryLookup::Found(p) => return BinaryLookup::Found(p),
                BinaryLookup::BrokenSymlink(p, reason) => {
                    if broken.is_none() {
                        broken = Some((p, reason));
                    }
                }
                BinaryLookup::Missing => {}
            }
        }
    }
    if let Some((path, reason)) = broken {
        BinaryLookup::BrokenSymlink(path, reason)
    } else {
        BinaryLookup::Missing
    }
}

fn inspect_candidate(path: &Path) -> BinaryLookup {
    let Ok(sym_meta) = std::fs::symlink_metadata(path) else {
        return BinaryLookup::Missing;
    };
    if sym_meta.file_type().is_symlink() && !path.exists() {
        let target = std::fs::read_link(path)
            .map(|t| t.display().to_string())
            .unwrap_or_else(|_| "unknown".into());
        return BinaryLookup::BrokenSymlink(
            path.to_path_buf(),
            format!("符号链接失效（目标不存在: {target}）"),
        );
    }
    if path.is_file() {
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            if let Ok(meta) = std::fs::metadata(path) {
                if meta.permissions().mode() & 0o111 == 0 {
                    return BinaryLookup::BrokenSymlink(
                        path.to_path_buf(),
                        "文件缺少可执行权限".into(),
                    );
                }
            }
        }
        return BinaryLookup::Found(path.to_path_buf());
    }
    BinaryLookup::Missing
}

pub(crate) struct InvocationParams<'a> {
    pub engine_id: &'a str,
    pub customs: &'a [AiCustomEngineProfile],
    pub model: Option<&'a str>,
    pub native_session_id: Option<&'a str>,
    pub policy: &'a AiPermissionPolicy,
    pub sandbox_cwd: &'a Path,
    pub system_prompt: &'a str,
    pub user_prompt: &'a str,
    pub combined_prompt: &'a str,
}

pub(crate) fn build_invocation(params: InvocationParams<'_>) -> Result<EngineInvocation> {
    if let Some(profile) = params.customs.iter().find(|p| p.id == params.engine_id) {
        let raw_program = match lookup_binary(&profile.command) {
            BinaryLookup::Found(p) => p,
            BinaryLookup::BrokenSymlink(_, reason) => {
                return Err(anyhow!("自定义引擎 {} 不可用: {reason}", profile.name));
            }
            BinaryLookup::Missing => {
                return Err(anyhow!("未找到自定义引擎命令: {}", profile.command));
            }
        };
        let mut substituted = false;
        let mut args: Vec<String> = profile
            .args
            .iter()
            .map(|arg| {
                if arg.contains("{{prompt}}") {
                    substituted = true;
                    arg.replace("{{prompt}}", params.combined_prompt)
                } else {
                    arg.clone()
                }
            })
            .collect();
        let stdin_payload = if profile.prompt_arg_mode == "stdin" {
            Some(params.combined_prompt.to_owned())
        } else {
            if !substituted {
                args.push(params.combined_prompt.to_owned());
            }
            None
        };
        let (program, args) = unwrap_platform_shim(raw_program, args);
        return Ok(EngineInvocation {
            program,
            args,
            stdin_payload,
            env: profile.env.clone(),
            kind: "custom".into(),
        });
    }

    let spec = BUILTIN_ENGINES
        .iter()
        .find(|s| s.id == params.engine_id)
        .ok_or_else(|| anyhow!("未知 AI 引擎: {}", params.engine_id))?;
    let raw_program = spec
        .binaries
        .iter()
        .find_map(|bin| match lookup_binary(bin) {
            BinaryLookup::Found(p) => Some(p),
            _ => None,
        })
        .ok_or_else(|| anyhow!("AI 引擎 {} 未安装或已损坏，请先检测安装状态", spec.name))?;

    let (args, stdin_payload) = build_builtin_args(spec.kind, &params)?;
    let (program, args) = unwrap_platform_shim(raw_program, args);

    Ok(EngineInvocation {
        program,
        args,
        stdin_payload,
        env: HashMap::new(),
        kind: spec.kind.into(),
    })
}

#[cfg(target_os = "windows")]
fn unwrap_platform_shim(program: PathBuf, args: Vec<String>) -> (PathBuf, Vec<String>) {
    let is_batch = program
        .extension()
        .and_then(|e| e.to_str())
        .is_some_and(|e| e.eq_ignore_ascii_case("cmd") || e.eq_ignore_ascii_case("bat"));
    if !is_batch {
        return (program, args);
    }
    if let Some((node_bin, script_path)) = parse_windows_npm_cmd_shim(&program) {
        let mut next_args = Vec::with_capacity(args.len() + 1);
        next_args.push(script_path.display().to_string());
        next_args.extend(args);
        return (node_bin, next_args);
    }
    (program, args)
}

#[cfg(not(target_os = "windows"))]
fn unwrap_platform_shim(program: PathBuf, args: Vec<String>) -> (PathBuf, Vec<String>) {
    (program, args)
}

#[cfg(any(target_os = "windows", test))]
fn parse_windows_npm_cmd_shim(cmd_path: &Path) -> Option<(PathBuf, PathBuf)> {
    let content = std::fs::read_to_string(cmd_path).ok()?;
    let base_dir = cmd_path.parent()?;
    for line in content.lines() {
        let mut cursor = line;
        while let Some(pos) = cursor.find("%dp0%\\").or_else(|| cursor.find("%~dp0\\")) {
            let after = &cursor[pos + 6..];
            let rel = after.split(['"', ' ', '\t']).next().unwrap_or("").trim();
            if rel.ends_with(".js") || rel.ends_with(".mjs") || rel.ends_with(".cjs") {
                let script = base_dir.join(rel.replace('\\', std::path::MAIN_SEPARATOR_STR));
                if script.is_file() {
                    let sibling_node = base_dir.join(if cfg!(target_os = "windows") {
                        "node.exe"
                    } else {
                        "node"
                    });
                    let node_bin = if sibling_node.is_file() {
                        sibling_node
                    } else {
                        match lookup_binary("node") {
                            BinaryLookup::Found(p) => p,
                            _ => return None,
                        }
                    };
                    return Some((node_bin, script));
                }
            }
            cursor = after;
        }
    }
    None
}

fn build_builtin_args(
    kind: &str,
    params: &InvocationParams<'_>,
) -> Result<(Vec<String>, Option<String>)> {
    let is_full = params.policy.is_full();
    let any_cli = params.policy.capabilities.any_enabled();
    let model = params.model.map(str::trim).filter(|m| !m.is_empty());
    let resume = params
        .native_session_id
        .map(str::trim)
        .filter(|s| !s.is_empty());
    let sandbox_cwd = params.sandbox_cwd;
    let system_prompt = params.system_prompt;
    let user_prompt = params.user_prompt;
    let combined_prompt = params.combined_prompt;

    let (args, stdin_payload) = match kind {
        "codex" => {
            let mut args = vec!["exec".to_owned()];
            if is_full {
                args.push("--dangerously-bypass-approvals-and-sandbox".into());
            } else if any_cli {
                args.push("-s".into());
                args.push("workspace-write".into());
                args.push("-c".into());
                args.push("sandbox_workspace_write.network_access=true".into());
            } else {
                args.push("-s".into());
                args.push("read-only".into());
            }
            if let Some(m) = model {
                args.push("-m".into());
                args.push(m.to_owned());
            }
            args.push("-C".into());
            args.push(sandbox_cwd.display().to_string());
            args.push("-c".into());
            args.push("notify=[]".into());
            args.push("-c".into());
            args.push(format!(
                "developer_instructions={}",
                serde_json::to_string(system_prompt)?
            ));
            if let Some(sid) = resume {
                args.push("resume".into());
                args.push("--json".into());
                args.push("--skip-git-repo-check".into());
                args.push(sid.to_owned());
                args.push("-".into());
            } else {
                args.push("--json".into());
                args.push("--skip-git-repo-check".into());
                args.push("-".into());
            }
            (args, Some(user_prompt.to_owned()))
        }
        "claude" => {
            let mut args = vec![
                "-p".into(),
                "--output-format".into(),
                "stream-json".into(),
                "--verbose".into(),
                "--include-partial-messages".into(),
            ];
            if is_full {
                args.push("--dangerously-skip-permissions".into());
            } else if !any_cli {
                args.push("--restricted".into());
                args.push("--tools".into());
                args.push(String::new());
            } else {
                args.push("--allowedTools".into());
                args.push("Bash(aexus-reader:*)".into());
                args.push("--disallowedTools".into());
                args.push("Read,Edit,Write,Glob,Grep,WebFetch,WebSearch,NotebookEdit".into());
            }
            if let Some(m) = model {
                args.push("--model".into());
                args.push(m.to_owned());
            }
            if let Some(sid) = resume {
                args.push("--resume".into());
                args.push(sid.to_owned());
            }
            args.push("--append-system-prompt".into());
            args.push(system_prompt.to_owned());
            (args, Some(user_prompt.to_owned()))
        }
        "agy" => {
            let mut args = vec![
                "-p".into(),
                "--output-format".into(),
                "stream-json".into(),
            ];
            if is_full {
                args.push("--dangerously-skip-permissions".into());
            } else if !any_cli {
                args.push("--mode".into());
                args.push("plan".into());
                args.push("--sandbox".into());
            } else {
                args.push("--sandbox".into());
            }
            if let Some(m) = model {
                args.push("--model".into());
                args.push(m.to_owned());
            }
            if let Some(sid) = resume {
                args.push("--resume".into());
                args.push(sid.to_owned());
            }
            let payload = if resume.is_some() {
                user_prompt.to_owned()
            } else {
                combined_prompt.to_owned()
            };
            args.push(payload);
            (args, None)
        }
        "deepseekharness" => {
            let mut args = vec![
                "--profile".into(),
                "headless".into(),
                "--json".into(),
            ];
            if !is_full {
                args.push("--sandbox".into());
                args.push("read-only".into());
            }
            if let Some(m) = model {
                args.push("--model".into());
                args.push(m.to_owned());
            }
            if let Some(sid) = resume {
                args.push("--resume".into());
                args.push(sid.to_owned());
            }
            let payload = if resume.is_some() {
                user_prompt.to_owned()
            } else {
                combined_prompt.to_owned()
            };
            args.push(payload);
            (args, None)
        }
        "pi" => {
            let mut args = vec!["-p".into(), "--mode".into(), "json".into()];
            if is_full {
                args.push("--approve".into());
            } else if !any_cli {
                args.push("--no-tools".into());
                args.push("--no-approve".into());
                args.push("--no-extensions".into());
                args.push("--no-context-files".into());
            } else {
                args.push("--tools".into());
                args.push(if cfg!(target_os = "windows") {
                    "powershell".into()
                } else {
                    "bash".into()
                });
                args.push("--no-approve".into());
                args.push("--no-extensions".into());
                args.push("--no-context-files".into());
            }
            if let Some(m) = model {
                args.push("--model".into());
                args.push(m.to_owned());
            }
            if let Some(sid) = resume {
                args.push("--session-id".into());
                args.push(sid.to_owned());
            }
            args.push("--append-system-prompt".into());
            args.push(system_prompt.to_owned());
            args.push(user_prompt.to_owned());
            (args, None)
        }
        "kilocode" => {
            let mut args = vec!["run".into(), "--format".into(), "json".into()];
            if is_full {
                args.push("--auto".into());
            } else if !any_cli {
                args.push("--agent".into());
                args.push("plan".into());
                args.push("--pure".into());
            } else {
                args.push("--pure".into());
            }
            if let Some(m) = model {
                args.push("--model".into());
                args.push(m.to_owned());
            }
            if let Some(sid) = resume {
                args.push("--session".into());
                args.push(sid.to_owned());
            }
            args.push("--dir".into());
            args.push(sandbox_cwd.display().to_string());
            let payload = if resume.is_some() {
                user_prompt.to_owned()
            } else {
                combined_prompt.to_owned()
            };
            args.push(payload);
            (args, None)
        }
        "cline" => {
            let mut args = vec!["--json".into()];
            if is_full {
                args.push("--yolo".into());
            } else if !any_cli {
                args.push("--plan".into());
            }
            if let Some(m) = model {
                args.push("--model".into());
                args.push(m.to_owned());
            }
            if let Some(sid) = resume {
                args.push("--id".into());
                args.push(sid.to_owned());
            }
            args.push("--cwd".into());
            args.push(sandbox_cwd.display().to_string());
            let payload = if resume.is_some() {
                user_prompt.to_owned()
            } else {
                combined_prompt.to_owned()
            };
            args.push(payload);
            (args, None)
        }
        other => return Err(anyhow!("未实现的引擎类型: {other}")),
    };

    Ok((args, stdin_payload))
}

#[cfg(test)]
mod tests {
    use super::*;
    use aexus_core::ai_policy::{
        AiCapabilities, AiPageScope, AiPageScopeMode, AiPermissionPreset,
    };

    #[test]
    fn restricted_engines_never_receive_bypass_flags_and_codex_resume_preserves_sandbox() {
        let cwd = Path::new("/tmp/sandbox");
        let scoped = AiPermissionPolicy {
            preset: AiPermissionPreset::Scoped,
            page_scope: AiPageScope {
                mode: AiPageScopeMode::AllowOnly,
                ranges: "1-5".into(),
                document_id: Some("doc-1".into()),
            },
            capabilities: AiCapabilities::all(),
        };
        let no_tools = AiPermissionPolicy {
            preset: AiPermissionPreset::Custom,
            page_scope: AiPageScope::default(),
            capabilities: AiCapabilities {
                read: false,
                excerpt: false,
                outline: false,
                mindmap: false,
                studyset: false,
            },
        };

        let make_params = |policy: &'static AiPermissionPolicy,
                           model: Option<&'static str>,
                           resume: Option<&'static str>| InvocationParams {
            engine_id: "test",
            customs: &[],
            model,
            native_session_id: resume,
            policy,
            sandbox_cwd: cwd,
            system_prompt: "sys",
            user_prompt: "usr",
            combined_prompt: "comb",
        };
        let scoped: &'static AiPermissionPolicy = Box::leak(Box::new(scoped));
        let no_tools: &'static AiPermissionPolicy = Box::leak(Box::new(no_tools));

        let (codex_resume, _) =
            build_builtin_args("codex", &make_params(scoped, Some("o3"), Some("th-99"))).unwrap();
        assert!(codex_resume.contains(&"-s".into()));
        assert!(codex_resume.contains(&"workspace-write".into()));
        assert!(codex_resume.contains(&"sandbox_workspace_write.network_access=true".into()));
        assert!(codex_resume.contains(&"-m".into()));
        assert!(codex_resume.contains(&"o3".into()));
        assert!(codex_resume.contains(&"resume".into()));
        assert!(!codex_resume.contains(&"--dangerously-bypass-approvals-and-sandbox".into()));

        let (codex_none, _) =
            build_builtin_args("codex", &make_params(no_tools, None, None)).unwrap();
        assert!(codex_none.contains(&"read-only".into()));

        let (agy, _) = build_builtin_args("agy", &make_params(scoped, None, None)).unwrap();
        assert!(!agy.contains(&"--dangerously-skip-permissions".into()));
        assert!(agy.contains(&"--sandbox".into()));
        assert!(!agy.contains(&"plan".into()));

        let (agy_none, _) = build_builtin_args("agy", &make_params(no_tools, None, None)).unwrap();
        assert!(agy_none.contains(&"plan".into()));
        assert!(agy_none.contains(&"--sandbox".into()));

        let (kilo, _) = build_builtin_args("kilocode", &make_params(scoped, None, None)).unwrap();
        assert!(!kilo.contains(&"--auto".into()));
        assert!(kilo.contains(&"--pure".into()));
        assert!(!kilo.contains(&"plan".into()));

        let (kilo_none, _) =
            build_builtin_args("kilocode", &make_params(no_tools, None, None)).unwrap();
        assert!(kilo_none.contains(&"plan".into()));

        let (cline, _) = build_builtin_args("cline", &make_params(scoped, None, None)).unwrap();
        assert!(!cline.contains(&"--yolo".into()));
        assert!(!cline.contains(&"--plan".into()));

        let (cline_none, _) =
            build_builtin_args("cline", &make_params(no_tools, None, None)).unwrap();
        assert!(cline_none.contains(&"--plan".into()));

        let (pi, _) = build_builtin_args("pi", &make_params(scoped, None, None)).unwrap();
        assert!(pi.contains(&"-p".into()));
        assert!(!pi.contains(&"--no-tools".into()));
        assert!(pi.contains(&"--tools".into()));

        let (pi_none, _) = build_builtin_args("pi", &make_params(no_tools, None, None)).unwrap();
        assert!(pi_none.contains(&"--no-tools".into()));

        let (dsh, _) = build_builtin_args(
            "deepseekharness",
            &make_params(scoped, Some("deepseek-reasoner"), None),
        )
        .unwrap();
        assert!(dsh.contains(&"--model".into()));
        assert!(dsh.contains(&"deepseek-reasoner".into()));

        let (claude_none, _) =
            build_builtin_args("claude", &make_params(no_tools, None, None)).unwrap();
        assert!(claude_none.contains(&"--restricted".into()));
        assert!(claude_none.contains(&"--tools".into()));
    }

    #[test]
    fn augmented_path_includes_search_directories_under_minimal_path() {
        let shim = Path::new("/tmp/aexus-test-shim");
        let joined = augmented_path_from(Some(shim), Some(OsStr::new("/usr/bin:/bin")));
        let entries: Vec<PathBuf> = std::env::split_paths(&joined).collect();
        assert_eq!(entries.first().map(PathBuf::as_path), Some(shim));
        for dir in extra_search_directories() {
            assert!(
                entries.contains(&dir),
                "augmented_path must include {:?} even under minimal PATH",
                dir
            );
        }
    }

    #[test]
    fn parses_windows_npm_cmd_shim_to_node_and_script() {
        let dir = tempfile::tempdir().unwrap();
        let node_stub = dir.path().join(if cfg!(target_os = "windows") {
            "node.exe"
        } else {
            "node"
        });
        std::fs::write(&node_stub, "").unwrap();
        let bin_dir = dir.path().join("node_modules").join("cli");
        std::fs::create_dir_all(&bin_dir).unwrap();
        let js_path = bin_dir.join("index.js");
        std::fs::write(&js_path, "console.log('ok');").unwrap();
        let cmd_path = dir.path().join("tool.cmd");
        std::fs::write(
            &cmd_path,
            "@ECHO off\r\n\"%dp0%\\node.exe\" \"%dp0%\\node_modules\\cli\\index.js\" %*\r\n",
        )
        .unwrap();
        let (node, script) = parse_windows_npm_cmd_shim(&cmd_path).expect("resolved npm shim");
        assert_eq!(node, node_stub);
        assert_eq!(script, js_path);
    }

    #[test]
    fn parse_version_extracts_clean_semver_and_rejects_echo_garbage() {
        assert_eq!(parse_version("codex-cli 0.177.3\n").as_deref(), Some("0.177.3"));
        assert_eq!(
            parse_version("2.1.335 (Claude Code)\n").as_deref(),
            Some("2.1.335")
        );
        assert_eq!(
            parse_version("tool v1.2.3-beta.4+build9").as_deref(),
            Some("1.2.3-beta.4+build9")
        );
        assert_eq!(parse_version("--version\n"), None);
        assert_eq!(parse_version("收到指令: --version\n"), None);
        assert_eq!(parse_version(""), None);
    }

    #[tokio::test]
    async fn probe_custom_engine_includes_custom_profile_and_builtin_omits_it() {
        let mut env = HashMap::new();
        env.insert("API_KEY".into(), "secret-token".into());
        let profile = AiCustomEngineProfile {
            id: "custom-demo".into(),
            name: "My Custom CLI".into(),
            command: "/nonexistent/custom-cli-binary".into(),
            args: vec!["--flag".into(), "{{prompt}}".into()],
            prompt_arg_mode: "stdin".into(),
            env,
        };
        let custom_info = probe_custom(&profile).await;
        assert_eq!(custom_info.custom_profile.as_ref(), Some(&profile));
        let custom_json = serde_json::to_value(&custom_info).unwrap();
        assert_eq!(custom_json["customProfile"]["args"][0], "--flag");
        assert_eq!(custom_json["customProfile"]["promptArgMode"], "stdin");
        assert_eq!(custom_json["customProfile"]["env"]["API_KEY"], "secret-token");

        let builtin_info = probe_builtin(&BUILTIN_ENGINES[0]).await;
        assert!(builtin_info.custom_profile.is_none());
        let builtin_json = serde_json::to_value(&builtin_info).unwrap();
        assert!(
            builtin_json.get("customProfile").is_none(),
            "builtin engine JSON must omit customProfile"
        );
    }
}
