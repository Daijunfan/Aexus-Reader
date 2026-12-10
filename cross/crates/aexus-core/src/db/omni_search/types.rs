//! Wire contracts for a single scoped Omni evaluation.
use crate::models::SearchHit;
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

pub(super) const PRIMARY_LIMIT: usize = 120;
pub(super) const OUTLINE_LIMIT: usize = 120;
pub(super) const TAG_LIMIT: usize = 60;
pub(super) const COMMAND_LIMIT: usize = 16;

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OmniSearchRequest {
    pub query: String,
    #[serde(default)]
    pub scope: OmniSearchScope,
    #[serde(default)]
    pub active_study_set_id: Option<String>,
    #[serde(default)]
    pub budgets: OmniSearchBudgets,
    #[serde(default)]
    pub quick_commands: Vec<OmniQuickCommandCandidate>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OmniSearchScope {
    #[serde(default)]
    pub study_set_id: Option<String>,
    #[serde(default)]
    pub document_id: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct OmniSearchBudgets {
    pub primary_per_kind: usize,
    pub outlines: usize,
    pub node_tags: usize,
    pub document_tags: usize,
}

impl Default for OmniSearchBudgets {
    fn default() -> Self {
        Self {
            primary_per_kind: PRIMARY_LIMIT,
            outlines: OUTLINE_LIMIT,
            node_tags: TAG_LIMIT,
            document_tags: TAG_LIMIT,
        }
    }
}

impl OmniSearchBudgets {
    pub(super) fn effective(self, mode: OmniQueryMode) -> Self {
        let idle = mode == OmniQueryMode::Idle;
        Self {
            primary_per_kind: self.primary_per_kind.min(if idle { 10 } else { PRIMARY_LIMIT }),
            outlines: self.outlines.min(if idle { 10 } else { OUTLINE_LIMIT }),
            node_tags: self.node_tags.min(if idle { 8 } else { TAG_LIMIT }),
            document_tags: self.document_tags.min(if idle { 0 } else { TAG_LIMIT }),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum OmniQueryMode {
    Idle,
    Literal,
    Structured,
    Tags,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum OmniCandidateKind {
    Outline,
    NodeTag,
    DocumentTag,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OmniCandidate {
    pub id: String,
    pub kind: OmniCandidateKind,
    pub node_id: Option<String>,
    pub study_set_id: Option<String>,
    pub document_id: Option<String>,
    pub page_index: Option<i32>,
    pub title: String,
    pub snippet: String,
    pub tags: Vec<String>,
    pub breadcrumb: String,
    pub color_index: Option<i32>,
    pub tag: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OmniQuickCommandCandidate {
    pub id: String,
    pub text: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum OmniDisplaySource {
    Primary,
    Outline,
    NodeTag,
    DocumentTag,
    QuickCommand,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OmniDisplayEntry {
    pub source: OmniDisplaySource,
    pub index: usize,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OmniPrimaryPresentation {
    pub breadcrumb: String,
    pub color_index: Option<i32>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OmniSearchResult {
    pub query_mode: OmniQueryMode,
    pub primary_hits: Vec<SearchHit>,
    pub primary_presentations: BTreeMap<String, OmniPrimaryPresentation>,
    pub outlines: Vec<OmniCandidate>,
    pub node_tags: Vec<OmniCandidate>,
    pub document_tags: Vec<OmniCandidate>,
    pub quick_command_ids: Vec<String>,
    pub display_order: Vec<OmniDisplayEntry>,
}

impl OmniSearchResult {
    pub(super) fn empty(query_mode: OmniQueryMode) -> Self {
        Self {
            query_mode,
            primary_hits: Vec::new(),
            primary_presentations: BTreeMap::new(),
            outlines: Vec::new(),
            node_tags: Vec::new(),
            document_tags: Vec::new(),
            quick_command_ids: Vec::new(),
            display_order: Vec::new(),
        }
    }
}
