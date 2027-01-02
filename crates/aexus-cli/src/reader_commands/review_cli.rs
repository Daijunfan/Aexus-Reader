use super::*;
use aexus_core::db::{
    ManualReviewCardInput, MindMapReviewAddRequest, MindMapReviewRemoveRequest, ReviewBatch,
};
use aexus_core::db::review_deck::{masked_cloze_text, pick_review_card, ReviewDeckGenerationOptions};
use aexus_review::{Flashcard, FlashcardQuestionMode, FlashcardState};
use anyhow::{ensure, Context};
use chrono::{Duration, Local, TimeZone};
use rusqlite::OptionalExtension;
use serde_json::Value;
use std::collections::HashMap;

include!("review_actions.rs");
include!("review_controls.rs");

#[derive(clap::Args)]
pub(super) struct Scope {
    #[arg(long, short='s', aliases=["studyset-id","study-set"])]
    studyset: Option<String>,
}

#[derive(Subcommand)]
pub(super) enum Action {
    #[command(aliases=["queue","list"])]
    Due(DueArgs),
    #[command(aliases=["answer","grade"])]
    Rate(RateArgs),
    Stats(StatsArgs),
    #[command(alias = "reset")]
    ResetDeck(ResetArgs),
    #[command(alias = "rm")]
    Delete(CardArgs),
    #[command(aliases=["stage","view"])]
    Ui(ReviewControls),
    #[command(aliases=["start","session"])]
    Open(ReviewOpen),
    #[command(aliases=["generate","gen"])]
    GenerateFromStudy(GenerateArgs),
    Sync(GenerateArgs),
    #[command(aliases=["info","show"])]
    Get {
        #[command(flatten)]
        scope: Scope,
        #[arg(required_unless_present = "card", conflicts_with = "card")]
        id: Option<String>,
        #[arg(long, alias = "id")]
        card: Option<String>,
        #[arg(long,aliases=["algo","scheduler"])]
        algorithm: Option<String>,
    },
    #[command(alias = "history")]
    Logs {
        #[command(flatten)]
        scope: Scope,
        #[arg(long, alias = "id")]
        card: Option<String>,
        #[arg(long, short = 'n', default_value_t = 50)]
        limit: i32,
    },
    #[command(aliases=["peek","current"])]
    Next {
        #[command(flatten)]
        scope: Scope,
        #[arg(long)]
        deck: Option<String>,
        #[arg(long, alias = "include-all")]
        all: bool,
        #[arg(long, alias = "require-due")]
        strict: bool,
        #[arg(long, aliases=["algo","scheduler"])]
        algorithm: Option<String>,
    },
    #[command(aliases=["deck-list","list-decks"])]
    Decks {
        #[command(flatten)]
        scope: Scope,
        #[arg(long)]
        include_empty: bool,
    },
    Heatmap {
        #[command(flatten)]
        scope: Scope,
        #[arg(long)]
        deck: Option<String>,
        #[arg(long, default_value_t = 365)]
        days: i64,
    },
    #[command(aliases=["refresh-existing","refresh-questions"])]
    Refresh {
        #[command(flatten)]
        scope: Scope,
        #[arg(long)]
        deck: Option<String>,
        #[arg(long)]
        all: bool,
        #[arg(value_name = "CARD")]
        ids: Vec<String>,
        #[arg(long, alias = "id", value_name = "ID")]
        card: Vec<String>,
        #[arg(long, alias = "selected-cards", value_delimiter = ',')]
        cards: Vec<String>,
    },
    Undo {
        log_id: String,
    },
    Preview {
        card_id: String,
    },
    #[command(visible_alias = "clozes")]
    ClozeList {
        #[arg(long)]
        studyset: Option<String>,
        #[arg(long, short = 'd', visible_alias = "document")]
        doc: Option<String>,
    },
    Create {
        #[command(flatten)]
        scope: Scope,
        #[arg(long, default_value = "")]
        deck: String,
        #[arg(long, default_value = "frontBack")]
        mode: String,
        #[arg(long, default_value = "")]
        front_title: String,
        #[arg(long, default_value = "")]
        front_prompt: String,
        #[arg(long = "back", alias = "back-content", default_value = "")]
        back_content: String,
        #[arg(long, default_value = "")]
        cloze_markup: String,
        #[arg(long, short = 'c', default_value_t = 0, value_parser = clap::value_parser!(i32).range(0..=15))]
        color: i32,
    },
    Edit {
        #[command(flatten)]
        scope: Scope,
        #[arg(required_unless_present = "card", conflicts_with = "card")]
        id: Option<String>,
        #[arg(long, alias = "id")]
        card: Option<String>,
        #[arg(long)]
        front_title: Option<String>,
        #[arg(long)]
        front_prompt: Option<String>,
        #[arg(long = "back", alias = "back-content")]
        back_content: Option<String>,
        #[arg(long)]
        cloze_markup: Option<String>,
        #[arg(long)]
        deck: Option<String>,
        #[arg(long)]
        mode: Option<String>,
        #[arg(long, short = 'c', value_parser = clap::value_parser!(i32).range(0..=15))]
        color: Option<i32>,
        #[arg(long, value_delimiter = ',')]
        tags: Option<Vec<String>>,
    },
    Star {
        #[command(flatten)]
        scope: Scope,
        #[arg(value_name = "CARD")]
        ids: Vec<String>,
        #[arg(long, alias = "id")]
        card: Vec<String>,
        #[arg(long, value_delimiter = ',')]
        cards: Vec<String>,
        #[arg(long)]
        unstar: bool,
    },
    Reschedule {
        #[command(flatten)]
        scope: Scope,
        #[arg(value_name = "CARD", conflicts_with = "card")]
        id: Option<String>,
        #[arg(long, alias = "id")]
        card: Option<String>,
        #[arg(long)]
        deck: Option<String>,
        #[arg(long)]
        due_today: bool,
        #[arg(long, alias = "due")]
        due_date: Option<i64>,
        #[arg(long)]
        in_days: Option<f64>,
    },
    DeckRename {
        #[command(flatten)]
        scope: Scope,
        old_name: String,
        new_name: String,
    },
    DeckDelete {
        #[command(flatten)]
        scope: Scope,
        deck: String,
    },
    NodeAdd {
        #[command(flatten)]
        scope: Scope,
        #[arg(long = "node", alias = "nodes", required = true, value_delimiter = ',')]
        nodes: Vec<String>,
        #[arg(long)]
        include_descendants: bool,
        #[arg(long)]
        deck: Option<String>,
        #[arg(long)]
        mode: Option<String>,
        #[arg(long)]
        split_cloze: bool,
        #[arg(long)]
        only_marked: bool,
    },
    NodeRemove {
        #[command(flatten)]
        scope: Scope,
        #[arg(long = "node", alias = "nodes", required = true, value_delimiter = ',')]
        nodes: Vec<String>,
        #[arg(long)]
        include_descendants: bool,
        #[arg(long)]
        deck: Option<String>,
    },
    Membership {
        #[command(flatten)]
        scope: Scope,
    },
}

