use super::{materialize_workbook, native, read_study, write_card};
use crate::models::{CodableRect, Excerpt, StudySet};
use aexus_mind::Topic;
use aexus_review::cloze::{has_cloze_markup, normalize_cloze_markup, parse_cloze_tokens};
use aexus_review::fsrs::CardRect;
use aexus_review::{Flashcard, FlashcardQuestionMode as Mode, FlashcardState};
use anyhow::{Context, Result};
use rusqlite::Connection;
use serde_json::Value;
use std::collections::{BTreeSet, HashMap, HashSet};

pub(super) fn preview(raw: &str, hidden: bool) -> String {
    if hidden { super::review_deck::masked_cloze_text(raw) } else { super::review_deck::plain_cloze_text(raw) }
}

fn merge_text(parts: impl IntoIterator<Item=String>) -> String {
    let mut index = HashMap::<String,usize>::new();
    let mut best = Vec::<(String,usize)>::new();
    for part in parts {
        let raw = part.trim();
        if raw.is_empty() { continue; }
        let key = preview(raw,false).trim().to_owned();
        let count = parse_cloze_tokens(raw).len();
        let i = *index.entry(key).or_insert(best.len());
        if i == best.len() { best.push((raw.to_owned(),count)); }
        else if count > best[i].1 { best[i] = (raw.to_owned(),count); }
    }
    best.into_iter().map(|(part,_)| part).collect::<Vec<_>>().join("\n\n")
}

fn short(text: &str, limit: usize) -> String {
    let text = text.trim();
    if let Some((end,_)) = text.char_indices().nth(limit) {
        format!("{}…",text[..end].trim_end())
    } else { text.into() }
}

fn smart_cloze(text: &str) -> Option<String> {
    static QUOTES: std::sync::OnceLock<Vec<regex::Regex>> = std::sync::OnceLock::new();
    for regex in QUOTES.get_or_init(|| ["「([^」]{2,28})」","“([^”]{2,28})”","《([^》]{2,28})》"]
        .into_iter().map(|r| regex::Regex::new(r).unwrap()).collect()) {
        if let Some(term) = regex.captures(text).and_then(|m| m.get(1)) {
            let mut result = text.to_owned();
            result.replace_range(term.range(),&format!("{{{{c1::{}}}}}",term.as_str()));
            return Some(result);
        }
    }
    for sep in ["：",": ","是指","定义为","核心是"," — "," is "] {
        if let Some((prefix, suffix)) = text.split_once(sep) {
            let term = suffix.trim();
            if (2..=60).contains(&term.chars().count()) { return Some(format!("{prefix}{sep}{{{{c1::{term}}}}}")); }
        }
    }
    let mut count = 0;
    let mut from = 0;
    for (i,ch) in text.char_indices().chain(std::iter::once((text.len(),'\n'))) {
        let decimal = ch == '.' && i > 0 && text.as_bytes()[i-1].is_ascii_digit() && text.as_bytes().get(i+1).is_some_and(u8::is_ascii_digit);
        if decimal || !matches!(ch, '，' | ',' | '；' | ';' | '。' | '\n' | '.') { continue; }
        let raw_clause = &text[from..i];
        let clause = raw_clause.trim();
        if !clause.is_empty() {
            count += 1;
            if count == 2 {
                return (clause.chars().count() >= 3).then(|| {
                    let start = from + raw_clause.len() - raw_clause.trim_start().len();
                    let mut result = text.to_owned();
                    result.replace_range(start..start + clause.len(), &format!("{{{{c1::{clause}}}}}"));
                    result
                });
            }
        }
        from = i + ch.len_utf8();
    }
    None
}

struct Question { mode: Mode, title: String, prompt: String, answer: String, markup: String }

fn cloze(title: &str, markup: &str, answer: &str) -> Question {
    let markup = normalize_cloze_markup(markup);
    Question { mode: Mode::Cloze, title: title.to_owned(), prompt: preview(&markup,true), answer: answer.into(), markup }
}

fn plain(mode: Mode, title: String, prompt: String, answer: String) -> Question {
    Question { mode,title,prompt,answer,markup:String::new() }
}

fn excerpt_question(ex: &Excerpt, existing_mode: Option<Mode>) -> Option<Question> {
    let source = ex.effective_cloze_markup();
    let text = if source.trim().is_empty() { ex.ocr_text.as_deref().unwrap_or("").trim() } else { source.trim() };
    if text.is_empty() && ex.image_path.is_none() { return None; }
    if has_cloze_markup(text) {
        let answer = preview(text,false);
        let summary = super::excerpt_capture::summarize_excerpt_title(&answer, 240);
        let front = if summary.is_empty() { "挖空记忆卡".into() } else { short(&summary,32) };
        return Some(cloze(&front,text,&answer));
    }
    let comment = ex.comment_text.as_deref().unwrap_or("").trim();
    if existing_mode == Some(Mode::ExcerptToComment) && !comment.is_empty() && !text.is_empty() {
        let first = super::excerpt_capture::summarize_excerpt_title(text, 240);
        let title = if first.is_empty() { "原书摘录卡".into() } else if first.chars().count()>120 { short(&first,118) } else { first };
        return Some(plain(Mode::ExcerptToComment,title,text.into(),comment.into()));
    }
    if ex.is_emphasis && existing_mode != Some(Mode::FrontBack) && text.chars().count() > 12 {
        if let Some(markup) = smart_cloze(text) {
            let summary = super::excerpt_capture::summarize_excerpt_title(text, 240);
            let front = if summary.is_empty() { "重点回忆卡".into() } else { short(&summary,32) };
            return Some(cloze(&front,&markup,text));
        }
    }
    let first = super::excerpt_capture::summarize_excerpt_title(text, 240);
    let title = if first.is_empty() { "原书摘录卡".into() } else if first.chars().count()>120 { short(&first,118) } else { first };
    let answer = if text.is_empty() { format!("参见截图摘录 (P.{})",i64::from(ex.page_index.max(0))+1) } else { text.into() };
    let prompt = if !text.is_empty() && title.trim() == answer.trim() {
        super::review_deck::non_spoiler_recall_prompt(text)
    } else {
        title.clone()
    };
    Some(plain(Mode::FrontBack, title, prompt, answer))
}

