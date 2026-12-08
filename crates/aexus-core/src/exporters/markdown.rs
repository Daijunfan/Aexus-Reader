use super::markdown_media::MarkdownAssets;
use super::outline::{write_file, StudyOutline};
use crate::db::AexusDatabase;
use crate::models::{CommentBlockKind, Excerpt, MindMapNode};
use aexus_mind::{Sheet, Topic};
use anyhow::{Context, Result};
use base64::Engine;
use serde_json::Value;
use sha2::{Digest, Sha256};
use std::collections::{BTreeSet, HashMap, HashSet};
use std::fmt::Write;
use std::path::Path;

fn label(raw: &str) -> String {
    raw.split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
        .replace('\\', "\\\\")
        .replace('[', "\\[")
        .replace(']', "\\]")
}

fn wiki(title: &str) -> String {
    let name = title
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
        .replace(['[', ']'], "")
        .replace('|', "｜");
    format!("[[{name}]]")
}

fn anchor(id: &str) -> String {
    let digest = hex::encode(Sha256::digest(id.as_bytes()));
    format!("topic-{}", &digest[..20])
}

fn clock(ms: i64) -> String {
    let s = ms.max(0) / 1000;
    if s >= 3600 {
        format!("{}:{:02}:{:02}", s / 3600, (s / 60) % 60, s % 60)
    } else {
        format!("{}:{:02}", s / 60, s % 60)
    }
}

fn tags(tags: &[String]) -> String {
    tags.iter()
        .map(|t| t.trim().trim_start_matches('#'))
        .filter(|s| !s.is_empty())
        .map(|s| format!("#{}", s.replace(['\n', '\r'], " ")))
        .collect::<BTreeSet<_>>()
        .into_iter()
        .collect::<Vec<_>>()
        .join(" ")
}

#[derive(Clone, Copy, PartialEq, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) enum HierarchyStyle {
    HeadingsAndBullets,
    PureIndentedOutline,
}

#[derive(Clone, serde::Deserialize)]
#[serde(default, rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct Options {
    hierarchy_style: HierarchyStyle,
    include_excerpts: bool,
    include_comments: bool,
    include_snapshots: bool,
    include_page_citations: bool,
    include_tags: bool,
    include_color_swatches: bool,
    use_obsidian_wikilinks: bool,
    render_cloze_as_highlight: bool,
    include_frontmatter: bool,
    include_table_of_contents: bool,
    include_cross_links: bool,
}
impl Default for Options {
    fn default() -> Self {
        Self {
            hierarchy_style: HierarchyStyle::HeadingsAndBullets,
            include_excerpts: true,
            include_comments: true,
            include_snapshots: true,
            include_page_citations: true,
            include_tags: true,
            include_color_swatches: false,
            use_obsidian_wikilinks: false,
            render_cloze_as_highlight: false,
            include_frontmatter: true,
            include_table_of_contents: true,
            include_cross_links: true,
        }
    }
}
impl Options {
    pub(super) fn for_format(obsidian: bool) -> Self {
        Self {
            use_obsidian_wikilinks: obsidian,
            render_cloze_as_highlight: obsidian,
            ..Self::default()
        }
    }
}
struct Notes<'a> {
    data: &'a StudyOutline,
    assets: MarkdownAssets,
    docs: HashMap<&'a str, &'a str>,
    sources: HashMap<&'a str, &'a Excerpt>,
    by_node: HashMap<&'a str, Vec<&'a str>>,
    used: HashSet<String>,
    out: String,
    options: Options,
}

impl<'a> Notes<'a> {
    fn quote(&mut self, text: &str) {
        let mut rendered = text.to_owned();
        if self.options.render_cloze_as_highlight {
            for token in aexus_review::parse_cloze_tokens(text).into_iter().rev() {
                if text[token.start..token.end]
                    .get(..3)
                    .is_some_and(|s| s.eq_ignore_ascii_case("{{c"))
                {
                    rendered
                        .replace_range(token.start..token.end, &format!("=={}==", token.answer));
                }
            }
        }
        for line in rendered.trim().lines() {
            self.out.push_str("> ");
            self.out.push_str(line);
            self.out.push('\n');
        }
    }

