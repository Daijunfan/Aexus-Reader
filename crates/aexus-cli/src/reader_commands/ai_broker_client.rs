use serde::{Deserialize, Serialize};
use std::ffi::OsString;
use std::io::{self, BufRead, BufReader, IsTerminal, Read, Write};
use std::net::TcpStream;
#[cfg(unix)]
use std::os::unix::net::UnixStream;
use std::time::Duration;

const MAX_BROKER_STDIN_BYTES: u64 = 16 * 1024 * 1024;
const BROKER_IO_TIMEOUT: Duration = Duration::from_secs(180);

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct BrokerRequest {
    token: String,
    args: Vec<String>,
    stdin: Option<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct BrokerResponse {
    exit_code: i32,
    stdout: String,
    stderr: String,
}

pub(super) fn run_broker_exec(raw_args: &[OsString]) -> i32 {
    match exec_inner(raw_args) {
        Ok(code) => code,
        Err(message) => {
            eprintln!("POLICY_DENIED: {message}");
            super::ai_guard::POLICY_EXIT_CODE
        }
    }
}

fn has_flag(args: &[String], flags: &[&str]) -> bool {
    args.iter().any(|arg| {
        flags
            .iter()
            .any(|f| arg == f || arg.starts_with(&format!("{f}=")))
    })
}

fn is_stdin_scan_value_flag(flag: &str) -> bool {
    matches!(
        flag,
        "--db"
            | "--database"
            | "--sock"
            | "--socket"
            | "--studyset"
            | "--study-set"
            | "--studyset-id"
            | "-s"
            | "--folder"
            | "--parent"
            | "--doc"
            | "--document"
            | "-d"
            | "--title"
            | "-t"
            | "--name"
            | "--sheet"
            | "--mode"
            | "--color"
            | "-c"
            | "--page"
            | "--pages"
            | "--tag"
            | "--tags"
            | "--text"
            | "--content"
            | "--comment"
            | "--latex"
            | "--file"
            | "--text-file"
            | "--image"
            | "--image-path"
            | "--items"
            | "--selections-file"
            | "--if-revision"
            | "--limit"
            | "-n"
            | "--sort"
            | "--format"
    )
}

fn command_consumes_stdin(args: &[String]) -> bool {
    if args.iter().any(|a| a == "--stdin") {
        return true;
    }
    for pair in args.windows(2) {
        if matches!(
            pair[0].as_str(),
            "--selections-file" | "--file" | "--text-file"
        ) && pair[1] == "-"
        {
            return true;
        }
    }
    let mut positional: Vec<&str> = Vec::new();
    let mut skip_next = false;
    for arg in args {
        if skip_next {
            skip_next = false;
            continue;
        }
        if arg == "--" {
            continue;
        }
        if arg.starts_with('-') {
            if !arg.contains('=') && is_stdin_scan_value_flag(arg) {
                skip_next = true;
            }
            continue;
        }
        positional.push(arg.as_str());
    }
    let group = positional.first().copied().unwrap_or("");
    let sub = positional.get(1).copied().unwrap_or("");
    match (group, sub) {
        ("doc" | "document" | "book" | "books" | "docs", "toc-replace") => {
            !has_flag(args, &["--items"])
        }
        (
            "mindmap" | "node" | "nodes" | "map" | "card" | "outline" | "outlines",
            "import-tree" | "import",
        ) => !has_flag(args, &["--items"]),
        ("excerpt" | "ex" | "excerpts", "create" | "create-text") => {
            !has_flag(args, &["--text"])
        }
        (
            "excerpt" | "ex" | "excerpts" | "mindmap" | "node" | "nodes" | "map" | "card"
            | "outline" | "outlines",
            "comment-add" | "comment",
        ) => {
            positional.len() <= 3
                && !has_flag(
                    args,
                    &[
                        "--text",
                        "--content",
                        "--comment",
                        "--latex",
                        "--file",
                        "--text-file",
                        "--image",
                        "--image-path",
                    ],
                )
        }
        ("doc" | "document" | "book" | "books" | "docs", "import" | "add") => {
            positional.len() <= 2
        }
        ("import", _) => positional.len() <= 1,
        _ => false,
    }
}

fn round_trip_broker<S: Read + Write>(
    stream: &mut S,
    req: &BrokerRequest,
) -> Result<BrokerResponse, String> {
    let mut encoded =
        serde_json::to_string(req).map_err(|err| format!("failed to encode request: {err}"))?;
    encoded.push('\n');
    stream
        .write_all(encoded.as_bytes())
        .map_err(|err| format!("failed to send request to AI broker: {err}"))?;
    stream
        .flush()
        .map_err(|err| format!("failed to flush AI broker stream: {err}"))?;

    let mut reader = BufReader::new(stream);
    let mut line = String::new();
    reader
        .read_line(&mut line)
        .map_err(|err| format!("failed to read AI broker response: {err}"))?;
    if line.trim().is_empty() {
        return Err("AI broker closed connection without response".into());
    }
    serde_json::from_str(&line).map_err(|err| format!("invalid AI broker response: {err}"))
}

fn exec_inner(raw_args: &[OsString]) -> Result<i32, String> {
    let addr = std::env::var("AEXUS_AI_BROKER_ADDR")
        .ok()
        .map(|s| s.trim().to_owned())
        .filter(|s| !s.is_empty());
    #[cfg(unix)]
    let unix_sock = std::env::var("AEXUS_AI_BROKER_SOCK")
        .ok()
        .map(|s| s.trim().to_owned())
        .filter(|s| !s.is_empty());
    #[cfg(not(unix))]
    let unix_sock: Option<String> = None;

    if addr.is_none() && unix_sock.is_none() {
        return Err("AI broker address is not configured".to_owned());
    }
    let token = std::env::var("AEXUS_AI_BROKER_TOKEN")
        .ok()
        .map(|s| s.trim().to_owned())
        .filter(|s| !s.is_empty())
        .ok_or_else(|| "AI broker token is not configured".to_owned())?;

    let args: Vec<String> = raw_args
        .iter()
        .map(|a| a.to_string_lossy().into_owned())
        .collect();

    let stdin_data = if !io::stdin().is_terminal() && command_consumes_stdin(&args) {
        let mut buf = Vec::new();
        io::stdin()
            .take(MAX_BROKER_STDIN_BYTES)
            .read_to_end(&mut buf)
            .map_err(|err| format!("failed to read stdin: {err}"))?;
        if buf.is_empty() {
            None
        } else {
            Some(String::from_utf8_lossy(&buf).into_owned())
        }
    } else {
        None
    };

    let req = BrokerRequest {
        token,
        args,
        stdin: stdin_data,
    };

    let resp = {
        #[cfg(unix)]
        let unix_attempt = unix_sock.as_deref().map(|path| {
            let mut stream = UnixStream::connect(path)
                .map_err(|err| format!("cannot connect to AI broker socket {path}: {err}"))?;
            let _ = stream.set_read_timeout(Some(BROKER_IO_TIMEOUT));
            let _ = stream.set_write_timeout(Some(BROKER_IO_TIMEOUT));
            round_trip_broker(&mut stream, &req)
        });
        #[cfg(not(unix))]
        let unix_attempt: Option<Result<BrokerResponse, String>> = None;

        match unix_attempt {
            Some(Ok(resp)) => resp,
            Some(Err(unix_err)) => {
                if let Some(addr) = addr.as_deref() {
                    let mut stream = TcpStream::connect(addr).map_err(|tcp_err| {
                        format!("{unix_err}; TCP fallback to {addr} failed: {tcp_err}")
                    })?;
                    let _ = stream.set_read_timeout(Some(BROKER_IO_TIMEOUT));
                    let _ = stream.set_write_timeout(Some(BROKER_IO_TIMEOUT));
                    round_trip_broker(&mut stream, &req)?
                } else {
                    return Err(unix_err);
                }
            }
            None => {
                let addr = addr
                    .as_deref()
                    .ok_or_else(|| "AI broker address is not configured".to_owned())?;
                let mut stream = TcpStream::connect(addr)
                    .map_err(|err| format!("cannot connect to AI broker at {addr}: {err}"))?;
                let _ = stream.set_read_timeout(Some(BROKER_IO_TIMEOUT));
                let _ = stream.set_write_timeout(Some(BROKER_IO_TIMEOUT));
                round_trip_broker(&mut stream, &req)?
            }
        }
    };

    if !resp.stdout.is_empty() {
        let _ = io::stdout().write_all(resp.stdout.as_bytes());
        let _ = io::stdout().flush();
    }
    if !resp.stderr.is_empty() {
        let _ = io::stderr().write_all(resp.stderr.as_bytes());
        let _ = io::stderr().flush();
    }
    Ok(resp.exit_code)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn command_consumes_stdin_avoids_blocking_non_stdin_commands() {
        let to_vec = |xs: &[&str]| xs.iter().map(|s| (*s).to_owned()).collect::<Vec<_>>();
        assert!(!command_consumes_stdin(&to_vec(&["library", "list", "--json"])));
        assert!(!command_consumes_stdin(&to_vec(&["doc", "info", "d1", "--json"])));
        assert!(!command_consumes_stdin(&to_vec(&[
            "excerpt", "create", "--doc", "d1", "--text", "hello"
        ])));
        assert!(command_consumes_stdin(&to_vec(&[
            "excerpt", "create", "--doc", "d1"
        ])));
        assert!(command_consumes_stdin(&to_vec(&[
            "doc", "toc-replace", "d1", "--one-based"
        ])));
        assert!(!command_consumes_stdin(&to_vec(&[
            "doc", "toc-replace", "d1", "--items", "[]"
        ])));
        assert!(command_consumes_stdin(&to_vec(&[
            "settings", "set", "theme", "--stdin"
        ])));
    }
}
