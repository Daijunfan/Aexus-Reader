use crate::models::TocItem;
use anyhow::{bail, ensure, Context, Result};
use base64::Engine as _;
use quick_xml::{
    events::{BytesStart, Event},
    Reader,
};
use serde::{Deserialize, Serialize};
use std::{collections::HashMap, fs::File, io::Read, path::Path};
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

struct Item {
    path: String,
    mime: String,
    properties: String,
}
#[derive(Default)]
struct Package {
    title: String,
    author: String,
    items: HashMap<String, Item>,
    spine: Vec<String>,
    cover: Option<String>,
    ncx: Option<String>,
}

pub fn parse_epub(path: &Path) -> Result<ParsedEpub> {
    read_book(path, false).map(|(book, _)| book)
}

pub(crate) fn parse_epub_with_cover(path: &Path) -> Result<(ParsedEpub, Option<Vec<u8>>)> {
    read_book(path, true)
}

fn read_book(path: &Path, want_cover: bool) -> Result<(ParsedEpub, Option<Vec<u8>>)> {
    let mut archive = ZipArchive::new(File::open(path)?)?;
    let opf = if let Ok(container) = read_part(&mut archive, "META-INF/container.xml") {
        let xml = decode(&container)?;
        let mut reader = Reader::from_str(&xml);
        let mut root = None;
        loop {
            match reader.read_event()? {
                Event::Start(e) | Event::Empty(e) if e.local_name().as_ref() == b"rootfile" => {
                    if let Some(p) = attr(&e, b"full-path")? {
                        root = Some(resolve("", &p)?);
                        break;
                    }
                }
                Event::Eof => break,
                _ => {}
            }
        }
        root.context("missing EPUB package root")?
    } else {
        archive
            .file_names()
            .find(|name| name.to_ascii_lowercase().ends_with(".opf"))
            .context("missing EPUB package")?
            .to_owned()
    };
    let package = parse_package(&decode(&read_part(&mut archive, &opf)?)?, &opf)?;
    let names = package
        .spine
        .iter()
        .enumerate()
        .map(|(n, id)| {
            let item = package
                .items
                .get(id)
                .with_context(|| format!("missing spine item {id}"))?;
            Ok((item.path.clone(), i32::try_from(n)?))
        })
        .collect::<Result<HashMap<String, i32>>>()?;
    ensure!(!names.is_empty(), "EPUB has no reading order");
    let media: HashMap<&str, &str> = package
        .items
        .values()
        .map(|v| (v.path.as_str(), v.mime.as_str()))
        .collect();
    let mut toc = Vec::new();
    if let Some(nav) = package
        .items
        .values()
        .find(|v| v.properties.split_whitespace().any(|p| p == "nav"))
    {
        let source = decode(&read_part(&mut archive, &nav.path)?)?;
        toc = navigation(&source, &nav.path, &names, false)?;
    }
    if toc.is_empty() {
        if let Some(ncx) = package
            .ncx
            .as_ref()
            .and_then(|id| package.items.get(id))
            .or_else(|| {
                package
                    .items
                    .values()
                    .find(|v| v.mime == "application/x-dtbncx+xml")
            })
        {
            let source = decode(&read_part(&mut archive, &ncx.path)?)?;
            toc = navigation(&source, &ncx.path, &names, true)?;
        }
    }
    let mut chapters = Vec::new();
    let mut budget = 192usize * 1024 * 1024;
    for (i, id) in package.spine.iter().enumerate() {
        let item = &package.items[id];
        let source = decode(&read_part(&mut archive, &item.path)?)?;
        let idx = i32::try_from(i)?;
        let mut rendered = render_chapter(
            &source,
            &item.path,
            &mut archive,
            &media,
            &names,
            &mut budget,
        )?;
        if let Some(t) = toc.iter().find(|t| t.page_index == idx) {
            rendered.2 = t.title.clone();
        }
        if rendered.2.is_empty() {
            rendered.2 = item
                .path
                .rsplit('/')
                .next()
                .unwrap_or(&item.path)
                .to_string();
        }
        ensure!(
            rendered.0.len() + rendered.1.len() <= budget,
            "EPUB exceeds in-memory reading limit"
        );
        budget -= rendered.0.len() + rendered.1.len();
        chapters.push(EpubChapter {
            index: idx,
            title: rendered.2,
            href: item.path.clone(),
            html: rendered.0,
            plain_text: rendered.1,
        });
    }
    if toc.is_empty() {
        toc = chapters
            .iter()
            .map(|c| TocItem {
                id: format!("epub-{}", c.index),
                title: c.title.clone(),
                page_index: c.index,
                level: 0,
                children: Vec::new(),
            })
            .collect();
    }
    let cover = if want_cover {
        package
            .items
            .values()
            .find(|v| v.properties.split_whitespace().any(|s| s == "cover-image"))
            .or_else(|| package.cover.as_ref().and_then(|id| package.items.get(id)))
            .and_then(|item| read_part(&mut archive, &item.path).ok())
    } else {
        None
    };
    let title = if package.title.is_empty() {
        path.file_stem()
            .unwrap_or_default()
            .to_string_lossy()
            .into_owned()
    } else {
        package.title
    };
    Ok((
        ParsedEpub {
            title,
            author: package.author,
            chapters,
            toc,
        },
        cover,
    ))
}

