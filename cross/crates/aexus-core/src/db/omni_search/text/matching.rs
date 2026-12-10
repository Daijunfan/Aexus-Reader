//! Match canonically equivalent display text without changing its original bytes.
use anyhow::Result;
use regex::{Regex, RegexBuilder};
use std::ops::Range;
use unicode_normalization::UnicodeNormalization;
use unicode_segmentation::UnicodeSegmentation;

pub(super) struct Pattern(Option<Regex>);

impl Pattern {
    pub(super) fn new(query: &str) -> Result<Self> {
        let expression = if query.is_empty() {
            None
        } else {
            let canonical: String = query.nfc().collect();
            Some(RegexBuilder::new(&regex::escape(&canonical)).case_insensitive(true).build()?)
        };
        Ok(Self(expression))
    }

    pub(super) fn find(&self, raw: &str) -> Option<Range<usize>> {
        let expression = self.0.as_ref()?;
        if raw.is_ascii() && !raw.contains("\r\n") {
            return expression.find(raw).map(|found| found.range());
        }
        let mut normalized = String::with_capacity(raw.len());
        let mut boundaries = Vec::new();
        for (offset, grapheme) in raw.grapheme_indices(true) {
            boundaries.push((normalized.len(), offset));
            normalized.extend(grapheme.nfc());
        }
        boundaries.push((normalized.len(), raw.len()));
        let mut cursor = 0;
        while let Some(found) = expression.find_at(&normalized, cursor) {
            let start = boundaries.binary_search_by_key(&found.start(), |(normal, _)| *normal);
            let end = boundaries.binary_search_by_key(&found.end(), |(normal, _)| *normal);
            if let (Ok(start), Ok(end)) = (start, end) {
                return Some(boundaries[start].1..boundaries[end].1);
            }
            // Do not split an original grapheme or skip an overlapping later match.
            let next = match start {
                Ok(position) => position + 1,
                Err(position) => position,
            };
            cursor = boundaries.get(next)?.0;
        }
        None
    }
}