fn topic_notes_and_comments(topic: &Topic) -> (&str, Vec<String>) {
    let details = topic.extras.get("aexus.margin.nodeDetails");
    let legacy_body = details.and_then(|v| v["bodyText"].as_str()).unwrap_or("");
    let original_notes = crate::db::node_notes(
        legacy_body,
        details
            .and_then(|v| v["comments"].as_array())
            .into_iter()
            .flatten()
            .filter_map(|c| Some((c["content"].as_str()?, c["kind"] == "latex"))),
    );
    if topic.notes.trim() != original_notes.trim() {
        (topic.notes.trim(), Vec::new())
    } else {
        let comments = details
            .and_then(|v| v["comments"].as_array())
            .into_iter()
            .flatten()
            .filter_map(|v| v["content"].as_str())
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(str::to_owned)
            .collect();
        (legacy_body, comments)
    }
}

fn node_question(topic: &Topic, notes: &str, linked: &[&Excerpt], comments: &[String], image: bool, existing_mode: Option<Mode>) -> Option<Question> {
    let mut sources: Vec<String> = linked.iter().map(|e| {
        let s = e.effective_cloze_markup();
        if s.trim().is_empty() { e.ocr_text.clone().unwrap_or_default() } else { s }
    }).collect();
    let prefer_excerpt = linked.first().zip(sources.first()).is_some_and(|(ex,markup)| has_cloze_markup(markup) && !has_cloze_markup(notes)
        && (linked.len()==1 || ex.text.trim().contains(notes.trim())));
    if !prefer_excerpt { sources.insert(0,notes.into()); }
    let body = merge_text(sources);
    let title = topic.title.trim();
    let full = [title,&body,&comments.join("\n")].into_iter().filter(|s| !s.is_empty()).collect::<Vec<_>>().join("\n");
    if has_cloze_markup(&full) {
        let title_key = preview(title,false).trim().trim_end_matches('…').trim_end_matches("...").trim_end().to_lowercase();
        let body_key = preview(&body,false).trim().to_lowercase();
        let redundant = !title_key.is_empty() && body_key.starts_with(&title_key);
        let markup = if has_cloze_markup(&body) && (redundant || !has_cloze_markup(title)) { body.clone() }
            else if redundant && has_cloze_markup(title) { title.into() } else { full };
        let summary = super::excerpt_capture::summarize_excerpt_title(&preview(title,true), 240);
        let front = if summary.is_empty() { "挖空记忆卡".into() } else { summary };
        let answer = merge_text(std::iter::once(preview(&markup,false)).chain(comments.iter().cloned()));
        return Some(cloze(&front,&markup,&answer));
    }
    let clean_title = super::excerpt_capture::summarize_excerpt_title(title, 240);
    if existing_mode == Some(Mode::ExcerptToComment) && !body.is_empty() && !comments.is_empty() {
        let first = super::excerpt_capture::summarize_excerpt_title(&body, 240);
        let front = if !clean_title.is_empty() {
            clean_title
        } else if first.is_empty() {
            "原书摘录卡".into()
        } else if first.chars().count() > 120 {
            short(&first, 118)
        } else {
            first
        };
        return Some(plain(Mode::ExcerptToComment,front,body,comments.join("\n\n")));
    }
    if !clean_title.is_empty() && (!body.is_empty() || !comments.is_empty()) && title != body {
        let answer = merge_text(std::iter::once(body).chain(comments.iter().cloned()));
        return Some(plain(Mode::TitleToContent,title.into(),title.into(),answer));
    }
    if !clean_title.is_empty() && body.is_empty() && comments.is_empty() {
        let child_titles: Vec<String> = topic
            .children
            .iter()
            .map(|c| c.title.trim())
            .filter(|s| !s.is_empty())
            .map(str::to_owned)
            .collect();
        if let Some(outline) = super::review_deck::format_child_outline(&child_titles) {
            return Some(plain(Mode::TitleToContent, title.into(), title.into(), outline));
        }
    }
    let text = if body.is_empty() { title } else { &body };
    if text.chars().count() > 14 {
        if let Some(markup) = smart_cloze(text) {
            let front = if clean_title.is_empty() { "重点回忆卡".into() } else { short(&clean_title, 36) };
            return Some(cloze(&front,&markup,text));
        }
    }
    if text.is_empty() && !image { return None; }
    let (front, mut prompt) = if text.is_empty() { ("图文闪卡".into(),"请辨识并回忆此截图摘录的核心内容".into()) } else {
        let summary = super::excerpt_capture::summarize_excerpt_title(text, 240);
        if summary.is_empty() {
            ("摘录记忆卡".into(), text.to_owned())
        } else {
            (short(&summary,32), summary)
        }
    };
    let answer = if text.is_empty() && comments.is_empty() { "参见原书截图".into() }
        else if body.is_empty() && comments.is_empty() && !image { super::review_deck::EMPTY_HEADING_BACK_HINT.into() }
        else { merge_text(std::iter::once(text.into()).chain(comments.iter().cloned())) };
    if !text.is_empty() && prompt.trim() == answer.trim() {
        prompt = super::review_deck::non_spoiler_recall_prompt(text);
    }
    Some(plain(Mode::FrontBack,front,prompt,answer))
}

fn card_rect(rect: &CodableRect) -> CardRect {
    CardRect { x:rect.x, y:rect.y, width:rect.width, height:rect.height, is_normalized:rect.is_normalized }
}

struct Source {
    node: Option<String>, aliases: Vec<String>, excerpt: Option<String>, document: Option<String>,
    page: Option<i32>, rect: Option<CardRect>, image: Option<String>, tags: Vec<String>, color: i32,
}

