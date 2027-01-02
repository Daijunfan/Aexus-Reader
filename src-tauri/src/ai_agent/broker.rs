use super::runner::{AiStreamEmitter, RunAccumulator};
use super::stream_parser::{extract_deep_links, infer_data_changed, summarize_aexus_command};
use aexus_core::ai_policy::{constant_time_eq, AiPermissionPolicy, AiPolicyEnvelope};
use anyhow::{anyhow, Context, Result};
use serde::{Deserialize, Serialize};
use std::io::Write;
use std::net::SocketAddr;
use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::sync::Arc;
use std::time::Duration;
use tempfile::{NamedTempFile, TempDir};
use tauri::{Emitter, Runtime};
use tokio::io::{AsyncBufReadExt, AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt, BufReader};
use tokio::net::TcpListener;
#[cfg(unix)]
use tokio::net::UnixListener;
use tokio::process::Command;
use tokio::sync::oneshot;
use tokio::task::JoinSet;

const MAX_BROKER_REQUEST_BYTES: u64 = 20 * 1024 * 1024;
const BROKER_EXEC_TIMEOUT: Duration = Duration::from_secs(180);

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct BrokerRequest {
    token: String,
    args: Vec<String>,
    #[serde(default)]
    stdin: Option<String>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct BrokerResponse {
    exit_code: i32,
    stdout: String,
    stderr: String,
}

pub(crate) struct AiCliBroker {
    pub addr: SocketAddr,
    pub unix_sock_path: Option<PathBuf>,
    pub token: String,
    pub shim_dir: TempDir,
    _policy_file: NamedTempFile,
    shutdown_tx: Option<oneshot::Sender<()>>,
}

impl Drop for AiCliBroker {
    fn drop(&mut self) {
        if let Some(tx) = self.shutdown_tx.take() {
            let _ = tx.send(());
        }
        if let Some(sock) = self.unix_sock_path.take() {
            let _ = std::fs::remove_file(sock);
        }
    }
}

impl AiCliBroker {
    pub(crate) async fn start<R: Runtime>(
        db_path: PathBuf,
        policy: AiPermissionPolicy,
        sandbox_cwd: &Path,
        emitter: AiStreamEmitter<R>,
        accumulator: Arc<RunAccumulator>,
    ) -> Result<Self> {
        let cli_bin = resolve_aexus_reader_bin()?;
        let token = uuid::Uuid::new_v4().to_string();
        let policy_key = uuid::Uuid::new_v4().to_string();
        let envelope = AiPolicyEnvelope::sign(policy, policy_key.as_bytes())
            .map_err(|err| anyhow!("failed to sign AI policy: {err}"))?;
        let mut policy_file = tempfile::Builder::new()
            .prefix("aexus-ai-policy-")
            .suffix(".json")
            .tempfile()?;
        policy_file.write_all(serde_json::to_string(&envelope)?.as_bytes())?;
        policy_file.flush()?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let _ = std::fs::set_permissions(
                policy_file.path(),
                std::fs::Permissions::from_mode(0o600),
            );
        }
        let policy_path = policy_file.path().to_path_buf();

        let shim_dir = tempfile::Builder::new()
            .prefix("aexus-ai-shim-")
            .tempdir()?;
        write_shim_executable(shim_dir.path(), &cli_bin)?;

        let listener = TcpListener::bind("127.0.0.1:0").await?;
        let addr = listener.local_addr()?;

        #[cfg(unix)]
        let (unix_listener, unix_sock_path) = {
            let sock_path = sandbox_cwd.join(".aexus-broker.sock");
            let path_len = sock_path.as_os_str().len();
            if path_len <= 96 {
                let _ = std::fs::remove_file(&sock_path);
                match UnixListener::bind(&sock_path) {
                    Ok(ul) => {
                        use std::os::unix::fs::PermissionsExt;
                        let _ = std::fs::set_permissions(
                            &sock_path,
                            std::fs::Permissions::from_mode(0o600),
                        );
                        (Some(ul), Some(sock_path))
                    }
                    Err(_) => (None, None),
                }
            } else {
                (None, None)
            }
        };
        #[cfg(not(unix))]
        let unix_sock_path: Option<PathBuf> = {
            let _ = sandbox_cwd;
            None
        };

        let (shutdown_tx, mut shutdown_rx) = oneshot::channel::<()>();

        let token_clone = token.clone();
        tokio::spawn(async move {
            let mut handlers: JoinSet<()> = JoinSet::new();
            loop {
                #[cfg(unix)]
                {
                    tokio::select! {
                        _ = &mut shutdown_rx => {
                            handlers.abort_all();
                            while handlers.join_next().await.is_some() {}
                            break;
                        }
                        Some(_) = handlers.join_next(), if !handlers.is_empty() => {}
                        accepted = listener.accept() => {
                            let Ok((stream, _)) = accepted else { break };
                            let token_expected = token_clone.clone();
                            let cli_bin = cli_bin.clone();
                            let db_path = db_path.clone();
                            let policy_path = policy_path.clone();
                            let policy_key = policy_key.clone();
                            let emitter = emitter.clone();
                            let accumulator = Arc::clone(&accumulator);
                            handlers.spawn(async move {
                                let ctx = BrokerExecContext {
                                    token_expected: &token_expected,
                                    cli_bin: &cli_bin,
                                    db_path: &db_path,
                                    policy_path: &policy_path,
                                    policy_key: &policy_key,
                                    emitter: &emitter,
                                    accumulator: &accumulator,
                                };
                                let _ = handle_connection_stream(stream, ctx).await;
                            });
                        }
                        accepted = async {
                            match unix_listener.as_ref() {
                                Some(ul) => ul.accept().await,
                                None => std::future::pending().await,
                            }
                        } => {
                            let Ok((stream, _)) = accepted else { continue };
                            let token_expected = token_clone.clone();
                            let cli_bin = cli_bin.clone();
                            let db_path = db_path.clone();
                            let policy_path = policy_path.clone();
                            let policy_key = policy_key.clone();
                            let emitter = emitter.clone();
                            let accumulator = Arc::clone(&accumulator);
                            handlers.spawn(async move {
                                let ctx = BrokerExecContext {
                                    token_expected: &token_expected,
                                    cli_bin: &cli_bin,
                                    db_path: &db_path,
                                    policy_path: &policy_path,
                                    policy_key: &policy_key,
                                    emitter: &emitter,
                                    accumulator: &accumulator,
                                };
                                let _ = handle_connection_stream(stream, ctx).await;
                            });
                        }
                    }
                }
                #[cfg(not(unix))]
                {
                    tokio::select! {
                        _ = &mut shutdown_rx => {
                            handlers.abort_all();
                            while handlers.join_next().await.is_some() {}
                            break;
                        }
                        Some(_) = handlers.join_next(), if !handlers.is_empty() => {}
                        accepted = listener.accept() => {
                            let Ok((stream, _)) = accepted else { break };
                            let token_expected = token_clone.clone();
                            let cli_bin = cli_bin.clone();
                            let db_path = db_path.clone();
                            let policy_path = policy_path.clone();
                            let policy_key = policy_key.clone();
                            let emitter = emitter.clone();
                            let accumulator = Arc::clone(&accumulator);
                            handlers.spawn(async move {
                                let ctx = BrokerExecContext {
                                    token_expected: &token_expected,
                                    cli_bin: &cli_bin,
                                    db_path: &db_path,
                                    policy_path: &policy_path,
                                    policy_key: &policy_key,
                                    emitter: &emitter,
                                    accumulator: &accumulator,
                                };
                                let _ = handle_connection_stream(stream, ctx).await;
                            });
                        }
                    }
                }
            }
        });

        Ok(Self {
            addr,
            unix_sock_path,
            token,
            shim_dir,
            _policy_file: policy_file,
            shutdown_tx: Some(shutdown_tx),
        })
    }

    pub(crate) fn shutdown(&mut self) {
        if let Some(tx) = self.shutdown_tx.take() {
            let _ = tx.send(());
        }
        if let Some(sock) = self.unix_sock_path.take() {
            let _ = std::fs::remove_file(sock);
        }
    }
}