    fn excerpt(
        &mut self,
        ex: &Excerpt,
        seen_images: &mut HashSet<String>,
        seen_comments: &mut HashSet<String>,
        skip_primary_image: bool,
    ) -> Result<()> {
        self.used.insert(ex.id.clone());
        let text = ex.effective_cloze_markup();
        if self.options.include_excerpts {
            self.quote(if text.trim().is_empty() {
                ex.ocr_text.as_deref().unwrap_or("")
            } else {
                &text
            });
        }
        let location = ex
            .media_range
            .as_ref()
            .map(|r| format!("{}–{}", clock(r.start_ms), clock(r.end_ms)))
            .unwrap_or_else(|| format!("p. {}", i64::from(ex.page_index) + 1));
        let name = self
            .docs
            .get(ex.document_id.as_str())
            .copied()
            .unwrap_or(&ex.document_id);
        if self.options.include_page_citations {
            writeln!(self.out, "> — *{} · {}*\n", label(name), location)?;
        }
        if let Some(raw) = ex
            .image_path
            .as_deref()
            .filter(|s| self.options.include_snapshots && !s.trim().is_empty())
        {
            self.image_file(raw, "摘录截图", seen_images, skip_primary_image)?;
        }
        if let Some(note) = ex
            .comment_text
            .as_deref()
            .map(str::trim)
            .filter(|s| self.options.include_comments && !s.is_empty())
        {
            if seen_comments.insert(note.into()) {
                writeln!(self.out, "- **批注**　{}\n", note.replace('\n', "\n  "))?;
            }
        }
        let labels = tags(&ex.tags);
        if self.options.include_tags && !labels.is_empty() {
            writeln!(self.out, "{labels}\n")?;
        }
        Ok(())
    }

    fn image_file(
        &mut self,
        raw: &str,
        title: &str,
        seen: &mut HashSet<String>,
        embedded_backup: bool,
    ) -> Result<()> {
        let url = match self.assets.file(raw) {
            Ok(url) => url,
            Err(e)
                if embedded_backup
                    && e.chain().any(|c| {
                        c.downcast_ref::<std::io::Error>()
                            .is_some_and(|v| v.kind() == std::io::ErrorKind::NotFound)
                    }) =>
            {
                return Ok(())
            }
            Err(e) => return Err(e),
        };
        if seen.insert(url.clone()) {
            writeln!(self.out, "![{}]({url})\n", label(title))?;
        }
        Ok(())
    }

