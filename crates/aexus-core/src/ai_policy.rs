use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub enum AiPermissionPreset {
    #[default]
    Full,
    Scoped,
    ReadOnly,
    Custom,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub enum AiPageScopeMode {
    #[default]
    All,
    AllowOnly,
    Deny,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct AiPageScope {
    #[serde(default)]
    pub mode: AiPageScopeMode,
    #[serde(default)]
    pub ranges: String,
    #[serde(default)]
    pub document_id: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AiCapabilities {
    #[serde(default = "default_true")]
    pub read: bool,
    #[serde(default = "default_true")]
    pub excerpt: bool,
    #[serde(default = "default_true")]
    pub outline: bool,
    #[serde(default = "default_true")]
    pub mindmap: bool,
    #[serde(default = "default_true")]
    pub studyset: bool,
}

fn default_true() -> bool {
    true
}

impl Default for AiCapabilities {
    fn default() -> Self {
        Self::all()
    }
}

impl AiCapabilities {
    pub const fn all() -> Self {
        Self {
            read: true,
            excerpt: true,
            outline: true,
            mindmap: true,
            studyset: true,
        }
    }

    pub const fn read_only() -> Self {
        Self {
            read: true,
            excerpt: false,
            outline: false,
            mindmap: false,
            studyset: false,
        }
    }

    pub const fn all_enabled(&self) -> bool {
        self.read && self.excerpt && self.outline && self.mindmap && self.studyset
    }

    pub const fn any_write(&self) -> bool {
        self.excerpt || self.outline || self.mindmap || self.studyset
    }

    pub const fn any_enabled(&self) -> bool {
        self.read || self.any_write()
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AiCapability {
    Read,
    Excerpt,
    Outline,
    Mindmap,
    Studyset,
}

impl AiCapability {
    pub const fn as_str(&self) -> &'static str {
        match self {
            Self::Read => "read",
            Self::Excerpt => "excerpt",
            Self::Outline => "outline",
            Self::Mindmap => "mindmap",
            Self::Studyset => "studyset",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AiPermissionPolicy {
    #[serde(default)]
    pub preset: AiPermissionPreset,
    #[serde(default)]
    pub page_scope: AiPageScope,
    #[serde(default)]
    pub capabilities: AiCapabilities,
}

impl Default for AiPermissionPolicy {
    fn default() -> Self {
        Self::full()
    }
}

impl AiPermissionPolicy {
    pub fn full() -> Self {
        Self {
            preset: AiPermissionPreset::Full,
            page_scope: AiPageScope {
                mode: AiPageScopeMode::All,
                ranges: String::new(),
                document_id: None,
            },
            capabilities: AiCapabilities::all(),
        }
    }

    pub fn read_only() -> Self {
        Self {
            preset: AiPermissionPreset::ReadOnly,
            page_scope: AiPageScope {
                mode: AiPageScopeMode::All,
                ranges: String::new(),
                document_id: None,
            },
            capabilities: AiCapabilities::read_only(),
        }
    }

    pub fn is_full(&self) -> bool {
        self.page_scope.mode == AiPageScopeMode::All && self.capabilities.all_enabled()
    }

    pub fn is_page_restricted(&self) -> bool {
        self.page_scope.mode != AiPageScopeMode::All
    }

    pub fn allows_capability(&self, capability: AiCapability) -> bool {
        match capability {
            AiCapability::Read => self.capabilities.read,
            AiCapability::Excerpt => self.capabilities.excerpt,
            AiCapability::Outline => self.capabilities.outline,
            AiCapability::Mindmap => self.capabilities.mindmap,
            AiCapability::Studyset => self.capabilities.studyset,
        }
    }

    pub fn validate(&self) -> Result<(), String> {
        if self.page_scope.mode != AiPageScopeMode::All {
            parse_one_based_page_ranges(&self.page_scope.ranges, None)?;
        }
        Ok(())
    }

    /// Evaluates whether the 0-based `page_index` of an optional `document_id` is permitted.
    pub fn allows_page(&self, document_id: Option<&str>, page_index: i32) -> bool {
        if page_index < 0 {
            return false;
        }
        match self.page_scope.mode {
            AiPageScopeMode::All => true,
            AiPageScopeMode::AllowOnly => {
                if let Some(scoped_doc) = self
                    .page_scope
                    .document_id
                    .as_deref()
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                {
                    match document_id {
                        Some(doc_id) if doc_id.eq_ignore_ascii_case(scoped_doc) => {}
                        _ => return false,
                    }
                }
                match parse_one_based_page_ranges(&self.page_scope.ranges, None) {
                    Ok(parsed) => parsed.contains_zero_based(page_index),
                    Err(_) => false,
                }
            }
            AiPageScopeMode::Deny => {
                if let Some(scoped_doc) = self
                    .page_scope
                    .document_id
                    .as_deref()
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                {
                    if let Some(doc_id) = document_id {
                        if !doc_id.eq_ignore_ascii_case(scoped_doc) {
                            return true;
                        }
                    }
                }
                match parse_one_based_page_ranges(&self.page_scope.ranges, None) {
                    Ok(parsed) => !parsed.contains_zero_based(page_index),
                    Err(_) => false,
                }
            }
        }
    }

    /// Returns `(sanitized_context, page_was_blocked)`.
    pub fn sanitize_context(&self, ctx: &AiLiveContext) -> (AiLiveContext, bool) {
        let mut sanitized = ctx.clone();
        let page_blocked = ctx
            .page_index
            .is_some_and(|p| !self.allows_page(ctx.document_id.as_deref(), p));
        let sel_doc_explicit = ctx
            .selection_document_id
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty());
        let ctx_doc = ctx
            .document_id
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty());
        let sel_doc_mismatch = match (sel_doc_explicit, ctx_doc) {
            (Some(s_doc), Some(c_doc)) => !s_doc.eq_ignore_ascii_case(c_doc),
            _ => false,
        };
        let sel_doc = sel_doc_explicit.or(ctx_doc);
        let sel_page = ctx.selection_page_index.or(ctx.page_index);
        let sel_blocked = sel_doc_mismatch
            || match sel_page {
                Some(p) => !self.allows_page(sel_doc, p),
                None => self.is_page_restricted(),
            };
        if !self.capabilities.read || page_blocked || sel_blocked {
            sanitized.selection_text = None;
            sanitized.selection_document_id = None;
            sanitized.selection_page_index = None;
            sanitized.active_excerpt_id = None;
            sanitized.active_excerpt_text = None;
        }
        if !self.capabilities.read {
            sanitized.selected_node_titles.clear();
            sanitized.selected_items.clear();
            sanitized.active_card = None;
        } else if let Some(card) = sanitized.active_card.as_ref() {
            let card_blocked = if self.is_page_restricted() {
                match card.page_index {
                    Some(p) => !self.allows_page(card.document_id.as_deref(), p),
                    None => self.page_scope.mode == AiPageScopeMode::AllowOnly,
                }
            } else {
                false
            };
            if card_blocked {
                sanitized.active_card = None;
            }
        }
        if !self.is_full() {
            sanitized.workbook_path = None;
        }
        (sanitized, page_blocked)
    }

    /// Filters page-scoped metadata and redacts filesystem paths on an `AexusDocument`
    /// when a restricted or page-scoped policy is active.
    pub fn sanitize_document(&self, doc: &mut crate::models::AexusDocument) {
        if self.is_page_restricted() {
            let doc_id = doc.id.clone();
            doc.bookmarks
                .retain(|&p| self.allows_page(Some(&doc_id), p));
            if let Some(items) = doc.custom_toc.take() {
                doc.custom_toc = Some(filter_toc_items_by_policy(self, &doc_id, items));
            }
            if let Some(folds) = doc.pdf_reading_folds.take() {
                doc.pdf_reading_folds = Some(
                    folds
                        .into_iter()
                        .filter(|fold| {
                            fold.bands
                                .iter()
                                .all(|b| self.allows_page(Some(&doc_id), b.page_index))
                        })
                        .collect(),
                );
            }
        }
        if !self.is_full() {
            doc.file_path = REDACTED_PATH_MARKER.to_owned();
            if doc.original_file_path.is_some() {
                doc.original_file_path = Some(REDACTED_PATH_MARKER.to_owned());
            }
            if doc.cover_image_path.is_some() {
                doc.cover_image_path = Some(REDACTED_PATH_MARKER.to_owned());
            }
        }
    }
}

pub fn filter_toc_items_by_policy(
    policy: &AiPermissionPolicy,
    document_id: &str,
    items: Vec<crate::models::TocItem>,
) -> Vec<crate::models::TocItem> {
    let mut out = Vec::new();
    for mut item in items {
        let filtered_children =
            filter_toc_items_by_policy(policy, document_id, std::mem::take(&mut item.children));
        if policy.allows_page(Some(document_id), item.page_index) {
            item.children = filtered_children;
            out.push(item);
        } else {
            out.extend(filtered_children);
        }
    }
    out
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct AiSelectedLibraryItem {
    #[serde(default)]
    pub id: String,
    #[serde(default)]
    pub kind: String,
    #[serde(default)]
    pub title: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct AiActiveReviewCard {
    #[serde(default)]
    pub card_id: String,
    #[serde(default)]
    pub deck_name: String,
    #[serde(default)]
    pub front_title: String,
    #[serde(default)]
    pub front_prompt: String,
    #[serde(default)]
    pub back_content: String,
    #[serde(default)]
    pub cloze_markup: String,
    #[serde(default)]
    pub flipped: bool,
    #[serde(default)]
    pub source_node_id: Option<String>,
    #[serde(default)]
    pub document_id: Option<String>,
    #[serde(default)]
    pub page_index: Option<i32>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct AiLiveContext {
    #[serde(default)]
    pub workspace: String,
    #[serde(default)]
    pub document_id: Option<String>,
    #[serde(default)]
    pub document_title: Option<String>,
    #[serde(default)]
    pub document_format: Option<String>,
    #[serde(default)]
    pub page_index: Option<i32>,
    #[serde(default)]
    pub page_count: Option<i32>,
    #[serde(default)]
    pub selection_text: Option<String>,
    #[serde(default)]
    pub selection_document_id: Option<String>,
    #[serde(default)]
    pub selection_page_index: Option<i32>,
    #[serde(default)]
    pub active_excerpt_id: Option<String>,
    #[serde(default)]
    pub active_excerpt_text: Option<String>,
    #[serde(default)]
    pub study_set_id: Option<String>,
    #[serde(default)]
    pub study_set_title: Option<String>,
    #[serde(default)]
    pub selected_node_ids: Vec<String>,
    #[serde(default)]
    pub selected_node_titles: Vec<String>,
    #[serde(default)]
    pub library_section: Option<String>,
    #[serde(default)]
    pub folder_id: Option<String>,
    #[serde(default)]
    pub folder_name: Option<String>,
    #[serde(default)]
    pub active_tag: Option<String>,
    #[serde(default)]
    pub selected_items: Vec<AiSelectedLibraryItem>,
    #[serde(default)]
    pub review_deck_name: Option<String>,
    #[serde(default)]
    pub active_card: Option<AiActiveReviewCard>,
    #[serde(default)]
    pub workbook_path: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PageRangeValidation {
    pub valid: bool,
    pub normalized: String,
    pub page_count: Option<usize>,
    pub error: Option<String>,
}

/// Sorted, merged inclusive 0-based page intervals parsed from 1-based UI page ranges.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct ParsedPageRanges {
    intervals: Vec<(i32, i32)>,
}

impl ParsedPageRanges {
    pub fn contains_zero_based(&self, page_index: i32) -> bool {
        if page_index < 0 {
            return false;
        }
        self.intervals
            .binary_search_by(|&(lo, hi)| {
                if page_index < lo {
                    std::cmp::Ordering::Greater
                } else if page_index > hi {
                    std::cmp::Ordering::Less
                } else {
                    std::cmp::Ordering::Equal
                }
            })
            .is_ok()
    }

    pub fn is_empty(&self) -> bool {
        self.intervals.is_empty()
    }

    pub fn count(&self) -> usize {
        self.intervals
            .iter()
            .map(|&(lo, hi)| (hi - lo + 1) as usize)
            .sum()
    }

    pub fn normalized_one_based(&self) -> String {
        self.intervals
            .iter()
            .map(|&(lo, hi)| {
                let start = lo + 1;
                let end = hi + 1;
                if start == end {
                    start.to_string()
                } else {
                    format!("{start}-{end}")
                }
            })
            .collect::<Vec<_>>()
            .join(", ")
    }
}

const MAX_SUPPORTED_PAGE: i32 = 1_000_000;

/// Single boundary parser: converts 1-based inclusive UI page range strings (e.g. `"1-20, 25"`)
/// into merged 0-based inclusive intervals.
pub fn parse_one_based_page_ranges(
    input: &str,
    total_pages: Option<i32>,
) -> Result<ParsedPageRanges, String> {
    let trimmed = input.trim();
    if trimmed.is_empty() {
        return Ok(ParsedPageRanges::default());
    }
    if let Some(total) = total_pages {
        if total <= 0 {
            return Err("文档总页数无效".into());
        }
    }
    let mut raw_intervals: Vec<(i32, i32)> = Vec::new();
    for token in trimmed.split([',', '，', ';', '；']) {
        let part = token.trim();
        if part.is_empty() {
            continue;
        }
        let normalized = part
            .replace("..", "-")
            .replace(['–', '—', '~', '～'], "-");
        let pieces: Vec<&str> = normalized.split('-').collect();
        let (lo_one, hi_one) = match pieces.as_slice() {
            [single] => {
                let n = parse_positive_page(single, part)?;
                (n, n)
            }
            [start, end] => {
                let lo = parse_positive_page(start, part)?;
                let hi = parse_positive_page(end, part)?;
                if lo > hi {
                    return Err(format!("无效页码范围 “{part}”：起始页不能大于结束页"));
                }
                (lo, hi)
            }
            _ => return Err(format!("无法解析页码范围 “{part}”")),
        };
        if let Some(total) = total_pages {
            if hi_one > total {
                return Err(format!(
                    "页码 “{part}” 超出文档总页数范围 (1-{total})"
                ));
            }
        }
        raw_intervals.push((lo_one - 1, hi_one - 1));
    }
    raw_intervals.sort_unstable();
    let mut merged: Vec<(i32, i32)> = Vec::with_capacity(raw_intervals.len());
    for (lo, hi) in raw_intervals {
        if let Some(last) = merged.last_mut() {
            if lo <= last.1.saturating_add(1) {
                last.1 = last.1.max(hi);
                continue;
            }
        }
        merged.push((lo, hi));
    }
    Ok(ParsedPageRanges { intervals: merged })
}

fn parse_positive_page(token: &str, original: &str) -> Result<i32, String> {
    let s = token.trim();
    if s.is_empty() || !s.bytes().all(|b| b.is_ascii_digit()) {
        return Err(format!("无效页码 “{original}”：请输入正整数或范围如 1-20"));
    }
    let value = s
        .parse::<i32>()
        .map_err(|_| format!("页码数值过大 “{original}”"))?;
    if !(1..=MAX_SUPPORTED_PAGE).contains(&value) {
        return Err(format!("页码必须大于等于 1：“{original}”"));
    }
    Ok(value)
}

pub fn validate_page_scope(ranges: &str, total_pages: Option<i32>) -> PageRangeValidation {
    match parse_one_based_page_ranges(ranges, total_pages) {
        Ok(parsed) => PageRangeValidation {
            valid: true,
            normalized: parsed.normalized_one_based(),
            page_count: Some(parsed.count()),
            error: None,
        },
        Err(error) => PageRangeValidation {
            valid: false,
            normalized: String::new(),
            page_count: None,
            error: Some(error),
        },
    }
}

/// Host-signed policy envelope written to a host-only file for brokered CLI execution.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AiPolicyEnvelope {
    pub version: u32,
    pub policy: AiPermissionPolicy,
    pub issued_at: i64,
    pub nonce: String,
    pub signature: String,
}

impl AiPolicyEnvelope {
    pub const CURRENT_VERSION: u32 = 1;

    pub fn sign(policy: AiPermissionPolicy, key: &[u8]) -> Result<Self, String> {
        let issued_at = chrono::Utc::now().timestamp();
        let nonce = uuid::Uuid::new_v4().to_string();
        let payload = Self::canonical_payload(Self::CURRENT_VERSION, &policy, issued_at, &nonce)?;
        let signature = hmac_sha256_hex(key, payload.as_bytes());
        Ok(Self {
            version: Self::CURRENT_VERSION,
            policy,
            issued_at,
            nonce,
            signature,
        })
    }

    pub fn verify(&self, key: &[u8]) -> Result<(), String> {
        if self.version != Self::CURRENT_VERSION {
            return Err(format!("unsupported policy envelope version {}", self.version));
        }
        let payload =
            Self::canonical_payload(self.version, &self.policy, self.issued_at, &self.nonce)?;
        let expected = hmac_sha256_hex(key, payload.as_bytes());
        if constant_time_eq(expected.as_bytes(), self.signature.as_bytes()) {
            Ok(())
        } else {
            Err("policy signature verification failed".into())
        }
    }

    fn canonical_payload(
        version: u32,
        policy: &AiPermissionPolicy,
        issued_at: i64,
        nonce: &str,
    ) -> Result<String, String> {
        let policy_json = serde_json::to_string(policy).map_err(|e| e.to_string())?;
        Ok(format!("{version}|{issued_at}|{nonce}|{policy_json}"))
    }
}

pub fn hmac_sha256_hex(key: &[u8], message: &[u8]) -> String {
    const BLOCK_SIZE: usize = 64;
    let mut k_block = [0u8; BLOCK_SIZE];
    if key.len() > BLOCK_SIZE {
        let digest = Sha256::digest(key);
        k_block[..digest.len()].copy_from_slice(&digest);
    } else {
        k_block[..key.len()].copy_from_slice(key);
    }
    let mut ipad = [0x36u8; BLOCK_SIZE];
    let mut opad = [0x5cu8; BLOCK_SIZE];
    for i in 0..BLOCK_SIZE {
        ipad[i] ^= k_block[i];
        opad[i] ^= k_block[i];
    }
    let mut inner = Sha256::new();
    inner.update(ipad);
    inner.update(message);
    let inner_hash = inner.finalize();

    let mut outer = Sha256::new();
    outer.update(opad);
    outer.update(inner_hash);
    hex::encode(outer.finalize())
}

pub fn constant_time_eq(a: &[u8], b: &[u8]) -> bool {
    if a.len() != b.len() {
        return false;
    }
    let mut diff = 0u8;
    for (&x, &y) in a.iter().zip(b.iter()) {
        diff |= x ^ y;
    }
    diff == 0
}

pub const REDACTED_PATH_MARKER: &str = "[REDACTED_BY_AI_POLICY]";

/// Recursively redacts filesystem path fields from serialized CLI output when AI restrictions apply.
pub fn redact_paths_in_json(value: &mut serde_json::Value) {
    match value {
        serde_json::Value::Object(map) => {
            for (k, v) in map.iter_mut() {
                if is_sensitive_path_key(k) {
                    if v.is_string() {
                        *v = serde_json::Value::String(REDACTED_PATH_MARKER.to_owned());
                    }
                } else {
                    redact_paths_in_json(v);
                }
            }
        }
        serde_json::Value::Array(items) => {
            for item in items {
                redact_paths_in_json(item);
            }
        }
        _ => {}
    }
}

fn is_sensitive_path_key(key: &str) -> bool {
    matches!(
        key,
        "filePath"
            | "originalFilePath"
            | "coverImagePath"
            | "imagePath"
            | "outputPath"
            | "database"
            | "defaultDatabasePath"
            | "sourcePath"
            | "file_path"
            | "original_file_path"
            | "cover_image_path"
            | "image_path"
            | "output_path"
    ) || key.ends_with("FilePath")
        || key.ends_with("filePath")
        || key.ends_with("ImagePath")
        || key.ends_with("_file_path")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_merges_and_normalizes_one_based_ranges() {
        let parsed = parse_one_based_page_ranges("1-5, 3-8, 12, 10–11; 20", Some(50)).unwrap();
        assert_eq!(parsed.normalized_one_based(), "1-8, 10-12, 20");
        assert_eq!(parsed.count(), 12);
        assert!(parsed.contains_zero_based(0));
        assert!(parsed.contains_zero_based(7));
        assert!(!parsed.contains_zero_based(8));
        assert!(parsed.contains_zero_based(9));
        assert!(parsed.contains_zero_based(19));
        assert!(!parsed.contains_zero_based(20));
    }

    #[test]
    fn rejects_invalid_or_out_of_bounds_ranges() {
        assert!(parse_one_based_page_ranges("0-5", None).is_err());
        assert!(parse_one_based_page_ranges("10-5", None).is_err());
        assert!(parse_one_based_page_ranges("abc", None).is_err());
        assert!(parse_one_based_page_ranges("1-25", Some(20)).is_err());
        let v = validate_page_scope("1-25", Some(20));
        assert!(!v.valid);
        assert!(v.error.is_some());
    }

    #[test]
    fn allow_only_and_deny_page_scope_enforce_document_boundaries() {
        let allow = AiPermissionPolicy {
            preset: AiPermissionPreset::Scoped,
            page_scope: AiPageScope {
                mode: AiPageScopeMode::AllowOnly,
                ranges: "1-20, 25".into(),
                document_id: Some("doc-a".into()),
            },
            capabilities: AiCapabilities::all(),
        };
        assert!(!allow.is_full());
        assert!(allow.allows_page(Some("doc-a"), 0));
        assert!(allow.allows_page(Some("doc-a"), 19));
        assert!(!allow.allows_page(Some("doc-a"), 20));
        assert!(allow.allows_page(Some("doc-a"), 24));
        assert!(!allow.allows_page(Some("doc-b"), 0));

        let deny = AiPermissionPolicy {
            preset: AiPermissionPreset::Scoped,
            page_scope: AiPageScope {
                mode: AiPageScopeMode::Deny,
                ranges: "5-10".into(),
                document_id: Some("doc-a".into()),
            },
            capabilities: AiCapabilities::all(),
        };
        assert!(deny.allows_page(Some("doc-a"), 3));
        assert!(!deny.allows_page(Some("doc-a"), 4));
        assert!(!deny.allows_page(Some("doc-a"), 9));
        assert!(deny.allows_page(Some("doc-a"), 10));
        assert!(deny.allows_page(Some("doc-b"), 5));
    }

    #[test]
    fn sanitize_context_strips_selection_when_page_blocked_or_read_disabled() {
        let policy = AiPermissionPolicy {
            preset: AiPermissionPreset::Scoped,
            page_scope: AiPageScope {
                mode: AiPageScopeMode::AllowOnly,
                ranges: "1-10".into(),
                document_id: Some("doc-1".into()),
            },
            capabilities: AiCapabilities::all(),
        };
        let ctx = AiLiveContext {
            workspace: "document".into(),
            document_id: Some("doc-1".into()),
            page_index: Some(15),
            selection_text: Some("secret text on page 16".into()),
            active_excerpt_id: Some("ex-1".into()),
            active_excerpt_text: Some("secret excerpt".into()),
            ..Default::default()
        };
        let (sanitized, blocked) = policy.sanitize_context(&ctx);
        assert!(blocked);
        assert!(sanitized.selection_text.is_none());
        assert!(sanitized.active_excerpt_id.is_none());
        assert!(sanitized.active_excerpt_text.is_none());

        let no_read = AiPermissionPolicy {
            preset: AiPermissionPreset::Custom,
            page_scope: AiPageScope::default(),
            capabilities: AiCapabilities {
                read: false,
                ..AiCapabilities::read_only()
            },
        };
        let mut ctx2 = ctx.clone();
        ctx2.selected_node_titles = vec!["Secret MindMap Title".into()];
        let (sanitized2, _) = no_read.sanitize_context(&ctx2);
        assert!(sanitized2.selected_node_titles.is_empty());

        // Selection originating from a blocked page must be stripped even if user moved to an allowed page.
        let stale_blocked_sel = AiLiveContext {
            workspace: "document".into(),
            document_id: Some("doc-1".into()),
            page_index: Some(0),
            selection_text: Some("leaked from page 16".into()),
            selection_document_id: Some("doc-1".into()),
            selection_page_index: Some(15),
            active_excerpt_id: Some("ex-2".into()),
            active_excerpt_text: Some("excerpt from p16".into()),
            ..Default::default()
        };
        let (sanitized_stale, page_blocked_stale) = policy.sanitize_context(&stale_blocked_sel);
        assert!(!page_blocked_stale);
        assert!(sanitized_stale.selection_text.is_none());
        assert!(sanitized_stale.selection_document_id.is_none());
        assert!(sanitized_stale.selection_page_index.is_none());
        assert!(sanitized_stale.active_excerpt_id.is_none());
        assert!(sanitized_stale.active_excerpt_text.is_none());

        // Selection whose document differs from current document must be stripped.
        let cross_doc_sel = AiLiveContext {
            workspace: "document".into(),
            document_id: Some("doc-1".into()),
            page_index: Some(0),
            selection_text: Some("from doc-2".into()),
            selection_document_id: Some("doc-2".into()),
            selection_page_index: Some(0),
            ..Default::default()
        };
        let (sanitized_cross, _) = policy.sanitize_context(&cross_doc_sel);
        assert!(sanitized_cross.selection_text.is_none());
        assert!(sanitized_cross.selection_document_id.is_none());

        // Under page restriction, unknown selection page (None) must fail closed.
        let unknown_page_sel = AiLiveContext {
            workspace: "document".into(),
            document_id: Some("doc-1".into()),
            page_index: None,
            selection_text: Some("unknown page text".into()),
            selection_document_id: Some("doc-1".into()),
            selection_page_index: None,
            ..Default::default()
        };
        let (sanitized_unknown, _) = policy.sanitize_context(&unknown_page_sel);
        assert!(sanitized_unknown.selection_text.is_none());

        // Selection on an allowed page of the matching document is preserved.
        let allowed_sel = AiLiveContext {
            workspace: "document".into(),
            document_id: Some("doc-1".into()),
            page_index: Some(2),
            selection_text: Some("allowed page 3 text".into()),
            selection_document_id: Some("doc-1".into()),
            selection_page_index: Some(2),
            ..Default::default()
        };
        let (sanitized_ok, blocked_ok) = policy.sanitize_context(&allowed_sel);
        assert!(!blocked_ok);
        assert_eq!(sanitized_ok.selection_text.as_deref(), Some("allowed page 3 text"));
        assert_eq!(sanitized_ok.selection_document_id.as_deref(), Some("doc-1"));
        assert_eq!(sanitized_ok.selection_page_index, Some(2));
    }

    #[test]
    fn policy_envelope_hmac_detects_tampering() {
        let key = b"super-secret-run-key";
        let policy = AiPermissionPolicy::read_only();
        let mut env = AiPolicyEnvelope::sign(policy, key).unwrap();
        assert!(env.verify(key).is_ok());
        assert!(env.verify(b"wrong-key").is_err());
        env.policy.capabilities.excerpt = true;
        assert!(env.verify(key).is_err());
    }

    #[test]
    fn redact_paths_in_json_hides_nested_filesystem_paths() {
        let mut val = serde_json::json!({
            "id": "doc-1",
            "title": "Paper",
            "filePath": "/var/library/paper.pdf",
            "originalFilePath": "/tmp/paper.pdf",
            "nested": [{ "coverImagePath": "/a/b.png", "safe": "ok" }]
        });
        redact_paths_in_json(&mut val);
        assert_eq!(val["filePath"], REDACTED_PATH_MARKER);
        assert_eq!(val["originalFilePath"], REDACTED_PATH_MARKER);
        assert_eq!(val["nested"][0]["coverImagePath"], REDACTED_PATH_MARKER);
        assert_eq!(val["nested"][0]["safe"], "ok");
    }
}
