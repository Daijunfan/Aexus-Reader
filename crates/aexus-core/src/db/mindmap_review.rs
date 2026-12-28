use super::review_deck::{save_generated, NodeSource, Sources};
use super::AexusDatabase;
use aexus_review::cloze::has_cloze_markup;
use aexus_review::{Flashcard, FlashcardQuestionMode as Mode};
use anyhow::{anyhow, ensure, Context, Result};
use rusqlite::{params, Connection};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MindMapReviewAddRequest {
    pub study_set_id: String,
    pub node_ids: Vec<String>,
    #[serde(default)]
    pub include_descendants: bool,
    pub deck_name: Option<String>,
    pub preferred_mode: Option<String>,
    #[serde(default)]
    pub split_cloze: bool,
    #[serde(default)]
    pub only_marked: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MindMapReviewAddResult {
    pub deck_name: String,
    pub created_count: usize,
    pub updated_count: usize,
    pub skipped_count: usize,
    pub cards: Vec<Flashcard>,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MindMapReviewRemoveRequest {
    pub study_set_id: String,
    pub node_ids: Vec<String>,
    #[serde(default)]
    pub include_descendants: bool,
    pub deck_name: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MindMapReviewRemoveResult {
    pub removed_count: usize,
    pub removed_card_ids: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MindMapNodeReviewStatus {
    pub node_id: String,
    pub card_count: usize,
    pub due_count: usize,
    pub deck_names: Vec<String>,
    pub card_ids: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct StudyReviewMembership {
    pub decks: Vec<String>,
    pub nodes: Vec<MindMapNodeReviewStatus>,
}

fn canonical_node_id(sources: &Sources, id: &str) -> String {
    sources
        .aliases
        .get(id)
        .cloned()
        .unwrap_or_else(|| id.to_owned())
}

fn parse_preferred_mode(value: Option<&str>) -> Result<Mode> {
    match value
        .unwrap_or("auto")
        .trim()
        .to_ascii_lowercase()
        .replace(['-', '_'], "")
        .as_str()
    {
        "" | "auto" | "titletocontent" | "title" => Ok(Mode::TitleToContent),
        "cloze" => Ok(Mode::Cloze),
        "excerpttocomment" | "comment" => Ok(Mode::ExcerptToComment),
        "frontback" | "basic" => Ok(Mode::FrontBack),
        other => Err(anyhow!("Unknown question mode {other}")),
    }
}

fn is_marked_node(node: &NodeSource, sources: &Sources) -> bool {
    std::iter::once(&node.title)
        .chain(std::iter::once(&node.body))
        .chain(&node.comments)
        .any(|s| has_cloze_markup(s))
        || node
            .excerpt
            .iter()
            .chain(&node.merged)
            .filter_map(|id| sources.excerpts.get(id))
            .any(|e| e.is_emphasis || has_cloze_markup(&e.effective_cloze_markup()))
}

fn build_children_map(
    tx: &Connection,
    study_set_id: &str,
    sources: &Sources,
) -> Result<HashMap<String, Vec<String>>> {
    let mut children: HashMap<String, Vec<String>> = HashMap::new();
    if let Some((_, book)) = crate::db::read_workbook(tx, study_set_id)? {
        for sheet in &book.sheets {
            let mut stack = vec![&sheet.root];
            stack.extend(&sheet.floating);
            while let Some(topic) = stack.pop() {
                if !topic.children.is_empty() {
                    let entry = children.entry(topic.id.clone()).or_default();
                    for child in &topic.children {
                        if !entry.iter().any(|existing| existing == &child.id) {
                            entry.push(child.id.clone());
                        }
                    }
                    stack.extend(topic.children.iter().rev());
                }
            }
        }
    }
    let mut extra_pairs: Vec<(String, String)> = Vec::new();
    for (child_id, parent_ids) in &sources.parents {
        let canonical_child = canonical_node_id(sources, child_id);
        for parent_id in parent_ids {
            let canonical_parent = canonical_node_id(sources, parent_id);
            extra_pairs.push((canonical_parent, canonical_child.clone()));
        }
    }
    extra_pairs.sort();
    for (parent_id, child_id) in extra_pairs {
        let entry = children.entry(parent_id).or_default();
        if !entry.iter().any(|existing| existing == &child_id) {
            entry.push(child_id);
        }
    }
    Ok(children)
}

fn expand_preorder(
    root: &str,
    children: &HashMap<String, Vec<String>>,
    visited: &mut HashSet<String>,
    ordered: &mut Vec<String>,
) {
    if !visited.insert(root.to_owned()) {
        return;
    }
    ordered.push(root.to_owned());
    if let Some(kids) = children.get(root) {
        for child in kids {
            expand_preorder(child, children, visited, ordered);
        }
    }
}

fn resolve_target_nodes(
    tx: &Connection,
    study_set_id: &str,
    sources: &Sources,
    raw_node_ids: &[String],
    include_descendants: bool,
) -> Result<Vec<String>> {
    let children = if include_descendants {
        build_children_map(tx, study_set_id, sources)?
    } else {
        HashMap::new()
    };
    let mut visited = HashSet::new();
    let mut ordered = Vec::new();
    for raw in raw_node_ids {
        let trimmed = raw.trim();
        if trimmed.is_empty() {
            continue;
        }
        let canonical = canonical_node_id(sources, trimmed);
        if include_descendants {
            expand_preorder(&canonical, &children, &mut visited, &mut ordered);
        } else if visited.insert(canonical.clone()) {
            ordered.push(canonical);
        }
    }
    Ok(ordered)
}

impl AexusDatabase {
    pub fn add_mindmap_nodes_to_review(
        &self,
        request: &MindMapReviewAddRequest,
    ) -> Result<MindMapReviewAddResult> {
        let selected = request.study_set_id.trim();
        ensure!(!selected.is_empty(), "missing study set");
        let preferred = parse_preferred_mode(request.preferred_mode.as_deref())?;

        self.with_transaction(|tx| {
            let study_title: String = tx
                .query_row(
                    "SELECT title FROM study_sets WHERE id=?1 AND is_trashed=0",
                    [selected],
                    |r| r.get(0),
                )
                .context("study is unavailable")?;
            let deck = request
                .deck_name
                .as_deref()
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .map(str::to_owned)
                .unwrap_or_else(|| {
                    let title = study_title.trim();
                    if title.is_empty() {
                        "默认卡片组".to_owned()
                    } else {
                        title.to_owned()
                    }
                });

            let sources = Sources::load(tx, selected)?;
            let target_nodes = resolve_target_nodes(
                tx,
                selected,
                &sources,
                &request.node_ids,
                request.include_descendants,
            )?;

            let mut prior = HashMap::<String, Vec<Flashcard>>::new();
            {
                let mut stmt = tx.prepare(
                    "SELECT payload_json FROM flashcards WHERE study_set_id=?1 AND deck_name=?2 ORDER BY id",
                )?;
                for raw in stmt.query_map(params![selected, &deck], |r| r.get::<_, String>(0))? {
                    let card: Flashcard = serde_json::from_str(&raw?)?;
                    if let Some(node_id) = card
                        .source_node_id
                        .as_deref()
                        .map(|id| canonical_node_id(&sources, id))
                    {
                        prior.entry(node_id).or_default().push(card);
                    }
                }
            }

            let mut created_count = 0usize;
            let mut updated_count = 0usize;
            let mut skipped_count = 0usize;
            let mut cards = Vec::new();

            for node_id in target_nodes {
                let Some(node) = sources.nodes.get(&node_id) else {
                    skipped_count += 1;
                    continue;
                };
                if request.only_marked && !is_marked_node(node, &sources) {
                    skipped_count += 1;
                    continue;
                }
                let mut seed = Flashcard::new(selected, &deck, "", "", "");
                seed.source_node_id = Some(node_id.clone());
                seed.question_mode = preferred;
                let Some(base) = sources.derive(&seed)? else {
                    skipped_count += 1;
                    continue;
                };
                let pool = prior.remove(&node_id).unwrap_or_default();
                let prior_count = pool.len();
                let saved = save_generated(
                    tx,
                    &sources,
                    &node_id,
                    &deck,
                    base,
                    pool,
                    request.split_cloze,
                )?;
                if saved.is_empty() {
                    skipped_count += 1;
                } else {
                    updated_count += saved.len().min(prior_count);
                    created_count += saved.len().saturating_sub(prior_count);
                    cards.extend(saved);
                }
            }

            Ok(MindMapReviewAddResult {
                deck_name: deck,
                created_count,
                updated_count,
                skipped_count,
                cards,
            })
        })
    }

    pub fn remove_mindmap_nodes_from_review(
        &self,
        request: &MindMapReviewRemoveRequest,
    ) -> Result<MindMapReviewRemoveResult> {
        let selected = request.study_set_id.trim();
        ensure!(!selected.is_empty(), "missing study set");

        self.with_transaction(|tx| {
            let _study_title: String = tx
                .query_row(
                    "SELECT title FROM study_sets WHERE id=?1 AND is_trashed=0",
                    [selected],
                    |r| r.get(0),
                )
                .context("study is unavailable")?;
            let sources = Sources::load(tx, selected)?;
            let resolved = resolve_target_nodes(
                tx,
                selected,
                &sources,
                &request.node_ids,
                request.include_descendants,
            )?;

            let mut target_ids: HashSet<String> = resolved.into_iter().collect();
            for raw in &request.node_ids {
                let trimmed = raw.trim();
                if !trimmed.is_empty() {
                    target_ids.insert(trimmed.to_owned());
                }
            }
            let matching_aliases: Vec<String> = sources
                .aliases
                .iter()
                .filter(|(_, canonical)| target_ids.contains(canonical.as_str()))
                .map(|(alias, _)| alias.clone())
                .collect();
            target_ids.extend(matching_aliases);

            let deck_filter = request
                .deck_name
                .as_deref()
                .map(str::trim)
                .filter(|s| !s.is_empty());

            let existing_cards: Vec<Flashcard> = crate::db::query_payloads(
                tx,
                "SELECT payload_json FROM flashcards WHERE study_set_id=?1 ORDER BY id",
                [selected],
            )?;

            let mut removed_card_ids = Vec::new();
            for card in existing_cards {
                let node_matches = card.source_node_id.as_deref().is_some_and(|raw_id| {
                    target_ids.contains(raw_id)
                        || target_ids.contains(&canonical_node_id(&sources, raw_id))
                });
                if !node_matches {
                    continue;
                }
                if let Some(deck) = deck_filter {
                    if card.deck_name != deck {
                        continue;
                    }
                }
                super::review_card_edit::remove_card(tx, &card.id)?;
                removed_card_ids.push(card.id);
            }

            Ok(MindMapReviewRemoveResult {
                removed_count: removed_card_ids.len(),
                removed_card_ids,
            })
        })
    }

    pub fn get_study_review_membership(
        &self,
        study_set_id: &str,
        now_ms: Option<f64>,
    ) -> Result<StudyReviewMembership> {
        let selected = study_set_id.trim();
        ensure!(!selected.is_empty(), "missing study set");
        let now = now_ms
            .filter(|v| v.is_finite())
            .unwrap_or_else(crate::models::now_millis);

        self.with_conn(|conn| {
            let _study_title: String = conn
                .query_row(
                    "SELECT title FROM study_sets WHERE id=?1 AND is_trashed=0",
                    [selected],
                    |r| r.get(0),
                )
                .context("study is unavailable")?;
            let sources = Sources::load(conn, selected)?;
            let cards: Vec<Flashcard> = crate::db::query_payloads(
                conn,
                "SELECT payload_json FROM flashcards WHERE study_set_id=?1 ORDER BY id",
                [selected],
            )?;

            let mut decks = BTreeSet::new();
            let mut by_node: BTreeMap<String, (usize, usize, BTreeSet<String>, Vec<String>)> =
                BTreeMap::new();

            for card in cards {
                let has_deck = !card.deck_name.trim().is_empty();
                if has_deck {
                    decks.insert(card.deck_name.clone());
                }
                if let Some(raw_node_id) = card
                    .source_node_id
                    .as_deref()
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                {
                    let canonical = canonical_node_id(&sources, raw_node_id);
                    let entry = by_node.entry(canonical).or_default();
                    entry.0 += 1;
                    if card.due_at <= now {
                        entry.1 += 1;
                    }
                    if has_deck {
                        entry.2.insert(card.deck_name);
                    }
                    entry.3.push(card.id);
                }
            }

            let nodes = by_node
                .into_iter()
                .map(|(node_id, (card_count, due_count, deck_names, card_ids))| {
                    MindMapNodeReviewStatus {
                        node_id,
                        card_count,
                        due_count,
                        deck_names: deck_names.into_iter().collect(),
                        card_ids,
                    }
                })
                .collect();

            Ok(StudyReviewMembership {
                decks: decks.into_iter().collect(),
                nodes,
            })
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::models::{Excerpt, StudySet};
    use aexus_mind::{Sheet, Topic, Workbook};
    use aexus_review::ReviewRating;
    use serde_json::{json, Map};

    fn build_sample_study(
        db: &AexusDatabase,
    ) -> Result<(StudySet, String, String, String, String)> {
        let study = StudySet::new("MindMap Review Study", vec!["doc-1".into()]);
        let mut root = Topic::new("Root Topic");
        root.notes = "Root overview body".into();
        let root_id = root.id.clone();

        let mut parent = Topic::new("Parent Concept");
        parent.notes = "Parent explanation details".into();
        parent.foreign_id = Some("legacy-parent-alias".into());
        let parent_id = parent.id.clone();

        let mut child = Topic::new("Child Cloze");
        child.notes = "Remember {{c1::FSRS}} and {{c2::active recall}}.".into();
        let child_id = child.id.clone();

        let mut sibling = Topic::new("Plain Sibling");
        sibling.notes = "Unmarked sibling notes".into();
        let sibling_id = sibling.id.clone();

        parent.children.push(child);
        root.children.push(parent);
        root.children.push(sibling);

        let wb = Workbook::single_sheet(Sheet::new("Main", root));
        db.create_study_with_workbook(&study, &wb)?;
        Ok((study, root_id, parent_id, child_id, sibling_id))
    }

    #[test]
    fn add_single_multi_branch_custom_deck_only_marked_and_split_cloze() -> Result<()> {
        let db = AexusDatabase::open_in_memory()?;
        let (study, _root_id, parent_id, child_id, sibling_id) = build_sample_study(&db)?;

        let single = db.add_mindmap_nodes_to_review(&MindMapReviewAddRequest {
            study_set_id: study.id.clone(),
            node_ids: vec![parent_id.clone()],
            include_descendants: false,
            deck_name: None,
            preferred_mode: Some("auto".into()),
            split_cloze: false,
            only_marked: false,
        })?;
        assert_eq!(single.deck_name, "MindMap Review Study");
        assert_eq!(single.created_count, 1);
        assert_eq!(single.updated_count, 0);
        assert_eq!(single.skipped_count, 0);
        assert_eq!(single.cards.len(), 1);
        assert_eq!(
            single.cards[0].source_node_id.as_deref(),
            Some(parent_id.as_str())
        );

        // Multi-node overlapping ancestor + descendant must deduplicate and expand in pre-order.
        let branch = db.add_mindmap_nodes_to_review(&MindMapReviewAddRequest {
            study_set_id: study.id.clone(),
            node_ids: vec![parent_id.clone(), child_id.clone(), sibling_id.clone()],
            include_descendants: true,
            deck_name: Some("Exam Deck".into()),
            preferred_mode: Some("auto".into()),
            split_cloze: true,
            only_marked: false,
        })?;
        assert_eq!(branch.deck_name, "Exam Deck");
        // parent (1 card) + child (2 split cloze cards) + sibling (1 card) = 4 cards, zero duplicates
        assert_eq!(branch.created_count, 4);
        assert_eq!(branch.updated_count, 0);
        assert_eq!(branch.skipped_count, 0);
        assert_eq!(branch.cards.len(), 4);
        let child_cards: Vec<&Flashcard> = branch
            .cards
            .iter()
            .filter(|c| c.source_node_id.as_deref() == Some(child_id.as_str()))
            .collect();
        assert_eq!(child_cards.len(), 2);

        // only_marked skips unmarked sibling & parent, keeps cloze child.
        let marked = db.add_mindmap_nodes_to_review(&MindMapReviewAddRequest {
            study_set_id: study.id.clone(),
            node_ids: vec![parent_id.clone(), sibling_id.clone()],
            include_descendants: true,
            deck_name: Some("Marked Only".into()),
            preferred_mode: None,
            split_cloze: false,
            only_marked: true,
        })?;
        assert_eq!(marked.deck_name, "Marked Only");
        assert_eq!(marked.created_count, 1);
        assert_eq!(marked.updated_count, 0);
        assert_eq!(marked.skipped_count, 2);
        assert_eq!(marked.cards.len(), 1);
        assert_eq!(
            marked.cards[0].source_node_id.as_deref(),
            Some(child_id.as_str())
        );

        Ok(())
    }

    #[test]
    fn readd_is_idempotent_and_preserves_fsrs_and_manual_edits() -> Result<()> {
        let db = AexusDatabase::open_in_memory()?;
        let (study, _root_id, parent_id, _child_id, _sibling_id) = build_sample_study(&db)?;

        let first = db.add_mindmap_nodes_to_review(&MindMapReviewAddRequest {
            study_set_id: study.id.clone(),
            node_ids: vec![parent_id.clone()],
            include_descendants: false,
            deck_name: None,
            preferred_mode: Some("titleToContent".into()),
            split_cloze: false,
            only_marked: false,
        })?;
        assert_eq!(first.created_count, 1);
        let card_id = first.cards[0].id.clone();

        // Rate the card so FSRS state advances.
        db.rate_flashcard(&card_id, ReviewRating::Good, 600)?;
        let rated = db.get_flashcard(&card_id)?.expect("rated card exists");
        assert!(rated.reps > 0);
        assert!(rated.stability > 0.0);

        // Manually edit question & answer.
        let mut expected = Map::new();
        expected.insert("frontTitle".into(), json!(rated.front_title));
        expected.insert("frontPrompt".into(), json!(rated.front_prompt));
        expected.insert("questionMode".into(), json!(rated.question_mode));
        expected.insert("clozeMarkup".into(), json!(rated.cloze_markup));
        expected.insert("backContent".into(), json!(rated.back_content));
        let mut changes = Map::new();
        changes.insert("frontTitle".into(), json!("Custom Question Title"));
        changes.insert("backContent".into(), json!("Custom Manual Answer"));
        let edited = db.patch_flashcard_text(&card_id, &expected, &changes)?;
        assert_eq!(edited.is_question_manually_edited, Some(true));

        // Re-adding via alias must update in place without creating duplicates or wiping FSRS/manual edits.
        let second = db.add_mindmap_nodes_to_review(&MindMapReviewAddRequest {
            study_set_id: study.id.clone(),
            node_ids: vec!["legacy-parent-alias".into()],
            include_descendants: false,
            deck_name: None,
            preferred_mode: Some("auto".into()),
            split_cloze: false,
            only_marked: false,
        })?;
        assert_eq!(second.created_count, 0);
        assert_eq!(second.updated_count, 1);
        assert_eq!(second.skipped_count, 0);
        assert_eq!(second.cards.len(), 1);

        let all_cards = db.list_flashcards(Some(&study.id), None)?;
        assert_eq!(all_cards.len(), 1);
        let after = db.get_flashcard(&card_id)?.expect("card preserved");
        assert_eq!(after.reps, rated.reps);
        assert_eq!(after.stability, rated.stability);
        assert_eq!(after.due_at, rated.due_at);
        assert_eq!(after.front_title, "Custom Question Title");
        assert_eq!(after.is_question_manually_edited, Some(true));
        Ok(())
    }

    #[test]
    fn membership_tracks_decks_due_counts_and_alias_canonicalization() -> Result<()> {
        let db = AexusDatabase::open_in_memory()?;
        let (study, _root_id, parent_id, child_id, _sibling_id) = build_sample_study(&db)?;

        let added = db.add_mindmap_nodes_to_review(&MindMapReviewAddRequest {
            study_set_id: study.id.clone(),
            node_ids: vec![parent_id.clone(), child_id.clone()],
            include_descendants: false,
            deck_name: Some("Deck A".into()),
            preferred_mode: Some("auto".into()),
            split_cloze: true,
            only_marked: false,
        })?;
        assert_eq!(added.cards.len(), 3);

        // Insert a second card for parent using its legacy alias in Deck B with a future due date.
        let mut alias_card = Flashcard::new(&study.id, "Deck B", "Alias Q", "Alias Q", "Alias A");
        alias_card.source_node_id = Some("legacy-parent-alias".into());
        alias_card.due_at = 9_999_999_999_999.0;
        db.upsert_flashcard(&alias_card)?;

        // Force parent's Deck A card to be due at 1000ms.
        let parent_a = added
            .cards
            .iter()
            .find(|c| c.source_node_id.as_deref() == Some(parent_id.as_str()))
            .expect("parent Deck A card");
        db.set_flashcard_due_date(&parent_a.id, 1_000)?;

        let membership = db.get_study_review_membership(&study.id, Some(2_000.0))?;
        assert_eq!(membership.decks, vec!["Deck A".to_string(), "Deck B".to_string()]);

        let parent_status = membership
            .nodes
            .iter()
            .find(|n| n.node_id == parent_id)
            .expect("canonical parent status");
        assert_eq!(parent_status.card_count, 2);
        assert_eq!(parent_status.due_count, 1);
        assert_eq!(
            parent_status.deck_names,
            vec!["Deck A".to_string(), "Deck B".to_string()]
        );
        assert_eq!(parent_status.card_ids.len(), 2);

        let child_status = membership
            .nodes
            .iter()
            .find(|n| n.node_id == child_id)
            .expect("child status");
        assert_eq!(child_status.card_count, 2);
        assert_eq!(child_status.deck_names, vec!["Deck A".to_string()]);
        Ok(())
    }

    #[test]
    fn remove_clears_cards_undo_fts_while_preserving_topics_excerpts_and_logs() -> Result<()> {
        let db = AexusDatabase::open_in_memory()?;
        let (study, _root_id, parent_id, child_id, _sibling_id) = build_sample_study(&db)?;

        let mut ex = Excerpt::new(&study.id, "doc-1", 0, "Linked excerpt content", 1);
        ex.id = "ex-keep".into();
        ex.linked_node_id = Some(parent_id.clone());
        db.upsert_excerpt(&ex)?;

        let deck_a = db.add_mindmap_nodes_to_review(&MindMapReviewAddRequest {
            study_set_id: study.id.clone(),
            node_ids: vec![parent_id.clone()],
            include_descendants: true,
            deck_name: Some("Deck A".into()),
            preferred_mode: Some("auto".into()),
            split_cloze: false,
            only_marked: false,
        })?;
        let deck_b = db.add_mindmap_nodes_to_review(&MindMapReviewAddRequest {
            study_set_id: study.id.clone(),
            node_ids: vec![parent_id.clone()],
            include_descendants: true,
            deck_name: Some("Deck B".into()),
            preferred_mode: Some("auto".into()),
            split_cloze: false,
            only_marked: false,
        })?;
        assert_eq!(deck_a.cards.len(), 2);
        assert_eq!(deck_b.cards.len(), 2);

        // Rate one card in Deck A so review_logs and review_undo are populated.
        let rated_id = deck_a.cards[0].id.clone();
        db.rate_flashcard(&rated_id, ReviewRating::Good, 500)?;

        // Deck-filtered removal removes only Deck A cards.
        let removed_a = db.remove_mindmap_nodes_from_review(&MindMapReviewRemoveRequest {
            study_set_id: study.id.clone(),
            node_ids: vec![parent_id.clone()],
            include_descendants: true,
            deck_name: Some("Deck A".into()),
        })?;
        assert_eq!(removed_a.removed_count, 2);
        assert!(removed_a.removed_card_ids.contains(&rated_id));

        // Deck B cards remain intact.
        let remaining = db.list_flashcards(Some(&study.id), None)?;
        assert_eq!(remaining.len(), 2);
        assert!(remaining.iter().all(|c| c.deck_name == "Deck B"));

        // review_undo and aexus_fts rows for removed card are cleared; review_logs are preserved.
        let (undo_count, fts_count, log_count): (i64, i64, i64) = db.with_conn(|c| {
            let u = c.query_row(
                "SELECT COUNT(*) FROM review_undo WHERE card_id=?1",
                [&rated_id],
                |r| r.get(0),
            )?;
            let f = c.query_row(
                "SELECT COUNT(*) FROM aexus_fts WHERE entity_id=?1 AND entity_kind='flashcard'",
                [&rated_id],
                |r| r.get(0),
            )?;
            let l = c.query_row(
                "SELECT COUNT(*) FROM review_logs WHERE card_id=?1",
                [&rated_id],
                |r| r.get(0),
            )?;
            Ok((u, f, l))
        })?;
        assert_eq!(undo_count, 0);
        assert_eq!(fts_count, 0);
        assert_eq!(log_count, 1);

        // Remove remaining across all decks (deck_name: None) via alias + child.
        let removed_all = db.remove_mindmap_nodes_from_review(&MindMapReviewRemoveRequest {
            study_set_id: study.id.clone(),
            node_ids: vec!["legacy-parent-alias".into(), child_id.clone()],
            include_descendants: false,
            deck_name: None,
        })?;
        assert_eq!(removed_all.removed_count, 2);
        assert!(db.list_flashcards(Some(&study.id), None)?.is_empty());

        // MindMap workbook topics and excerpts remain intact.
        let wb = db.with_conn(|c| crate::db::read_workbook(c, &study.id))?;
        assert!(wb.is_some());
        let excerpts = db.list_excerpts(Some(&study.id), None)?;
        assert_eq!(excerpts.len(), 1);
        assert_eq!(excerpts[0].id, "ex-keep");
        Ok(())
    }
}