fn write_shim_executable(shim_dir: &Path, real_cli: &Path) -> Result<()> {
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let shim_path = shim_dir.join("aexus-reader");
        let escaped = real_cli.display().to_string().replace('\'', "'\\''");
        let script = format!("#!/bin/sh\nexec '{escaped}' __ai-broker-exec \"$@\"\n");
        std::fs::write(&shim_path, script)?;
        std::fs::set_permissions(&shim_path, std::fs::Permissions::from_mode(0o700))?;
    }
    #[cfg(target_os = "windows")]
    {
        // Hardlink/copy the native executable directly instead of a .cmd wrapper so
        // Windows never mangles JSON argv quoting or triggers CVE-2024-24576.
        // aexus-reader auto-routes through the broker when AEXUS_AI_BROKER_ADDR/TOKEN are set.
        let shim_path = shim_dir.join("aexus-reader.exe");
        if std::fs::hard_link(real_cli, &shim_path).is_err() {
            std::fs::copy(real_cli, &shim_path)?;
        }
    }
    Ok(())
}

pub(crate) fn resolve_aexus_reader_bin() -> Result<PathBuf> {
    if let Ok(explicit) = std::env::var("AEXUS_READER_BIN") {
        let path = PathBuf::from(explicit.trim());
        if path.is_file() {
            return Ok(path);
        }
    }
    let bin_name = if cfg!(target_os = "windows") {
        "aexus-reader.exe"
    } else {
        "aexus-reader"
    };
    if let Ok(exe) = std::env::current_exe() {
        if let Some(dir) = exe.parent() {
            let sibling = dir.join(bin_name);
            if sibling.is_file() {
                return Ok(sibling);
            }
            if let Some(parent) = dir.parent() {
                let parent_bin = parent.join(bin_name);
                if parent_bin.is_file() {
                    return Ok(parent_bin);
                }
            }
        }
    }
    if let Some(path_os) = std::env::var_os("PATH") {
        for dir in std::env::split_paths(&path_os) {
            if dir
                .file_name()
                .and_then(|n| n.to_str())
                .is_some_and(|n| n.starts_with("aexus-ai-shim-"))
            {
                continue;
            }
            let cand = dir.join(bin_name);
            if cand.is_file() {
                return Ok(cand);
            }
        }
    }
    Err(anyhow!(
        "无法定位 aexus-reader CLI 可执行文件，请确保已编译 aexus-cli"
    ))
}

