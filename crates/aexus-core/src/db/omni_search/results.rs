use super::text;
use super::types::{
    OmniCandidate, OmniCandidateKind, OmniDisplayEntry, OmniDisplaySource,
    OmniPrimaryPresentation, OmniQueryMode, OmniSearchBudgets, OmniSearchResult,
};
use crate::models::{SearchHit, SearchHitKind};
use std::collections::HashSet;

pub(super) const PRIMARY_KINDS: [SearchHitKind; 6] = [
    SearchHitKind::DocumentPage, SearchHitKind::OcrText, SearchHitKind::Excerpt,
    SearchHitKind::MindMapNode, SearchHitKind::Comment, SearchHitKind::Flashcard,
];

fn kind_index(kind: SearchHitKind) -> usize {
    match kind {
        SearchHitKind::DocumentPage => 0,
        SearchHitKind::OcrText => 1,
        SearchHitKind::Excerpt => 2,
        SearchHitKind::MindMapNode => 3,
        SearchHitKind::Comment => 4,
        SearchHitKind::Flashcard => 5,
    }
}

pub(super) struct Results {
    pub value: OmniSearchResult,
    pub budgets: OmniSearchBudgets,
    primary_counts: [usize; 6],
    primary_seen: HashSet<(usize, String)>,
    comment_seen: HashSet<String>,
    candidate_seen: HashSet<String>,
}

impl Results {
    pub(super) fn new(mode: OmniQueryMode, budgets: OmniSearchBudgets) -> Self {
        Self {
            value: OmniSearchResult::empty(mode),
            budgets: budgets.effective(mode),
            primary_counts: [0; 6],
            primary_seen: HashSet::new(),
            comment_seen: HashSet::new(),
            candidate_seen: HashSet::new(),
        }
    }

    pub(super) fn primary_room(&self, kind: SearchHitKind) -> bool {
        self.primary_counts[kind_index(kind)] < self.budgets.primary_per_kind
    }

    pub(super) fn primary(&mut self, hit: SearchHit) -> Option<usize> {
        if !self.primary_room(hit.kind)
            || !self.primary_seen.insert((kind_index(hit.kind), hit.entity_id.clone()))
        {
            return None;
        }
        Some(self.insert_primary(hit))
    }

    fn insert_primary(&mut self, mut hit: SearchHit) -> usize {
        self.primary_counts[kind_index(hit.kind)] += 1;
        hit.title = text::plain(&hit.title).into_owned();
        hit.snippet = text::clipped(&hit.snippet);
        let index = self.value.primary_hits.len();
        self.value.primary_hits.push(hit);
        index
    }

    pub(super) fn present_primary(&mut self, index: usize, mut presentation: OmniPrimaryPresentation) {
        if let Some(hit) = self.value.primary_hits.get(index) {
            presentation.breadcrumb = text::plain(&presentation.breadcrumb).into_owned();
            self.value.primary_presentations.insert(hit.id.clone(), presentation);
        }
    }

    pub(super) fn comment(&mut self, hit: SearchHit, presentation: OmniPrimaryPresentation) {
        if !self.primary_room(SearchHitKind::Comment)
            || !self.comment_seen.insert(hit.id.clone())
        {
            return;
        }
        // Distinct persisted comments can share their canonical node entity ID.
        let index = self.insert_primary(hit);
        self.present_primary(index, presentation);
        self.show_primary(index);
    }

    pub(super) fn show_primary(&mut self, index: usize) {
        self.value.display_order.push(OmniDisplayEntry {
            source: OmniDisplaySource::Primary, index,
        });
    }

    pub(super) fn show_primary_prefix(&mut self) {
        for index in 0..self.value.primary_hits.len() {
            self.show_primary(index);
        }
    }

    pub(super) fn outline_room(&self) -> bool {
        self.value.outlines.len() < self.budgets.outlines
    }

    pub(super) fn node_tag_room(&self) -> bool {
        self.value.node_tags.len() < self.budgets.node_tags
    }

    pub(super) fn document_tag_room(&self) -> bool {
        self.value.document_tags.len() < self.budgets.document_tags
    }

    pub(super) fn candidate(&mut self, mut candidate: OmniCandidate) -> Option<usize> {
        let (items, limit, source) = match candidate.kind {
            OmniCandidateKind::Outline => (
                &mut self.value.outlines, self.budgets.outlines, OmniDisplaySource::Outline,
            ),
            OmniCandidateKind::NodeTag => (
                &mut self.value.node_tags, self.budgets.node_tags, OmniDisplaySource::NodeTag,
            ),
            OmniCandidateKind::DocumentTag => (
                &mut self.value.document_tags, self.budgets.document_tags,
                OmniDisplaySource::DocumentTag,
            ),
        };
        if items.len() >= limit || !self.candidate_seen.insert(candidate.id.clone()) {
            return None;
        }
        candidate.title = text::plain(&candidate.title).into_owned();
        candidate.snippet = text::clipped(&candidate.snippet);
        candidate.breadcrumb = text::plain(&candidate.breadcrumb).into_owned();
        let index = items.len();
        items.push(candidate);
        self.value.display_order.push(OmniDisplayEntry { source, index });
        Some(index)
    }
}

pub(super) fn stable_id(kind: &str, parts: &[&str]) -> String {
    format!("{kind}:{}", serde_json::json!(parts))
}