    fn topic(&mut self, topic: &Topic, depth: usize) -> Result<()> {
        let title = label(&topic.title);
        let a = anchor(&topic.id);
        writeln!(self.out, "<a id=\"{a}\"></a>")?;
        let color = if self.options.include_color_swatches {
            format!(
                " `[{}]`",
                crate::tokens::highlight_palette()
                    [topic.color_index().unwrap_or(0).clamp(0, 15) as usize]
                    .name
            )
        } else {
            String::new()
        };
        let heading =
            self.options.hierarchy_style == HierarchyStyle::HeadingsAndBullets && depth < 4;
        let indent = if self.options.hierarchy_style == HierarchyStyle::PureIndentedOutline {
            depth
        } else {
            depth.saturating_sub(4)
        };
        if heading {
            writeln!(self.out, "{} {title}{color}\n", "#".repeat(depth + 2))?;
        } else {
            writeln!(self.out, "{}- **{title}**{color}\n", "  ".repeat(indent))?;
        }
        let body_start = self.out.len();
        let mut images = HashSet::new();
        let mut comments = HashSet::new();
        let image_ref = topic
            .extras
            .get("image")
            .and_then(|v| v.get("src"))
            .and_then(Value::as_str)
            .map(|s| s.strip_prefix("xap:").unwrap_or(s).trim_start_matches('/'));
        let archived = topic
            .native_fields
            .get("image")
            .and_then(Value::as_str)
            .or_else(|| {
                image_ref.and_then(|k| self.data.book.resources.get(k).map(String::as_str))
            });
        if let Some(raw) = archived.filter(|s| self.options.include_snapshots && !s.is_empty()) {
            let encoded = raw
                .split_once(",")
                .filter(|(p, _)| p.starts_with("data:image/") && p.ends_with(";base64"))
                .map(|(_, s)| s)
                .unwrap_or(raw);
            let bytes = base64::engine::general_purpose::STANDARD
                .decode(encoded.split_whitespace().collect::<String>())
                .context("无效的工作簿内嵌图片")?;
            let url = self.assets.embedded(&bytes, image_ref.unwrap_or("topic"))?;
            images.insert(url.clone());
            writeln!(self.out, "![{title}]({url})\n")?;
        }
        let info: Option<MindMapNode> = topic
            .extras
            .get("aexus.margin.nodeDetails")
            .map(|v| serde_json::from_value(v.clone()))
            .transpose()?;
        let legacy = topic
            .extras
            .get("aexus.margin.legacyNodeID")
            .and_then(Value::as_str);
        let mut ids: Vec<&str> = topic.excerpt_id().into_iter().collect();
        for key in [
            "aexus.margin.excerptIDs",
            "aexusMergedExcerptIDs",
            "mergedExcerptIDs",
        ] {
            ids.extend(
                topic
                    .extras
                    .get(key)
                    .and_then(Value::as_array)
                    .into_iter()
                    .flatten()
                    .filter_map(Value::as_str),
            );
        }
        ids.extend(
            topic
                .extras
                .get("aexusSources")
                .and_then(Value::as_array)
                .into_iter()
                .flatten()
                .filter_map(|v| v["excerptID"].as_str()),
        );
        if ids.is_empty() {
            if let Some(node) = &info {
                ids.extend(node.excerpt_id.as_deref());
                ids.extend(node.merged_excerpt_ids.iter().map(String::as_str));
            }
        }
        for key in std::iter::once(topic.id.as_str()).chain(legacy) {
            if let Some(others) = self.by_node.get(key) {
                ids.extend(others);
            }
        }
        let mut seen_ids = HashSet::new();
        let linked: Vec<&'a Excerpt> = ids
            .into_iter()
            .filter(|id| seen_ids.insert(*id))
            .filter_map(|id| self.sources.get(id).copied())
            .collect();
        let text = if let Some(info) = info.as_ref().filter(|_| !self.options.include_comments) {
            info.body_text.trim()
        } else {
            topic.notes.trim()
        };
        if self.options.include_excerpts
            && !text.is_empty()
            && !linked.iter().any(|e| e.text.trim() == text)
        {
            self.quote(text);
            self.out.push('\n');
        }
        if let Some(f) = topic.equation.as_deref().filter(|s| !s.trim().is_empty()) {
            writeln!(self.out, "$$\n{f}\n$$\n")?;
        }
        if let Some(t) = &topic.task {
            writeln!(
                self.out,
                "- [{}] {}%　{} {}\n",
                if t.progress >= 100 { "x" } else { " " },
                t.progress,
                t.assignee,
                t.due.as_deref().unwrap_or("")
            )?;
        }
        if let Some(callout) = topic.callout.as_deref() {
            self.quote(callout);
            self.out.push('\n');
        }
        if let Some(url) = topic.link.as_deref().filter(|s| !s.is_empty()) {
            writeln!(
                self.out,
                "[链接](<{}>)\n",
                url.replace('<', "%3C")
                    .replace('>', "%3E")
                    .replace(['\r', '\n'], "")
            )?;
        }
        if let Some(node) = &info {
            if let Some(raw) = node
                .image_path
                .as_deref()
                .filter(|s| self.options.include_snapshots && !s.trim().is_empty())
            {
                self.image_file(raw, &title, &mut images, archived.is_some())?;
            }
            let comments_to_render = if self.options.include_comments {
                node.comments.as_slice()
            } else {
                &[]
            };
            for comment in comments_to_render {
                let body = comment.content.trim();
                if !body.is_empty() && comments.insert(body.to_owned()) {
                    if comment.kind == CommentBlockKind::Latex {
                        writeln!(self.out, "$$\n{}\n$$\n", body.trim_matches('$'))?;
                    } else if !self.options.include_excerpts
                        || !text.lines().any(|line| line.trim() == body)
                    {
                        writeln!(self.out, "- **批注**　{}\n", body.replace('\n', "\n  "))?;
                    }
                }
                if let Some(raw) = comment
                    .image_path
                    .as_deref()
                    .filter(|s| !s.trim().is_empty())
                {
                    self.image_file(raw, "批注配图", &mut images, false)?;
                } else if !comment.drawing_strokes.is_empty() {
                    writeln!(
                        self.out,
                        "- 手绘批注（{} 笔）\n",
                        comment.drawing_strokes.len()
                    )?;
                }
            }
        }
        for (index, ex) in linked.iter().enumerate() {
            self.excerpt(
                ex,
                &mut images,
                &mut comments,
                index == 0 && archived.is_some(),
            )?;
        }
        if self.options.include_page_citations && linked.is_empty() {
            if let (Some(doc), Some(page)) = (topic.document_id(), topic.page_index()) {
                writeln!(
                    self.out,
                    "> — *{} · p. {}*\n",
                    label(self.docs.get(doc).copied().unwrap_or(doc)),
                    i64::from(page) + 1
                )?;
            }
        }
        let labels = tags(&topic.labels);
        if self.options.include_tags && !labels.is_empty() {
            writeln!(self.out, "{labels}\n")?;
        }
        if !heading {
            let body = self.out.split_off(body_start);
            let prefix = "  ".repeat(indent + 1);
            for line in body.lines() {
                if !line.is_empty() {
                    self.out.push_str(&prefix);
                }
                self.out.push_str(line);
                self.out.push('\n');
            }
        }
        Ok(())
    }