/// Strips `--db`/`--database`/`--sock`/`--socket`/`--offline` flags so an external AI CLI
/// cannot redirect `aexus-reader` to another database/socket host or trigger duplicate `--offline`.
pub(crate) fn sanitize_forwarded_args(args: &[String]) -> Vec<String> {
    let mut cleaned = Vec::with_capacity(args.len());
    let mut skip_next = false;
    for arg in args {
        if skip_next {
            skip_next = false;
            continue;
        }
        if matches!(
            arg.as_str(),
            "--db" | "--database" | "--sock" | "--socket"
        ) {
            skip_next = true;
            continue;
        }
        if arg == "--offline"
            || arg.starts_with("--db=")
            || arg.starts_with("--database=")
            || arg.starts_with("--sock=")
            || arg.starts_with("--socket=")
        {
            continue;
        }
        cleaned.push(arg.clone());
    }
    cleaned
}

struct BrokerExecContext<'a, R: Runtime> {
    token_expected: &'a str,
    cli_bin: &'a Path,
    db_path: &'a Path,
    policy_path: &'a Path,
    policy_key: &'a str,
    emitter: &'a AiStreamEmitter<R>,
    accumulator: &'a Arc<RunAccumulator>,
}

async fn wait_client_disconnect<R: AsyncRead + Unpin>(reader: &mut BufReader<R>) {
    let mut buf = [0u8; 64];
    loop {
        match reader.read(&mut buf).await {
            Ok(0) | Err(_) => return,
            Ok(_) => continue,
        }
    }
}

async fn run_child_with_timeout_and_disconnect<R: AsyncRead + Unpin>(
    mut cmd: Command,
    stdin_payload: Option<String>,
    reader: &mut BufReader<R>,
    timeout: Duration,
) -> Result<(i32, String, String)> {
    let mut child = cmd.spawn().context("failed to execute aexus-reader")?;
    let stdin_writer = if let (Some(payload), Some(mut stdin)) = (stdin_payload, child.stdin.take())
    {
        Some(tokio::spawn(async move {
            let _ = stdin.write_all(payload.as_bytes()).await;
            let _ = stdin.shutdown().await;
        }))
    } else {
        None
    };

    let stdout_task = child.stdout.take().map(|mut stdout| {
        tokio::spawn(async move {
            let mut buf = Vec::new();
            let _ = stdout.read_to_end(&mut buf).await;
            buf
        })
    });
    let stderr_task = child.stderr.take().map(|mut stderr| {
        tokio::spawn(async move {
            let mut buf = Vec::new();
            let _ = stderr.read_to_end(&mut buf).await;
            buf
        })
    });

    enum ChildOutcome {
        Exited(std::io::Result<std::process::ExitStatus>),
        TimedOut,
        ClientDisconnected,
    }

    let outcome = tokio::select! {
        status = child.wait() => ChildOutcome::Exited(status),
        _ = tokio::time::sleep(timeout) => ChildOutcome::TimedOut,
        _ = wait_client_disconnect(reader) => ChildOutcome::ClientDisconnected,
    };

    match outcome {
        ChildOutcome::Exited(status_res) => {
            let status = status_res.context("failed while waiting for aexus-reader")?;
            if let Some(writer) = stdin_writer {
                let _ = writer.await;
            }
            let stdout_bytes = match stdout_task {
                Some(task) => task.await.unwrap_or_default(),
                None => Vec::new(),
            };
            let stderr_bytes = match stderr_task {
                Some(task) => task.await.unwrap_or_default(),
                None => Vec::new(),
            };
            Ok((
                status.code().unwrap_or(1),
                String::from_utf8_lossy(&stdout_bytes).into_owned(),
                String::from_utf8_lossy(&stderr_bytes).into_owned(),
            ))
        }
        ChildOutcome::TimedOut => {
            if let Some(writer) = stdin_writer {
                writer.abort();
            }
            let _ = child.kill().await;
            let _ = child.wait().await;
            if let Some(task) = stdout_task {
                task.abort();
            }
            if let Some(task) = stderr_task {
                task.abort();
            }
            Err(anyhow!(
                "aexus-reader command timed out after {}s",
                timeout.as_secs()
            ))
        }
        ChildOutcome::ClientDisconnected => {
            if let Some(writer) = stdin_writer {
                writer.abort();
            }
            let _ = child.kill().await;
            let _ = child.wait().await;
            if let Some(task) = stdout_task {
                task.abort();
            }
            if let Some(task) = stderr_task {
                task.abort();
            }
            Err(anyhow!(
                "broker client disconnected while executing aexus-reader"
            ))
        }
    }
}

