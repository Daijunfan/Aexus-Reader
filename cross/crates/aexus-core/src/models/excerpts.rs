//! Source excerpts, cloze ranges, and UTF-16-aware cloze rendering.

use serde::{Deserialize, Serialize};
use uuid::Uuid;

use super::geometry::{decode_text_anchor, CodableRect, ReaderTextGeometryAnchor};
use super::{default_one_i32, now_millis};

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ClozeSpan {
    pub id: String,
    #[serde(default = "default_one_i32")]
    pub cloze_index: i32,
    pub location: i32,
    pub length: i32,
    pub answer_text: String,
    #[serde(default)]
    pub hint: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub enum ExcerptKind {
    #[default]
    Text,
    RectImage,
    LassoImage,
    OcrText,
    MediaClip,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MediaTimeRange {
    #[serde(alias = "startMilliseconds")]
    pub start_ms: i64,
    #[serde(alias = "endMilliseconds")]
    pub end_ms: i64,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Excerpt {
    pub id: String,
    #[serde(rename = "studySetID")]
    pub study_set_id: String,
    #[serde(rename = "documentID")]
    pub document_id: String,
    pub page_index: i32,
    #[serde(default)]
    pub kind: ExcerptKind,
    #[serde(default)]
    pub text: String,
    #[serde(default)]
    pub ocr_text: Option<String>,
    #[serde(default)]
    pub image_path: Option<String>,
    #[serde(default)]
    pub rects: Vec<CodableRect>,
    #[serde(default,deserialize_with="decode_text_anchor",skip_serializing_if="Option::is_none")]
    pub text_geometry_anchor:Option<ReaderTextGeometryAnchor>,
    #[serde(default)]
    pub color_index: i32,
    #[serde(default)]
    pub cloze_spans: Vec<ClozeSpan>,
    #[serde(rename = "linkedNodeID", default)]
    pub linked_node_id: Option<String>,
    #[serde(default)]
    pub tags: Vec<String>,
    #[serde(default)]
    pub is_emphasis: bool,
    pub created_at: f64,
    pub updated_at: f64,
    #[serde(default)]
    pub comment_text: Option<String>,
    #[serde(default)]
    pub media_range: Option<MediaTimeRange>,
}

impl Excerpt {
    /// Resolve Swift NSRange offsets in UTF-16. Imports can retain stale ranges after OCR edits.
    pub fn effective_cloze_markup(&self) -> String {
        if self.cloze_spans.is_empty() { return self.text.clone(); }
        use std::ops::Range;
        static EXISTING: std::sync::OnceLock<regex::Regex> = std::sync::OnceLock::new();
        let existing = EXISTING.get_or_init(|| regex::Regex::new(r"\{\{[^{}]+\}\}").unwrap());
        let mut occupied: Vec<Range<usize>> = existing.find_iter(&self.text).map(|m| m.range()).collect();
        let mut boundaries = Vec::new();
        let mut units = 0_i64;
        for (byte, ch) in self.text.char_indices() {
            boundaries.push((units, byte));
            units += ch.len_utf16() as i64;
        }
        boundaries.push((units,self.text.len()));
        let to_byte = |offset| boundaries.binary_search_by_key(&offset, |&(u,_)| u).ok().map(|i| boundaries[i].1);
        let mut spans: Vec<_> = self.cloze_spans.iter().collect();
        spans.sort_by_key(|s| (s.location, s.cloze_index));
        let mut insertions = Vec::new();
        for span in spans {
            let offset = i64::from(span.location);
            let available = |r: &Range<usize>| !occupied.iter().any(|other| r.start < other.end && other.start < r.end);
            let direct = to_byte(offset).zip(to_byte(offset + i64::from(span.length)))
                .filter(|(start,end)| start < end).map(|(start,end)| start..end).filter(&available);
            let range = direct.clone().filter(|r| span.answer_text.is_empty() || &self.text[r.clone()] == span.answer_text.as_str())
                .or_else(|| {
                    if span.answer_text.is_empty() { return None; }
                    self.text.match_indices(span.answer_text.as_str()).map(|(byte,s)| byte..byte+s.len())
                        .filter(&available).min_by_key(|r| {
                            let i = boundaries.binary_search_by_key(&r.start, |&(_,b)| b).unwrap();
                            (boundaries[i].0 - offset).abs()
                        })
                }).or_else(|| direct.filter(|_| !self.text.contains("{{")));
            if let Some(range) = range {
                occupied.push(range.clone());
                insertions.push((range,span));
            }
        }
        insertions.sort_by_key(|(r,_)| std::cmp::Reverse(r.start));
        let mut markup = self.text.clone();
        for (range, span) in insertions {
            let answer = if span.answer_text.is_empty() { &self.text[range.clone()] } else { &span.answer_text };
            let hint = span.hint.as_deref().filter(|s| !s.is_empty()).map(|s| format!("::{s}")).unwrap_or_default();
            markup.replace_range(range, &format!("{{{{c{}::{answer}{hint}}}}}",span.cloze_index));
        }
        markup
    }
    pub fn new(
        study_set_id: impl Into<String>,
        document_id: impl Into<String>,
        page_index: i32,
        text: impl Into<String>,
        color_index: i32,
    ) -> Self {
        let now = now_millis();
        Self {
            id: Uuid::new_v4().to_string().to_uppercase(),
            study_set_id: study_set_id.into(),
            document_id: document_id.into(),
            page_index: page_index.max(0),
            kind: ExcerptKind::Text,
            text: text.into(),
            ocr_text: None,
            image_path: None,
            rects: Vec::new(),
            text_geometry_anchor:None,
            color_index: color_index.clamp(0, 15),
            cloze_spans: Vec::new(),
            linked_node_id: None,
            tags: Vec::new(),
            is_emphasis: false,
            created_at: now,
            updated_at: now,
            comment_text: None,
            media_range: None,
        }
    }
}
