use anyhow::Result;
use serde_json::Value;
use std::io::{self, Write};

pub(super) fn error(yaml_mode: bool, code: i32, detail: &str) {
    let record = serde_json::json!({"ok": false, "exitCode": code, "error": detail});
    if yaml_mode {
        let _ = yaml(&mut io::stderr().lock(), &record);
    } else {
        eprintln!("{record}");
    }
}

pub(super) fn policy_denied(yaml_mode: bool, detail: &str) {
    let record = serde_json::json!({
        "ok": false,
        "code": "POLICY_DENIED",
        "exitCode": super::ai_guard::POLICY_EXIT_CODE,
        "error": detail
    });
    if yaml_mode {
        let _ = yaml(&mut io::stderr().lock(), &record);
    } else {
        eprintln!("{record}");
    }
}

pub(super) fn yaml(writer: &mut impl Write, value: &Value) -> Result<()> {
    block(writer, value, 0, false)?;
    writeln!(writer)?;
    Ok(())
}

fn quoted(writer: &mut impl Write, value: &str) -> io::Result<()> {
    write!(writer, "\"")?;
    for ch in value.chars() {
        match ch {
            '"' => writer.write_all(br#"\""#)?,
            '\\' => writer.write_all(br"\\")?,
            '\n' => writer.write_all(br"\n")?,
            '\r' => writer.write_all(br"\r")?,
            '\t' => writer.write_all(br"\t")?,
            '\u{8}' => writer.write_all(br"\b")?,
            '\u{c}' => writer.write_all(br"\f")?,
            '\u{0}'..='\u{1f}'
            | '\u{7f}'..='\u{9f}'
            | '\u{2028}'
            | '\u{2029}'
            | '\u{fffe}'
            | '\u{ffff}' => write!(writer, "\\u{:04X}", ch as u32)?,
            other => write!(writer, "{other}")?,
        }
    }
    write!(writer, "\"")
}

fn is_block(value: &Value) -> bool {
    match value {
        Value::Array(items) => !items.is_empty(),
        Value::Object(items) => !items.is_empty(),
        _ => false,
    }
}

fn indent(writer: &mut impl Write, depth: usize, skip: bool) -> io::Result<()> {
    if !skip {
        for _ in 0..depth {
            writer.write_all(b"  ")?;
        }
    }
    Ok(())
}

fn block(writer: &mut impl Write, value: &Value, depth: usize, inline_first: bool) -> Result<()> {
    match value {
        Value::Array(items) if !items.is_empty() => {
            for (index, item) in items.iter().enumerate() {
                if index > 0 {
                    writeln!(writer)?;
                }
                indent(writer, depth, inline_first && index == 0)?;
                write!(writer, "- ")?;
                block(writer, item, depth + 1, true)?;
            }
        }
        Value::Object(map) if !map.is_empty() => {
            let mut pairs: Vec<_> = map.iter().collect();
            pairs.sort_by(|a, b| a.0.cmp(b.0));
            for (index, (name, item)) in pairs.into_iter().enumerate() {
                if index > 0 {
                    writeln!(writer)?;
                }
                indent(writer, depth, inline_first && index == 0)?;
                quoted(writer, name)?;
                if is_block(item) {
                    writeln!(writer, ":")?;
                    block(writer, item, depth + 1, false)?;
                } else {
                    write!(writer, ": ")?;
                    block(writer, item, depth + 1, true)?;
                }
            }
        }
        Value::String(text) => quoted(writer, text)?,
        scalar => serde_json::to_writer(writer, scalar)?,
    }
    Ok(())
}

pub(super) struct Output {
    pub(super) yaml: bool,
    pub(super) json: bool,
    pub(super) jsonl: bool,
    pub(super) quiet: bool,
}

impl Output {
    pub(super) fn emit_rows<T: serde::Serialize>(
        &self,
        rows: &[T],
        line: impl Fn(&T) -> String,
    ) -> Result<()> {
        self.emit(&rows, || {
            let mut body = String::new();
            for (index, row) in rows.iter().enumerate() {
                if index > 0 {
                    body.push('\n');
                }
                body.push_str(&line(row));
            }
            body
        })
    }

    pub(super) fn emit<T: serde::Serialize>(&self, record: &T, human: impl FnOnce() -> String) -> Result<()> {
        let mut writer = io::stdout().lock();
        if self.yaml || self.json || self.jsonl || self.quiet {
            let mut value = serde_json::to_value(record)?;
            if super::ai_guard::should_redact_paths() {
                aexus_core::ai_policy::redact_paths_in_json(&mut value);
            }
            if self.yaml {
                yaml(&mut writer, &value)?;
            } else if self.json {
                if std::io::IsTerminal::is_terminal(&writer) {
                    serde_json::to_writer_pretty(&mut writer, &value)?;
                } else {
                    serde_json::to_writer(&mut writer, &value)?;
                }
                writeln!(writer)?;
            } else {
                let rows = value
                    .as_array()
                    .map(Vec::as_slice)
                    .unwrap_or_else(|| std::slice::from_ref(&value));
                for row in rows {
                    if self.jsonl {
                        serde_json::to_writer(&mut writer, row)?;
                        writeln!(writer)?;
                    } else {
                        let id = [
                            "id",
                            "topicId",
                            "fileExtension",
                            "studySetID",
                            "excerptID",
                            "entityID",
                            "key",
                            "tag",
                            "name",
                            "out",
                            "outputPath",
                            "database",
                            "snapshotID",
                            "snapshotId",
                            "path",
                        ]
                        .iter()
                        .find_map(|k| row.get(*k).and_then(|v| v.as_str()))
                        .or_else(|| row.pointer("/studySet/id").and_then(|v| v.as_str()))
                        .or_else(|| row.as_str());
                        if let Some(id) = id {
                            writeln!(writer, "{id}")?;
                        } else if let Some(page) = row.get("pageIndex").and_then(|v| v.as_i64()) {
                            writeln!(writer, "{page}")?;
                        } else if row.is_number() {
                            writeln!(writer, "{row}")?;
                        }
                    }
                }
            }
        } else {
            let body = human();
            if !body.is_empty() {
                writeln!(writer, "{body}")?;
            }
        }
        Ok(())
    }
}