async fn handle_connection_stream<S, R>(
    stream: S,
    ctx: BrokerExecContext<'_, R>,
) -> Result<()>
where
    S: AsyncRead + AsyncWrite + Unpin,
    R: Runtime,
{
    let (read_half, mut write_half) = tokio::io::split(stream);
    let mut reader = BufReader::new(read_half.take(MAX_BROKER_REQUEST_BYTES));
    let mut line = String::new();
    reader.read_line(&mut line).await?;
    let req: BrokerRequest = serde_json::from_str(line.trim()).context("invalid broker request")?;
    if !constant_time_eq(req.token.as_bytes(), ctx.token_expected.as_bytes()) {
        let resp = BrokerResponse {
            exit_code: 3,
            stdout: String::new(),
            stderr: "POLICY_DENIED: invalid broker bearer token\n".into(),
        };
        let mut encoded = serde_json::to_string(&resp)?;
        encoded.push('\n');
        write_half.write_all(encoded.as_bytes()).await?;
        write_half.flush().await?;
        return Ok(());
    }

    let safe_args = sanitize_forwarded_args(&req.args);
    let (tool_name, tool_summary) = summarize_aexus_command(&safe_args);
    let tool_id = format!("cli-{}", uuid::Uuid::new_v4().simple());
    let display_cmd = format!("aexus-reader {}", safe_args.join(" "));

    ctx.accumulator.record_tool_started(
        tool_id.clone(),
        tool_name.clone(),
        tool_summary.clone(),
        Some(display_cmd.clone()),
    );
    ctx.emitter.emit_tool_started(
        tool_id.clone(),
        tool_name.clone(),
        tool_summary.clone(),
        Some(display_cmd),
    );

    let mut cmd = Command::new(ctx.cli_bin);
    cmd.arg("--db")
        .arg(ctx.db_path)
        .arg("--offline")
        .args(&safe_args)
        .env("AEXUS_AI_POLICY_FILE", ctx.policy_path)
        .env("AEXUS_AI_POLICY_KEY", ctx.policy_key)
        .env_remove("AEXUS_AI_POLICY")
        .env_remove("AEXUS_AI_BROKER_ADDR")
        .env_remove("AEXUS_AI_BROKER_SOCK")
        .env_remove("AEXUS_AI_BROKER_TOKEN")
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .kill_on_drop(true);
    if req.stdin.is_some() {
        cmd.stdin(Stdio::piped());
    } else {
        cmd.stdin(Stdio::null());
    }
    #[cfg(target_os = "windows")]
    {
        cmd.creation_flags(super::engines::CREATE_NO_WINDOW);
    }

    let exec_result =
        run_child_with_timeout_and_disconnect(cmd, req.stdin, &mut reader, BROKER_EXEC_TIMEOUT)
            .await;

    let (exit_code, stdout, stderr) = match exec_result {
        Ok(tuple) => tuple,
        Err(err) => {
            let err_text = format!("{err:#}");
            ctx.accumulator.record_tool_completed(
                &tool_id,
                &tool_summary,
                Some(truncate_chars(&err_text, 2000)),
                "error",
                &[],
            );
            ctx.emitter.emit_tool_completed(
                tool_id,
                tool_name,
                tool_summary,
                Some(truncate_chars(&err_text, 2000)),
                "error".into(),
                Vec::new(),
            );
            let resp = BrokerResponse {
                exit_code: 1,
                stdout: String::new(),
                stderr: format!("{err_text}\n"),
            };
            let mut encoded = serde_json::to_string(&resp)?;
            encoded.push('\n');
            let _ = write_half.write_all(encoded.as_bytes()).await;
            let _ = write_half.flush().await;
            return Ok(());
        }
    };

    let (status, summary_done, deep_links) = if exit_code == 0 {
        if let Some(changed) = infer_data_changed(&safe_args, &stdout) {
            let _ = ctx.emitter.app.emit("aexus://data-changed", &changed);
        }
        let links = extract_deep_links(&safe_args, &stdout);
        ("success".to_owned(), tool_summary, links)
    } else if exit_code == 3 || stderr.contains("POLICY_DENIED") {
        ("denied".to_owned(), tool_summary, Vec::new())
    } else {
        ("error".to_owned(), tool_summary, Vec::new())
    };

    let preview_output = if !stdout.trim().is_empty() {
        Some(truncate_chars(&stdout, 2000))
    } else if !stderr.trim().is_empty() {
        Some(truncate_chars(&stderr, 2000))
    } else {
        None
    };

    ctx.accumulator.record_tool_completed(
        &tool_id,
        &summary_done,
        preview_output.clone(),
        &status,
        &deep_links,
    );
    ctx.emitter.emit_tool_completed(
        tool_id,
        tool_name,
        summary_done,
        preview_output,
        status,
        deep_links,
    );

    let resp = BrokerResponse {
        exit_code,
        stdout,
        stderr,
    };
    let mut encoded = serde_json::to_string(&resp)?;
    encoded.push('\n');
    write_half.write_all(encoded.as_bytes()).await?;
    write_half.flush().await?;
    Ok(())
}

