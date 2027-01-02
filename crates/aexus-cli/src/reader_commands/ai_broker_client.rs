use serde::{Deserialize, Serialize};
use std::ffi::OsString;
use std::io::{self, BufRead, BufReader, IsTerminal, Read, Write};
use std::net::TcpStream;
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

fn exec_inner(raw_args: &[OsString]) -> Result<i32, String> {
    let addr = std::env::var("AEXUS_AI_BROKER_ADDR")
        .ok()
        .map(|s| s.trim().to_owned())
        .filter(|s| !s.is_empty())
        .ok_or_else(|| "AI broker address is not configured".to_owned())?;
    let token = std::env::var("AEXUS_AI_BROKER_TOKEN")
        .ok()
        .map(|s| s.trim().to_owned())
        .filter(|s| !s.is_empty())
        .ok_or_else(|| "AI broker token is not configured".to_owned())?;

    let args: Vec<String> = raw_args
        .iter()
        .map(|a| a.to_string_lossy().into_owned())
        .collect();

    let stdin_data = if !io::stdin().is_terminal() {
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

    let mut stream = TcpStream::connect(&addr)
        .map_err(|err| format!("cannot connect to AI broker at {addr}: {err}"))?;
    let _ = stream.set_read_timeout(Some(BROKER_IO_TIMEOUT));
    let _ = stream.set_write_timeout(Some(BROKER_IO_TIMEOUT));

    let req = BrokerRequest {
        token,
        args,
        stdin: stdin_data,
    };
    let mut encoded =
        serde_json::to_string(&req).map_err(|err| format!("failed to encode request: {err}"))?;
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
    let resp: BrokerResponse = serde_json::from_str(&line)
        .map_err(|err| format!("invalid AI broker response: {err}"))?;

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