fn excerpt_source(ex: &Excerpt) -> Source {
    Source { node:ex.linked_node_id.clone(),aliases:Vec::new(),excerpt:Some(ex.id.clone()),
        document:Some(ex.document_id.clone()),page:Some(ex.page_index),rect:ex.rects.first().map(card_rect),
        image:ex.image_path.clone(),tags:ex.tags.clone(),color:ex.color_index }
}

fn split_stem(id: &str) -> Option<&str> {
    let (base, ordinal) = id.rsplit_once("#c")?;
    (!ordinal.is_empty() && ordinal.bytes().all(|b|b.is_ascii_digit())).then_some(base)
}

struct Existing {
    cards: Vec<Flashcard>, nodes: HashMap<String,Vec<usize>>, excerpts: HashMap<String,Vec<usize>>,
    consumed: HashSet<usize>,
}

impl Existing {
    fn new(cards: Vec<Flashcard>) -> Self {
        let mut rows = Self { cards, nodes:HashMap::new(), excerpts:HashMap::new(), consumed:HashSet::new() };
        for (i,c) in rows.cards.iter().enumerate() {
            if let Some(id) = &c.source_node_id { rows.nodes.entry(id.clone()).or_default().push(i); }
            if let Some(id) = &c.source_excerpt_id { rows.excerpts.entry(id.clone()).or_default().push(i); }
        }
        rows
    }

    fn pool_for(&self, source: &Source) -> BTreeSet<usize> {
        let mut pool = BTreeSet::new();
        for id in source.node.iter().chain(&source.aliases) {
            pool.extend(self.nodes.get(id).into_iter().flatten().copied());
        }
        if pool.is_empty() {
            if let Some(id) = &source.excerpt {
                pool.extend(self.excerpts.get(id).into_iter().flatten().copied());
            }
        }
        pool.retain(|id| !self.consumed.contains(id));
        pool
    }

    fn preferred_mode(&self, source: &Source) -> Option<Mode> {
        let pool = self.pool_for(source);
        pool.iter().map(|&i| &self.cards[i]).max_by(|a,b| {
            (a.reps>0 || a.state!=FlashcardState::New).cmp(&(b.reps>0 || b.state!=FlashcardState::New))
                .then(a.reps.cmp(&b.reps)).then(a.stability.total_cmp(&b.stability))
                .then(a.sm2_interval.total_cmp(&b.sm2_interval)).then(a.last_reviewed_at.unwrap_or(0.0).total_cmp(&b.last_reviewed_at.unwrap_or(0.0)))
        }).map(|c| c.question_mode)
    }

