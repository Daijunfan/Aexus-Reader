use crate::models::{AexusDocument, CodableRect, Excerpt, PageAnnotation};
use serde::{Deserialize, Serialize};

/// A connection-local capability. Its contents have no meaning to the client.
#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(transparent)]
pub struct OrganizerSourceGuard(pub(super) String);

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct OrganizerSourceSnapshot {
    pub document: AexusDocument,
    pub guard: OrganizerSourceGuard,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct OrganizerPendingRegion {
    pub logical_page_index: i32,
    pub viewport_rects: Vec<CodableRect>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "camelCase", deny_unknown_fields)]
pub enum OrganizerRegionSource {
    Annotation { expected: Box<PageAnnotation> },
    Excerpt { expected: Box<Excerpt> },
    Pending { #[serde(rename = "pendingIndex")] pending_index: usize },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum OrganizerSelectionKind {
    Pages,
    Contents,
    Selection,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct OrganizerSelection {
    #[serde(rename = "documentID")]
    pub document_id: String,
    pub first_page: i32,
    pub last_page: i32,
    pub kind: OrganizerSelectionKind,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub region_source: Option<OrganizerRegionSource>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "camelCase", deny_unknown_fields)]
pub enum OrganizerDestination {
    Create {
        title: String,
        #[serde(rename = "folderID", skip_serializing_if = "Option::is_none")]
        folder_id: Option<String>,
    },
    Append {
        target: OrganizerSourceGuard,
        #[serde(rename = "ifOrder", skip_serializing_if = "Option::is_none")]
        if_order: Option<Vec<String>>,
    },
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct OrganizerBatch {
    /// Empty string is the standalone owner, which is distinct from a missing owner.
    #[serde(rename = "ownerStudySetID")]
    pub owner_study_set_id: String,
    pub sources: Vec<OrganizerSourceGuard>,
    pub destination: OrganizerDestination,
    pub selections: Vec<OrganizerSelection>,
}
