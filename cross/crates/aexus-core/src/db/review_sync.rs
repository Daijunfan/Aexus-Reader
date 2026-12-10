use super::{materialize_workbook, native, read_study, write_card};
use crate::models::{CodableRect, Excerpt, StudySet};
use aexus_mind::Topic;
use aexus_review::cloze::{has_cloze_markup, normalize_cloze_markup, parse_cloze_tokens};
use aexus_review::fsrs::CardRect;
use aexus_review::{Flashcard, FlashcardQuestionMode as Mode, FlashcardState};
use anyhow::{Context, Result};
use rusqlite::{Connection, OptionalExtension};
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

fn excerpt_question(ex: &Excerpt) -> Option<Question> {
    let source = ex.effective_cloze_markup();
    let text = if source.trim().is_empty() { ex.ocr_text.as_deref().unwrap_or("").trim() } else { source.trim() };
    if text.is_empty() && ex.image_path.is_none() { return None; }
    if has_cloze_markup(text) {
        let answer = preview(text,false);
        return Some(cloze(&short(&answer,32),text,&answer));
    }
    if ex.is_emphasis && text.chars().count() > 12 {
        if let Some(markup) = smart_cloze(text) { return Some(cloze(&short(text,32),&markup,text)); }
    }
    let first = text.lines().next().unwrap_or("").trim();
    let title = if first.is_empty() { "原书摘录卡".into() } else if first.chars().count()>120 { short(first,118) } else { first.into() };
    let answer = if text.is_empty() { format!("参见截图摘录 (P.{})",i64::from(ex.page_index.max(0))+1) } else { text.into() };
    Some(plain(Mode::FrontBack,title.clone(),title,answer))
}

fn node_question(topic: &Topic, linked: &[&Excerpt], comments: &[String], image: bool) -> Option<Question> {
    let details = topic.extras.get("aexus.margin.nodeDetails");
    let legacy_body = details.and_then(|v| v["bodyText"].as_str()).unwrap_or("");
    let original_notes = crate::db::node_notes(legacy_body,
        details.and_then(|v| v["comments"].as_array()).into_iter().flatten()
            .filter_map(|c| Some((c["content"].as_str()?, c["kind"] == "latex"))));
    let notes = if topic.notes == original_notes { legacy_body } else { topic.notes.trim() };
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
        let front = if title.is_empty() { "挖空记忆卡".into() } else { preview(title,true) };
        let answer = merge_text(std::iter::once(preview(&markup,false)).chain(comments.iter().cloned()));
        return Some(cloze(&front,&markup,&answer));
    }
    if !title.is_empty() && (!body.is_empty() || !comments.is_empty()) && title != body {
        let answer = merge_text(std::iter::once(body).chain(comments.iter().cloned()));
        return Some(plain(Mode::TitleToContent,title.into(),title.into(),answer));
    }
    let text = if body.is_empty() { title } else { &body };
    if text.chars().count() > 14 {
        if let Some(markup) = smart_cloze(text) {
            return Some(cloze(&if title.is_empty() { "重点回忆卡".into() } else { short(title,36) },&markup,text));
        }
    }
    if text.is_empty() && !image { return None; }
    let (front,prompt) = if text.is_empty() { ("图文闪卡".into(),"请辨识并回忆此截图摘录的核心内容".into()) } else { (short(text,32),short(text,240)) };
    let answer = if text.is_empty() && comments.is_empty() { "参见原书截图".into() }
        else { merge_text(std::iter::once(text.into()).chain(comments.iter().cloned())) };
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

