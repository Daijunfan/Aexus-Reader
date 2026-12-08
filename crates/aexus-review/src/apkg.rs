use crate::fsrs::{Flashcard, FlashcardQuestionMode};
use anyhow::{Context, Result};
use chrono::Utc;
use rusqlite::{params, Connection};
use serde::{Deserialize, Serialize};
use std::fs::File;
use std::io::Write;
use std::path::Path;
use zip::write::SimpleFileOptions;
use zip::ZipWriter;

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ApkgExportOptions {
    pub deck_name: String,
    pub include_tags: bool,
    pub include_source_ref: bool,
}

impl Default for ApkgExportOptions {
    fn default() -> Self {
        Self {
            deck_name: "Aexus Reader".to_string(),
            include_tags: true,
            include_source_ref: true,
        }
    }
}

/// Exports flashcards to a standards-compliant Anki `.apkg` package (ZIP containing `collection.anki2` + `media`).
pub fn export_apkg(
    cards: &[Flashcard],
    out_path: &Path,
    options: &ApkgExportOptions,
) -> Result<usize> {
    let tmp = tempfile::NamedTempFile::new().context("create temp anki2 sqlite")?;
    let conn = Connection::open(tmp.path()).context("open anki2 sqlite")?;
    let now_sec = Utc::now().timestamp();
    let deck_id: i64 = 1_700_000_000_001;
    let basic_model_id: i64 = 1_700_000_000_101;
    let cloze_model_id: i64 = 1_700_000_000_102;

    conn.execute_batch(
        "
        CREATE TABLE col (
            id integer primary key, crt integer not null, mod integer not null,
            scm integer not null, ver integer not null, dty integer not null,
            usn integer not null, ls integer not null, conf text not null,
            models text not null, decks text not null, dconf text not null, tags text not null
        );
        CREATE TABLE notes (
            id integer primary key, guid text not null, mid integer not null,
            mod integer not null, usn integer not null, tags text not null,
            flds text not null, sfld text not null, csum integer not null,
            flags integer not null, data text not null
        );
        CREATE TABLE cards (
            id integer primary key, nid integer not null, did integer not null,
            ord integer not null, mod integer not null, usn integer not null,
            type integer not null, queue integer not null, due integer not null,
            ivl integer not null, factor integer not null, reps integer not null,
            lapses integer not null, left integer not null, odue integer not null,
            odid integer not null, flags integer not null, data text not null
        );
        CREATE TABLE revlog (
            id integer primary key, cid integer not null, usn integer not null,
            ease integer not null, ivl integer not null, lastIvl integer not null,
            factor integer not null, time integer not null, type integer not null
        );
        CREATE TABLE graves (usn integer not null, oid integer not null, type integer not null);
        ",
    )?;

    let decks = serde_json::json!({
        "1": {"id": 1, "mod": now_sec, "name": "Default", "usn": 0, "lrnToday": [0, 0], "revToday": [0, 0], "newToday": [0, 0], "timeToday": [0, 0], "collapsed": false, "desc": "", "dyn": 0, "conf": 1},
        deck_id.to_string(): {"id": deck_id, "mod": now_sec, "name": options.deck_name, "usn": 0, "lrnToday": [0, 0], "revToday": [0, 0], "newToday": [0, 0], "timeToday": [0, 0], "collapsed": false, "desc": "Exported by Aexus Reader v4", "dyn": 0, "conf": 1}
    });
    let models = serde_json::json!({
        basic_model_id.to_string(): {
            "id": basic_model_id, "name": "Aexus Basic", "type": 0, "mod": now_sec, "usn": 0,
            "sortf": 0, "did": deck_id,
            "tmpls": [{"name": "Card 1", "ord": 0, "qfmt": "{{Front}}", "afmt": "{{FrontSide}}<hr id=answer>{{Back}}"}],
            "flds": [{"name": "Front", "ord": 0}, {"name": "Back", "ord": 1}],
            "css": ".card { font-family: -apple-system, 'Segoe UI', sans-serif; font-size: 16px; line-height: 1.6; }"
        },
        cloze_model_id.to_string(): {
            "id": cloze_model_id, "name": "Aexus Cloze", "type": 1, "mod": now_sec, "usn": 0,
            "sortf": 0, "did": deck_id,
            "tmpls": [{"name": "Cloze", "ord": 0, "qfmt": "{{cloze:Text}}", "afmt": "{{cloze:Text}}<br>{{Extra}}"}],
            "flds": [{"name": "Text", "ord": 0}, {"name": "Extra", "ord": 1}],
            "css": ".card { font-family: -apple-system, 'Segoe UI', sans-serif; font-size: 16px; line-height: 1.6; } .cloze { font-weight: bold; color: #2b7de9; }"
        }
    });
    let conf = serde_json::json!({"activeDecks": [deck_id], "curDeck": deck_id, "curModel": basic_model_id});
    let dconf = serde_json::json!({"1": {"id": 1, "name": "Default", "replayq": true, "lapse": {"delays": [10]}, "rev": {"perDay": 200}, "new": {"perDay": 20}}});

    conn.execute(
        "INSERT INTO col VALUES (1, ?, ?, ?, 11, 0, 0, 0, ?, ?, ?, ?, '{}')",
        params![
            now_sec,
            now_sec,
            now_sec * 1000,
            conf.to_string(),
            models.to_string(),
            decks.to_string(),
            dconf.to_string(),
        ],
    )?;

    for (idx, card) in cards.iter().enumerate() {
        let nid = now_sec * 1000 + (idx as i64) * 2 + 1;
        let cid = nid + 1;
        let is_cloze = card.question_mode == FlashcardQuestionMode::Cloze
            || !card.cloze_markup.trim().is_empty();
        let mid = if is_cloze {
            cloze_model_id
        } else {
            basic_model_id
        };
        let front = if is_cloze && !card.cloze_markup.trim().is_empty() {
            convert_latex_for_anki(&card.cloze_markup)
        } else if !card.front_prompt.trim().is_empty() {
            format!(
                "<b>{}</b><br>{}",
                card.front_title,
                convert_latex_for_anki(&card.front_prompt)
            )
        } else {
            card.front_title.clone()
        };
        let mut back = convert_latex_for_anki(&card.back_content);
        if options.include_source_ref {
            if let Some(p) = card.page_index {
                back.push_str(&format!("<br><small>Aexus Reader · P.{}</small>", p + 1));
            }
        }
        let flds = format!("{front}\x1f{back}");
        let tags = if options.include_tags && !card.tags.is_empty() {
            format!(" {} ", card.tags.join(" "))
        } else {
            String::new()
        };
        conn.execute(
            "INSERT INTO notes VALUES (?, ?, ?, ?, 0, ?, ?, ?, 0, 0, '')",
            params![nid, card.id, mid, now_sec, tags, flds, card.front_title],
        )?;
        conn.execute(
            "INSERT INTO cards VALUES (?, ?, ?, 0, ?, 0, ?, ?, ?, ?, ?, ?, ?, 0, 0, 0, 0, '')",
            params![
                cid,
                nid,
                deck_id,
                now_sec,
                card.state.raw_value(),
                card.state.raw_value(),
                idx as i64 + 1,
                card.scheduled_days.round() as i64,
                (card.sm2_ease_factor * 1000.0).round() as i64,
                card.reps,
                card.lapses
            ],
        )?;
    }
    drop(conn);

    let sqlite_bytes = std::fs::read(tmp.path())?;
    let file = File::create(out_path).context("create apkg output file")?;
    let mut zip = ZipWriter::new(file);
    let zip_opts = SimpleFileOptions::default().compression_method(zip::CompressionMethod::Deflated);
    zip.start_file("collection.anki2", zip_opts)?;
    zip.write_all(&sqlite_bytes)?;
    zip.start_file("media", zip_opts)?;
    zip.write_all(b"{}")?;
    zip.finish()?;
    Ok(cards.len())
}

