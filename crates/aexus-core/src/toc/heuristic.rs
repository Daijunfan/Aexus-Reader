//! The native bounded PDF heading rules, applied to physical text lines.

use crate::models::TocItem;
use anyhow::{anyhow, Result};
use regex::Regex;
use std::collections::HashSet;
use std::sync::OnceLock;
use unicode_normalization::UnicodeNormalization;
use unicode_segmentation::UnicodeSegmentation;

pub(crate) const MAX_SCAN_PAGES: i32 = 520;
pub(crate) const MAX_SCAN_LINES: usize = 18;
const MIN_TITLE_LENGTH: usize = 2;
const MAX_TITLE_LENGTH: usize = 68;
const MAX_FIRST_TITLE_LENGTH: usize = 48;

struct Patterns {
    chapter: Regex,
    subsection: Regex,
}

impl Patterns {
    fn shared() -> Result<&'static Self> {
        static PATTERNS: OnceLock<std::result::Result<Patterns, regex::Error>> = OnceLock::new();
        PATTERNS.get_or_init(|| {
            Ok(Self {
                chapter: Regex::new(
                    r"^(?:第[一二三四五六七八九十百零\d]+[章节篇部]|Chapter\s+\d+|CHAPTER\s+\d+|Part\s+[IVX\d]+|[一二三四五六七八九十]+、)",
                )?,
                subsection: Regex::new(r"^(\d+(?:\.\d+){0,2})\s+[A-Za-z\u4e00-\u9fa5]")?,
            })
        }).as_ref().map_err(|error| anyhow!("invalid PDF heading pattern: {error}"))
    }
}

pub(crate) struct PdfHeadings {
    patterns: &'static Patterns,
    seen: HashSet<String>,
    flat: Vec<TocItem>,
}

impl PdfHeadings {
    pub(crate) fn new() -> Result<Self> {
        Ok(Self { patterns: Patterns::shared()?, seen: HashSet::new(), flat: Vec::new() })
    }

    pub(crate) fn push_page<'a>(&mut self, page_index: i32, lines: impl IntoIterator<Item = &'a str>) {
        if !(0..MAX_SCAN_PAGES).contains(&page_index) {
            return;
        }
        for (ordinal, line) in lines.into_iter().map(str::trim)
            .filter(|line| !line.is_empty()).take(MAX_SCAN_LINES).enumerate()
        {
            // Swift String.count counts extended graphemes, not UTF-8 bytes/scalars.
            let length = line.graphemes(true).count();
            if !(MIN_TITLE_LENGTH..=MAX_TITLE_LENGTH).contains(&length) {
                continue;
            }
            let level = if self.patterns.chapter.is_match(line) {
                Some(0)
            } else if let Some(captures) = self.patterns.subsection.captures(line) {
                captures.get(1).map(|number| number.as_str().bytes()
                    .filter(|byte| *byte == b'.').count().min(2) as i32)
            } else if page_index == 0 && ordinal == 0 && length <= MAX_FIRST_TITLE_LENGTH {
                Some(0)
            } else {
                None
            };
            if let Some(level) = level {
                if self.seen.insert(line.to_lowercase().nfc().collect()) {
                    self.flat.push(TocItem {
                        id: String::new(), title: line.to_owned(), page_index,
                        level, anchor: None, children: Vec::new(),
                    });
                }
            }
        }
    }

    pub(crate) fn finish(self) -> Vec<TocItem> {
        tree_from_flat(self.flat)
    }
}

pub(crate) fn source_lines(text: &str) -> impl Iterator<Item = &str> {
    // Foundation's .newlines also recognizes vertical-tab, form-feed and Unicode separators.
    text.split(['\n', '\r', '\u{000b}', '\u{000c}', '\u{0085}', '\u{2028}', '\u{2029}'])
}

pub(super) fn tree_from_flat(flat: Vec<TocItem>) -> Vec<TocItem> {
    fn flush(stack: &mut Vec<TocItem>, roots: &mut Vec<TocItem>) {
        if let Some(item) = stack.pop() {
            if let Some(parent) = stack.last_mut() {
                parent.children.push(item);
            } else {
                roots.push(item);
            }
        }
    }
    let (mut roots, mut stack) = (Vec::new(), Vec::<TocItem>::new());
    for item in flat {
        while stack.last().is_some_and(|last| last.level >= item.level) {
            flush(&mut stack, &mut roots);
        }
        stack.push(item);
    }
    while !stack.is_empty() {
        flush(&mut stack, &mut roots);
    }
    roots
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn native_heading_rules_preserve_order_levels_and_deduplicate() -> Result<()> {
        let mut headings = PdfHeadings::new()?;
        headings.push_page(0, ["A short cover title", "第一章 概述", "1.1 Scope", "1.1.1 Detail"]);
        headings.push_page(1, ["Not a title on later pages", "CHAPTER 2 Methods", "chapter 2 methods",
            "一、附录", "1.1 Scope", "1.2.3.4 Not a supported subsection"]);
        let items = headings.finish();
        assert_eq!(items.iter().map(|item| item.title.as_str()).collect::<Vec<_>>(),
            ["A short cover title", "第一章 概述", "CHAPTER 2 Methods", "一、附录"]);
        assert_eq!(items[1].children[0].title, "1.1 Scope");
        assert_eq!(items[1].children[0].children[0].title, "1.1.1 Detail");
        assert_eq!(items[2].page_index, 1);
        Ok(())
    }

    #[test]
    fn scanning_limits_count_nonempty_lines_and_swift_graphemes() -> Result<()> {
        let mut headings = PdfHeadings::new()?;
        let long = format!("Chapter 1 {}", "e\u{301}".repeat(58));
        assert_eq!(long.graphemes(true).count(), 68);
        headings.push_page(0, ["", &long]);
        let mut lines = vec!["ordinary body"; MAX_SCAN_LINES];
        lines.push("Chapter 9 Too late on page");
        headings.push_page(1, lines);
        headings.push_page(519, ["Part IV Last scanned page"]);
        headings.push_page(520, ["Chapter 3 Outside scan"]);
        let items = headings.finish();
        assert_eq!(items.len(), 2);
        assert_eq!(items[0].title, long);
        assert_eq!(items[1].page_index, 519);
        Ok(())
    }

    #[test]
    fn canonical_unicode_duplicates_keep_the_first_display_title() -> Result<()> {
        let mut headings = PdfHeadings::new()?;
        headings.push_page(1, ["Chapter 1 Café", "CHAPTER 1 Cafe\u{301}"]);
        let items = headings.finish();
        assert_eq!(items.len(), 1);
        assert_eq!(items[0].title, "Chapter 1 Café");
        Ok(())
    }

    #[test]
    fn first_line_fallback_is_only_the_first_nonempty_line_of_page_zero() -> Result<()> {
        let mut headings = PdfHeadings::new()?;
        headings.push_page(0, ["x", "A short later line"]);
        headings.push_page(1, ["A short first line on page two"]);
        assert!(headings.finish().is_empty());
        Ok(())
    }
}