// Swift's default unsplit generation combines only the old cN siblings of the same source/deck.
fn combine_split_history(conn: &Connection, cards: &[Flashcard], pool: &BTreeSet<usize>, best: &Flashcard) -> Result<String> {
    let siblings: Vec<_> = pool.iter().map(|&i| &cards[i])
        .filter(|c| c.deck_name == best.deck_name && c.source_node_id == best.source_node_id && c.source_excerpt_id == best.source_excerpt_id)
        .collect();
    if !siblings.iter().any(|c| split_stem(&c.id).is_some()) { return Ok(best.id.clone()); }
    let base = siblings.iter().find(|c|split_stem(&c.id).is_none()).map(|c|c.id.clone());
    let survivor = base.unwrap_or_else(|| {
        let stem = split_stem(&best.id).unwrap_or(&best.id);
        if split_stem(stem).is_some() { format!("{stem}#base") } else { stem.into() }
    });
    let existing: Option<String> = conn.query_row("SELECT study_set_id FROM flashcards WHERE id=?1",
        [&survivor], |r| r.get(0)).optional()?;
    anyhow::ensure!(existing.is_none() || siblings.iter().any(|c|c.id==survivor), "拆卡合并的目标 ID 已被另一来源占用");
    if existing.is_none() {
        // Preserve unknown native payload fields on the winning row as its ID changes.
        conn.execute("UPDATE flashcards SET id=?1,payload_json=json_set(payload_json,'$.id',?1) WHERE id=?2",
            rusqlite::params![survivor,best.id])?;
    }
    for old in siblings.into_iter().filter(|c| c.id != survivor && split_stem(&c.id).is_some()) {
        let args = rusqlite::params![survivor,old.id];
        conn.execute("UPDATE review_logs SET card_id=?1,payload_json=json_set(payload_json,'$.cardID',?1) WHERE card_id=?2",args)?;
        conn.execute("UPDATE review_undo SET card_id=?1,before_json=json_set(before_json,'$.id',?1),after_json=json_set(after_json,'$.id',?1) WHERE card_id=?2",args)?;
        conn.execute("INSERT OR IGNORE INTO card_link_origins(card_id,study_set_id,original_node_id)
            SELECT ?1,study_set_id,original_node_id FROM card_link_origins WHERE card_id=?2",args)?;
        conn.execute("DELETE FROM card_link_origins WHERE card_id=?1",[&old.id])?;
        conn.execute("DELETE FROM native_geometry WHERE table_name='flashcards' AND row_id=?1",[&old.id])?;
        conn.execute("DELETE FROM aexus_fts WHERE entity_kind='flashcard' AND entity_id=?1",[&old.id])?;
        conn.execute("DELETE FROM flashcards WHERE id=?1",[&old.id])?;
    }
    Ok(survivor)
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

    fn save(&mut self, conn: &Connection, study: &StudySet, source: Source, q: Question) -> Result<usize> {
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
        let decks: HashSet<_> = pool.iter().map(|&i| self.cards[i].deck_name.as_str()).collect();
        if decks.contains(study.title.as_str()) || decks.len() > 1 {
            pool.retain(|&i| self.cards[i].deck_name == study.title);
        }
        self.consumed.extend(&pool);
        if pool.iter().any(|&i| self.cards[i].is_question_manually_edited == Some(true)) { return Ok(0); }
        let best = pool.iter().map(|&i| &self.cards[i]).max_by(|a,b| {
            (a.reps>0 || a.state!=FlashcardState::New).cmp(&(b.reps>0 || b.state!=FlashcardState::New))
                .then(a.reps.cmp(&b.reps)).then(a.stability.total_cmp(&b.stability))
                .then(a.sm2_interval.total_cmp(&b.sm2_interval)).then(a.last_reviewed_at.unwrap_or(0.0).total_cmp(&b.last_reviewed_at.unwrap_or(0.0)))
        });
        let mut card = best.cloned().unwrap_or_else(|| Flashcard::new(&study.id,&study.title,"","",""));
        if let Some(best) = best { card.id = combine_split_history(conn,&self.cards,&pool,best)?; }
        if card.deck_name.trim().is_empty() { card.deck_name = study.title.clone(); }
        // Keep the durable native alias while pointing the card at the currently mounted topic.
        if let Some(original) = card.source_node_id.as_deref().filter(|old| Some(*old) != source.node.as_deref()) {
            conn.execute("INSERT OR IGNORE INTO card_link_origins(card_id,study_set_id,original_node_id) VALUES (?1,?2,?3)",
                rusqlite::params![card.id,study.id,original])?;
        }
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
        write_card(conn,&card)?;
        Ok(1)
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
            let comments: Vec<_> = details.and_then(|v|v["comments"].as_array()).into_iter().flatten()
                .filter_map(|v|v["content"].as_str()).map(str::trim).filter(|s|!s.is_empty()).map(str::to_owned).collect();
            let image = details.and_then(|v|v["imagePath"].as_str()).map(str::to_owned).or_else(|| first.and_then(|e|e.image_path.clone()));
            let structural = topic.id == sheet.root.id && (details.is_none() || !topic.children.is_empty());
            if structural && captures.is_empty() && comments.is_empty() && image.is_none()
                && matches!(topic.notes.trim(),"" | "核心知识框架根节点") && !has_cloze_markup(&topic.title) { continue; }
            linked.extend(captures.iter().map(|e|e.id.as_str()));
            let Some(q) = node_question(topic,&captures,&comments,image.is_some()) else { continue; };
            let mut tags = topic.labels.clone();
            if let Some(ex) = first { for tag in &ex.tags { if !tags.contains(tag) { tags.push(tag.clone()); } } }
            let rect = details.and_then(|v|v.get("highlightRect")).and_then(|v|serde_json::from_value(v.clone()).ok())
                .or_else(||first.and_then(|e|e.rects.first().map(card_rect)));
            let source = Source { node:Some(topic.id.clone()),aliases,excerpt:first.map(|e|e.id.clone()),
                document:topic.document_id().map(str::to_owned).or_else(||first.map(|e|e.document_id.clone())),
                page:topic.page_index().or_else(||first.map(|e|e.page_index)).and_then(source_page),
                color:topic.color_index().or_else(||first.map(|e|e.color_index)).unwrap_or(0),rect,image,tags };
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
            if let Some(q) = excerpt_question(ex) { count += existing.save(conn,&study,excerpt_source(ex),q)?; }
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
}