    fn sheet(&mut self, sheet: &Sheet) -> Result<()> {
        let mut topics: Vec<_> = std::iter::once(&sheet.root)
            .chain(&sheet.floating)
            .map(|t| (t, 0))
            .collect();
        topics.reverse();
        let mut titles = HashMap::new();
        while let Some((t, depth)) = topics.pop() {
            titles.insert(t.id.as_str(), t.title.as_str());
            self.topic(t, depth)?;
            topics.extend(t.children.iter().rev().map(|c| (c, depth + 1)));
        }
        let link = |id: &str| {
            let name = titles.get(id).copied().unwrap_or(id);
            if self.options.use_obsidian_wikilinks {
                wiki(name)
            } else {
                format!("[{}](#{})", label(name), anchor(id))
            }
        };
        if !sheet.boundaries.is_empty() || !sheet.summaries.is_empty() {
            writeln!(self.out, "### 分组与概要\n")?;
        }
        for (title, topics) in sheet
            .boundaries
            .iter()
            .map(|b| (&b.title, &b.topics))
            .chain(sheet.summaries.iter().map(|s| (&s.title, &s.topics)))
        {
            writeln!(
                self.out,
                "- **{}**　{}",
                label(title),
                topics
                    .iter()
                    .map(|id| link(id))
                    .collect::<Vec<_>>()
                    .join("、")
            )?;
        }
        if self.options.include_cross_links && !sheet.relationships.is_empty() {
            writeln!(self.out, "\n### 交叉链接\n")?;
        }
        for r in sheet
            .relationships
            .iter()
            .filter(|_| self.options.include_cross_links)
        {
            writeln!(
                self.out,
                "- {} {} {}　{}",
                link(&r.source),
                if r.start_arrow.as_deref() == Some("arrow") {
                    "↔"
                } else {
                    "→"
                },
                link(&r.target),
                label(&r.title)
            )?;
        }
        self.out.push('\n');
        Ok(())
    }
}

pub(super) fn export(db: &AexusDatabase, id: &str, out: &Path) -> Result<()> {
    write(db, StudyOutline::read(db, id)?, out, false)
}

