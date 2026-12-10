//! Text outline adapters share graph identity and transactional library persistence.

use super::{package::Destination, xmind_import};
use crate::{AexusDatabase, StudySet};
use aexus_mind::Workbook;
use anyhow::{ensure, Context, Result};
use quick_xml::{events::Event, Reader};
use std::{fs, path::Path};

#[derive(Clone, Copy)]
pub(super) enum OutlineFormat {
    Opml,
    Markdown,
}

impl OutlineFormat {
    pub(super) fn from_extension(extension: &str) -> Option<Self> {
        match extension.to_ascii_lowercase().as_str() {
            "opml" | "xml" => Some(Self::Opml),
            "md" | "markdown" => Some(Self::Markdown),
            _ => None,
        }
    }
}

// The shared decoder accepts an empty body as an editable placeholder and can
// replace the OPML head title with a single root title. Keep library metadata
// separately, without duplicating topic parsing or discarding sheet extensions.
fn opml_title(source: &str) -> Result<String> {
    let mut reader = Reader::from_str(source);
    let mut path = Vec::<String>::new();
    let mut head_complete = false;
    let mut body_complete = false;
    let mut has_outline = false;
    let mut title_started = false;
    let mut inside_title = false;
    let mut title = String::new();
    loop {
        let event = reader.read_event().context("Malformed outline XML")?;
        let empty = matches!(&event, Event::Empty(_));
        match event {
            Event::Start(tag) | Event::Empty(tag) => {
                let name = std::str::from_utf8(tag.local_name().as_ref())?
                    .to_ascii_lowercase();
                let parent = path.last().map(String::as_str);
                if !body_complete && path.len() == 2 && parent == Some("body") && name == "outline" {
                    has_outline = true;
                }
                if !head_complete && !title_started && path.len() == 2
                    && parent == Some("head") && name == "title" {
                    title_started = true;
                    inside_title = !empty;
                }
                if empty {
                    if path.len() == 1 {
                        head_complete |= name == "head";
                        body_complete |= name == "body";
                    }
                } else {
                    path.push(name);
                }
            }
            Event::Text(text) if inside_title => title.push_str(&text.unescape()?),
            Event::CData(text) if inside_title => title.push_str(std::str::from_utf8(text.as_ref())?),
            Event::End(_) => {
                let name = path.pop().context("Unexpected closing outline tag")?;
                if path.len() == 2 && name == "title" {
                    inside_title = false;
                }
                if path.len() == 1 {
                    head_complete |= name == "head";
                    body_complete |= name == "body";
                }
            }
            Event::Eof => break,
            _ => {}
        }
    }
    ensure!(has_outline, "OPML 没有可导入的画布");
    let title = title.trim();
    Ok(if title.is_empty() { "导入大纲" } else { title }.to_owned())
}

fn parse(source: &str, format: OutlineFormat, file_title: &str) -> Result<(Workbook, String)> {
    let source = source.trim_start_matches('\u{feff}');
    ensure!(!source.trim().is_empty(), "大纲文件为空");
    let (book, title) = match format {
        OutlineFormat::Opml => {
            // Validate the opml root, body and complete XML before inspecting
            // library metadata, so arbitrary .xml files are never accepted.
            let book = aexus_mind::import_outline(source, "opml")?;
            (book, opml_title(source)?)
        }
        OutlineFormat::Markdown => (
            aexus_mind::parse_markdown_workbook(source)?,
            file_title.to_owned(),
        ),
    };
    ensure!(!book.sheets.is_empty(), "大纲没有可导入的画布");
    Ok((book, title))
}

pub(super) fn import(
    db: &AexusDatabase,
    path: &Path,
    format: OutlineFormat,
    destination: Destination<'_>,
) -> Result<StudySet> {
    let source = fs::read_to_string(path)
        .with_context(|| format!("读取 UTF-8 大纲 {}", path.display()))?;
    let file_title = path.file_stem().and_then(|name| name.to_str()).unwrap_or("导入大纲");
    let (book, title) = parse(&source, format, file_title)?;
    xmind_import::import_with_options(db, book, title, destination)
}

#[cfg(test)]
mod tests;