    fn save(&mut self, conn: &Connection, study: &StudySet, source: Source, q: Question) -> Result<usize> {
        let pool = self.pool_for(&source);
        self.consumed.extend(&pool);
        if pool.is_empty() {
            let mut card = Flashcard::new(&study.id, &study.title, "", "", "");
            card.source_node_id = source.node;
            card.source_excerpt_id = source.excerpt;
            card.document_id = source.document;
            card.page_index = source.page;
            card.highlight_rect = source.rect;
            card.image_path = source.image;
            card.color_index = source.color;
            card.tags = source.tags;
            card.front_title = q.title;
            card.front_prompt = q.prompt;
            card.back_content = q.answer;
            card.cloze_markup = q.markup;
            card.question_mode = q.mode;
            write_card(conn, &card)?;
            return Ok(1);
        }
        let mut by_deck: std::collections::BTreeMap<&str, Vec<&Flashcard>> = std::collections::BTreeMap::new();
        for &i in &pool {
            let card = &self.cards[i];
            by_deck.entry(card.deck_name.as_str()).or_default().push(card);
        }
        let mut synced = 0usize;
        for (deck_name, deck_cards) in by_deck {
            let split_peers: Vec<&Flashcard> = deck_cards
                .iter()
                .copied()
                .filter(|c| split_stem(&c.id).is_some())
                .collect();
            if !split_peers.is_empty() {
                // Preserve existing split-cloze cards, custom answers, and independent FSRS/SM-2 schedules
                // during ordinary study sync; apply manual-question protection per sibling card.
                let assignments = super::review_deck::split_assignments(&split_peers, &q.markup);
                let mut covered_groups = HashSet::new();
                for old in &split_peers {
                    let mut card = (*old).clone();
                    if let Some(original) = card.source_node_id.as_deref().filter(|prev| Some(*prev) != source.node.as_deref()) {
                        conn.execute("INSERT OR IGNORE INTO card_link_origins(card_id,study_set_id,original_node_id) VALUES (?1,?2,?3)",
                            rusqlite::params![card.id,study.id,original])?;
                    }
                    card.source_node_id = source.node.clone();
                    card.source_excerpt_id = source.excerpt.clone();
                    card.document_id = source.document.clone();
                    card.page_index = source.page;
                    card.highlight_rect = source.rect.clone();
                    card.image_path = source.image.clone();
                    card.color_index = source.color;
                    card.tags = source.tags.clone();
                    if let Some(&(group, pos, total)) = assignments.get(&card.id) {
                        covered_groups.insert(group);
                        if old.is_question_manually_edited != Some(true) {
                            card.question_mode = aexus_review::FlashcardQuestionMode::Cloze;
                            card.front_title = format!("{} ({pos}/{total})", q.title);
                            card.cloze_markup = super::review_deck::isolate_cloze_markup(&q.markup, group);
                            card.front_prompt = super::review_deck::masked_cloze_text(&card.cloze_markup);
                        }
                        if old.is_answer_manually_edited != Some(true) {
                            card.back_content = q.answer.clone();
                        }
                    } else {
                        if let Some(ord) = old.id.rsplit_once("#c").and_then(|(_, s)| s.parse::<usize>().ok()) {
                            covered_groups.insert(ord);
                        }
                        if old.is_answer_manually_edited != Some(true) {
                            card.back_content = q.answer.clone();
                        }
                    }
                    if card != **old {
                        write_card(conn, &card)?;
                    }
                    if old.is_question_manually_edited != Some(true) {
                        synced += 1;
                    }
                }
                if q.mode == Mode::Cloze {
                    let groups: Vec<usize> = parse_cloze_tokens(&q.markup)
                        .iter()
                        .map(|t| t.index)
                        .collect::<BTreeSet<_>>()
                        .into_iter()
                        .collect();
                    if groups.len() > 1 {
                        let base_stem = split_peers
                            .first()
                            .and_then(|c| split_stem(&c.id))
                            .map(str::to_owned)
                            .unwrap_or_else(|| {
                                let src = source.node.as_deref().or(source.excerpt.as_deref()).unwrap_or("card");
                                format!("{src}#{deck_name}")
                            });
                        for (pos, &group) in groups.iter().enumerate() {
                            if covered_groups.contains(&group) {
                                continue;
                            }
                            let mut candidate = format!("{base_stem}#c{group}");
                            loop {
                                let exists: bool = conn.query_row(
                                    "SELECT EXISTS(SELECT 1 FROM flashcards WHERE id=?1)",
                                    [&candidate],
                                    |r| r.get(0),
                                )?;
                                if !exists {
                                    break;
                                }
                                let suffix = uuid::Uuid::new_v4().simple().to_string();
                                candidate = format!("{base_stem}#{}#c{group}", &suffix[..8]);
                            }
                            let mut card = Flashcard::new(&study.id, deck_name, "", "", "");
                            card.id = candidate;
                            card.source_node_id = source.node.clone();
                            card.source_excerpt_id = source.excerpt.clone();
                            card.document_id = source.document.clone();
                            card.page_index = source.page;
                            card.highlight_rect = source.rect.clone();
                            card.image_path = source.image.clone();
                            card.color_index = source.color;
                            card.tags = source.tags.clone();
                            card.question_mode = Mode::Cloze;
                            card.front_title = format!("{} ({}/{})", q.title, pos + 1, groups.len());
                            card.cloze_markup = super::review_deck::isolate_cloze_markup(&q.markup, group);
                            card.front_prompt = super::review_deck::masked_cloze_text(&card.cloze_markup);
                            card.back_content = q.answer.clone();
                            write_card(conn, &card)?;
                            synced += 1;
                        }
                    }
                }
                continue;
            }
            let best = deck_cards.iter().copied().max_by(|a,b| {
                (a.reps>0 || a.state!=FlashcardState::New).cmp(&(b.reps>0 || b.state!=FlashcardState::New))
                    .then(a.reps.cmp(&b.reps)).then(a.stability.total_cmp(&b.stability))
                    .then(a.sm2_interval.total_cmp(&b.sm2_interval)).then(a.last_reviewed_at.unwrap_or(0.0).total_cmp(&b.last_reviewed_at.unwrap_or(0.0)))
            }).unwrap();
            let mut card = best.clone();
            // Keep the durable native alias while pointing the card at the currently mounted topic.
            if let Some(original) = card.source_node_id.as_deref().filter(|old| Some(*old) != source.node.as_deref()) {
                conn.execute("INSERT OR IGNORE INTO card_link_origins(card_id,study_set_id,original_node_id) VALUES (?1,?2,?3)",
                    rusqlite::params![card.id,study.id,original])?;
            }
            card.source_node_id = source.node.clone();
            card.source_excerpt_id = source.excerpt.clone();
            card.document_id = source.document.clone();
            card.page_index = source.page;
            card.highlight_rect = source.rect.clone();
            card.image_path = source.image.clone();
            card.color_index = source.color;
            card.tags = source.tags.clone();
            if best.is_question_manually_edited != Some(true) {
                card.front_title = q.title.clone();
                card.front_prompt = q.prompt.clone();
                card.cloze_markup = q.markup.clone();
                card.question_mode = q.mode;
            }
            if best.is_answer_manually_edited != Some(true) {
                card.back_content = q.answer.clone();
            }
            if *best != card {
                write_card(conn, &card)?;
            }
            if best.is_question_manually_edited != Some(true) || *best != card {
                synced += 1;
            }
        }
        Ok(synced)
    }
}

pub(super) fn node_source_ids(topic: &Topic) -> impl Iterator<Item = &str> {
    let arrays = ["aexus.margin.excerptIDs", "aexusMergedExcerptIDs", "mergedExcerptIDs"];
    topic.excerpt_id().into_iter()
        .chain(arrays.into_iter().flat_map(move |key| topic.extras.get(key)
            .and_then(Value::as_array).into_iter().flatten().filter_map(Value::as_str)))
        .chain(topic.extras.get("aexusSources").and_then(Value::as_array)
            .into_iter().flatten().filter_map(|entry| entry["excerptID"].as_str()))
}

fn node_sources(topic: &Topic) -> Vec<&str> {
    let mut ids = Vec::new();
    for id in node_source_ids(topic) {
        if !ids.contains(&id) { ids.push(id); }
    }
    ids
}

fn node_aliases(topic: &Topic) -> Vec<String> {
    let mut ids: Vec<_> = topic.foreign_id.iter().cloned().collect();
    if let Some(id) = topic.extras.get("aexus.margin.legacyNodeID").and_then(Value::as_str) { ids.push(id.into()); }
    for old in topic.extras.get("aexusMergedTopics").and_then(Value::as_array).into_iter().flatten() {
        for id in [old["id"].as_str(),old["foreignID"].as_str(),old.pointer("/extras/aexus.margin.legacyNodeID").and_then(Value::as_str)].into_iter().flatten() {
            if !ids.iter().any(|s| s==id) { ids.push(id.to_owned()); }
        }
    }
    ids
}

fn source_page(raw: i32) -> Option<i32> {
    if raw >= 65535 { let low = (i64::from(raw) + 1) & 255; return (low > 0).then_some(low as i32 - 1); }
    (0..10000).contains(&raw).then_some(raw)
}