fn study(db: &AexusDatabase, scope: Scope) -> Result<Option<String>> {
    scope
        .studyset
        .map(|s| Ok(study_set(db, nonempty(&s, "study set")?, false)?.id))
        .transpose()
}

fn scheduler(db: &AexusDatabase) -> Result<FSRSv5Scheduler> {
    let algorithm = PreferenceCatalog::get(db, "review.algorithm")?
        .and_then(|v| ReviewAlgorithm::from_str_opt(&v))
        .unwrap_or_default();
    let retention = PreferenceCatalog::get(db, "review.desired-retention")?
        .and_then(|v| v.parse().ok())
        .unwrap_or(0.90);
    Ok(FSRSv5Scheduler::new(algorithm, retention))
}

fn pick<'a>(cards: &'a [Flashcard], raw: &str) -> Result<&'a Flashcard> {
    nonempty(raw, "card selector")?;
    pick_review_card(cards, raw)
}

fn write_output(out: &Output, payload: Value, quiet: Vec<String>, human: String) -> Result<()> {
    if out.quiet {
        out.emit(&quiet, String::new)
    } else {
        out.emit(&payload, || human)
    }
}

fn flashcard_allowed(card: &Flashcard) -> bool {
    ai_guard::allows_optional_page(card.document_id.as_deref(), card.page_index)
}

fn check_flashcard_allowed(card: &Flashcard) -> Result<()> {
    if !flashcard_allowed(card) {
        return Err(ai_guard::PolicyDenied(format!(
            "flashcard '{}' references a page outside the allowed AI page scope",
            card.id
        ))
        .into());
    }
    Ok(())
}

fn parse_question_mode(raw: &str) -> Result<FlashcardQuestionMode> {
    match raw
        .trim()
        .to_ascii_lowercase()
        .replace(['-', '_'], "")
        .as_str()
    {
        "frontback" | "basic" => Ok(FlashcardQuestionMode::FrontBack),
        "cloze" => Ok(FlashcardQuestionMode::Cloze),
        "titletocontent" | "title" => Ok(FlashcardQuestionMode::TitleToContent),
        "excerpttocomment" | "comment" => Ok(FlashcardQuestionMode::ExcerptToComment),
        other => Err(anyhow!("Unknown question mode: {other}")),
    }
}

