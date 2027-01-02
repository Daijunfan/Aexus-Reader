use aexus_core::db::AiDeepLink;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::collections::HashMap;

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum ParsedStreamEvent {
    SessionId(String),
    TextDelta(String),
    ReasoningDelta(String),
    ToolStarted {
        tool_id: String,
        tool_name: String,
        tool_summary: String,
        command: Option<String>,
    },
    ToolCompleted {
        tool_id: String,
        tool_name: String,
        tool_summary: String,
        output: Option<String>,
        status: String,
        deep_links: Vec<AiDeepLink>,
    },
    Error(String),
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AiDataChangedEvent {
    pub domains: Vec<String>,
    pub document_id: Option<String>,
    pub study_set_id: Option<String>,
}

pub(crate) struct StreamParser {
    engine_kind: String,
    emitted_partial_text: bool,
    emitted_any_text: bool,
    emitted_partial_reasoning: bool,
    codex_item_texts: HashMap<String, String>,
    tool_names: HashMap<String, (String, String)>,
}

impl StreamParser {
    pub(crate) fn new(engine_kind: impl Into<String>) -> Self {
        Self {
            engine_kind: engine_kind.into(),
            emitted_partial_text: false,
            emitted_any_text: false,
            emitted_partial_reasoning: false,
            codex_item_texts: HashMap::new(),
            tool_names: HashMap::new(),
        }
    }

    fn is_structured_json_protocol(&self) -> bool {
        matches!(
            self.engine_kind.as_str(),
            "codex" | "claude" | "agy" | "pi" | "kilocode" | "cline" | "deepseekharness"
        )
    }

    pub(crate) fn parse_line(&mut self, raw_line: &str) -> Vec<ParsedStreamEvent> {
        let trimmed = raw_line.trim();
        if trimmed.is_empty() {
            return Vec::new();
        }
        let Ok(value) = serde_json::from_str::<Value>(trimmed) else {
            if self.is_structured_json_protocol() && trimmed.starts_with('{') {
                return vec![ParsedStreamEvent::Error(
                    "AI 协议输出被截断或 JSON 格式不完整".into(),
                )];
            }
            return vec![ParsedStreamEvent::TextDelta(format!("{raw_line}\n"))];
        };
        match self.engine_kind.as_str() {
            "codex" => self.parse_codex(&value),
            "claude" | "agy" => self.parse_claude_like(&value),
            "pi" => self.parse_pi(&value),
            "kilocode" => self.parse_kilo(&value),
            "cline" => self.parse_cline(&value),
            "deepseekharness" => self.parse_dsh(&value),
            _ => self.parse_generic_json(&value, raw_line),
        }
    }

    fn parse_codex(&mut self, v: &Value) -> Vec<ParsedStreamEvent> {
        let mut out = Vec::new();
        let kind = v["type"].as_str().unwrap_or("");
        if kind == "thread.started" {
            if let Some(tid) = v["thread_id"].as_str() {
                out.push(ParsedStreamEvent::SessionId(tid.to_owned()));
            }
            return out;
        }
        if matches!(kind, "item.started" | "item.updated" | "item.completed") {
            let item = &v["item"];
            let item_id = item["id"].as_str().unwrap_or("codex-item").to_owned();
            let item_type = item["type"].as_str().unwrap_or("");
            match item_type {
                "agent_message" | "message" => {
                    if let Some(text) = extract_codex_text(item) {
                        let prev = self.codex_item_texts.get(&item_id).map(String::as_str).unwrap_or("");
                        let delta = utf8_safe_suffix(prev, &text);
                        self.codex_item_texts.insert(item_id, text);
                        if !delta.is_empty() {
                            out.push(ParsedStreamEvent::TextDelta(delta));
                        }
                    }
                }
                "reasoning" => {
                    if let Some(text) = extract_codex_text(item) {
                        let key = format!("r:{item_id}");
                        let prev = self.codex_item_texts.get(&key).map(String::as_str).unwrap_or("");
                        let delta = utf8_safe_suffix(prev, &text);
                        self.codex_item_texts.insert(key, text);
                        if !delta.is_empty() {
                            out.push(ParsedStreamEvent::ReasoningDelta(delta));
                        }
                    }
                }
                "command_execution" | "mcp_tool_call" => {
                    let cmd = item["command"]
                        .as_str()
                        .or_else(|| item["tool"].as_str())
                        .map(str::to_owned);
                    if cmd.as_deref().is_some_and(is_brokered_aexus_command) {
                        return out;
                    }
                    let tool_name = item["tool"]
                        .as_str()
                        .unwrap_or("shell")
                        .to_owned();
                    let summary = cmd
                        .as_deref()
                        .map(|c| format!("执行命令: {}", truncate_inline(c, 64)))
                        .unwrap_or_else(|| format!("调用工具 {tool_name}"));
                    if kind == "item.started" {
                        self.tool_names
                            .insert(item_id.clone(), (tool_name.clone(), summary.clone()));
                        out.push(ParsedStreamEvent::ToolStarted {
                            tool_id: item_id,
                            tool_name,
                            tool_summary: summary,
                            command: cmd,
                        });
                    } else if kind == "item.completed" {
                        let output = item["aggregated_output"]
                            .as_str()
                            .or_else(|| item["output"].as_str())
                            .map(|s| truncate_inline(s, 1200));
                        let exit = item["exit_code"].as_i64().unwrap_or(0);
                        let status = if exit == 3 {
                            "denied"
                        } else if exit == 0 {
                            "success"
                        } else {
                            "error"
                        };
                        out.push(ParsedStreamEvent::ToolCompleted {
                            tool_id: item_id,
                            tool_name,
                            tool_summary: summary,
                            output,
                            status: status.into(),
                            deep_links: Vec::new(),
                        });
                    }
                }
                _ => {}
            }
            return out;
        }
        if kind == "turn.failed" || kind == "error" {
            let msg = v["error"]["message"]
                .as_str()
                .or_else(|| v["message"].as_str())
                .unwrap_or("Codex 执行失败");
            out.push(ParsedStreamEvent::Error(msg.to_owned()));
        }
        out
    }

    fn parse_claude_like(&mut self, v: &Value) -> Vec<ParsedStreamEvent> {
        let mut out = Vec::new();
        if let Some(sid) = v["session_id"]
            .as_str()
            .or_else(|| v["sessionId"].as_str())
            .or_else(|| v["conversation_id"].as_str())
        {
            if !sid.is_empty() {
                out.push(ParsedStreamEvent::SessionId(sid.to_owned()));
            }
        }
        let kind = v["type"].as_str().unwrap_or("");
        match kind {
            "stream_event" => {
                let ev = &v["event"];
                let ev_type = ev["type"].as_str().unwrap_or("");
                if ev_type == "message_start" {
                    self.emitted_partial_text = false;
                    self.emitted_partial_reasoning = false;
                } else if ev_type == "content_block_delta" {
                    let delta = &ev["delta"];
                    match delta["type"].as_str().unwrap_or("") {
                        "text_delta" => {
                            if let Some(text) = delta["text"].as_str() {
                                self.emitted_partial_text = true;
                                if !text.is_empty() {
                                    self.emitted_any_text = true;
                                }
                                out.push(ParsedStreamEvent::TextDelta(text.to_owned()));
                            }
                        }
                        "thinking_delta" => {
                            if let Some(text) = delta["thinking"].as_str() {
                                self.emitted_partial_reasoning = true;
                                out.push(ParsedStreamEvent::ReasoningDelta(text.to_owned()));
                            }
                        }
                        _ => {}
                    }
                } else if ev_type == "content_block_start"
                    && ev["content_block"]["type"].as_str() == Some("tool_use")
                {
                    let block = &ev["content_block"];
                    let id = block["id"].as_str().unwrap_or("tool").to_owned();
                    let name = block["name"].as_str().unwrap_or("tool").to_owned();
                    let cmd = block["input"]["command"].as_str().map(str::to_owned);
                    // Defer Bash tool_use until the complete "assistant" block carries input.command
                    // so brokered `aexus-reader` calls are deduplicated cleanly without duplicate Bash cards.
                    let defer_bash = name == "Bash" && cmd.is_none();
                    if !defer_bash && !cmd.as_deref().is_some_and(is_brokered_aexus_command) {
                        let summary = format!("调用工具 {name}");
                        self.tool_names
                            .insert(id.clone(), (name.clone(), summary.clone()));
                        out.push(ParsedStreamEvent::ToolStarted {
                            tool_id: id,
                            tool_name: name,
                            tool_summary: summary,
                            command: cmd,
                        });
                    }
                }
            }
            "assistant" => {
                if let Some(blocks) = v["message"]["content"].as_array() {
                    for block in blocks {
                        match block["type"].as_str().unwrap_or("") {
                            "text" if !self.emitted_partial_text => {
                                if let Some(text) = block["text"].as_str() {
                                    if !text.is_empty() {
                                        self.emitted_any_text = true;
                                    }
                                    out.push(ParsedStreamEvent::TextDelta(text.to_owned()));
                                }
                            }
                            "thinking" if !self.emitted_partial_reasoning => {
                                if let Some(text) = block["thinking"].as_str() {
                                    out.push(ParsedStreamEvent::ReasoningDelta(text.to_owned()));
                                }
                            }
                            "tool_use" => {
                                let id = block["id"].as_str().unwrap_or("tool").to_owned();
                                let name = block["name"].as_str().unwrap_or("tool").to_owned();
                                let cmd = block["input"]["command"].as_str().map(str::to_owned);
                                if !self.tool_names.contains_key(&id)
                                    && !cmd.as_deref().is_some_and(is_brokered_aexus_command)
                                {
                                    let summary = cmd
                                        .as_deref()
                                        .map(|c| format!("{name}: {}", truncate_inline(c, 60)))
                                        .unwrap_or_else(|| format!("调用工具 {name}"));
                                    self.tool_names
                                        .insert(id.clone(), (name.clone(), summary.clone()));
                                    out.push(ParsedStreamEvent::ToolStarted {
                                        tool_id: id,
                                        tool_name: name,
                                        tool_summary: summary,
                                        command: cmd,
                                    });
                                }
                            }
                            _ => {}
                        }
                    }
                }
                self.emitted_partial_text = false;
                self.emitted_partial_reasoning = false;
            }
            "user" => {
                if let Some(blocks) = v["message"]["content"].as_array() {
                    for block in blocks {
                        if block["type"].as_str() == Some("tool_result") {
                            let id = block["tool_use_id"].as_str().unwrap_or("").to_owned();
                            if let Some((name, summary)) = self.tool_names.remove(&id) {
                                let is_err = block["is_error"].as_bool().unwrap_or(false);
                                let content = block["content"]
                                    .as_str()
                                    .map(|s| truncate_inline(s, 1200));
                                out.push(ParsedStreamEvent::ToolCompleted {
                                    tool_id: id,
                                    tool_name: name,
                                    tool_summary: summary,
                                    output: content,
                                    status: if is_err { "error" } else { "success" }.into(),
                                    deep_links: Vec::new(),
                                });
                            }
                        }
                    }
                }
            }
            "result" => {
                if v["is_error"].as_bool().unwrap_or(false) {
                    let msg = v["result"]
                        .as_str()
                        .or_else(|| v["error"].as_str())
                        .unwrap_or("执行失败");
                    out.push(ParsedStreamEvent::Error(msg.to_owned()));
                } else if !self.emitted_any_text {
                    if let Some(res) = v["result"].as_str().filter(|s| !s.is_empty()) {
                        self.emitted_partial_text = true;
                        self.emitted_any_text = true;
                        out.push(ParsedStreamEvent::TextDelta(res.to_owned()));
                    }
                }
            }
            "text_delta" | "content_delta" => {
                if let Some(text) = v["delta"].as_str().or_else(|| v["text"].as_str()) {
                    self.emitted_partial_text = true;
                    if !text.is_empty() {
                        self.emitted_any_text = true;
                    }
                    out.push(ParsedStreamEvent::TextDelta(text.to_owned()));
                }
            }
            "error" => {
                let msg = v["error"]["message"]
                    .as_str()
                    .or_else(|| v["message"].as_str())
                    .unwrap_or("CLI 返回错误");
                out.push(ParsedStreamEvent::Error(msg.to_owned()));
            }
            _ => {}
        }
        out
    }

    fn parse_pi(&mut self, v: &Value) -> Vec<ParsedStreamEvent> {
        let mut out = Vec::new();
        let kind = v["type"].as_str().unwrap_or("");
        match kind {
            "session" => {
                if let Some(id) = v["id"].as_str() {
                    out.push(ParsedStreamEvent::SessionId(id.to_owned()));
                }
            }
            "message_update" => {
                let ev = &v["assistantMessageEvent"];
                match ev["type"].as_str().unwrap_or("") {
                    "text_delta" => {
                        if let Some(delta) = ev["delta"].as_str() {
                            self.emitted_partial_text = true;
                            out.push(ParsedStreamEvent::TextDelta(delta.to_owned()));
                        }
                    }
                    "thinking_delta" => {
                        if let Some(delta) = ev["delta"].as_str() {
                            out.push(ParsedStreamEvent::ReasoningDelta(delta.to_owned()));
                        }
                    }
                    _ => {}
                }
            }
            "tool_execution_start" => {
                let id = v["toolCallId"].as_str().unwrap_or("pi-tool").to_owned();
                let name = v["toolName"].as_str().unwrap_or("tool").to_owned();
                let cmd = v["args"]["command"].as_str().map(str::to_owned);
                if !cmd.as_deref().is_some_and(is_brokered_aexus_command) {
                    let summary = format!("调用 {name}");
                    self.tool_names
                        .insert(id.clone(), (name.clone(), summary.clone()));
                    out.push(ParsedStreamEvent::ToolStarted {
                        tool_id: id,
                        tool_name: name,
                        tool_summary: summary,
                        command: cmd,
                    });
                }
            }
            "tool_execution_end" => {
                let id = v["toolCallId"].as_str().unwrap_or("pi-tool").to_owned();
                if let Some((name, summary)) = self.tool_names.remove(&id) {
                    let is_err = v["isError"].as_bool().unwrap_or(false);
                    let output = v["result"].as_str().map(|s| truncate_inline(s, 1200));
                    out.push(ParsedStreamEvent::ToolCompleted {
                        tool_id: id,
                        tool_name: name,
                        tool_summary: summary,
                        output,
                        status: if is_err { "error" } else { "success" }.into(),
                        deep_links: Vec::new(),
                    });
                }
            }
            "error" => {
                let msg = v["message"]
                    .as_str()
                    .or_else(|| v["error"].as_str())
                    .unwrap_or("Pi 执行错误");
                out.push(ParsedStreamEvent::Error(msg.to_owned()));
            }
            _ => {}
        }
        out
    }

    fn parse_kilo(&mut self, v: &Value) -> Vec<ParsedStreamEvent> {
        let mut out = Vec::new();
        if let Some(sid) = v["sessionID"]
            .as_str()
            .or_else(|| v["session_id"].as_str())
            .or_else(|| v["sessionId"].as_str())
        {
            out.push(ParsedStreamEvent::SessionId(sid.to_owned()));
        }
        let kind = v["type"].as_str().unwrap_or("");
        match kind {
            "text" | "text_delta" | "message" => {
                if let Some(text) = v["part"]["text"]
                    .as_str()
                    .or_else(|| v["delta"].as_str())
                    .or_else(|| v["text"].as_str())
                {
                    out.push(ParsedStreamEvent::TextDelta(text.to_owned()));
                }
            }
            "reasoning" | "thinking" => {
                if let Some(text) = v["part"]["text"]
                    .as_str()
                    .or_else(|| v["text"].as_str())
                    .or_else(|| v["delta"].as_str())
                {
                    out.push(ParsedStreamEvent::ReasoningDelta(text.to_owned()));
                }
            }
            "tool_use" | "tool" => {
                let part = &v["part"];
                let id = part["callID"]
                    .as_str()
                    .or_else(|| v["id"].as_str())
                    .unwrap_or("kilo-tool")
                    .to_owned();
                let name = part["tool"]
                    .as_str()
                    .or_else(|| v["name"].as_str())
                    .unwrap_or("tool")
                    .to_owned();
                let cmd = part["state"]["input"]["command"]
                    .as_str()
                    .map(str::to_owned);
                if cmd.as_deref().is_some_and(is_brokered_aexus_command) {
                    return out;
                }
                let state_status = part["state"]["status"].as_str().unwrap_or("running");
                let summary = format!("调用 {name}");
                if state_status == "completed" || state_status == "error" {
                    let output = part["state"]["output"]
                        .as_str()
                        .map(|s| truncate_inline(s, 1200));
                    out.push(ParsedStreamEvent::ToolCompleted {
                        tool_id: id,
                        tool_name: name,
                        tool_summary: summary,
                        output,
                        status: if state_status == "error" {
                            "error"
                        } else {
                            "success"
                        }
                        .into(),
                        deep_links: Vec::new(),
                    });
                } else {
                    out.push(ParsedStreamEvent::ToolStarted {
                        tool_id: id,
                        tool_name: name,
                        tool_summary: summary,
                        command: cmd,
                    });
                }
            }
            "error" => {
                let msg = v["error"]["message"]
                    .as_str()
                    .or_else(|| v["message"].as_str())
                    .unwrap_or("Kilo Code 执行失败");
                out.push(ParsedStreamEvent::Error(msg.to_owned()));
            }
            _ => {}
        }
        out
    }

    fn parse_cline(&mut self, v: &Value) -> Vec<ParsedStreamEvent> {
        let mut out = Vec::new();
        if let Some(sid) = v["sessionId"]
            .as_str()
            .or_else(|| v["taskId"].as_str())
            .or_else(|| v["session_id"].as_str())
        {
            out.push(ParsedStreamEvent::SessionId(sid.to_owned()));
        }
        let kind = v["type"].as_str().unwrap_or("");
        let say = v["say"].as_str().unwrap_or("");
        if kind == "error" || say == "error" {
            let msg = v["text"]
                .as_str()
                .or_else(|| v["error"].as_str())
                .unwrap_or("Cline 执行错误");
            out.push(ParsedStreamEvent::Error(msg.to_owned()));
            return out;
        }
        if say == "reasoning" || kind == "reasoning" {
            if let Some(text) = v["text"].as_str().or_else(|| v["delta"].as_str()) {
                out.push(ParsedStreamEvent::ReasoningDelta(text.to_owned()));
            }
            return out;
        }
        if let Some(text) = v["delta"]
            .as_str()
            .or_else(|| v["text"].as_str())
            .or_else(|| v["content"].as_str())
        {
            if !text.is_empty() {
                out.push(ParsedStreamEvent::TextDelta(text.to_owned()));
            }
        }
        out
    }

    fn parse_dsh(&mut self, v: &Value) -> Vec<ParsedStreamEvent> {
        let mut out = Vec::new();
        if let Some(sid) = v["session_id"]
            .as_str()
            .or_else(|| v["sessionId"].as_str())
        {
            out.push(ParsedStreamEvent::SessionId(sid.to_owned()));
        }
        match v["type"].as_str().unwrap_or("") {
            "text_delta" | "text" | "content" | "message" => {
                if let Some(text) = v["delta"]
                    .as_str()
                    .or_else(|| v["text"].as_str())
                    .or_else(|| v["content"].as_str())
                {
                    out.push(ParsedStreamEvent::TextDelta(text.to_owned()));
                }
            }
            "reasoning_delta" | "reasoning" | "thinking" => {
                if let Some(text) = v["delta"]
                    .as_str()
                    .or_else(|| v["text"].as_str())
                    .or_else(|| v["thinking"].as_str())
                {
                    out.push(ParsedStreamEvent::ReasoningDelta(text.to_owned()));
                }
            }
            "tool_start" | "tool_call" => {
                let id = v["id"].as_str().unwrap_or("dsh-tool").to_owned();
                let name = v["name"].as_str().unwrap_or("tool").to_owned();
                let cmd = v["command"].as_str().map(str::to_owned);
                if !cmd.as_deref().is_some_and(is_brokered_aexus_command) {
                    out.push(ParsedStreamEvent::ToolStarted {
                        tool_id: id,
                        tool_name: name.clone(),
                        tool_summary: format!("调用 {name}"),
                        command: cmd,
                    });
                }
            }
            "tool_end" | "tool_result" => {
                let id = v["id"].as_str().unwrap_or("dsh-tool").to_owned();
                let name = v["name"].as_str().unwrap_or("tool").to_owned();
                let is_err = v["isError"].as_bool().unwrap_or(false);
                let output = v["output"].as_str().map(|s| truncate_inline(s, 1200));
                out.push(ParsedStreamEvent::ToolCompleted {
                    tool_id: id,
                    tool_name: name.clone(),
                    tool_summary: format!("调用 {name}"),
                    output,
                    status: if is_err { "error" } else { "success" }.into(),
                    deep_links: Vec::new(),
                });
            }
            "error" => {
                let msg = v["message"]
                    .as_str()
                    .or_else(|| v["error"].as_str())
                    .unwrap_or("DeepSeek Harness 执行失败");
                out.push(ParsedStreamEvent::Error(msg.to_owned()));
            }
            _ => {}
        }
        out
    }

    fn parse_generic_json(&mut self, v: &Value, raw_line: &str) -> Vec<ParsedStreamEvent> {
        if let Some(text) = v["delta"]
            .as_str()
            .or_else(|| v["text"].as_str())
            .or_else(|| v["content"].as_str())
        {
            return vec![ParsedStreamEvent::TextDelta(text.to_owned())];
        }
        vec![ParsedStreamEvent::TextDelta(format!("{raw_line}\n"))]
    }
}

fn utf8_safe_suffix(prev: &str, next: &str) -> String {
    if let Some(rest) = next.strip_prefix(prev) {
        return rest.to_owned();
    }
    let common_bytes: usize = prev
        .chars()
        .zip(next.chars())
        .take_while(|(a, b)| a == b)
        .map(|(a, _)| a.len_utf8())
        .sum();
    if next.is_char_boundary(common_bytes) && common_bytes < next.len() {
        next[common_bytes..].to_owned()
    } else {
        String::new()
    }
}

fn extract_codex_text(item: &Value) -> Option<String> {
    if let Some(s) = item["text"].as_str() {
        return Some(s.to_owned());
    }
    if let Some(arr) = item["content"].as_array() {
        let mut combined = String::new();
        for part in arr {
            if let Some(s) = part["text"].as_str() {
                combined.push_str(s);
            }
        }
        if !combined.is_empty() {
            return Some(combined);
        }
    }
    None
}

fn is_brokered_aexus_command(cmd: &str) -> bool {
    cmd.contains("aexus-reader")
}

fn truncate_inline(text: &str, max_chars: usize) -> String {
    let trimmed = text.trim();
    let mut out: String = trimmed.chars().take(max_chars).collect();
    if trimmed.chars().count() > max_chars {
        out.push('…');
    }
    out
}

fn is_help_query(args: &[String], positional: &[&str]) -> bool {
    args.iter().any(|a| a == "--help" || a == "-h") || positional.first() == Some(&"help")
}

pub(crate) fn summarize_aexus_command(args: &[String]) -> (String, String) {
    let positional: Vec<&str> = args
        .iter()
        .map(String::as_str)
        .filter(|a| !a.starts_with('-'))
        .collect();
    let group = positional.first().copied().unwrap_or("aexus-reader");
    let sub = positional.get(1).copied().unwrap_or("");
    let tool_name = if sub.is_empty() {
        group.to_owned()
    } else {
        format!("{group} {sub}")
    };
    if is_help_query(args, &positional) {
        return (tool_name.clone(), format!("查看 {tool_name} 帮助"));
    }
    let summary = match (group, sub) {
        ("doc" | "document" | "book", "page-text" | "text" | "pages") => {
            if let Some(range) = positional.get(3) {
                format!("读取页面 ({range})")
            } else {
                "读取文档页面文本".into()
            }
        }
        ("doc" | "document" | "book", "info") => "获取文档信息".into(),
        ("doc" | "document" | "book", "list") => "列出文库文档".into(),
        ("doc" | "document" | "book", "toc") => {
            if args.iter().any(|a| a == "--import-to-mindmap" || a == "--import-map") {
                "将文档目录导入脑图".into()
            } else {
                "读取文档目录".into()
            }
        }
        ("doc" | "document" | "book", "toc-replace" | "toc-add" | "toc-rename" | "toc-delete" | "toc-indent" | "toc-outdent" | "toc-reset") => {
            "更新文档目录".into()
        }
        ("doc" | "document" | "book", "annotation") => "操作文档批注".into(),
        ("doc" | "document" | "book", "note") => "操作扩展笔记".into(),
        ("doc" | "document" | "book", "ocr" | "render-page") => "渲染 / OCR 文档页面".into(),
        ("search" | "find", _) => "检索文库内容".into(),
        ("excerpt" | "ex" | "excerpts", "create" | "create-text" | "create-rect" | "create-clip") => {
            "创建摘录".into()
        }
        ("excerpt" | "ex" | "excerpts", "list" | "get") => "查看摘录".into(),
        ("excerpt" | "ex" | "excerpts", _) => "更新摘录".into(),
        ("mindmap" | "node" | "map" | "card" | "outline", "import-tree" | "import") => {
            "批量导入脑图树".into()
        }
        ("mindmap" | "node" | "map" | "card" | "outline", "node-create" | "create" | "add") => {
            "创建脑图节点".into()
        }
        ("mindmap" | "node" | "map" | "card" | "outline", "tree" | "list" | "get" | "stats" | "filter") => {
            "读取脑图结构".into()
        }
        ("mindmap" | "node" | "map" | "card" | "outline" | "frame" | "link", _) => {
            "编辑脑图结构".into()
        }
        ("study" | "studyset" | "ss", "create") => "创建学习集".into(),
        ("study" | "studyset" | "ss", "attach-doc" | "detach-doc") => "调整学习集文档".into(),
        ("study" | "studyset" | "ss", "list" | "info") => "查看学习集".into(),
        ("study" | "studyset" | "ss", _) => "更新学习集".into(),
        ("review" | "srs" | "flashcard", "sync" | "generate-from-study" | "rate") => {
            "更新复习卡片".into()
        }
        ("review" | "srs" | "flashcard", _) => "查看复习状态".into(),
        _ => format!("执行 {tool_name}"),
    };
    (tool_name, summary)
}

pub(crate) fn infer_data_changed(args: &[String], stdout: &str) -> Option<AiDataChangedEvent> {
    let positional: Vec<&str> = args
        .iter()
        .map(String::as_str)
        .filter(|a| !a.starts_with('-'))
        .collect();
    if is_help_query(args, &positional) {
        return None;
    }
    let group = positional.first().copied().unwrap_or("");
    let sub = positional.get(1).copied().unwrap_or("");

    let mut domains: Vec<String> = Vec::new();
    match (group, sub) {
        ("doc" | "document" | "book", "toc")
            if args
                .iter()
                .any(|a| a == "--import-to-mindmap" || a == "--import-map") =>
        {
            domains.push("mindmap".into());
            domains.push("library".into());
        }
        (
            "doc" | "document" | "book",
            "toc-add" | "toc-rename" | "toc-delete" | "toc-indent" | "toc-outdent" | "toc-reset"
            | "toc-replace",
        ) => {
            domains.push("toc".into());
        }
        ("doc" | "document" | "book", "annotation")
            if !matches!(positional.get(2).copied(), Some("list" | "get")) =>
        {
            domains.push("annotations".into());
        }
        ("doc" | "document" | "book", "note")
            if !matches!(positional.get(2).copied(), Some("list" | "get" | "export")) =>
        {
            domains.push("notes".into());
        }
        (
            "doc" | "document" | "book",
            "rename" | "move" | "pin" | "unpin" | "smart-crop" | "restore" | "delete" | "notebook"
            | "tag" | "tags" | "tag-add" | "tag-remove" | "tag-set" | "tag-clear",
        ) => {
            domains.push("library".into());
        }
        ("doc" | "document" | "book", "bookmark") => {
            domains.push("library".into());
            domains.push("toc".into());
        }
        ("doc" | "document" | "book", "fold")
            if !matches!(positional.get(2).copied(), Some("list" | "export")) =>
        {
            domains.push("toc".into());
        }
        ("library" | "lib" | "shelf", "restore-trash" | "empty-trash" | "purge-trash" | "clean-trash") => {
            domains.push("library".into());
        }
        ("excerpt" | "ex" | "excerpts", s) if !matches!(s, "list" | "get" | "jump-source") => {
            domains.push("excerpts".into());
            domains.push("mindmap".into());
        }
        ("mindmap" | "node" | "map" | "card" | "outline", s)
            if !matches!(s, "tree" | "list" | "filter" | "stats" | "get" | "verify-linkage") =>
        {
            domains.push("mindmap".into());
        }
        ("frame" | "link", s) if s != "list" && s != "ls" => {
            domains.push("mindmap".into());
        }
        ("study" | "studyset" | "ss", s)
            if !matches!(s, "list" | "info" | "verify-linkage" | "state") =>
        {
            domains.push("library".into());
            domains.push("mindmap".into());
        }
        ("folder" | "folders", s) if s != "list" => {
            domains.push("library".into());
        }
        (
            "review" | "srs" | "flashcard",
            "sync" | "generate-from-study" | "refresh" | "rate" | "reset-deck" | "delete" | "undo",
        ) => {
            domains.push("review".into());
        }
        ("undo" | "redo", _) => {
            domains.extend(["library".into(), "excerpts".into(), "mindmap".into(), "toc".into()]);
        }
        _ => {}
    }
    if domains.is_empty() {
        return None;
    }

    let parsed: Option<Value> = serde_json::from_str(stdout.trim()).ok();
    let document_id = parsed
        .as_ref()
        .and_then(|v| {
            v["documentID"]
                .as_str()
                .or_else(|| v["documentId"].as_str())
                .or_else(|| v["excerpt"]["documentID"].as_str())
                .or_else(|| {
                    if matches!(group, "doc" | "document" | "book") {
                        v["id"].as_str()
                    } else {
                        None
                    }
                })
        })
        .map(str::to_owned)
        .or_else(|| find_flag_value(args, &["--doc", "--document", "-d"]));
    let study_set_id = parsed
        .as_ref()
        .and_then(|v| {
            v["studySetID"]
                .as_str()
                .or_else(|| v["studySetId"].as_str())
                .or_else(|| v["studySet"]["id"].as_str())
                .or_else(|| {
                    if matches!(group, "study" | "studyset" | "ss") {
                        v["id"].as_str()
                    } else {
                        None
                    }
                })
        })
        .map(str::to_owned)
        .or_else(|| find_flag_value(args, &["--studyset", "--study-set", "-s"]));

    Some(AiDataChangedEvent {
        domains,
        document_id,
        study_set_id,
    })
}

pub(crate) fn extract_deep_links(args: &[String], stdout: &str) -> Vec<AiDeepLink> {
    let Ok(v) = serde_json::from_str::<Value>(stdout.trim()) else {
        return Vec::new();
    };
    let positional: Vec<&str> = args
        .iter()
        .map(String::as_str)
        .filter(|a| !a.starts_with('-'))
        .collect();
    let group = positional.first().copied().unwrap_or("");
    let sub = positional.get(1).copied().unwrap_or("");

    let mut links = Vec::new();
    match (group, sub) {
        (
            "doc" | "document" | "book",
            "toc-replace" | "toc-add" | "toc-rename" | "toc-delete" | "toc-reset",
        ) => {
            if let Some(doc_id) = v["documentID"]
                .as_str()
                .map(str::to_owned)
                .or_else(|| positional.get(2).map(|s| (*s).to_owned()))
            {
                links.push(AiDeepLink {
                    kind: "toc".into(),
                    label: "查看目录".into(),
                    document_id: Some(doc_id),
                    page_index: None,
                    study_set_id: None,
                    node_id: None,
                });
            }
        }
        ("doc" | "document" | "book", "page-text" | "text" | "pages") => {
            let item = if let Some(arr) = v.as_array() {
                arr.first()
            } else {
                Some(&v)
            };
            if let Some(item) = item {
                if let (Some(doc_id), Some(page)) =
                    (item["documentID"].as_str(), item["pageIndex"].as_i64())
                {
                    links.push(AiDeepLink {
                        kind: "document".into(),
                        label: format!("跳至 P.{}", page + 1),
                        document_id: Some(doc_id.to_owned()),
                        page_index: Some(page as i32),
                        study_set_id: None,
                        node_id: None,
                    });
                }
            }
        }
        ("excerpt" | "ex" | "excerpts", "create" | "create-text" | "create-rect") => {
            let ex = if v.get("excerpt").is_some() {
                &v["excerpt"]
            } else {
                &v
            };
            if let (Some(doc_id), Some(page)) =
                (ex["documentID"].as_str(), ex["pageIndex"].as_i64())
            {
                links.push(AiDeepLink {
                    kind: "document".into(),
                    label: format!("跳至摘录 P.{}", page + 1),
                    document_id: Some(doc_id.to_owned()),
                    page_index: Some(page as i32),
                    study_set_id: ex["studySetID"]
                        .as_str()
                        .filter(|s| !s.is_empty())
                        .map(str::to_owned),
                    node_id: ex["linkedNodeID"].as_str().map(str::to_owned),
                });
            }
        }
        ("study" | "studyset" | "ss", "create" | "attach-doc" | "clone" | "merge") => {
            let sid = v["studySet"]["id"]
                .as_str()
                .or_else(|| v["id"].as_str())
                .map(str::to_owned);
            if let Some(sid) = sid {
                links.push(AiDeepLink {
                    kind: "study".into(),
                    label: "打开学习集".into(),
                    document_id: None,
                    page_index: None,
                    study_set_id: Some(sid),
                    node_id: None,
                });
            }
        }
        ("mindmap" | "node" | "map" | "card" | "outline", "import-tree" | "import" | "node-create" | "create" | "add") => {
            let sid = v["studySetID"]
                .as_str()
                .map(str::to_owned)
                .or_else(|| find_flag_value(args, &["--studyset", "--study-set"]));
            let node_id = v["rootNodeIDs"]
                .as_array()
                .and_then(|arr| arr.first())
                .and_then(Value::as_str)
                .or_else(|| v["id"].as_str())
                .map(str::to_owned);
            let node_title = find_flag_value(args, &["--title", "-t"])
                .or_else(|| v["title"].as_str().map(str::to_owned))
                .map(|t| t.trim().to_owned())
                .filter(|t| !t.is_empty());
            let label = match node_title {
                Some(title) => format!("定位：{}", truncate_inline(&title, 14)),
                None => "定位脑图".into(),
            };
            if sid.is_some() {
                links.push(AiDeepLink {
                    kind: "mindmap".into(),
                    label,
                    document_id: None,
                    page_index: None,
                    study_set_id: sid,
                    node_id,
                });
            }
        }
        _ => {}
    }
    links
}

fn find_flag_value(args: &[String], flags: &[&str]) -> Option<String> {
    for (idx, arg) in args.iter().enumerate() {
        for flag in flags {
            if arg == flag {
                if let Some(next) = args.get(idx + 1) {
                    return Some(next.clone());
                }
            } else if let Some(rest) = arg.strip_prefix(&format!("{flag}=")) {
                return Some(rest.to_owned());
            }
        }
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_codex_jsonl_thread_text_and_reasoning() {
        let mut p = StreamParser::new("codex");
        assert_eq!(
            p.parse_line(r#"{"type":"thread.started","thread_id":"th-123"}"#),
            vec![ParsedStreamEvent::SessionId("th-123".into())]
        );
        assert_eq!(
            p.parse_line(
                r#"{"type":"item.updated","item":{"id":"m1","type":"agent_message","text":"Hello"}}"#
            ),
            vec![ParsedStreamEvent::TextDelta("Hello".into())]
        );
        assert_eq!(
            p.parse_line(
                r#"{"type":"item.completed","item":{"id":"m1","type":"agent_message","text":"Hello world"}}"#
            ),
            vec![ParsedStreamEvent::TextDelta(" world".into())]
        );
        assert_eq!(
            p.parse_line(
                r#"{"type":"item.completed","item":{"id":"r1","type":"reasoning","text":"Step 1"}}"#
            ),
            vec![ParsedStreamEvent::ReasoningDelta("Step 1".into())]
        );
    }

    #[test]
    fn parses_claude_stream_json_without_duplicate_text() {
        let mut p = StreamParser::new("claude");
        let evs = p.parse_line(r#"{"type":"system","session_id":"cl-42"}"#);
        assert_eq!(evs, vec![ParsedStreamEvent::SessionId("cl-42".into())]);
        let evs = p.parse_line(
            r#"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"Hi"}}}"#,
        );
        assert_eq!(evs, vec![ParsedStreamEvent::TextDelta("Hi".into())]);
        let evs = p.parse_line(
            r#"{"type":"assistant","message":{"content":[{"type":"text","text":"Hi"}]}}"#,
        );
        assert!(evs.is_empty(), "assistant snapshot must not duplicate deltas");
        let turn2 = p.parse_line(
            r#"{"type":"assistant","message":{"content":[{"type":"text","text":"Second turn after tool"}]}}"#,
        );
        assert_eq!(
            turn2,
            vec![ParsedStreamEvent::TextDelta("Second turn after tool".into())]
        );
        let trailing_result = p.parse_line(
            r#"{"type":"result","is_error":false,"result":"Second turn after tool"}"#,
        );
        assert!(
            trailing_result.is_empty(),
            "trailing result event must never duplicate already-emitted Claude text"
        );
    }

    #[test]
    fn claude_single_turn_stream_plus_assistant_plus_result_emits_pong_once() {
        let mut p = StreamParser::new("claude");
        let mut collected = String::new();
        for line in [
            r#"{"type":"stream_event","event":{"type":"message_start"}}"#,
            r#"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"PONG"}}}"#,
            r#"{"type":"assistant","message":{"content":[{"type":"text","text":"PONG"}]}}"#,
            r#"{"type":"result","is_error":false,"result":"PONG"}"#,
        ] {
            for ev in p.parse_line(line) {
                if let ParsedStreamEvent::TextDelta(t) = ev {
                    collected.push_str(&t);
                }
            }
        }
        assert_eq!(collected, "PONG");

        // Fallback when only a trailing result event is received (no prior deltas/assistant text).
        let mut fallback = StreamParser::new("claude");
        assert_eq!(
            fallback.parse_line(r#"{"type":"result","is_error":false,"result":"ONLY_RESULT"}"#),
            vec![ParsedStreamEvent::TextDelta("ONLY_RESULT".into())]
        );
    }

    #[test]
    fn codex_cjk_edits_never_panic_on_utf8_boundaries() {
        let mut p = StreamParser::new("codex");
        assert_eq!(
            p.parse_line(
                r#"{"type":"item.updated","item":{"type":"agent_message","text":"你好世界"}}"#
            ),
            vec![ParsedStreamEvent::TextDelta("你好世界".into())]
        );
        assert_eq!(
            p.parse_line(
                r#"{"type":"item.completed","item":{"type":"agent_message","text":"你好，新世界！"}}"#
            ),
            vec![ParsedStreamEvent::TextDelta("，新世界！".into())]
        );
    }

    #[test]
    fn parses_agy_pi_kilo_cline_dsh_and_custom_plain_text() {
        let mut agy = StreamParser::new("agy");
        assert_eq!(
            agy.parse_line(r#"{"type":"text_delta","sessionId":"agy-1","delta":"Alpha"}"#),
            vec![
                ParsedStreamEvent::SessionId("agy-1".into()),
                ParsedStreamEvent::TextDelta("Alpha".into()),
            ]
        );

        let mut pi = StreamParser::new("pi");
        assert_eq!(
            pi.parse_line(r#"{"type":"session","id":"pi-9"}"#),
            vec![ParsedStreamEvent::SessionId("pi-9".into())]
        );
        assert_eq!(
            pi.parse_line(
                r#"{"type":"message_update","assistantMessageEvent":{"type":"text_delta","delta":"Beta"}}"#
            ),
            vec![ParsedStreamEvent::TextDelta("Beta".into())]
        );

        let mut kilo = StreamParser::new("kilocode");
        assert_eq!(
            kilo.parse_line(r#"{"type":"text","sessionID":"k-1","part":{"text":"Gamma"}}"#),
            vec![
                ParsedStreamEvent::SessionId("k-1".into()),
                ParsedStreamEvent::TextDelta("Gamma".into()),
            ]
        );

        let mut cline = StreamParser::new("cline");
        assert_eq!(
            cline.parse_line(r#"{"type":"say","sessionId":"c-7","text":"Delta"}"#),
            vec![
                ParsedStreamEvent::SessionId("c-7".into()),
                ParsedStreamEvent::TextDelta("Delta".into()),
            ]
        );

        let mut dsh = StreamParser::new("deepseekharness");
        assert_eq!(
            dsh.parse_line(r#"{"type":"reasoning_delta","session_id":"d-2","delta":"Think"}"#),
            vec![
                ParsedStreamEvent::SessionId("d-2".into()),
                ParsedStreamEvent::ReasoningDelta("Think".into()),
            ]
        );

        let mut custom = StreamParser::new("custom");
        assert_eq!(
            custom.parse_line("Plain line output"),
            vec![ParsedStreamEvent::TextDelta("Plain line output\n".into())]
        );
    }

    #[test]
    fn infers_data_changed_and_deep_links_for_mutations() {
        let args: Vec<String> = vec![
            "mindmap".into(),
            "import-tree".into(),
            "--studyset".into(),
            "study-9".into(),
            "--json".into(),
        ];
        let stdout = r#"{"studySetID":"study-9","importedCount":4,"rootNodeIDs":["n-1"]}"#;
        let changed = infer_data_changed(&args, stdout).unwrap();
        assert_eq!(changed.domains, vec!["mindmap"]);
        assert_eq!(changed.study_set_id.as_deref(), Some("study-9"));

        let links = extract_deep_links(&args, stdout);
        assert_eq!(links.len(), 1);
        assert_eq!(links[0].kind, "mindmap");
        assert_eq!(links[0].node_id.as_deref(), Some("n-1"));

        let toc_args: Vec<String> = vec![
            "doc".into(),
            "toc-replace".into(),
            "doc-5".into(),
            "--one-based".into(),
        ];
        let toc_out = r#"{"documentID":"doc-5","count":3,"items":[]}"#;
        let toc_changed = infer_data_changed(&toc_args, toc_out).unwrap();
        assert_eq!(toc_changed.domains, vec!["toc"]);
        assert_eq!(toc_changed.document_id.as_deref(), Some("doc-5"));
        let toc_links = extract_deep_links(&toc_args, toc_out);
        assert_eq!(toc_links[0].kind, "toc");

        let help_args: Vec<String> = vec!["doc".into(), "toc-add".into(), "--help".into()];
        assert!(infer_data_changed(&help_args, "Usage: ...").is_none());
        let (_, help_summary) = summarize_aexus_command(&help_args);
        assert!(help_summary.contains("帮助"), "got {help_summary}");
    }

    #[test]
    fn malformed_json_object_from_structured_engine_emits_error_while_custom_keeps_text() {
        let mut codex = StreamParser::new("codex");
        let events = codex.parse_line(r#"{"type":"item.completed","item":{"aggregated_output":"xxx"#);
        assert!(matches!(events.as_slice(), [ParsedStreamEvent::Error(_)]));

        let mut custom = StreamParser::new("custom");
        let custom_events = custom.parse_line(r#"{"unclosed"#);
        assert_eq!(
            custom_events,
            vec![ParsedStreamEvent::TextDelta("{\"unclosed\n".into())]
        );
    }
}