pub(super) fn sync(conn: &Connection, id: &str) -> Result<usize> {
    let study = read_study(conn,id)?.context("学习集已移除")?;
    anyhow::ensure!(!study.is_trashed,"学习集已移入回收站");
    // Materializing a native workbook can reconcile source IDs. Read the existing cards after that update.
    let (_, workbook) = materialize_workbook(conn,&study)?;
    let all: Vec<Excerpt> = native::source_rows(conn,"SELECT payload_json FROM excerpts WHERE study_set_id=?1 ORDER BY created_at,id",id)?;
    let by_id: HashMap<_,_> = all.iter().map(|e|(e.id.as_str(),e)).collect();
    let mut by_node: HashMap<&str,Vec<&Excerpt>> = HashMap::new();
    for e in &all { if let Some(node) = e.linked_node_id.as_deref() { by_node.entry(node).or_default().push(e); } }
    let mut existing = Existing::new(native::source_rows(conn,"SELECT payload_json FROM flashcards WHERE study_set_id=?1 ORDER BY id",id)?);
    let mut linked = HashSet::new();
    let mut count = 0;
    for sheet in &workbook.sheets {
        let mut topics = vec![&sheet.root];
        topics.extend(&sheet.floating);
        while let Some(topic) = topics.pop() {
            topics.extend(topic.children.iter().rev());
            let details = topic.extras.get("aexus.margin.nodeDetails");
            let aliases = node_aliases(topic);
            let mut captures: Vec<_> = node_sources(topic).into_iter().filter_map(|id|by_id.get(id).copied()).collect();
            for id in std::iter::once(&topic.id).chain(&aliases) {
                for ex in by_node.get(id.as_str()).into_iter().flatten() {
                    if !captures.iter().any(|v| v.id==ex.id) { captures.push(*ex); }
                }
            }
            let first = captures.first().copied();
            let (notes, comments) = topic_notes_and_comments(topic);
            let image = details.and_then(|v|v["imagePath"].as_str()).map(str::to_owned).or_else(|| first.and_then(|e|e.image_path.clone()));
            let structural = topic.id == sheet.root.id && (details.is_none() || !topic.children.is_empty());
            if structural && captures.is_empty() && comments.is_empty() && image.is_none()
                && matches!(topic.notes.trim(),"" | "核心知识框架根节点") && !has_cloze_markup(&topic.title) { continue; }
            linked.extend(captures.iter().map(|e|e.id.as_str()));
            let mut tags = topic.labels.clone();
            if let Some(ex) = first { for tag in &ex.tags { if !tags.contains(tag) { tags.push(tag.clone()); } } }
            let rect = details.and_then(|v|v.get("highlightRect")).and_then(|v|serde_json::from_value(v.clone()).ok())
                .or_else(||first.and_then(|e|e.rects.first().map(card_rect)));
            let source = Source { node:Some(topic.id.clone()),aliases,excerpt:first.map(|e|e.id.clone()),
                document:topic.document_id().map(str::to_owned).or_else(||first.map(|e|e.document_id.clone())),
                page:topic.page_index().or_else(||first.map(|e|e.page_index)).and_then(source_page),
                color:topic.color_index().or_else(||first.map(|e|e.color_index)).unwrap_or(0),rect,image:image.clone(),tags };
            let existing_mode = existing.preferred_mode(&source);
            let Some(q) = node_question(topic,notes,&captures,&comments,image.is_some(),existing_mode) else { continue; };
            count += existing.save(conn,&study,source,q)?;
        }
    }
    // A virtual mirror and its original share one review source.
    let mut q = conn.prepare("SELECT excerpt_id,group_id,is_origin FROM virtual_excerpt_members WHERE study_set_id=?1")?;
    let virtuals = q.query_map([id],|r| Ok((r.get::<_,String>(0)?,r.get::<_,String>(1)?,r.get::<_,bool>(2)?)))?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    let groups: HashSet<&str> = virtuals.iter().filter(|(id,_,_)|linked.contains(id.as_str())).map(|(_,g,_)|g.as_str()).collect();
    let covered: HashSet<&str> = virtuals.iter().filter(|(_,g,origin)| !*origin || groups.contains(g.as_str())).map(|(id,_,_)|id.as_str()).collect();
    for ex in &all {
        if !linked.contains(ex.id.as_str()) && !covered.contains(ex.id.as_str()) {
            let source = excerpt_source(ex);
            let existing_mode = existing.preferred_mode(&source);
            if let Some(q) = excerpt_question(ex, existing_mode) { count += existing.save(conn,&study,source,q)?; }
        }
    }
    Ok(count)
}

#[cfg(test)]
mod tests {
    use super::smart_cloze;

    #[test]
    fn smart_cloze_preserves_prior_matches_and_clause_whitespace() {
        let cases = [
            ("相同片段，相同片段。", "相同片段，{{c1::相同片段}}。"),
            (
                "前文提及共同主题，\u{3000}共同主题 \t。",
                "前文提及共同主题，\u{3000}{{c1::共同主题}} \t。",
            ),
            ("圆周率 3.14，第二分句", "圆周率 3.14，{{c1::第二分句}}"),
        ];
        for (text, expected) in cases {
            assert_eq!(smart_cloze(text).as_deref(), Some(expected));
        }
    }