pub(super) fn run(db: &AexusDatabase, out: &Output, action: Action, offline: bool) -> Result<()> {
    let now = now_millis();
    match action {
        Action::Undo { log_id } => {
            if ai_guard::is_page_restricted() {
                let target_card_id: Option<String> = db.with_conn(|conn| {
                    let from_undo: Option<String> = conn
                        .query_row(
                            "SELECT card_id FROM review_undo WHERE log_id = ?1",
                            [&log_id],
                            |r| r.get(0),
                        )
                        .optional()?;
                    if from_undo.is_some() {
                        return Ok(from_undo);
                    }
                    conn.query_row(
                        "SELECT card_id FROM review_logs WHERE id = ?1",
                        [&log_id],
                        |r| r.get(0),
                    )
                    .optional()
                    .map_err(Into::into)
                })?;
                if let Some(cid) = target_card_id {
                    if let Some(card) = db.get_flashcard(&cid)? {
                        check_flashcard_allowed(&card)?;
                    }
                }
            }
            let card = db.undo_flashcard_rating(&log_id)?;
            out.emit(&card, || format!("Restored {}", card.id))
        }
        Action::Preview { card_id } => {
            let card = db
                .get_flashcard(&card_id)?
                .ok_or_else(|| anyhow!("review card not found: {card_id}"))?;
            check_flashcard_allowed(&card)?;
            let ratings = scheduler(db)?.preview_all_ratings(&card, None, now_millis());
            out.emit(&ratings, || {
                ratings
                    .iter()
                    .map(|r| r.formatted_interval.as_str())
                    .collect::<Vec<_>>()
                    .join("  ")
            })
        }
        Action::ClozeList { studyset, doc } => {
            let study = studyset.map(|s| study_set(db, &s, false)).transpose()?;
            let doc = doc.map(|s| document(db, &s, false)).transpose()?;
            let visible = excerpts::visible_owner(db)?;
            let mut rows = db.list_excerpts(
                study.as_ref().map(|s| s.id.as_str()),
                doc.as_ref().map(|d| d.id.as_str()),
            )?;
            rows.retain(|e| {
                visible(e)
                    && ai_guard::allows_page(Some(&e.document_id), e.page_index)
                    && (!e.cloze_spans.is_empty() || aexus_review::cloze::has_cloze_markup(&e.text))
            });
            out.emit_rows(&rows, |e| format!("{}  {}", e.id, e.text))
        }
        Action::Due(a) => due_filtered(db, out, a),
        Action::Rate(a) => rate_one(db, out, a, offline),
        Action::Stats(a) => scoped_stats(db, out, a),
        Action::ResetDeck(a) => reset_deck(db, out, a, offline),
        Action::Delete(a) => remove_card(db, out, a, offline),
        Action::Ui(a) => review_controls(db, out, a, offline),
        Action::Open(a) => open_review(db, out, a, offline),
        Action::GenerateFromStudy(args) => generate_selected(db, out, args, false),
        Action::Sync(args) => generate_selected(db, out, args, true),
        Action::Get {
            scope,
            id,
            card,
            algorithm,
        } => {
            let scope = study(db, scope)?;
            let cards = db.list_flashcards(scope.as_deref(), None)?;
            let c = pick(&cards, id.or(card).as_deref().context("Missing card ID")?)?;
            check_flashcard_allowed(c)?;
            let mut sch = scheduler(db)?;
            if let Some(algorithm) = algorithm.as_deref() {
                sch.algorithm = parse_algorithm(algorithm)?;
            }
            let grades = sch.preview_all_ratings(c, None, now);
            let history: Vec<_> = db
                .list_review_logs(Some(&c.study_set_id))?
                .into_iter()
                .filter(|l| l.card_id == c.id)
                .collect();
            let r = retrievability(&sch, c, now);
            let detail = json!({"card":c,"retrievability":r,"againInterval":grades[0].compact_english_interval,
                "hardInterval":grades[1].compact_english_interval,"goodInterval":grades[2].compact_english_interval,
                "easyInterval":grades[3].compact_english_interval,"reviewLogs":history});
            write_output(
                out,
                detail,
                vec![c.id.clone()],
                format!(
                    "{} · {}\n{}\n{}\n{} reviews",
                    c.id,
                    c.deck_name,
                    c.front_prompt,
                    c.back_content,
                    history.len()
                ),
            )
        }
        Action::Logs { scope, card, limit } => {
            let scope = study(db, scope)?;
            let mut logs = db.list_review_logs(scope.as_deref())?;
            let restricted = ai_guard::is_page_restricted();
            let cards = if card.is_some() || restricted {
                Some(db.list_flashcards(scope.as_deref(), None)?)
            } else {
                None
            };
            if let Some(raw) = card {
                let cards_ref = cards.as_deref().unwrap_or_default();
                match pick(cards_ref, &raw) {
                    Ok(card) => {
                        check_flashcard_allowed(card)?;
                        logs.retain(|l| l.card_id == card.id);
                    }
                    Err(_) => {
                        let prefix = nonempty(&raw, "card prefix")?.to_ascii_lowercase();
                        logs.retain(|l| l.card_id.to_ascii_lowercase().starts_with(&prefix));
                    }
                }
            }
            if restricted {
                let allowed_ids: HashSet<&str> = cards
                    .as_deref()
                    .unwrap_or_default()
                    .iter()
                    .filter(|c| flashcard_allowed(c))
                    .map(|c| c.id.as_str())
                    .collect();
                logs.retain(|l| allowed_ids.contains(l.card_id.as_str()));
            }
            logs.truncate(limit.clamp(1, 1000) as usize);
            let human = logs
                .iter()
                .map(|l| {
                    format!(
                        "{}\t{}\t{:?}\t{:.1}d",
                        l.id, l.card_id, l.rating, l.scheduled_days
                    )
                })
                .collect::<Vec<_>>()
                .join("\n");
            write_output(
                out,
                json!(logs),
                logs.iter().map(|l| l.id.clone()).collect(),
                human,
            )
        }
        Action::Next {
            scope,
            deck,
            all,
            strict,
            algorithm,
        } => {
            let study_id = study(db, scope)?;
            let sch = scheduler(db)?;
            let algo = algorithm
                .as_deref()
                .map(|a| {
                    if a.eq_ignore_ascii_case("fsrs-v5") {
                        Ok(ReviewAlgorithm::Fsrs)
                    } else {
                        ReviewAlgorithm::from_str_opt(a)
                            .with_context(|| format!("Unknown scheduler {a}"))
                    }
                })
                .transpose()?
                .unwrap_or(sch.algorithm);
            let in_deck = |c: &Flashcard| {
                flashcard_allowed(c)
                    && deck
                        .as_deref()
                        .filter(|d| !d.is_empty())
                        .is_none_or(|d| c.deck_name == d)
            };
            let due: Vec<_> = db
                .list_flashcards(study_id.as_deref(), Some(now))?
                .into_iter()
                .filter(in_deck)
                .collect();
            let candidate = if let Some(first) = due.first() {
                Some(first.clone())
            } else if all {
                db.list_flashcards(study_id.as_deref(), None)?
                    .into_iter()
                    .filter(in_deck)
                    .min_by(|a, b| {
                        a.due_at
                            .total_cmp(&b.due_at)
                            .then(a.created_at.total_cmp(&b.created_at))
                            .then(a.id.cmp(&b.id))
                    })
            } else {
                None
            };
            let Some(c) = candidate else {
                ensure!(!strict, "No flashcards currently due for review");
                let title = study_id
                    .as_deref()
                    .map(|s| db.get_study_set(s))
                    .transpose()?
                    .flatten()
                    .map(|s| s.title);
                return write_output(
                    out,
                    json!({"hasDueCard":false,"remainingDueCount":0,"algorithm":algo,"studySetID":study_id,"studySetTitle":title,"deckName":deck,"tags":[],"card":null}),
                    vec![],
                    "No cards due".into(),
                );
            };
            let mut payload = serde_json::to_value(&c)?;
            payload["hasDueCard"] = json!(!due.is_empty());
            payload["remainingDueCount"] = json!(due.len());
            payload["algorithm"] = json!(algo);
            payload["studySetTitle"] = json!(db.get_study_set(&c.study_set_id)?.map(|s| s.title));
            payload["documentTitle"] = json!(c
                .document_id
                .as_deref()
                .map(|id| db.get_document(id))
                .transpose()?
                .flatten()
                .map(|d| d.title));
            payload["maskedClozePreview"] =
                json!((!c.cloze_markup.is_empty()).then(|| masked_cloze_text(&c.cloze_markup)));
            payload["retrievability"] = json!(retrievability(&sch, &c, now));
            payload["card"] = json!(c);
            payload["intervals"] = json!({});
            for (p, (key, label)) in sch.preview_all_ratings(&c, Some(algo), now).iter().zip([
                ("again", "重来"),
                ("hard", "困难"),
                ("good", "良好"),
                ("easy", "简单"),
            ]) {
                payload["intervals"][key] = json!({"rating":p.rating,"label":label,"scheduledDays":p.scheduled_days,
                    "intervalSeconds":p.interval_seconds,"formattedInterval":p.formatted_interval,"compactInterval":p.compact_english_interval});
            }
            write_output(
                out,
                payload,
                vec![c.id.clone()],
                format!(
                    "{} · {} due\n{}\n{}",
                    c.front_title,
                    due.len(),
                    c.front_prompt,
                    c.back_content
                ),
            )
        }
        Action::Decks {
            scope,
            include_empty,
        } => decks(db, out, study(db, scope)?.as_deref(), include_empty, now),
        Action::Heatmap { scope, deck, days } => heatmap(
            db,
            out,
            study(db, scope)?.as_deref(),
            deck.as_deref(),
            days.clamp(7, 366),
            now,
        ),
        Action::Refresh {
            scope,
            deck,
            all,
            mut ids,
            card,
            cards,
        } => {
            let scope = study(db, scope)?;
            let deck = deck
                .map(|s| nonempty(&s, "deck").map(str::to_owned))
                .transpose()?;
            ids.extend(card);
            ids.extend(cards);
            let explicit = scope.is_some() || deck.is_some() || !ids.is_empty();
            ensure!(
                all != explicit,
                "Use --all alone, or select a study set, deck or cards"
            );
            if ai_guard::is_page_restricted() {
                let existing = db.list_flashcards(scope.as_deref(), None)?;
                let id_filter: HashSet<&str> = ids.iter().map(String::as_str).collect();
                for c in existing.iter().filter(|c| {
                    deck.as_deref().is_none_or(|d| c.deck_name == d)
                        && (id_filter.is_empty() || id_filter.contains(c.id.as_str()))
                }) {
                    check_flashcard_allowed(c)?;
                }
            }
            let result =
                db.refresh_existing_review_cards(scope.as_deref(), deck.as_deref(), &ids)?;
            let quiet = result["updatedCardIDs"]
                .as_array()
                .into_iter()
                .flatten()
                .filter_map(|v| v.as_str().map(str::to_owned))
                .collect();
            let human = format!(
                "{} updated, {} unchanged, {} skipped",
                result["updatedCount"], result["unchangedCount"], result["skippedCount"]
            );
            write_output(out, result, quiet, human)
        }
        Action::Create {
            scope,
            deck,
            mode,
            front_title,
            front_prompt,
            back_content,
            cloze_markup,
            color,
        } => {
            let study_set_id = study(db, scope)?;
            let question_mode = parse_question_mode(&mode)?;
            let card = db.create_manual_review_card(&ManualReviewCardInput {
                study_set_id,
                deck_name: deck,
                question_mode,
                front_title,
                front_prompt,
                back_content,
                cloze_markup,
                color_index: color,
                tags: Vec::new(),
            })?;
            optional_reload(db, offline);
            write_output(
                out,
                json!(card),
                vec![card.id.clone()],
                format!("Created card {} ({})", card.front_title, card.id),
            )
        }
        Action::Edit {
            scope,
            id,
            card,
            front_title,
            front_prompt,
            back_content,
            cloze_markup,
            deck,
            mode,
            color,
            tags,
        } => {
            let sid = study(db, scope)?;
            let cards = db.list_flashcards(sid.as_deref(), None)?;
            let current = pick(&cards, id.or(card).as_deref().context("Missing card ID")?)?;
            check_flashcard_allowed(current)?;
            let current_val = serde_json::to_value(current)?;
            let mut expected = serde_json::Map::new();
            let mut changes = serde_json::Map::new();
            let mut record_change = |key: &str, val: Value| {
                if let Some(prev) = current_val.get(key) {
                    expected.insert(key.to_owned(), prev.clone());
                }
                changes.insert(key.to_owned(), val);
            };
            if let Some(v) = front_title {
                record_change("frontTitle", json!(v));
            }
            if let Some(v) = front_prompt {
                record_change("frontPrompt", json!(v));
            }
            if let Some(v) = back_content {
                record_change("backContent", json!(v));
            }
            if let Some(v) = cloze_markup {
                record_change("clozeMarkup", json!(v));
            }
            if let Some(v) = deck {
                record_change("deckName", json!(v));
            }
            if let Some(v) = mode {
                record_change("questionMode", json!(parse_question_mode(&v)?));
            }
            if let Some(v) = color {
                record_change("colorIndex", json!(v));
            }
            if let Some(v) = tags {
                record_change("tags", json!(v));
            }
            ensure!(!changes.is_empty(), "Supply at least one field to edit");
            for q_key in ["frontTitle", "frontPrompt", "questionMode", "clozeMarkup"] {
                if changes.contains_key(q_key) {
                    for req in ["frontTitle", "frontPrompt", "questionMode", "clozeMarkup"] {
                        if let Some(prev) = current_val.get(req) {
                            expected.entry(req.to_owned()).or_insert_with(|| prev.clone());
                        }
                    }
                    break;
                }
            }
            let updated = db.patch_flashcard_text(&current.id, &expected, &changes)?;
            optional_reload(db, offline);
            write_output(
                out,
                json!(updated),
                vec![updated.id.clone()],
                format!("Updated card {}", updated.id),
            )
        }
        Action::Star {
            scope,
            mut ids,
            card,
            cards,
            unstar,
        } => {
            let sid = study(db, scope)?;
            ids.extend(card);
            ids.extend(cards);
            ensure!(!ids.is_empty(), "Supply at least one card ID");
            let available = db.list_flashcards(sid.as_deref(), None)?;
            let starred = !unstar;
            let mut to_update = Vec::new();
            let mut all_ids = Vec::new();
            for token in &ids {
                let c = pick(&available, token)?;
                check_flashcard_allowed(c)?;
                if !all_ids.contains(&c.id) {
                    all_ids.push(c.id.clone());
                    if c.is_starred != starred {
                        to_update.push(c.id.clone());
                    }
                }
            }
            if !to_update.is_empty() {
                db.apply_review_batch(&ReviewBatch::Star {
                    ids: to_update.clone(),
                    starred,
                })?;
                optional_reload(db, offline);
            }
            write_output(
                out,
                json!({"cardIDs": all_ids, "updatedCount": to_update.len(), "isStarred": starred}),
                all_ids,
                format!("Updated star={} for {} cards", starred, to_update.len()),
            )
        }
        Action::Reschedule {
            scope,
            id,
            card,
            deck,
            due_today,
            due_date,
            in_days,
        } => {
            let sid = study(db, scope)?;
            let selector = id.or(card);
            if let Some(deck_name) = deck.as_deref().filter(|_| selector.is_none()) {
                ensure!(due_today, "Deck rescheduling requires --due-today");
                let study_id = sid
                    .or_else(|| selected_study(db, None).ok().map(|s| s.id))
                    .context("Select a study set with --studyset")?;
                if ai_guard::is_page_restricted() {
                    for c in db
                        .list_flashcards(Some(&study_id), None)?
                        .iter()
                        .filter(|c| c.deck_name == deck_name)
                    {
                        check_flashcard_allowed(c)?;
                    }
                }
                let count = db.schedule_review_deck_due_today(&study_id, deck_name)?;
                optional_reload(db, offline);
                return write_output(
                    out,
                    json!({"studySetID": study_id, "deckName": deck_name, "rescheduledCount": count}),
                    vec![count.to_string()],
                    format!("Scheduled {count} cards in {deck_name} due today"),
                );
            }
            let cards = db.list_flashcards(sid.as_deref(), None)?;
            let c = pick(&cards, selector.as_deref().context("Missing card ID or --deck")?)?;
            check_flashcard_allowed(c)?;
            let target_ms = if due_today {
                now as i64
            } else if let Some(ms) = due_date {
                ms
            } else if let Some(days) = in_days {
                ensure!(days.is_finite() && days >= 0.0, "--in-days must be non-negative");
                (now + days * 86_400_000.0) as i64
            } else {
                anyhow::bail!("Supply --due-today, --due-date <epoch_ms>, or --in-days <days>");
            };
            let updated = db.set_flashcard_due_date(&c.id, target_ms)?;
            optional_reload(db, offline);
            write_output(
                out,
                json!(updated),
                vec![updated.id.clone()],
                format!("Rescheduled card {}", updated.id),
            )
        }
        Action::DeckRename {
            scope,
            old_name,
            new_name,
        } => {
            let study = selected_study(db, scope.studyset.as_deref())?;
            if ai_guard::is_page_restricted() {
                for c in db
                    .list_flashcards(Some(&study.id), None)?
                    .iter()
                    .filter(|c| c.deck_name == old_name)
                {
                    check_flashcard_allowed(c)?;
                }
            }
            let updated = db.rename_review_deck(&study.id, &old_name, &new_name)?;
            optional_reload(db, offline);
            write_output(
                out,
                json!({"studySetID": study.id, "oldName": old_name, "newName": new_name, "updatedCount": updated}),
                vec![new_name.clone()],
                format!("Renamed deck '{old_name}' to '{new_name}' ({updated} cards)"),
            )
        }
        Action::DeckDelete { scope, deck } => {
            let study = selected_study(db, scope.studyset.as_deref())?;
            let cards: Vec<Flashcard> = db
                .list_flashcards(Some(&study.id), None)?
                .into_iter()
                .filter(|c| c.deck_name == deck)
                .collect();
            for c in &cards {
                check_flashcard_allowed(c)?;
            }
            let expected_ids: Vec<String> = cards.iter().map(|c| c.id.clone()).collect();
            let deleted = db.delete_review_deck(&study.id, &deck, &expected_ids)?;
            optional_reload(db, offline);
            write_output(
                out,
                json!({"studySetID": study.id, "deckName": deck, "deletedCount": deleted}),
                vec![deleted.to_string()],
                format!("Deleted deck '{deck}' ({deleted} cards)"),
            )
        }
        Action::NodeAdd {
            scope,
            nodes,
            include_descendants,
            deck,
            mode,
            split_cloze,
            only_marked,
        } => {
            let study = selected_study(db, scope.studyset.as_deref())?;
            if ai_guard::is_page_restricted() {
                if let Some((_, wb)) = db.get_study_workbook(&study.id)? {
                    let caps = db.with_conn(|c| excerpt_merge::all_captures(c, &study.id))?;
                    for (_, topic) in wb.topics() {
                        ai_guard::check_topic_allowed(topic, Some(&caps))?;
                    }
                }
            }
            let result = db.add_mindmap_nodes_to_review(&MindMapReviewAddRequest {
                study_set_id: study.id.clone(),
                node_ids: nodes,
                include_descendants,
                deck_name: deck,
                preferred_mode: mode,
                split_cloze,
                only_marked,
            })?;
            optional_reload(db, offline);
            let ids = result.cards.iter().map(|c| c.id.clone()).collect();
            write_output(
                out,
                json!(result),
                ids,
                format!(
                    "Added nodes to deck '{}': {} created, {} updated, {} skipped",
                    result.deck_name, result.created_count, result.updated_count, result.skipped_count
                ),
            )
        }
        Action::NodeRemove {
            scope,
            nodes,
            include_descendants,
            deck,
        } => {
            let study = selected_study(db, scope.studyset.as_deref())?;
            if ai_guard::is_page_restricted() {
                for c in db.list_flashcards(Some(&study.id), None)? {
                    check_flashcard_allowed(&c)?;
                }
            }
            let result = db.remove_mindmap_nodes_from_review(&MindMapReviewRemoveRequest {
                study_set_id: study.id.clone(),
                node_ids: nodes,
                include_descendants,
                deck_name: deck,
            })?;
            optional_reload(db, offline);
            let ids = result.removed_card_ids.clone();
            write_output(
                out,
                json!(result),
                ids,
                format!("Removed {} cards from review", result.removed_count),
            )
        }
        Action::Membership { scope } => {
            let study = selected_study(db, scope.studyset.as_deref())?;
            let mut membership = db.get_study_review_membership(&study.id, Some(now))?;
            if ai_guard::is_page_restricted() {
                let allowed_cards: HashSet<String> = db
                    .list_flashcards(Some(&study.id), None)?
                    .into_iter()
                    .filter(flashcard_allowed)
                    .map(|c| c.id)
                    .collect();
                for node in &mut membership.nodes {
                    node.card_ids.retain(|cid| allowed_cards.contains(cid));
                    node.card_count = node.card_ids.len();
                    node.due_count = node.due_count.min(node.card_count);
                }
                membership.nodes.retain(|n| n.card_count > 0);
            }
            let ids = membership.nodes.iter().map(|n| n.node_id.clone()).collect();
            write_output(
                out,
                json!(membership),
                ids,
                format!(
                    "{} decks, {} nodes in review",
                    membership.decks.len(),
                    membership.nodes.len()
                ),
            )
        }
    }
}

