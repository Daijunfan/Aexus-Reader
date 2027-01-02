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
                        .filter(|s| !s.trim().is_empty())
                        .or_else(|| v["error"].as_str().filter(|s| !s.trim().is_empty()))
                        .map(str::to_owned)
                        .or_else(|| extract_errors_array(&v["errors"]))
                        .unwrap_or_else(|| "执行失败".into());
                    out.push(ParsedStreamEvent::Error(msg));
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
        let ask = v["ask"].as_str().unwrap_or("");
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
        if say == "command" || ask == "command" {
            let cmd = v["text"].as_str().map(str::to_owned);
            if !cmd.as_deref().is_some_and(is_brokered_aexus_command) {
                let id = v["ts"]
                    .as_i64()
                    .map(|t| format!("cline-cmd-{t}"))
                    .unwrap_or_else(|| "cline-cmd".into());
                let summary = cmd
                    .as_deref()
                    .map(|c| format!("执行命令: {}", truncate_inline(c, 64)))
                    .unwrap_or_else(|| "执行命令".into());
                self.tool_names
                    .insert("cline-cmd".into(), (id.clone(), summary.clone()));
                out.push(ParsedStreamEvent::ToolStarted {
                    tool_id: id,
                    tool_name: "shell".into(),
                    tool_summary: summary,
                    command: cmd,
                });
            }
            return out;
        }
        if say == "command_output" {
            if let Some((id, summary)) = self.tool_names.remove("cline-cmd") {
                let output = v["text"].as_str().map(|s| truncate_inline(s, 1200));
                out.push(ParsedStreamEvent::ToolCompleted {
                    tool_id: id,
                    tool_name: "shell".into(),
                    tool_summary: summary,
                    output,
                    status: "success".into(),
                    deep_links: Vec::new(),
                });
            }
            return out;
        }
        let is_assistant_text = matches!(say, "text" | "completion_result")
            || (say.is_empty()
                && ask.is_empty()
                && matches!(kind, "say" | "text" | "text_delta" | "content_delta" | "message"));
        if is_assistant_text {
            if let Some(text) = v["delta"]
                .as_str()
                .or_else(|| v["text"].as_str())
                .or_else(|| v["content"].as_str())
            {
                if !text.is_empty() {
                    out.push(ParsedStreamEvent::TextDelta(text.to_owned()));
                }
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
            "tool_end" | "tool_result" => {
                let id = v["id"].as_str().unwrap_or("dsh-tool").to_owned();
                if let Some((name, summary)) = self.tool_names.remove(&id) {
                    let is_err = v["isError"].as_bool().unwrap_or(false);
                    let output = v["output"].as_str().map(|s| truncate_inline(s, 1200));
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

fn extract_errors_array(v: &Value) -> Option<String> {
    let arr = v.as_array()?;
    let parts: Vec<&str> = arr
        .iter()
        .filter_map(|item| {
            item.as_str()
                .or_else(|| item["message"].as_str())
                .or_else(|| item["error"].as_str())
        })
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .collect();
    if parts.is_empty() {
        None
    } else {
        Some(parts.join("; "))
    }
}

fn is_value_taking_flag(flag: &str) -> bool {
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
            | "--if-revision"
            | "--doc"
            | "--docs"
            | "--document"
            | "-d"
            | "--title"
            | "-t"
            | "--name"
            | "--to"
            | "--parent"
            | "--folder"
            | "--tag"
            | "--tags"
            | "--add"
            | "--remove"
            | "--set"
            | "--page"
            | "--pages"
            | "--color"
            | "-c"
            | "--text"
            | "--items"
            | "--note"
            | "--deck"
            | "--card"
            | "--cards"
            | "--id"
            | "--rating"
            | "-r"
            | "--grade"
            | "--algorithm"
            | "--algo"
            | "--scheduler"
            | "--retention"
            | "--duration-ms"
            | "--limit"
            | "-n"
            | "--sort"
            | "--search"
            | "--query"
            | "--type"
            | "--ext"
            | "--doc-format"
            | "--icon"
            | "--order"
            | "--paper"
            | "--layout"
            | "--orientation"
            | "--split"
            | "--ori"
            | "--dir"
            | "--mode"
            | "--view-mode"
            | "--style"
            | "--mindmap-style"
            | "--ratio"
            | "--from"
            | "--source"
            | "--sources"
            | "--studysets"
            | "--target"
            | "--label"
            | "--nodes"
            | "--node"
            | "--rect"
            | "--bounds"
            | "--out"
            | "--output"
            | "-o"
            | "--value"
            | "--category"
            | "--shell"
            | "--sheet"
            | "--cloze"
            | "--kind"
            | "--state"
            | "--days"
            | "--branch"
            | "--root"
            | "--due"
            | "--due-date"
            | "--front-title"
            | "--front-prompt"
            | "--back"
            | "--back-content"
            | "--cloze-markup"
            | "--question-mode"
            | "--new-name"
            | "--tab"
            | "--view"
            | "--drawer"
            | "--context"
            | "--selected-cards"
            | "--start-ms"
            | "--end-ms"
            | "--active"
            | "--if-order"
            | "--chapter"
            | "--selections-file"
            | "--excerpt"
            | "--occurrence"
            | "--occurrences"
            | "--scale"
            | "--theme"
            | "--languages"
            | "--lang"
            | "--format"
            | "--width"
            | "--points"
            | "--item"
            | "--block"
            | "--stroke"
            | "--content"
            | "--body"
            | "--comment"
            | "--file"
            | "--image-path"
            | "--notes"
            | "--position"
            | "--index"
            | "--insertion-mode"
            | "--opacity"
            | "--layer"
            | "--x"
            | "--y"
            | "--height"
            | "--collapsed"
            | "--child-mindmap"
            | "--add-tag"
            | "--remove-tag"
            | "--text-file"
            | "--max-depth"
            | "--in-days"
            | "--pin"
            | "--pinned"
            | "--enable"
            | "--enabled"
            | "--tag-add"
            | "--tag-remove"
            | "--preset"
            | "--bidirectional"
    )
}

fn canonical_group(raw: &str) -> &str {
    match raw {
        "library" | "lib" | "shelf" => "library",
        "doc" | "document" | "book" | "books" | "docs" => "doc",
        "folder" | "folders" => "folder",
        "category" | "categories" => "category",
        "study" | "studyset" | "studysets" | "ss" => "study",
        "excerpt" | "ex" | "excerpts" => "excerpt",
        "mindmap" | "node" | "nodes" | "map" | "card" => "mindmap",
        "outline" | "outlines" => "outline",
        "frame" | "frames" => "frame",
        "link" | "links" => "link",
        "review" | "srs" | "flashcard" => "review",
        "search" | "find" => "search",
        "settings" | "prefs" => "settings",
        "versions" | "version-library" => "versions",
        other => other,
    }
}

struct ParsedAexusCommand<'a> {
    raw_group: &'a str,
    group: &'a str,
    sub: &'a str,
    positional: Vec<&'a str>,
    is_help: bool,
}

fn parse_aexus_command<'a>(args: &'a [String]) -> ParsedAexusCommand<'a> {
    let mut positional: Vec<&'a str> = Vec::new();
    let mut skip_next = false;
    let mut after_double_dash = false;
    let mut is_help = false;
    for raw in args {
        let arg = raw.as_str();
        if after_double_dash {
            positional.push(arg);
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
        if arg == "--help" || arg == "-h" {
            is_help = true;
            continue;
        }
        if arg.starts_with('-') {
            if !arg.contains('=') && is_value_taking_flag(arg) {
                skip_next = true;
            }
            continue;
        }
        positional.push(arg);
    }
    if positional.first() == Some(&"help") {
        is_help = true;
    }
    let raw_group = positional.first().copied().unwrap_or("");
    let group = canonical_group(raw_group);
    let sub = positional.get(1).copied().unwrap_or("");
    ParsedAexusCommand {
        raw_group,
        group,
        sub,
        positional,
        is_help,
    }
}

fn has_any_flag(args: &[String], flags: &[&str]) -> bool {
    args.iter().any(|arg| {
        flags
            .iter()
            .any(|f| arg == f || arg.starts_with(&format!("{f}=")))
    })
}

fn is_tag_sub_mutating(args: &[String], cmd: &ParsedAexusCommand<'_>) -> bool {
    match cmd.sub {
        "tag-add" | "tag-remove" | "tag-set" | "tag-clear" => true,
        "tag" | "tags" => {
            if has_any_flag(args, &["--add", "--remove", "--rm", "--delete", "--set", "--clear"]) {
                return true;
            }
            match cmd.positional.get(3).copied() {
                None => false,
                Some(word) => !matches!(word.to_ascii_lowercase().as_str(), "list" | "ls"),
            }
        }
        _ => false,
    }
}

fn is_study_auto_add_mutating(cmd: &ParsedAexusCommand<'_>) -> bool {
    cmd.positional
        .iter()
        .skip(2)
        .any(|arg| matches!(*arg, "toggle" | "on" | "off" | "true" | "false"))
}

fn is_layout_mutating(args: &[String], cmd: &ParsedAexusCommand<'_>) -> bool {
    has_any_flag(
        args,
        &[
            "--orientation",
            "--split",
            "--ori",
            "--dir",
            "--mode",
            "--view-mode",
            "--style",
            "--mindmap-style",
            "--layout",
            "--ratio",
        ],
    ) || cmd.positional.len() >= 4
        || cmd.positional.get(2).is_some_and(|tok| {
            matches!(
                tok.to_ascii_lowercase().as_str(),
                "leftmaprightdoc"
                    | "mapleft"
                    | "rightleft"
                    | "rl"
                    | "classic"
                    | "leftdocrightmap"
                    | "docleft"
                    | "leftright"
                    | "lr"
                    | "horizontal"
                    | "topdocbottommap"
                    | "doctop"
                    | "topbottom"
                    | "tb"
                    | "vertical"
                    | "topmapbottomdoc"
                    | "maptop"
                    | "bottomtop"
                    | "bt"
                    | "split"
                    | "splitdocandmindmap"
                    | "both"
                    | "mapdoc"
                    | "docmap"
                    | "doc"
                    | "doconly"
                    | "reader"
                    | "readeronly"
                    | "map"
                    | "mindmap"
                    | "mindmaponly"
                    | "docoutline"
                    | "splitdocandoutline"
                    | "outline"
                    | "outlineonly"
                    | "treeright"
                    | "tree-right"
                    | "tree"
                    | "right"
                    | "framework"
                    | "brace"
                    | "frame"
                    | "treedown"
                    | "tree-down"
                    | "down"
                    | "org"
                    | "radial"
                    | "star"
                    | "center"
                    | "freeform"
                    | "free"
                    | "canvas"
                    | "manual"
            )
        })
}

pub(crate) fn summarize_aexus_command(args: &[String]) -> (String, String) {
    let cmd = parse_aexus_command(args);
    let display_group = if cmd.raw_group.is_empty() {
        "aexus-reader"
    } else {
        cmd.raw_group
    };
    let tool_name = if cmd.sub.is_empty() {
        display_group.to_owned()
    } else {
        format!("{display_group} {}", cmd.sub)
    };
    if cmd.is_help {
        return (tool_name.clone(), format!("查看 {tool_name} 帮助"));
    }
    let summary = match (cmd.group, cmd.sub) {
        ("library", "list") => "列出文库内容".into(),
        ("library", "stats") => "查看文库统计".into(),
        ("library", "tags") => "查看文库标签".into(),
        ("library", "folders") => "查看文件夹列表".into(),
        ("library", "studysets") => "列出学习集".into(),
        ("library", "trash") => "查看回收站".into(),
        ("library", "restore-trash") => "恢复回收站项目".into(),
        ("library", "empty-trash" | "purge-trash" | "clean-trash") => "清空回收站".into(),
        ("library", "seed-demo") => "初始化示例文库".into(),
        ("library", "search" | "find") => "检索文库内容".into(),
        ("folder", "list") => "查看文件夹列表".into(),
        ("folder", "create") => "新建文件夹".into(),
        ("folder", "rename") => "重命名文件夹".into(),
        ("folder", "move") => "移动项目到文件夹".into(),
        ("folder", "delete") => "删除文件夹".into(),
        ("category", "list") => "查看文库分类".into(),
        ("category", "create") => "新建分类".into(),
        ("category", "rename") => "重命名分类".into(),
        ("category", "move") => "移动分类".into(),
        ("category", "delete") => "删除分类".into(),
        ("doc", "page-text" | "text" | "pages") => {
            if let Some(range) = cmd.positional.get(3) {
                format!("读取页面 ({range})")
            } else {
                "读取文档页面文本".into()
            }
        }
        ("doc", "info") => "获取文档信息".into(),
        ("doc", "list") => "列出文库文档".into(),
        ("doc", "rename") => "重命名文档".into(),
        ("doc", "move") => "移动文档".into(),
        ("doc", "delete") => "删除文档".into(),
        ("doc", "restore") => "恢复文档".into(),
        ("doc", "pin") => "置顶文档".into(),
        ("doc", "unpin") => "取消置顶文档".into(),
        ("doc", "smart-crop" | "crop") => "调整智能切边".into(),
        ("doc", "bookmarks") => "查看文档书签".into(),
        ("doc", "bookmark") => "更新文档书签".into(),
        ("doc", "tag" | "tags") if !is_tag_sub_mutating(args, &cmd) => "查看文档标签".into(),
        ("doc", "tag" | "tags" | "tag-add" | "tag-remove" | "tag-set" | "tag-clear") => {
            "管理文档标签".into()
        }
        ("doc", "import" | "add") | ("import", _) => "导入文档".into(),
        ("doc", "notebook") => "新建笔记本".into(),
        ("doc", "cover") => "更新文档封面".into(),
        ("doc", "fold") => "操作页面折叠".into(),
        ("doc", "reorg") => "重组文档页面".into(),
        ("doc", "toc") => {
            if has_any_flag(args, &["--import-to-mindmap", "--import-map"]) {
                "将文档目录导入脑图".into()
            } else {
                "读取文档目录".into()
            }
        }
        (
            "doc",
            "toc-replace" | "toc-add" | "toc-rename" | "toc-delete" | "toc-indent"
            | "toc-outdent" | "toc-reset",
        ) => "更新文档目录".into(),
        ("doc", "annotation") => "操作文档批注".into(),
        ("doc", "note") => "操作扩展笔记".into(),
        ("doc", "ocr" | "ocr-image" | "render-page") => "渲染 / OCR 文档页面".into(),
        ("doc", "search" | "find") | ("search", _) => "检索文库内容".into(),
        ("excerpt", "create" | "create-text" | "create-rect" | "create-clip") => {
            "创建摘录".into()
        }
        ("excerpt", "list" | "get") => "查看摘录".into(),
        ("excerpt", "attach") => "将摘录挂载到脑图".into(),
        ("excerpt", "delete") => "删除摘录".into(),
        ("excerpt", _) => "更新摘录".into(),
        ("mindmap" | "outline", "import-tree" | "import") => "批量导入脑图树".into(),
        ("mindmap" | "outline", "node-create" | "create" | "add") => "创建脑图节点".into(),
        ("mindmap" | "outline", "tree" | "list" | "get" | "node-get" | "stats" | "filter") => {
            "读取脑图结构".into()
        }
        ("mindmap" | "outline", _) => "编辑脑图结构".into(),
        ("frame", "list" | "ls") => "查看脑图外框".into(),
        ("frame", "create" | "add") => "创建脑图外框".into(),
        ("frame", "update") => "更新脑图外框".into(),
        ("frame", "delete" | "rm") => "删除脑图外框".into(),
        ("link", "list" | "ls") => "查看脑图连线".into(),
        ("link", "create" | "add") => "创建脑图连线".into(),
        ("link", "update") => "更新脑图连线".into(),
        ("link", "delete" | "rm") => "删除脑图连线".into(),
        ("study", "create") => "创建学习集".into(),
        ("study", "attach-doc" | "detach-doc") => "调整学习集文档".into(),
        ("study", "list" | "info" | "status" | "state" | "workspace") => "查看学习集".into(),
        ("study", "restore") => "恢复学习集".into(),
        ("study", "delete") => "删除学习集".into(),
        ("study", _) => "更新学习集".into(),
        (
            "review",
            "sync" | "generate-from-study" | "generate" | "gen" | "refresh"
            | "refresh-existing" | "refresh-questions" | "rate" | "answer" | "grade"
            | "reset-deck" | "reset" | "delete" | "rm" | "undo" | "create" | "edit" | "star"
            | "reschedule" | "deck-rename" | "deck-delete" | "node-add" | "node-remove",
        ) => "更新复习卡片".into(),
        ("review", _) => "查看复习状态".into(),
        ("settings", "get" | "list") => "查看应用设置".into(),
        ("settings", "set" | "reset") => "修改应用设置".into(),
        ("undo", _) => "撤销上一步操作".into(),
        ("redo", _) => "重做操作".into(),
        ("undo-status" | "history", _) => "查看撤销历史".into(),
        _ => format!("执行 {tool_name}"),
    };
    (tool_name, summary)
}

pub(crate) fn infer_data_changed(args: &[String], stdout: &str) -> Option<AiDataChangedEvent> {
    let cmd = parse_aexus_command(args);
    if cmd.is_help {
        return None;
    }

    let mut domains: Vec<String> = Vec::new();
    let mut doc_entity_fallback = false;
    let mut doc_positional_fallback = false;
    match (cmd.group, cmd.sub) {
        ("doc", "toc") if has_any_flag(args, &["--import-to-mindmap", "--import-map"]) => {
            domains.push("mindmap".into());
            domains.push("library".into());
            doc_positional_fallback = true;
        }
        (
            "doc",
            "toc-add" | "toc-rename" | "toc-delete" | "toc-indent" | "toc-outdent" | "toc-reset"
            | "toc-replace",
        ) => {
            domains.push("toc".into());
            doc_positional_fallback = true;
        }
        ("doc", "annotation")
            if !matches!(cmd.positional.get(2).copied(), Some("list" | "get")) =>
        {
            domains.push("annotations".into());
        }
        ("doc", "note")
            if !matches!(cmd.positional.get(2).copied(), Some("list" | "get" | "export")) =>
        {
            domains.push("notes".into());
        }
        (
            "doc",
            "rename" | "move" | "pin" | "unpin" | "smart-crop" | "crop" | "restore" | "delete"
            | "notebook" | "import" | "add" | "cover" | "ocr",
        ) => {
            domains.push("library".into());
            doc_entity_fallback = true;
            if matches!(
                cmd.sub,
                "rename" | "move" | "pin" | "unpin" | "smart-crop" | "crop" | "restore" | "delete" | "cover" | "ocr"
            ) {
                doc_positional_fallback = true;
            }
        }
        ("doc", "tag" | "tags" | "tag-add" | "tag-remove" | "tag-set" | "tag-clear")
            if is_tag_sub_mutating(args, &cmd) =>
        {
            domains.push("library".into());
            doc_entity_fallback = true;
            doc_positional_fallback = true;
        }
        ("doc", "reorg") if !matches!(cmd.positional.get(2).copied(), Some("list" | "source")) => {
            domains.push("library".into());
            doc_entity_fallback = true;
        }
        ("doc", "bookmark") => {
            domains.push("library".into());
            domains.push("toc".into());
            doc_entity_fallback = true;
            doc_positional_fallback = true;
        }
        ("doc", "fold") if !matches!(cmd.positional.get(2).copied(), Some("list" | "export")) => {
            domains.push("toc".into());
        }
        ("import", _) => {
            domains.push("library".into());
            doc_entity_fallback = true;
        }
        (
            "library",
            "restore-trash" | "empty-trash" | "purge-trash" | "clean-trash" | "seed-demo",
        ) => {
            domains.push("library".into());
        }
        ("category", s) if !s.is_empty() && s != "list" => {
            domains.push("library".into());
        }
        ("settings", "set" | "reset") => {
            domains.push("settings".into());
            domains.push("library".into());
        }
        ("study", "theme" | "set-theme" | "appearance") => {
            let mutates = cmd.positional.len() > 2
                || args.iter().any(|a| {
                    matches!(a.as_str(), "--theme" | "--preset")
                        || a.starts_with("--theme=")
                        || a.starts_with("--preset=")
                });
            if mutates {
                domains.push("settings".into());
            } else {
                return None;
            }
        }
        ("versions", s) if !matches!(s, "" | "list" | "ls" | "inspect" | "preview") => {
            domains.push("library".into());
            domains.push("mindmap".into());
        }
        ("excerpt", s)
            if !matches!(
                s,
                "" | "list" | "get" | "jump-source" | "source" | "locate" | "goto-source"
            ) =>
        {
            domains.push("excerpts".into());
            domains.push("mindmap".into());
        }
        ("mindmap" | "outline", "layout-mode" | "layout") if !is_layout_mutating(args, &cmd) => {}
        ("mindmap" | "outline", s)
            if !matches!(
                s,
                "" | "tree"
                    | "list"
                    | "filter"
                    | "stats"
                    | "get"
                    | "node-get"
                    | "verify-linkage"
                    | "frame-list"
                    | "link-list"
            ) =>
        {
            domains.push("mindmap".into());
        }
        ("frame" | "link", s) if !matches!(s, "" | "list" | "ls") => {
            domains.push("mindmap".into());
        }
        ("study", "tag" | "tags") if !is_tag_sub_mutating(args, &cmd) => {}
        ("study", "auto-add") if !is_study_auto_add_mutating(&cmd) => {}
        ("study", "layout") if !is_layout_mutating(args, &cmd) => {}
        ("study", s)
            if !matches!(
                s,
                "" | "list" | "info" | "verify-linkage" | "state" | "status" | "workspace"
            ) =>
        {
            domains.push("library".into());
            domains.push("mindmap".into());
        }
        ("folder", s) if !matches!(s, "" | "list") => {
            domains.push("library".into());
        }
        (
            "review",
            "sync" | "generate-from-study" | "generate" | "gen" | "refresh"
            | "refresh-existing" | "refresh-questions" | "rate" | "answer" | "grade"
            | "reset-deck" | "reset" | "delete" | "rm" | "undo" | "create" | "edit" | "star"
            | "reschedule" | "deck-rename" | "deck-delete" | "node-add" | "node-remove",
        ) => {
            domains.push("review".into());
        }
        ("undo" | "redo", _) => {
            domains.extend([
                "library".into(),
                "excerpts".into(),
                "mindmap".into(),
                "toc".into(),
                "annotations".into(),
                "notes".into(),
                "review".into(),
            ]);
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
                    if doc_entity_fallback {
                        v["id"].as_str()
                    } else {
                        None
                    }
                })
        })
        .map(str::to_owned)
        .or_else(|| find_flag_value(args, &["--doc", "--document", "-d"]))
        .or_else(|| {
            if doc_positional_fallback {
                positional_uuid(&cmd, 2)
            } else {
                None
            }
        });
    let study_set_id = parsed
        .as_ref()
        .and_then(|v| {
            v["studySetID"]
                .as_str()
                .or_else(|| v["studySetId"].as_str())
                .or_else(|| v["studySet"]["id"].as_str())
                .or_else(|| {
                    if cmd.group == "study" {
                        v["id"].as_str()
                    } else {
                        None
                    }
                })
        })
        .filter(|s| !s.is_empty())
        .map(str::to_owned)
        .or_else(|| find_flag_value(args, &["--studyset", "--study-set", "--studyset-id", "-s"]));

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
    let cmd = parse_aexus_command(args);
    if cmd.is_help {
        return Vec::new();
    }

    let mut links = Vec::new();
    match (cmd.group, cmd.sub) {
        (
            "doc",
            "toc-replace" | "toc-add" | "toc-rename" | "toc-delete" | "toc-indent"
            | "toc-outdent" | "toc-reset",
        ) => {
            if let Some(doc_id) = v["documentID"]
                .as_str()
                .map(str::to_owned)
                .or_else(|| positional_uuid(&cmd, 2))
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
        ("doc", "import" | "add" | "notebook") | ("import", _) => {
            let doc_id = v["id"]
                .as_str()
                .or_else(|| v["documentID"].as_str())
                .or_else(|| v["documents"][0]["id"].as_str())
                .map(str::to_owned);
            if let Some(doc_id) = doc_id {
                links.push(AiDeepLink {
                    kind: "document".into(),
                    label: "打开文档".into(),
                    document_id: Some(doc_id),
                    page_index: Some(0),
                    study_set_id: None,
                    node_id: None,
                });
            }
        }
        ("doc", "page-text" | "text" | "pages") => {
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
        ("excerpt", "create" | "create-text" | "create-rect") => {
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
        ("study", "create" | "attach-doc" | "clone" | "merge") => {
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
        ("mindmap" | "outline", "import-tree" | "import" | "node-create" | "create" | "add") => {
            let sid = v["studySetID"]
                .as_str()
                .map(str::to_owned)
                .or_else(|| find_flag_value(args, &["--studyset", "--study-set", "-s"]));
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

fn positional_uuid(cmd: &ParsedAexusCommand<'_>, idx: usize) -> Option<String> {
    cmd.positional
        .get(idx)
        .copied()
        .filter(|raw| uuid::Uuid::parse_str(raw).is_ok())
        .map(str::to_owned)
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

    #[test]
    fn flag_value_aware_parsing_and_canonical_aliases_work_accurately() {
        let to_vec = |xs: &[&str]| xs.iter().map(|s| (*s).to_owned()).collect::<Vec<_>>();

        // Flag values must not pollute positional subcommand detection
        assert!(infer_data_changed(&to_vec(&["outline", "--studyset", "s1", "get", "n1"]), "{}").is_none());
        assert!(infer_data_changed(&to_vec(&["doc", "annotation", "--studyset", "s1", "list", "d1"]), "[]").is_none());
        assert!(infer_data_changed(&to_vec(&["doc", "tags", "d1", "list"]), "[]").is_none());
        assert!(infer_data_changed(&to_vec(&["study", "status"]), "{}").is_none());
        assert!(infer_data_changed(&to_vec(&["study", "workspace"]), "{}").is_none());

        // doc annotation remove must NOT confuse annotation id with documentID
        let ann_rm = infer_data_changed(
            &to_vec(&["doc", "annotation", "--studyset", "s1", "remove", "ann-1"]),
            r#"{"id":"ann-1","documentID":"doc-42","studySetID":"s1","deleted":true}"#,
        )
        .unwrap();
        assert_eq!(ann_rm.domains, vec!["annotations"]);
        assert_eq!(ann_rm.document_id.as_deref(), Some("doc-42"));
        assert_eq!(ann_rm.study_set_id.as_deref(), Some("s1"));

        let ann_rm_no_doc = infer_data_changed(
            &to_vec(&["doc", "annotation", "remove", "ann-1"]),
            r#"{"id":"ann-1","deleted":true}"#,
        )
        .unwrap();
        assert_eq!(ann_rm_no_doc.document_id, None);

        // doc toc-add returns bare array: positional fallback accepts standard UUIDs only
        let valid_uuid = "550e8400-e29b-41d4-a716-446655440000";
        let toc_add_uuid = infer_data_changed(
            &to_vec(&["docs", "toc-add", valid_uuid, "--title", "Ch1", "--page", "0"]),
            "[]",
        )
        .unwrap();
        assert_eq!(toc_add_uuid.domains, vec!["toc"]);
        assert_eq!(toc_add_uuid.document_id.as_deref(), Some(valid_uuid));

        // Book titles or short prefixes must NEVER leak into documentId or deep links
        let toc_add_title = infer_data_changed(
            &to_vec(&["docs", "toc-add", "Attention Is All You Need", "--title", "Ch1", "--page", "0"]),
            "[]",
        )
        .unwrap();
        assert_eq!(toc_add_title.domains, vec!["toc"]);
        assert_eq!(toc_add_title.document_id, None);

        let toc_add_prefix = infer_data_changed(
            &to_vec(&["docs", "toc-add", "550e8400", "--title", "Ch1", "--page", "0"]),
            "[]",
        )
        .unwrap();
        assert_eq!(toc_add_prefix.document_id, None);

        assert!(extract_deep_links(
            &to_vec(&["doc", "toc-add", "Attention Is All You Need", "--title", "Ch1", "--page", "0"]),
            "[]",
        )
        .is_empty());
        let uuid_links = extract_deep_links(
            &to_vec(&["doc", "toc-add", valid_uuid, "--title", "Ch1", "--page", "0"]),
            "[]",
        );
        assert_eq!(uuid_links.len(), 1);
        assert_eq!(uuid_links[0].document_id.as_deref(), Some(valid_uuid));

        // doc import, top-level import, category, settings, undo/redo, review aliases
        assert_eq!(
            infer_data_changed(&to_vec(&["doc", "import", "a.pdf"]), r#"{"id":"d1"}"#)
                .unwrap()
                .domains,
            vec!["library"]
        );
        assert_eq!(
            infer_data_changed(&to_vec(&["import", "a.pdf"]), r#"{"id":"d1"}"#)
                .unwrap()
                .domains,
            vec!["library"]
        );
        assert_eq!(
            infer_data_changed(&to_vec(&["categories", "create", "Math"]), "{}")
                .unwrap()
                .domains,
            vec!["library"]
        );
        assert!(infer_data_changed(&to_vec(&["category", "list"]), "[]").is_none());
        assert!(infer_data_changed(&to_vec(&["prefs", "set", "theme", "dark"]), "{}")
            .unwrap()
            .domains
            .contains(&"settings".to_owned()));
        let undo_ev = infer_data_changed(&to_vec(&["undo"]), "{}").unwrap();
        for d in ["library", "excerpts", "mindmap", "toc", "annotations", "notes", "review"] {
            assert!(undo_ev.domains.contains(&d.to_owned()), "undo missing {d}");
        }
        assert_eq!(
            infer_data_changed(&to_vec(&["review", "grade", "c1", "good"]), "{}")
                .unwrap()
                .domains,
            vec!["review"]
        );

        // Chinese summaries for library/folder/category/doc/undo
        assert_eq!(summarize_aexus_command(&to_vec(&["folder", "create", "AI"])).1, "新建文件夹");
        assert_eq!(summarize_aexus_command(&to_vec(&["doc", "delete", "d1"])).1, "删除文档");
        assert_eq!(summarize_aexus_command(&to_vec(&["library", "trash"])).1, "查看回收站");
        assert_eq!(summarize_aexus_command(&to_vec(&["category", "rename", "A", "--name", "B"])).1, "重命名分类");
        assert_eq!(summarize_aexus_command(&to_vec(&["undo"])).1, "撤销上一步操作");
    }

    #[test]
    fn dsh_dedups_brokered_tools_cline_filters_metadata_and_claude_extracts_errors_array() {
        let mut dsh = StreamParser::new("deepseekharness");
        assert!(dsh
            .parse_line(r#"{"type":"tool_start","id":"t1","name":"bash","command":"aexus-reader doc info d1"}"#)
            .is_empty());
        assert!(
            dsh.parse_line(r#"{"type":"tool_end","id":"t1","name":"bash","output":"ok"}"#)
                .is_empty(),
            "brokered dsh tool_end must not emit orphan ToolCompleted"
        );
        let started = dsh.parse_line(r#"{"type":"tool_start","id":"t2","name":"python","command":"python3 -V"}"#);
        assert!(matches!(started.as_slice(), [ParsedStreamEvent::ToolStarted { .. }]));
        let ended = dsh.parse_line(r#"{"type":"tool_end","id":"t2","name":"python","output":"3.11"}"#);
        assert!(matches!(ended.as_slice(), [ParsedStreamEvent::ToolCompleted { .. }]));

        let mut cline = StreamParser::new("cline");
        assert!(cline
            .parse_line(r#"{"type":"say","say":"api_req_started","text":"{\"tokens\":100}"}"#)
            .is_empty());
        assert!(cline
            .parse_line(r#"{"type":"say","say":"command","text":"aexus-reader library list"}"#)
            .is_empty());
        assert!(cline
            .parse_line(r#"{"type":"say","say":"command_output","text":"{\"documents\":[]}"}"#)
            .is_empty());
        assert_eq!(
            cline.parse_line(r#"{"type":"say","say":"text","text":"Real answer"}"#),
            vec![ParsedStreamEvent::TextDelta("Real answer".into())]
        );

        let mut claude = StreamParser::new("claude");
        let errs = claude.parse_line(
            r#"{"type":"result","is_error":true,"errors":["Quota exceeded","Invalid API key"]}"#,
        );
        assert_eq!(
            errs,
            vec![ParsedStreamEvent::Error(
                "Quota exceeded; Invalid API key".into()
            )]
        );
    }
}