    #[test]
    fn sync_preserves_independent_split_cloze_schedules_and_untitled_decks() -> anyhow::Result<()> {
        use crate::db::review_deck::ReviewDeckGenerationOptions;
        use crate::db::AexusDatabase;
        use crate::models::{Excerpt, StudySet};
        use aexus_review::ReviewRating;
        use serde_json::json;

        let db = AexusDatabase::open_in_memory()?;
        let study = StudySet::new("Split Sync Study", vec![]);
        db.upsert_study_set(&study)?;

        let ex1: Excerpt = serde_json::from_value(json!({
            "id": "ex-split",
            "studySetID": study.id,
            "documentID": "doc-1",
            "pageIndex": 0,
            "text": "{{c1::Alpha}} and {{c2::Beta}} are distinct.",
            "colorIndex": 1,
            "tags": [],
            "createdAt": 1,
            "updatedAt": 2
        }))?;
        let ex_untitled: Excerpt = serde_json::from_value(json!({
            "id": "ex-untitled",
            "studySetID": study.id,
            "documentID": "doc-1",
            "pageIndex": 1,
            "text": "Untitled deck fact.",
            "colorIndex": 2,
            "tags": [],
            "createdAt": 3,
            "updatedAt": 4
        }))?;
        db.upsert_excerpt(&ex1)?;
        db.upsert_excerpt(&ex_untitled)?;

        // Generate split cloze cards in the study's default deck and review them independently.
        let split_cards = db.generate_review_deck(
            &study.id,
            &ReviewDeckGenerationOptions {
                deck_name: Some(study.title.clone()),
                preferred_mode: Some("cloze".into()),
                split_cloze: true,
                ..Default::default()
            },
        )?;
        assert_eq!(split_cards.len(), 2);
        db.rate_flashcard(&split_cards[0].id, ReviewRating::Good, 400)?;
        db.rate_flashcard(&split_cards[1].id, ReviewRating::Again, 400)?;
        let before_c1 = db.get_flashcard(&split_cards[0].id)?.unwrap();
        let before_c2 = db.get_flashcard(&split_cards[1].id)?.unwrap();

        // Generate an untitled deck card for ex_untitled.
        let untitled_cards = db.generate_review_deck(
            &study.id,
            &ReviewDeckGenerationOptions {
                deck_name: Some(String::new()),
                ..Default::default()
            },
        )?;
        let untitled_target = untitled_cards
            .iter()
            .find(|c| c.source_excerpt_id.as_deref() == Some("ex-untitled"))
            .expect("untitled card created");
        assert_eq!(untitled_target.deck_name, "");

        // Add an unrelated cloze excerpt and run ordinary study sync (as Reader cloze save does).
        let ex_new: Excerpt = serde_json::from_value(json!({
            "id": "ex-new",
            "studySetID": study.id,
            "documentID": "doc-1",
            "pageIndex": 2,
            "text": "New {{c1::quorum}} rule.",
            "colorIndex": 3,
            "tags": [],
            "createdAt": 5,
            "updatedAt": 6
        }))?;
        db.upsert_excerpt(&ex_new)?;
        db.with_transaction(|c| super::sync(c, &study.id))?;

        // Both split cards must survive with their independent schedules intact.
        let after_c1 = db.get_flashcard(&split_cards[0].id)?.expect("c1 preserved");
        let after_c2 = db.get_flashcard(&split_cards[1].id)?.expect("c2 preserved");
        assert_eq!(after_c1.reps, before_c1.reps);
        assert_eq!(after_c1.due_at, before_c1.due_at);
        assert_eq!(after_c2.reps, before_c2.reps);
        assert_eq!(after_c2.lapses, before_c2.lapses);
        assert_eq!(after_c2.due_at, before_c2.due_at);

        // Existing untitled card must keep deck_name == "".
        let after_untitled = db.get_flashcard(&untitled_target.id)?.expect("untitled preserved");
        assert_eq!(after_untitled.deck_name, "");

        // Editing only the answer on one split card must survive ordinary sync and non-split regeneration.
        let mut expected = serde_json::Map::new();
        expected.insert("backContent".into(), json!(after_c1.back_content));
        let mut changes = serde_json::Map::new();
        changes.insert("backContent".into(), json!("Custom split answer for Alpha"));
        db.patch_flashcard_text(&after_c1.id, &expected, &changes)?;
        db.with_transaction(|c| super::sync(c, &study.id))?;
        let after_custom_sync = db.get_flashcard(&after_c1.id)?.unwrap();
        assert_eq!(after_custom_sync.back_content, "Custom split answer for Alpha");
        assert_eq!(after_custom_sync.is_answer_manually_edited, Some(true));

        // Regenerating the same deck with split_cloze=false must preserve existing split cards & custom answer.
        db.generate_review_deck(
            &study.id,
            &ReviewDeckGenerationOptions {
                deck_name: Some(study.title.clone()),
                preferred_mode: Some("cloze".into()),
                split_cloze: false,
                ..Default::default()
            },
        )?;
        let after_regen_c1 = db.get_flashcard(&after_c1.id)?.expect("c1 kept split");
        let after_regen_c2 = db.get_flashcard(&after_c2.id)?.expect("c2 kept split");
        assert_eq!(after_regen_c1.back_content, "Custom split answer for Alpha");
        assert_eq!(after_regen_c2.lapses, before_c2.lapses);

        // ExcerptToComment template must survive ordinary sync, and unchanged sync writes 0 rows.
        let ex_comment: Excerpt = serde_json::from_value(json!({
            "id": "ex-comment",
            "studySetID": study.id,
            "documentID": "doc-1",
            "pageIndex": 3,
            "text": "Short quoted passage",
            "commentText": "Detailed analytical commentary",
            "colorIndex": 1,
            "tags": [],
            "createdAt": 7,
            "updatedAt": 8
        }))?;
        db.upsert_excerpt(&ex_comment)?;
        let comment_cards = db.generate_review_deck(
            &study.id,
            &ReviewDeckGenerationOptions {
                deck_name: Some(study.title.clone()),
                preferred_mode: Some("excerptToComment".into()),
                ..Default::default()
            },
        )?;
        let comment_card = comment_cards
            .iter()
            .find(|c| c.source_excerpt_id.as_deref() == Some("ex-comment"))
            .expect("comment card created");
        assert_eq!(comment_card.question_mode, aexus_review::FlashcardQuestionMode::ExcerptToComment);
        assert_eq!(comment_card.back_content, "Detailed analytical commentary");
        db.with_transaction(|c| super::sync(c, &study.id))?;
        let after_comment_sync = db.get_flashcard(&comment_card.id)?.unwrap();
        assert_eq!(after_comment_sync.question_mode, aexus_review::FlashcardQuestionMode::ExcerptToComment);
        assert_eq!(after_comment_sync.back_content, "Detailed analytical commentary");

        let changes_before: i64 = db.with_conn(|c| Ok(c.query_row("SELECT total_changes()", [], |r| r.get(0))?))?;
        let synced_count = db.with_transaction(|c| super::sync(c, &study.id))?;
        let changes_after: i64 = db.with_conn(|c| Ok(c.query_row("SELECT total_changes()", [], |r| r.get(0))?))?;
        assert!(synced_count >= 4);
        assert_eq!(changes_before, changes_after, "unchanged sync should perform zero SQLite writes");
        Ok(())
    }