pub(super) fn write(
    db: &AexusDatabase,
    data: StudyOutline,
    out: &Path,
    obsidian: bool,
) -> Result<()> {
    write_configured(db, data, out, Options::for_format(obsidian))
}
pub(super) fn write_configured(
    db: &AexusDatabase,
    data: StudyOutline,
    out: &Path,
    options: Options,
) -> Result<()> {
    data.protect_output(db, out)?;
    let obsidian = options.use_obsidian_wikilinks;
    let mut by_node: HashMap<&str, Vec<&str>> = HashMap::new();
    for ex in &data.excerpts {
        if let Some(node) = ex.linked_node_id.as_deref() {
            by_node.entry(node).or_default().push(&ex.id);
        }
    }
    let mut md = Notes {
        data: &data,
        options,
        assets: MarkdownAssets::new(&db.storage_root(), out)?,
        by_node,
        docs: data
            .documents
            .iter()
            .map(|d| (d.id.as_str(), d.title.as_str()))
            .collect(),
        sources: data.excerpts.iter().map(|e| (e.id.as_str(), e)).collect(),
        used: HashSet::new(),
        out: String::new(),
    };
    let mut nodes = 0;
    let mut roots = Vec::new();
    for sheet in &data.book.sheets {
        let mut todo: Vec<_> = std::iter::once(&sheet.root)
            .chain(&sheet.floating)
            .collect();
        roots.extend(todo.iter().copied());
        while let Some(t) = todo.pop() {
            nodes += 1;
            todo.extend(&t.children);
        }
    }
    let aliases = if obsidian {
        format!(
            "aliases: {}\n",
            serde_json::to_string(&[&data.study.title])?
        )
    } else {
        String::new()
    };
    if md.options.include_frontmatter {
        writeln!(md.out,"---\ntitle: {}\n{aliases}study_set_id: {}\nexported_at: {}\ndocuments_count: {}\nnodes_count: {nodes}\nexcerpts_count: {}\n{}---\n",
        serde_json::to_string(&data.study.title)?,serde_json::to_string(&data.study.id)?,serde_json::to_string(&chrono::Utc::now().to_rfc3339())?,data.documents.len(),data.excerpts.len(),if md.options.include_tags&&!data.study.tags.is_empty(){format!("tags: {}\n",serde_json::to_string(&data.study.tags)?)}else{String::new()})?;
    }
    writeln!(md.out, "# {}\n", label(&data.study.title))?;
    if !data.documents.is_empty() {
        let docs = data
            .documents
            .iter()
            .map(|d| {
                let extent = d
                    .media_info
                    .as_ref()
                    .map(|m| clock(m.duration_ms))
                    .unwrap_or_else(|| format!("{}p", d.page_count));
                format!(
                    "{} ({extent})",
                    if obsidian {
                        wiki(&d.title)
                    } else {
                        label(&d.title)
                    }
                )
            })
            .collect::<Vec<_>>();
        writeln!(md.out, "> **关联文献**　{}\n", docs.join(" · "))?;
    }
    if md.options.include_table_of_contents && roots.len() > 1 {
        writeln!(md.out, "## 目录导航\n")?;
        for t in roots {
            writeln!(md.out, "- [{}](#{})", label(&t.title), anchor(&t.id))?;
        }
        md.out.push('\n');
    }
    for sheet in &data.book.sheets {
        if data.book.sheets.len() > 1 {
            writeln!(md.out, "## {}\n", label(&sheet.title))?;
        }
        md.sheet(sheet)?;
    }
    let rest: Vec<_> = data
        .excerpts
        .iter()
        .filter(|ex| !md.used.contains(&ex.id))
        .collect();
    if md.options.include_excerpts && !rest.is_empty() {
        writeln!(md.out, "## 未入脑图摘录汇总\n")?;
        for ex in rest {
            md.excerpt(ex, &mut HashSet::new(), &mut HashSet::new(), false)?;
        }
    }
    write_file(out, md.out.as_bytes())
}