fn read_part(zip: &mut ZipArchive<File>, name: &str) -> Result<Vec<u8>> {
    let entry = zip
        .by_name(name)
        .with_context(|| format!("missing EPUB resource {name}"))?;
    const MAX: u64 = 32 * 1024 * 1024;
    ensure!(entry.size() <= MAX, "EPUB resource exceeds 32 MiB: {name}");
    let mut data = Vec::new();
    entry.take(MAX + 1).read_to_end(&mut data)?;
    ensure!(data.len() as u64 <= MAX, "EPUB resource exceeds 32 MiB");
    Ok(data)
}
fn decode(bytes: &[u8]) -> Result<String> {
    if bytes.starts_with(&[0xff, 0xfe]) || bytes.starts_with(&[0xfe, 0xff]) {
        let little = bytes[0] == 0xff;
        ensure!(bytes.len() % 2 == 0, "invalid EPUB UTF-16 resource");
        let u: Vec<u16> = bytes[2..]
            .chunks_exact(2)
            .map(|b| {
                if little {
                    u16::from_le_bytes([b[0], b[1]])
                } else {
                    u16::from_be_bytes([b[0], b[1]])
                }
            })
            .collect();
        return Ok(String::from_utf16(&u)?);
    }
    Ok(std::str::from_utf8(bytes.strip_prefix(&[0xef, 0xbb, 0xbf]).unwrap_or(bytes))?.to_owned())
}
fn attr(e: &BytesStart<'_>, name: &[u8]) -> Result<Option<String>> {
    for a in e.attributes().with_checks(false) {
        let a = a?;
        if a.key.as_ref() == name {
            return Ok(Some(a.unescape_value()?.into_owned()));
        }
    }
    Ok(None)
}
fn resolve(base: &str, href: &str) -> Result<String> {
    let plain = href.split(['#', '?']).next().unwrap_or("");
    if plain.is_empty() {
        return Ok(base.to_string());
    }
    let mut raw = Vec::new();
    let mut chars = plain.as_bytes().iter().copied();
    while let Some(b) = chars.next() {
        if b == b'%' {
            let pair = [
                chars.next().context("bad percent escape")?,
                chars.next().context("bad percent escape")?,
            ];
            raw.push(u8::from_str_radix(std::str::from_utf8(&pair)?, 16)?);
        } else {
            raw.push(b);
        }
    }
    let local = String::from_utf8(raw)?;
    ensure!(
        !local.starts_with('/')
            && !local.contains(['\\', '\0'])
            && !local.split('/').next().unwrap_or("").contains(':'),
        "nonlocal EPUB resource"
    );
    let mut parts: Vec<&str> = base
        .rsplit_once('/')
        .map(|(p, _)| p.split('/').collect())
        .unwrap_or_default();
    for part in local.split('/') {
        match part {
            "" | "." => {}
            ".." => {
                ensure!(parts.pop().is_some(), "EPUB path escapes container");
            }
            _ => parts.push(part),
        }
    }
    Ok(parts.join("/"))
}
fn parse_package(xml: &str, path: &str) -> Result<Package> {
    let mut out = Package::default();
    let mut field = String::new();
    let mut reader = Reader::from_str(xml);
    loop {
        let event = reader.read_event()?;
        match event {
            Event::Start(ref e) | Event::Empty(ref e) => match e.local_name().as_ref() {
                b"title" | b"creator" if matches!(event, Event::Start(_)) => {
                    field = String::from_utf8_lossy(e.local_name().as_ref()).into_owned()
                }
                b"item" => {
                    if let (Some(id), Some(href)) = (attr(e, b"id")?, attr(e, b"href")?) {
                        if let Ok(local) = resolve(path, &href) {
                            out.items.insert(
                                id,
                                Item {
                                    path: local,
                                    mime: attr(e, b"media-type")?.unwrap_or_default(),
                                    properties: attr(e, b"properties")?.unwrap_or_default(),
                                },
                            );
                        }
                    }
                }
                b"spine" => out.ncx = attr(e, b"toc")?,
                b"itemref" => {
                    if let Some(id) = attr(e, b"idref")? {
                        out.spine.push(id);
                    }
                }
                b"meta" if attr(e, b"name")?.as_deref() == Some("cover") => {
                    out.cover = attr(e, b"content")?
                }
                _ => {}
            },
            Event::Text(t) if !field.is_empty() => {
                let val = t.unescape()?;
                let val = val.trim();
                if field == "title" && out.title.is_empty() {
                    out.title = val.into();
                } else if field == "creator" && out.author.is_empty() {
                    out.author = val.into();
                }
            }
            Event::End(e) if e.local_name().as_ref() == field.as_bytes() => field.clear(),
            Event::Eof => break,
            _ => {}
        }
    }
    Ok(out)
}
fn navigation(
    xml: &str,
    path: &str,
    spine: &HashMap<String, i32>,
    ncx: bool,
) -> Result<Vec<TocItem>> {
    #[derive(Default)]
    struct Link {
        target: String,
        label: String,
        depth: i32,
    }
    let mut links = Vec::<Link>::new();
    let mut levels = Vec::new();
    let mut capture = None;
    let mut in_nav = ncx;
    let mut depth = 0i32;
    let mut reader = Reader::from_str(xml);
    loop {
        match reader.read_event()? {
            Event::Start(e) => match e.local_name().as_ref() {
                b"nav" if !ncx => {
                    in_nav = attr(&e, b"epub:type")?
                        .is_some_and(|s| s.split_whitespace().any(|p| p == "toc"))
                }
                b"ol" if in_nav => depth += 1,
                b"navPoint" if ncx => {
                    levels.push(links.len());
                    links.push(Link {
                        depth: levels.len() as i32 - 1,
                        ..Link::default()
                    });
                }
                b"text" if ncx => capture = levels.last().copied(),
                b"a" if in_nav && !ncx => {
                    capture = Some(links.len());
                    links.push(Link {
                        target: attr(&e, b"href")?.unwrap_or_default(),
                        depth: (depth - 1).max(0),
                        ..Link::default()
                    });
                }
                b"content" if ncx => {
                    if let Some(&idx) = levels.last() {
                        links[idx].target = attr(&e, b"src")?.unwrap_or_default();
                    }
                }
                _ => {}
            },
            Event::Empty(e) if ncx && e.local_name().as_ref() == b"content" => {
                if let Some(&idx) = levels.last() {
                    links[idx].target = attr(&e, b"src")?.unwrap_or_default();
                }
            }
            Event::Text(t) => {
                if let Some(i) = capture {
                    links[i].label.push_str(&t.unescape()?);
                }
            }
            Event::End(e) => match e.local_name().as_ref() {
                b"text" | b"a" => capture = None,
                b"navPoint" => {
                    levels.pop();
                }
                b"nav" if !ncx => in_nav = false,
                b"ol" if in_nav => depth -= 1,
                _ => {}
            },
            Event::Eof => break,
            _ => {}
        }
    }
    Ok(links
        .into_iter()
        .enumerate()
        .filter_map(|(i, l)| {
            let idx = *spine.get(&resolve(path, &l.target).ok()?)?;
            let title = l.label.trim().to_owned();
            (!title.is_empty()).then_some(TocItem {
                id: format!("epub-nav-{i}"),
                title,
                page_index: idx,
                level: l.depth,
                children: vec![],
            })
        })
        .collect())
}