    #[test]
    fn syntax_only_markdown_titles_fall_back_to_non_empty_flashcard_titles() -> anyhow::Result<()> {
        use crate::db::AexusDatabase;
        use crate::models::{Excerpt, StudySet};
        use aexus_mind::{Sheet, Topic, Workbook};
        use aexus_review::Flashcard;

        let db = AexusDatabase::open_in_memory()?;
        let study = StudySet::new("SyntaxTitles", vec!["doc-1".into()]);
        let mut root = Topic::new("Root");
        let mut cloze_topic = Topic::new("---");
        cloze_topic.notes = "记住 {{c1::关键结论}} 的推导".into();
        let cloze_tid = cloze_topic.id.clone();

        let mut emphasis_topic = Topic::new("$$");
        emphasis_topic.notes = "核心概念：主动回忆能够显著提升长期记忆稳定性。".into();
        let emphasis_tid = emphasis_topic.id.clone();

        let mut pipe_topic = Topic::new("| | |");
        pipe_topic.notes = "| | |".into();
        let pipe_tid = pipe_topic.id.clone();

        let mut sep_topic = Topic::new("| --- | --- |");
        sep_topic.notes = "| --- | --- |".into();
        let sep_tid = sep_topic.id.clone();

        root.children.extend([cloze_topic, emphasis_topic, pipe_topic, sep_topic]);
        let wb = Workbook::single_sheet(Sheet::new("Main", root));
        db.create_study_with_workbook(&study, &wb)?;

        let mut syntax_cloze_ex = Excerpt::new(&study.id, "doc-1", 0, "{{c1::---}}", 1);
        syntax_cloze_ex.id = "ex-syntax-cloze".into();
        db.upsert_excerpt(&syntax_cloze_ex)?;

        db.sync_flashcards_from_study(&study.id)?;
        let cards = db.list_flashcards(Some(&study.id), None)?;
        let find_node = |tid: &str| -> &Flashcard {
            cards
                .iter()
                .find(|c| c.source_node_id.as_deref() == Some(tid))
                .expect("missing card for syntax topic")
        };

        assert_eq!(find_node(&cloze_tid).front_title, "挖空记忆卡");
        assert_eq!(find_node(&emphasis_tid).front_title, "重点回忆卡");
        let pipe_card = find_node(&pipe_tid);
        assert_eq!(pipe_card.front_title, "摘录记忆卡");
        assert!(!pipe_card.front_prompt.is_empty());
        let sep_card = find_node(&sep_tid);
        assert_eq!(sep_card.front_title, "摘录记忆卡");
        assert!(!sep_card.front_prompt.is_empty());

        let ex_card = cards
            .iter()
            .find(|c| c.source_excerpt_id.as_deref() == Some("ex-syntax-cloze"))
            .expect("missing syntax cloze excerpt card");
        assert_eq!(ex_card.front_title, "挖空记忆卡");
        Ok(())
    }

    #[test]
    fn heading_only_topics_synthesize_child_outline_and_avoid_duplicate_leaf_back() -> anyhow::Result<()> {
        use crate::db::review_deck::ReviewDeckGenerationOptions;
        use crate::db::AexusDatabase;
        use crate::models::StudySet;
        use aexus_mind::{Sheet, Topic, Workbook};

        let db = AexusDatabase::open_in_memory()?;
        let study = StudySet::new("HeadingOutline", vec![]);
        let mut root = Topic::new("Book");
        let mut branch = Topic::new("Memory Systems");
        let child_a = Topic::new("Working Memory");
        let child_b = Topic::new("Long-Term Memory");
        let leaf_id = child_a.id.clone();
        branch.children.extend([child_a, child_b]);
        let branch_id = branch.id.clone();
        root.children.push(branch);
        let wb = Workbook::single_sheet(Sheet::new("Main", root));
        db.create_study_with_workbook(&study, &wb)?;

        // Check generate_review_deck path.
        let generated = db.generate_review_deck(
            &study.id,
            &ReviewDeckGenerationOptions {
                deck_name: Some("GenDeck".into()),
                preferred_mode: Some("frontBack".into()),
                ..Default::default()
            },
        )?;
        let gen_branch = generated
            .iter()
            .find(|c| c.source_node_id.as_deref() == Some(branch_id.as_str()))
            .expect("generated branch card");
        assert_eq!(gen_branch.front_prompt, "Memory Systems");
        assert_eq!(gen_branch.back_content, "• Working Memory\n• Long-Term Memory");

        let gen_leaf = generated
            .iter()
            .find(|c| c.source_node_id.as_deref() == Some(leaf_id.as_str()))
            .expect("generated leaf card");
        assert_eq!(gen_leaf.front_prompt, "Working Memory");
        assert_ne!(gen_leaf.back_content, gen_leaf.front_prompt);

        // Check sync_flashcards_from_study path on an independent study set.
        let sync_study = StudySet::new("HeadingOutlineSync", vec![]);
        let mut sync_root = Topic::new("Book");
        let mut sync_branch_topic = Topic::new("Memory Systems");
        let sync_child_a = Topic::new("Working Memory");
        let sync_child_b = Topic::new("Long-Term Memory");
        let sync_leaf_id = sync_child_a.id.clone();
        sync_branch_topic.children.extend([sync_child_a, sync_child_b]);
        let sync_branch_id = sync_branch_topic.id.clone();
        sync_root.children.push(sync_branch_topic);
        db.create_study_with_workbook(&sync_study, &Workbook::single_sheet(Sheet::new("Main", sync_root)))?;

        db.sync_flashcards_from_study(&sync_study.id)?;
        let synced = db.list_flashcards(Some(&sync_study.id), None)?;
        let sync_branch = synced
            .iter()
            .find(|c| c.source_node_id.as_deref() == Some(sync_branch_id.as_str()))
            .expect("synced branch card");
        assert_eq!(sync_branch.back_content, "• Working Memory\n• Long-Term Memory");

        let sync_leaf = synced
            .iter()
            .find(|c| c.source_node_id.as_deref() == Some(sync_leaf_id.as_str()))
            .expect("synced leaf card");
        assert_ne!(sync_leaf.back_content, sync_leaf.front_prompt);
        Ok(())
    }

