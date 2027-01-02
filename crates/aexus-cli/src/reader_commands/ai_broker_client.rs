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

#[derive(Debug, Deserialize)]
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
    for arg in args {
        if arg == "--" {
            break;
        }
        if flags
            .iter()
            .any(|f| arg == f || arg.starts_with(&format!("{f}=")))
        {
            return true;
        }
    }
    false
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
    let flag_slice = match args.iter().position(|a| a == "--") {
        Some(idx) => &args[..idx],
        None => args,
    };
    if flag_slice.iter().any(|a| a == "--stdin") {
        return true;
    }
    for pair in flag_slice.windows(2) {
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
    let mut after_double_dash = false;
    for arg in args {
        if after_double_dash {
            positional.push(arg.as_str());
            continue;
        }
        if skip_next {
            skip_next = false;
            continue;
        }
        if arg == "--" {
            after_double_dash = true;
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

enum BrokerTransport {
    #[cfg(unix)]
    Unix(UnixStream),
    Tcp(TcpStream),
}

fn connect_broker(unix_sock: Option<&str>, addr: Option<&str>) -> Result<BrokerTransport, String> {
    #[cfg(unix)]
    let unix_err = if let Some(path) = unix_sock {
        match UnixStream::connect(path) {
            Ok(stream) => {
                let _ = stream.set_read_timeout(Some(BROKER_IO_TIMEOUT));
                let _ = stream.set_write_timeout(Some(BROKER_IO_TIMEOUT));
                return Ok(BrokerTransport::Unix(stream));
            }
            Err(err) => Some(format!("cannot connect to AI broker socket {path}: {err}")),
        }
    } else {
        None
    };
    #[cfg(not(unix))]
    let unix_err: Option<String> = {
        let _ = unix_sock;
        None
    };

    if let Some(addr) = addr {
        let stream = TcpStream::connect(addr).map_err(|tcp_err| match unix_err {
            Some(ref uerr) => format!("{uerr}; TCP fallback to {addr} failed: {tcp_err}"),
            None => format!("cannot connect to AI broker at {addr}: {tcp_err}"),
        })?;
        let _ = stream.set_read_timeout(Some(BROKER_IO_TIMEOUT));
        let _ = stream.set_write_timeout(Some(BROKER_IO_TIMEOUT));
        return Ok(BrokerTransport::Tcp(stream));
    }

    Err(unix_err.unwrap_or_else(|| "AI broker address is not configured".to_owned()))
}

fn send_broker_request(
    unix_sock: Option<&str>,
    addr: Option<&str>,
    req: &BrokerRequest,
) -> Result<BrokerResponse, String> {
    match connect_broker(unix_sock, addr)? {
        #[cfg(unix)]
        BrokerTransport::Unix(mut stream) => round_trip_broker(&mut stream, req),
        BrokerTransport::Tcp(mut stream) => round_trip_broker(&mut stream, req),
    }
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

    let resp = send_broker_request(unix_sock.as_deref(), addr.as_deref(), &req)?;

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
        // Arguments after `--` must be treated strictly as positionals, never flags.
        assert!(!command_consumes_stdin(&to_vec(&[
            "library", "list", "--", "--stdin"
        ])));
        assert!(command_consumes_stdin(&to_vec(&[
            "excerpt", "create", "--doc", "d1", "--", "--text"
        ])));
        assert!(!command_consumes_stdin(&to_vec(&[
            "doc", "import", "--", "-dash-file.pdf"
        ])));
        assert!(!command_consumes_stdin(&to_vec(&[
            "mindmap",
            "comment-add",
            "node-1",
            "--",
            "-leading-hyphen-comment"
        ])));
    }

    #[cfg(unix)]
    #[test]
    fn unix_round_trip_error_never_falls_back_to_tcp_while_connect_error_does() {
        use std::net::TcpListener;
        use std::os::unix::net::UnixListener;
        use std::sync::{
            atomic::{AtomicUsize, Ordering},
            Arc,
        };

        let dir = tempfile::tempdir().unwrap();
        let sock_path = dir.path().join("broker.sock");
        let unix_listener = UnixListener::bind(&sock_path).unwrap();
        let tcp_listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let tcp_addr = tcp_listener.local_addr().unwrap().to_string();
        tcp_listener.set_nonblocking(true).unwrap();

        let unix_thread = std::thread::spawn(move || {
            let (mut stream, _) = unix_listener.accept().unwrap();
            let mut reader = BufReader::new(&mut stream);
            let mut req_line = String::new();
            let _ = reader.read_line(&mut req_line);
            // Simulate broker crash / disconnect after receiving a non-idempotent write request.
            drop(stream);
        });

        let req = BrokerRequest {
            token: "tok".into(),
            args: vec!["excerpt".into(), "create".into()],
            stdin: None,
        };
        let err = send_broker_request(
            Some(sock_path.to_str().unwrap()),
            Some(&tcp_addr),
            &req,
        )
        .expect_err("closed unix round-trip must return error");
        assert!(err.contains("closed connection"));
        unix_thread.join().unwrap();
        // TCP listener must NOT have received any fallback connection.
        assert!(matches!(
            tcp_listener.accept(),
            Err(e) if e.kind() == io::ErrorKind::WouldBlock
        ));

        // Now test that an unreachable Unix socket DOES fall back to TCP.
        let tcp_hits = Arc::new(AtomicUsize::new(0));
        let tcp_hits_bg = Arc::clone(&tcp_hits);
        tcp_listener.set_nonblocking(false).unwrap();
        let tcp_thread = std::thread::spawn(move || {
            let (mut stream, _) = tcp_listener.accept().unwrap();
            tcp_hits_bg.fetch_add(1, Ordering::SeqCst);
            let mut line = String::new();
            {
                let mut reader = BufReader::new(&mut stream);
                let _ = reader.read_line(&mut line);
            }
            let _ = stream.write_all(b"{\"exitCode\":0,\"stdout\":\"ok\",\"stderr\":\"\"}\n");
            let _ = stream.flush();
        });
        let missing_sock = dir.path().join("does-not-exist.sock");
        let resp = send_broker_request(
            Some(missing_sock.to_str().unwrap()),
            Some(&tcp_addr),
            &req,
        )
        .expect("connect error on unix socket must fall back to TCP");
        assert_eq!(resp.exit_code, 0);
        assert_eq!(resp.stdout, "ok");
        tcp_thread.join().unwrap();
        assert_eq!(tcp_hits.load(Ordering::SeqCst), 1);
    }
}