fn retrievability(s: &FSRSv5Scheduler, c: &Flashcard, now: f64) -> f64 {
    if c.state == FlashcardState::New {
        1.0
    } else {
        s.retrievability_of(c, now)
    }
}

fn decks(
    db: &AexusDatabase,
    out: &Output,
    scope: Option<&str>,
    include_empty: bool,
    now: f64,
) -> Result<()> {
    let titles: HashMap<_, _> = db
        .list_study_sets(false)?
        .into_iter()
        .map(|s| (s.id, s.title))
        .collect();
    let mut cards = db.list_flashcards(scope, None)?;
    cards.retain(flashcard_allowed);
    let mut histories = HashMap::<String, (usize, usize)>::new();
    for l in db.list_review_logs(scope)? {
        let e = histories.entry(l.card_id).or_default();
        e.0 += 1;
        e.1 += (l.rating != ReviewRating::Again) as usize;
    }
    let mut groups = BTreeMap::<(String, String), Vec<&Flashcard>>::new();
    for c in &cards {
        groups
            .entry((c.study_set_id.clone(), c.deck_name.clone()))
            .or_default()
            .push(c);
    }
    if include_empty {
        let existing: HashSet<_> = groups.keys().map(|k| k.0.clone()).collect();
        for (id, title) in &titles {
            if !existing.contains(id) && scope.is_none_or(|s| id == s) {
                groups.entry((id.clone(), title.clone())).or_default();
            }
        }
    }
    let sch = scheduler(db)?;
    let mut rows = Vec::new();
    for ((sid, deck), cards) in groups {
        let total = cards.len();
        let mut counts = [0usize; 4];
        let mut due = 0;
        let mut stab = 0.;
        let mut n = 0;
        let mut ret = 0.;
        let (mut log_count, mut passes) = (0, 0);
        for c in cards {
            counts[c.state.raw_value() as usize] += 1;
            if c.due_at <= now || c.state == FlashcardState::New {
                due += 1;
            }
            if c.stability > 0. {
                stab += c.stability;
                n += 1;
            }
            ret += retrievability(&sch, c, now);
            if let Some(&(t, p)) = histories.get(&c.id) {
                log_count += t;
                passes += p;
            }
        }
        let data = json!({"studySetID":sid,"studySetTitle":titles.get(&sid).unwrap_or(&sid),"deckName":deck,
            "totalCards":total,"dueNow":due,"newCount":counts[0],"learningCount":counts[1],"reviewCount":counts[2],"relearningCount":counts[3],
            "averageStability":if n>0{stab/n as f64}else{0.0},"averageRetrievability":if total>0{ret/total as f64}else{1.0},
            "retentionRate":if log_count>0{passes as f64/log_count as f64}else{1.0}});
        rows.push((
            std::cmp::Reverse(due),
            std::cmp::Reverse(total),
            deck,
            sid,
            data,
        ));
    }
    rows.sort_by(|a, b| (&a.0, &a.1, &a.2, &a.3).cmp(&(&b.0, &b.1, &b.2, &b.3)));
    let human = rows
        .iter()
        .map(|r| {
            format!(
                "{}\t{}\t{} due / {} cards",
                r.2,
                r.4["studySetTitle"].as_str().unwrap_or(""),
                r.0 .0,
                r.1 .0
            )
        })
        .collect::<Vec<_>>()
        .join("\n");
    write_output(
        out,
        json!(rows.iter().map(|r| &r.4).collect::<Vec<_>>()),
        rows.into_iter().map(|r| r.2).collect(),
        human,
    )
}