fn convert_latex_for_anki(s: &str) -> String {
    // Convert $$...$$ to \[...\] and $...$ to \(...\) for Anki MathJax compatibility
    let mut out = String::with_capacity(s.len());
    let chars: Vec<char> = s.chars().collect();
    let mut i = 0;
    while i < chars.len() {
        if chars[i] == '$' && i + 1 < chars.len() && chars[i + 1] == '$' {
            if let Some(end) = find_double_dollar(&chars, i + 2) {
                out.push_str("\\[");
                for &c in &chars[i + 2..end] {
                    out.push(c);
                }
                out.push_str("\\]");
                i = end + 2;
                continue;
            }
        } else if chars[i] == '$' {
            if let Some(end) = find_single_dollar(&chars, i + 1) {
                out.push_str("\\(");
                for &c in &chars[i + 1..end] {
                    out.push(c);
                }
                out.push_str("\\)");
                i = end + 1;
                continue;
            }
        }
        out.push(chars[i]);
        i += 1;
    }
    out
}

fn find_double_dollar(chars: &[char], start: usize) -> Option<usize> {
    let mut i = start;
    while i + 1 < chars.len() {
        if chars[i] == '$' && chars[i + 1] == '$' {
            return Some(i);
        }
        i += 1;
    }
    None
}

fn find_single_dollar(chars: &[char], start: usize) -> Option<usize> {
    let mut i = start;
    while i < chars.len() {
        if chars[i] == '$' && i > start {
            return Some(i);
        }
        i += 1;
    }
    None
}