    #[test]
    fn front_back_plain_excerpts_never_duplicate_prompt_and_back() -> anyhow::Result<()> {
        use crate::db::review_deck::ReviewDeckGenerationOptions;
        use crate::db::AexusDatabase;
        use crate::models::{AexusDocument, DocumentFormat, Excerpt, StudySet};

        let db = AexusDatabase::open_in_memory()?;
        let pdf_doc = AexusDocument::new("Estuary PDF", "estuary.pdf", DocumentFormat::Pdf, 2, 0);
        let md_doc = AexusDocument::new("Notes MD", "notes.md", DocumentFormat::Markdown, 1, 0);
        let epub_doc = AexusDocument::new("Book EPUB", "book.epub", DocumentFormat::Epub, 1, 0);
        for d in [&pdf_doc, &md_doc, &epub_doc] {
            db.upsert_document(d)?;
        }
        let study = StudySet::new(
            "PlainExcerpts",
            vec![pdf_doc.id.clone(), md_doc.id.clone(), epub_doc.id.clone()],
        );
        db.upsert_study_set(&study)?;
        db.load_or_create_workbook(&study.id)?;

        // Linked PDF excerpt (node title == excerpt text, single sentence, no clause separator).
        let pdf_text = "Fresh water meets salt water in the estuary.";
        let pdf_ex = db.capture_excerpt(
            Excerpt::new(&study.id, &pdf_doc.id, 0, pdf_text, 0),
            Some(true),
            0,
            None,
        )?;
        // Unlinked Markdown excerpt with clause separator (smart_cloze cue).
        let md_text = "主动回忆：在不看原文的情况下提取知识。";
        let md_ex = Excerpt::new(&study.id, &md_doc.id, 0, md_text, 1);
        db.upsert_excerpt(&md_ex)?;
        // Unlinked tiny EPUB excerpt (< 8 chars).
        let epub_text = "Estuary";
        let epub_ex = Excerpt::new(&study.id, &epub_doc.id, 0, epub_text, 2);
        db.upsert_excerpt(&epub_ex)?;

        let cards = db.generate_review_deck(
            &study.id,
            &ReviewDeckGenerationOptions {
                deck_name: Some("FrontBackDeck".into()),
                preferred_mode: Some("frontBack".into()),
                ..Default::default()
            },
        )?;
        assert_eq!(cards.len(), 3);
        for (expected_back, label) in [
            (pdf_text, "pdf"),
            (md_text, "markdown"),
            (epub_text, "epub"),
        ] {
            let card = cards
                .iter()
                .find(|c| c.back_content == expected_back)
                .unwrap_or_else(|| panic!("missing {label} card preserving full back_content"));
            assert_eq!(card.question_mode, aexus_review::FlashcardQuestionMode::FrontBack);
            assert_ne!(
                card.front_prompt.trim(),
                card.back_content.trim(),
                "{label} card must not spoil answer with identical frontPrompt === backContent"
            );
            assert!(!card.front_prompt.trim().is_empty());
        }
        assert!(pdf_ex.linked_node_id.is_some());
        Ok(())
    }

    #[test]
    fn sync_does_not_resurrect_legacy_comments_after_topic_notes_edit() -> anyhow::Result<()> {
        use super::topic_notes_and_comments;
        use crate::db::AexusDatabase;
        use crate::models::StudySet;
        use aexus_mind::{Sheet, Topic, Workbook};
        use serde_json::json;

        let mut unchanged_topic = Topic::new("Spaced Repetition");
        unchanged_topic.extras.insert(
            "aexus.margin.nodeDetails".into(),
            json!({
                "bodyText": "Old excerpt body",
                "comments": [
                    { "id": "c1", "kind": "text", "content": "Stale legacy comment" }
                ]
            }),
        );
        unchanged_topic.notes =
            crate::db::node_notes("Old excerpt body", [("Stale legacy comment", false)]);
        let (notes_before, comments_before) = topic_notes_and_comments(&unchanged_topic);
        assert_eq!(notes_before, "Old excerpt body");
        assert_eq!(comments_before, vec!["Stale legacy comment"]);

        let mut edited_topic = unchanged_topic.clone();
        edited_topic.notes = "Updated authoritative notes only".into();
        let (notes_after, comments_after) = topic_notes_and_comments(&edited_topic);
        assert_eq!(notes_after, "Updated authoritative notes only");
        assert!(comments_after.is_empty());

        let db = AexusDatabase::open_in_memory()?;
        let study = StudySet::new("NotesOverrideComments", vec![]);
        let mut root = Topic::new("Book");
        let tid = unchanged_topic.id.clone();
        root.children.push(unchanged_topic);
        db.create_study_with_workbook(&study, &Workbook::single_sheet(Sheet::new("Main", root)))?;

        // Simulate mind-map editing topic.notes while legacy nodeDetails.comments remains in extras.
        let (rev, mut loaded) = db.load_or_create_workbook(&study.id)?;
        let node = loaded.sheets[0]
            .find_mut(&tid)
            .expect("topic present in loaded workbook");
        node.notes = "Updated authoritative notes only".into();
        db.save_study_workbook(&study.id, &loaded, Some(rev))?;

        db.sync_flashcards_from_study(&study.id)?;
        let cards = db.list_flashcards(Some(&study.id), None)?;
        let card = cards
            .iter()
            .find(|c| c.source_node_id.as_deref() == Some(tid.as_str()))
            .expect("synced card present");
        assert_eq!(card.back_content, "Updated authoritative notes only");
        assert!(!card.back_content.contains("Stale legacy comment"));
        Ok(())
    }
}
