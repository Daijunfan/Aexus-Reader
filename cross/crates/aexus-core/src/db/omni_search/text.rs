use anyhow::Result;
use unicode_segmentation::UnicodeSegmentation;

mod matching;
mod projection;
pub(super) use projection::plain;

const SNIPPET_GRAPHEMES: usize = 320;

pub(super) fn clipped(raw: &str) -> String {
    let projected = plain(raw);
    let mut graphemes = projected.graphemes(true);
    let mut text: String = graphemes.by_ref().take(SNIPPET_GRAPHEMES).collect();
    if graphemes.next().is_some() {
        text.push('…');
    }
    text
}

pub(super) struct Highlighter(matching::Pattern);

impl Highlighter {
    pub(super) fn new(query: &str) -> Result<Self> {
        Ok(Self(matching::Pattern::new(query)?))
    }

    pub(super) fn snippet(&self, raw: &str) -> String {
        let text = plain(raw);
        let Some(found) = self.0.find(&text) else {
            return text.graphemes(true).take(120).collect();
        };
        let begin = text[..found.start].grapheme_indices(true).rev().nth(27)
            .map_or(0, |(index, _)| index);
        let matched = &text[found.start..found.end];
        let match_end = found.start + prefix_end(matched, 160);
        let end = if match_end == found.end {
            match_end + prefix_end(&text[match_end..], 44)
        } else {
            match_end
        };
        format!(
            "{}{}【{}】{}{}",
            if begin == 0 { "" } else { "…" },
            &text[begin..found.start],
            &text[found.start..match_end],
            &text[match_end..end],
            if end == text.len() { "" } else { "…" },
        ).replace('\n', " ")
    }
}

fn prefix_end(text: &str, count: usize) -> usize {
    text.grapheme_indices(true).nth(count).map_or(text.len(), |(index, _)| index)
}

#[cfg(test)]
mod tests;
