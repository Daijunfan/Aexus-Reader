use anyhow::Result;
use serde_json::Value;
use std::io::{self, Write};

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