fn escape(s: &str) -> String {
    quick_xml::escape::escape(s).into_owned()
}
fn allowed(tag: &str) -> bool {
    matches!(
        tag,
        "p" | "div"
            | "section"
            | "article"
            | "aside"
            | "h1"
            | "h2"
            | "h3"
            | "h4"
            | "h5"
            | "h6"
            | "em"
            | "strong"
            | "b"
            | "i"
            | "u"
            | "s"
            | "span"
            | "ul"
            | "ol"
            | "li"
            | "blockquote"
            | "pre"
            | "code"
            | "br"
            | "hr"
            | "a"
            | "img"
            | "figure"
            | "figcaption"
            | "table"
            | "thead"
            | "tbody"
            | "tr"
            | "th"
            | "td"
            | "sup"
            | "sub"
            | "ruby"
            | "rt"
            | "rp"
            | "dl"
            | "dt"
            | "dd"
            | "small"
            | "mark"
    )
}

/// Render inert semantic XHTML. Only images from this book's manifest become data URLs.
fn render_chapter(
    source: &str,
    path: &str,
    zip: &mut ZipArchive<File>,
    media: &HashMap<&str, &str>,
    spine: &HashMap<String, i32>,
    budget: &mut usize,
) -> Result<(String, String, String)> {
    let xml = source
        .replace("&nbsp;", "&#160;")
        .replace("&mdash;", "&#8212;")
        .replace("&ndash;", "&#8211;")
        .replace("&copy;", "&#169;");
    let mut reader = Reader::from_str(&xml);
    let mut html = String::new();
    let mut plain = String::new();
    let mut title = String::new();
    let mut body = false;
    let mut skip = 0usize;
    let mut heading = false;
    let mut has_page = false;
    loop {
        let event = reader.read_event()?;
        match event {
            Event::Start(ref e) | Event::Empty(ref e) => {
                let tag = String::from_utf8_lossy(e.local_name().as_ref()).into_owned();
                let empty = matches!(event, Event::Empty(_));
                if tag == "body" {
                    body = true;
                    has_page = true;
                    continue;
                }
                if !body {
                    continue;
                }
                if skip > 0
                    || matches!(
                        tag.as_str(),
                        "script" | "style" | "iframe" | "object" | "form" | "template"
                    )
                {
                    if !empty {
                        skip += 1;
                    }
                    continue;
                }
                if !allowed(&tag) {
                    continue;
                }
                if matches!(tag.as_str(), "h1" | "h2" | "h3") && title.is_empty() {
                    heading = true;
                }
                html.push('<');
                html.push_str(&tag);
                for key in ["id", "title", "alt", "lang", "dir", "colspan", "rowspan"] {
                    if let Some(value) = attr(e, key.as_bytes())? {
                        html.push_str(&format!(" {key}=\"{}\"", escape(&value)));
                    }
                }
                if tag == "a" {
                    if let Some(href) = attr(e, b"href")? {
                        if let Ok(target) = resolve(path, &href) {
                            if let Some(idx) = spine.get(&target) {
                                let anchor = href.split_once('#').map(|(_, s)| s).unwrap_or("");
                                if target == path && !anchor.is_empty() {
                                    html.push_str(&format!(" href=\"#{}\"", escape(anchor)));
                                } else {
                                    html.push_str(&format!(" href=\"#aexus-chapter-{idx}\" data-aexus-chapter=\"{idx}\""));
                                    if !anchor.is_empty(){
                                        html.push_str(&format!(" data-aexus-fragment=\"{}\"",escape(anchor)));
                                    }
                                }
                            }
                        }
                    }
                }
                if tag == "img" {
                    if let Some(src) = attr(e, b"src")? {
                        if let Ok(target) = resolve(path, &src) {
                            if let Some(&mime) = media.get(target.as_str()) {
                                if matches!(
                                    mime,
                                    "image/png" | "image/jpeg" | "image/gif" | "image/webp"
                                ) {
                                    let data = read_part(zip, &target)?;
                                    let len = data.len().saturating_mul(4) / 3 + 64;
                                    ensure!(
                                        html.len() + len <= *budget,
                                        "EPUB images exceed in-memory reading limit"
                                    );
                                    html.push_str(&format!(
                                        " src=\"data:{mime};base64,{}\"",
                                        base64::engine::general_purpose::STANDARD.encode(data)
                                    ));
                                }
                            }
                        }
                    }
                }
                html.push('>');
                if empty && !matches!(tag.as_str(), "br" | "hr" | "img") {
                    html.push_str(&format!("</{tag}>"));
                }
                if matches!(
                    tag.as_str(),
                    "br" | "p" | "li" | "h1" | "h2" | "h3" | "tr" | "div"
                ) && !plain.ends_with('\n')
                {
                    plain.push('\n');
                }
            }
            Event::Text(t) if body && skip == 0 => {
                let val = t.unescape()?;
                html.push_str(&escape(&val));
                plain.push_str(&val);
                if heading {
                    title.push_str(&val);
                }
            }
            Event::CData(t) if body && skip == 0 => {
                let val = std::str::from_utf8(&t)?;
                html.push_str(&escape(val));
                plain.push_str(val);
            }
            Event::End(e) => {
                let tag = String::from_utf8_lossy(e.local_name().as_ref()).into_owned();
                if !body {
                    continue;
                }
                if skip > 0 {
                    skip -= 1;
                    continue;
                }
                if tag == "body" {
                    body = false;
                    continue;
                }
                if matches!(tag.as_str(), "h1" | "h2" | "h3") {
                    heading = false;
                }
                if allowed(&tag) && !matches!(tag.as_str(), "br" | "hr" | "img") {
                    html.push_str(&format!("</{tag}>"));
                }
            }
            Event::Eof => break,
            _ => {}
        }
    }
    if !has_page {
        bail!("EPUB spine resource has no XHTML body: {path}");
    }
    Ok((html, plain.trim().to_string(), title.trim().to_string()))
}