fn heatmap(
    db: &AexusDatabase,
    out: &Output,
    scope: Option<&str>,
    deck: Option<&str>,
    days: i64,
    now: f64,
) -> Result<()> {
    let (_, logs) = analytics_snapshot(db, scope, deck)?;
    let stats = compute_review_stats(&[], &logs, now);
    let longest = stats.longest_streak_days;
    let history: HashMap<_, _> = stats.heatmap.iter()
        .filter(|d| !d.is_future)
        .map(|d| (d.date.as_str(), d))
        .collect();
    let today = Local
        .timestamp_millis_opt(now as i64)
        .single()
        .context("Invalid system clock")?
        .date_naive();
    let mut daily = Vec::new();
    let mut active = 0;
    let mut total = 0;
    for offset in (0..days).rev() {
        let day = today - Duration::days(offset);
        let date = day.to_string();
        let entry = history.get(date.as_str());
        let counts = entry.map_or([0; 4], |d| d.ratings);
        let count: usize = counts.iter().sum();
        active += (count > 0) as usize;
        total += count;
        daily.push(json!({"date":date,"count":count,"againCount":counts[0],"hardCount":counts[1],"goodCount":counts[2],"easyCount":counts[3],"intensityLevel":entry.map_or(0, |d| d.level)}));
    }
    let result = json!({"days":days,"activeDays":active,"totalReviews":total,"currentStreakDays":stats.streak_days,"longestStreakDays":longest,"daily":daily});
    write_output(out,result,vec![total.to_string()],format!("{total} reviews over {active} active days ({days} days). Current streak {}, longest {longest}.",stats.streak_days))
}