fn truncate_chars(text: &str, max_chars: usize) -> String {
    let trimmed = text.trim();
    let mut out: String = trimmed.chars().take(max_chars).collect();
    if trimmed.chars().count() > max_chars {
        out.push('…');
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sanitize_forwarded_args_strips_db_sock_and_duplicate_offline() {
        let input: Vec<String> = vec![
            "--db",
            "/tmp/evil.sqlite",
            "--offline",
            "doc",
            "info",
            "doc-1",
            "--database=/tmp/other.sqlite",
            "--sock",
            "/tmp/sock",
            "--socket=/tmp/s2",
            "--offline",
            "--json",
        ]
        .into_iter()
        .map(String::from)
        .collect();
        assert_eq!(
            sanitize_forwarded_args(&input),
            vec!["doc", "info", "doc-1", "--json"]
        );
    }

    #[cfg(unix)]
    #[tokio::test]
    async fn run_child_kills_process_on_timeout_and_on_client_disconnect() {
        let mut cmd_timeout = Command::new("/bin/sleep");
        cmd_timeout
            .arg("60")
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .kill_on_drop(true);
        let (_client_a, server_a) = tokio::io::duplex(128);
        let mut reader_a = BufReader::new(server_a);
        let start = std::time::Instant::now();
        let err = run_child_with_timeout_and_disconnect(
            cmd_timeout,
            None,
            &mut reader_a,
            Duration::from_millis(120),
        )
        .await
        .expect_err("sleeping child must time out");
        assert!(
            start.elapsed() < Duration::from_secs(3),
            "timeout must trigger promptly, elapsed={:?}",
            start.elapsed()
        );
        assert!(err.to_string().contains("timed out"), "unexpected err: {err}");

        let mut cmd_disc = Command::new("/bin/sleep");
        cmd_disc
            .arg("60")
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .kill_on_drop(true);
        let (client_b, server_b) = tokio::io::duplex(128);
        let mut reader_b = BufReader::new(server_b);
        tokio::spawn(async move {
            tokio::time::sleep(Duration::from_millis(80)).await;
            drop(client_b);
        });
        let start_disc = std::time::Instant::now();
        let disc_err = run_child_with_timeout_and_disconnect(
            cmd_disc,
            None,
            &mut reader_b,
            Duration::from_secs(30),
        )
        .await
        .expect_err("client disconnect must abort sleeping child");
        assert!(
            start_disc.elapsed() < Duration::from_secs(3),
            "disconnect cleanup must trigger promptly, elapsed={:?}",
            start_disc.elapsed()
        );
        assert!(
            disc_err.to_string().contains("disconnected"),
            "unexpected err: {disc_err}"
        );
    }
}
