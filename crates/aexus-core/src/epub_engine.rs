use crate::models::TocItem;
use anyhow::{anyhow, Context, Result};
use quick_xml::events::Event;
use quick_xml::Reader;
use regex::Regex;
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::fs::File;
use std::io::Read;
use std::path::Path;
use zip::ZipArchive;

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct EpubChapter {
    pub index: i32,
    pub title: String,
    pub href: String,
    pub html: String,
    pub plain_text: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ParsedEpub {
    pub title: String,
    pub author: String,
    pub chapters: Vec<EpubChapter>,
    pub toc: Vec<TocItem>,
}

pub fn parse_epub(path: &Path) -> Result<ParsedEpub> {
    let file = File::open(path).with_context(|| format!("open epub {}", path.display()))?;
    let mut archive = ZipArchive::new(file).context("read epub zip")?;

    let opf_path = find_opf_path(&mut archive)?;
    let opf_dir = Path::new(&opf_path)
        .parent()
        .map(|p| p.to_string_lossy().replace('\\', "/"))
        .unwrap_or_default();

    let opf_xml = read_zip_string(&mut archive, &opf_path)?;
    let (title, author, manifest, spine) = parse_opf(&opf_xml)?;

    let mut chapters = Vec::new();
    let mut toc = Vec::new();
    let strip_tags = Regex::new(r"(?is)<(script|style)[^>]*>.*?</(script|style)>").unwrap();
    let html_tags = Regex::new(r"<[^>]+>").unwrap();
    let h1_re = Regex::new(r"(?is)<h[1-3][^>]*>(.*?)</h[1-3]>").unwrap();

    for (idx, idref) in spine.iter().enumerate() {
        let Some(href) = manifest.get(idref) else {
            continue;
        };
        let full_href = if opf_dir.is_empty() {
            href.clone()
        } else {
            format!("{opf_dir}/{href}")
        };
        let raw_html = read_zip_string(&mut archive, &full_href)
            .or_else(|_| read_zip_string(&mut archive, href))
            .unwrap_or_default();
        let cleaned = strip_tags.replace_all(&raw_html, "").to_string();
        let body_html = extract_body_inner(&cleaned);
        let plain = html_tags
            .replace_all(&body_html, " ")
            .split_whitespace()
            .collect::<Vec<_>>()
            .join(" ");

        let chap_title = h1_re
            .captures(&body_html)
            .and_then(|c| c.get(1))
            .map(|m| html_tags.replace_all(m.as_str(), "").trim().to_string())
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| format!("第 {} 章", idx + 1));

        toc.push(TocItem {
            id: format!("epub-ch-{idx}"),
            title: chap_title.clone(),
            page_index: idx as i32,
            level: 0,
            children: Vec::new(),
        });
        chapters.push(EpubChapter {
            index: idx as i32,
            title: chap_title,
            href: full_href,
            html: body_html,
            plain_text: plain,
        });
    }

    if chapters.is_empty() {
        return Err(anyhow!("epub contains no readable spine chapters"));
    }

    Ok(ParsedEpub {
        title: if title.is_empty() {
            path.file_stem()
                .and_then(|s| s.to_str())
                .unwrap_or("EPUB")
                .to_string()
        } else {
            title
        },
        author,
        chapters,
        toc,
    })
}

fn read_zip_string(archive: &mut ZipArchive<File>, name: &str) -> Result<String> {
    let mut entry = archive
        .by_name(name)
        .with_context(|| format!("missing zip entry {name}"))?;
    let mut s = String::new();
    entry.read_to_string(&mut s)?;
    Ok(s)
}

fn find_opf_path(archive: &mut ZipArchive<File>) -> Result<String> {
    if let Ok(container) = read_zip_string(archive, "META-INF/container.xml") {
        let mut reader = Reader::from_str(&container);
        loop {
            match reader.read_event() {
                Ok(Event::Empty(e)) | Ok(Event::Start(e)) => {
                    if e.name().as_ref().ends_with(b"rootfile") {
                        for attr in e.attributes().flatten() {
                            if attr.key.as_ref() == b"full-path" {
                                return Ok(String::from_utf8_lossy(&attr.value).to_string());
                            }
                        }
                    }
                }
                Ok(Event::Eof) => break,
                _ => {}
            }
        }
    }
    for i in 0..archive.len() {
        let entry = archive.by_index(i)?;
        if entry.name().ends_with(".opf") {
            return Ok(entry.name().to_string());
        }
    }
    Err(anyhow!("could not locate OPF package inside EPUB"))
}

fn parse_opf(xml: &str) -> Result<(String, String, HashMap<String, String>, Vec<String>)> {
    let mut reader = Reader::from_str(xml);
    let mut title = String::new();
    let mut author = String::new();
    let mut manifest = HashMap::new();
    let mut spine = Vec::new();
    let mut in_title = false;
    let mut in_creator = false;

    loop {
        match reader.read_event() {
            Ok(Event::Start(e)) => {
                let n = String::from_utf8_lossy(e.name().as_ref()).to_string();
                if n.ends_with("title") {
                    in_title = true;
                } else if n.ends_with("creator") {
                    in_creator = true;
                } else if n.ends_with("item") {
                    insert_manifest_item(&e, &mut manifest);
                } else if n.ends_with("itemref") {
                    push_spine_item(&e, &mut spine);
                }
            }
            Ok(Event::Empty(e)) => {
                let n = String::from_utf8_lossy(e.name().as_ref()).to_string();
                if n.ends_with("item") {
                    insert_manifest_item(&e, &mut manifest);
                } else if n.ends_with("itemref") {
                    push_spine_item(&e, &mut spine);
                }
            }
            Ok(Event::Text(t)) => {
                if let Ok(txt) = t.unescape() {
                    if in_title && title.is_empty() {
                        title = txt.trim().to_string();
                    } else if in_creator && author.is_empty() {
                        author = txt.trim().to_string();
                    }
                }
            }
            Ok(Event::End(e)) => {
                let n = String::from_utf8_lossy(e.name().as_ref()).to_string();
                if n.ends_with("title") {
                    in_title = false;
                } else if n.ends_with("creator") {
                    in_creator = false;
                }
            }
            Ok(Event::Eof) => break,
            _ => {}
        }
    }
    Ok((title, author, manifest, spine))
}

fn insert_manifest_item(
    e: &quick_xml::events::BytesStart<'_>,
    manifest: &mut HashMap<String, String>,
) {
    let mut id = None;
    let mut href = None;
    for attr in e.attributes().flatten() {
        match attr.key.as_ref() {
            b"id" => id = Some(String::from_utf8_lossy(&attr.value).to_string()),
            b"href" => href = Some(String::from_utf8_lossy(&attr.value).to_string()),
            _ => {}
        }
    }
    if let (Some(i), Some(h)) = (id, href) {
        manifest.insert(i, h);
    }
}

fn push_spine_item(e: &quick_xml::events::BytesStart<'_>, spine: &mut Vec<String>) {
    for attr in e.attributes().flatten() {
        if attr.key.as_ref() == b"idref" {
            spine.push(String::from_utf8_lossy(&attr.value).to_string());
        }
    }
}

fn extract_body_inner(html: &str) -> String {
    let body_re = Regex::new(r"(?is)<body[^>]*>(.*)</body>").unwrap();
    if let Some(cap) = body_re.captures(html) {
        if let Some(m) = cap.get(1) {
            return m.as_str().to_string();
        }
    }
    html.to_string()
}