#[derive(clap::Args)]
pub(super) struct GenerateArgs {
    #[arg(long, short='s', aliases=["studyset-id","study-set"], required_unless_present="positional_study", conflicts_with="positional_study")]
    studyset: Option<String>,
    #[arg(value_name = "STUDY")]
    positional_study: Option<String>,
    #[arg(long, alias = "root")]
    branch: Option<String>,
    #[arg(long)]
    deck: Option<String>,
    #[arg(long)]
    mode: Option<String>,
    #[arg(long)]
    from_cloze: bool,
    #[arg(long)]
    split_cloze: bool,
    #[arg(long, short = 'c', allow_hyphen_values = true)]
    color: Option<i32>,
    #[arg(long, alias = "tags", value_delimiter = ',')]
    tag: Vec<String>,
}

fn generate_selected(
    db: &AexusDatabase,
    out: &Output,
    args: GenerateArgs,
    legacy_sync: bool,
) -> Result<()> {
    let study = study_set(
        db,
        args.studyset
            .as_deref()
            .or(args.positional_study.as_deref())
            .context("Missing study set")?,
        false,
    )?;
    if ai_guard::is_page_restricted() {
        for ex in db.list_excerpts(Some(&study.id), None)? {
            ai_guard::check_page(&ex.document_id, ex.page_index)?;
        }
        if let Some((_, wb)) = db.get_study_workbook(&study.id)? {
            let caps = db.with_conn(|c| excerpt_merge::all_captures(c, &study.id))?;
            for (_, topic) in wb.topics() {
                ai_guard::check_topic_allowed(topic, Some(&caps))?;
            }
        }
    }
    let options = ReviewDeckGenerationOptions {
        deck_name: args.deck,
        branch_node_id: args.branch,
        preferred_mode: args.mode,
        only_marked: args.from_cloze,
        split_cloze: args.split_cloze,
        color: args.color,
        tags: args.tag,
    };
    let mut cards = db.generate_review_deck(&study.id, &options)?;
    cards.retain(flashcard_allowed);
    let count = cards.len();
    let description = match cards
        .first()
        .map(|card| card.deck_name.as_str())
        .or_else(|| {
            options
                .deck_name
                .as_deref()
                .map(str::trim)
                .filter(|name| !name.is_empty())
        }) {
        Some(deck) => format!("{count} cards in deck {deck}"),
        None => format!("{count} cards in study {}", study.title),
    };
    if legacy_sync {
        return out.emit(&json!({"ok":true,"synced":count}), || {
            format!("Synced {description}")
        });
    }
    let ids = cards.iter().map(|card| card.id.clone()).collect();
    write_output(out, json!(cards), ids, description)
}
