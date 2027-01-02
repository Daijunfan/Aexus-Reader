use crate::cloze::{
    escape_html, find_double_dollar_end, find_single_dollar_end, normalize_cloze_markup,
    parse_cloze_tokens,
};
use crate::fsrs::{Flashcard, FlashcardQuestionMode, FlashcardState, ReviewLog};
use anyhow::{Context, Result};
use chrono::{Local, TimeZone, Utc};
use std::collections::{BTreeMap, BTreeSet};
use rusqlite::{params, Connection};
use serde::{Deserialize, Serialize};
use std::fs::File;
use std::io::Write;
use std::path::{Path, PathBuf};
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
    export_apkg_with_history(cards, &[], out_path, options)
}

pub fn export_apkg_with_history(
    cards: &[Flashcard],
    logs: &[ReviewLog],
    out_path: &Path,
    options: &ApkgExportOptions,
) -> Result<usize> {
    export_apkg_with_sources(cards, logs, &BTreeMap::new(), out_path, options)
}

/// A source resolved against the exporting library, including the original and merged excerpts.
#[derive(Default)]
pub struct ApkgCardSource {
    pub images: Vec<PathBuf>,
    pub comments: Vec<String>,
    pub document_title: Option<String>,
    pub page_index: Option<i32>,
}

/// Returns the actual number of Anki cards. Multiple cloze groups can share one note.
pub fn export_apkg_with_sources(
    cards: &[Flashcard],
    logs: &[ReviewLog],
    sources: &BTreeMap<String, ApkgCardSource>,
    out_path: &Path,
    options: &ApkgExportOptions,
) -> Result<usize> {
    Ok(export_apkg_with_report(cards,logs,sources,out_path,options,true)?.card_count)
}

#[derive(Debug, Serialize)]
#[serde(rename_all="camelCase")]
pub struct ApkgReport {
    pub output_path: PathBuf,
    pub deck_name: String,
    pub note_count: usize,
    pub card_count: usize,
    pub basic_card_count: usize,
    pub cloze_card_count: usize,
    pub media_file_count: usize,
    pub revlog_count: usize,
    pub byte_size: u64,
}

/// Legacy collection.anki2 plus the numeric media mapping. Counts describe rows written.
pub fn export_apkg_with_report(
    cards:&[Flashcard], logs:&[ReviewLog], sources:&BTreeMap<String,ApkgCardSource>, out_path:&Path,
    options:&ApkgExportOptions, preserve_progress:bool,
) -> Result<ApkgReport> {
    let tmp = tempfile::NamedTempFile::new().context("create temp anki2 sqlite")?;
    let mut conn = Connection::open(tmp.path()).context("open anki2 sqlite")?;
    let now_sec = Utc::now().timestamp();
    let now_ms = Utc::now().timestamp_millis();
    let day = Local::now().date_naive();
    let midnight = day.and_hms_opt(0, 0, 0).and_then(|t| Local.from_local_datetime(&t).earliest())
        .map(|time| time.timestamp()).unwrap_or(now_sec - now_sec.rem_euclid(86_400));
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
        deck_id.to_string(): {"id": deck_id, "mod": now_sec, "name": options.deck_name, "usn": 0, "lrnToday": [0, 0], "revToday": [0, 0], "newToday": [0, 0], "timeToday": [0, 0], "collapsed": false, "desc": "Exported by Aexus Reader", "dyn": 0, "conf": 1}
    });
    let mut models = serde_json::json!({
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
    for model in models.as_object_mut().unwrap().values_mut() {
        model["tags"] = serde_json::json!([]);
        model["vers"] = serde_json::json!([]);
        model["latexPre"] = serde_json::json!("\\documentclass[12pt]{article}\\usepackage{amssymb,amsmath}\\begin{document}");
        model["latexPost"] = serde_json::json!("\\end{document}");
        model["req"] = serde_json::json!([[0, "any", [0]]]);
        for field in model["flds"].as_array_mut().unwrap() {
            field["font"] = serde_json::json!("Arial");
            field["size"] = serde_json::json!(20);
            field["rtl"] = serde_json::json!(false);
            field["sticky"] = serde_json::json!(false);
            field["media"] = serde_json::json!([]);
        }
        let template = &mut model["tmpls"][0];
        template["did"] = serde_json::Value::Null;
        template["bqfmt"] = serde_json::json!("");
        template["bafmt"] = serde_json::json!("");
    }
    let conf = serde_json::json!({"activeDecks": [deck_id], "curDeck": deck_id, "curModel": basic_model_id});
    let dconf = serde_json::json!({"1":{"id":1,"name":"Default","mod":now_sec,"usn":-1,
        "maxTaken":60,"autoplay":true,"timer":0,"replayq":true,"dyn":false,
        "new":{"delays":[1,10],"ints":[1,4],"initialFactor":2500,"order":1,"perDay":20,"bury":true},
        "rev":{"perDay":200,"ease4":1.3,"ivlFct":1.0,"maxIvl":36500,"hardFactor":1.2,"bury":true},
        "lapse":{"delays":[10],"mult":0,"minInt":1,"leechFails":8,"leechAction":0}}});

    conn.execute(
        "INSERT INTO col VALUES (1, ?, ?, ?, 11, 0, 0, 0, ?, ?, ?, ?, '{}')",
        params![
            midnight,
            now_ms,
            now_ms,
            conf.to_string(),
            models.to_string(),
            decks.to_string(),
            dconf.to_string(),
        ],
    )?;

    let tx = conn.transaction()?;
    let mut media = BTreeMap::<PathBuf, (usize, String)>::new();
    let mut primary_cards = BTreeMap::new();
    let mut next_card = now_ms;
    let mut cloze_card_count=0;
    for (idx, card) in cards.iter().enumerate() {
        let nid = now_ms + idx as i64 + 1;
        let source = [&card.cloze_markup, &card.front_prompt, &card.back_content]
            .into_iter().enumerate()
            .find(|(i, value)| (*i < 2 || card.question_mode == FlashcardQuestionMode::Cloze)
                && !parse_cloze_tokens(value).is_empty())
            .map(|(_, value)| normalize_cloze_markup(value));
        let source_tokens = source.as_deref().map(parse_cloze_tokens).unwrap_or_default();
        let ordinals: BTreeSet<_> = source_tokens
            .iter()
            .map(|t| (t.index - 1) as i64)
            .collect();
        let mut front = if let Some(cloze) = &source {
            match cloze_safe_heading(&card.front_title, cloze, &source_tokens) {
                Some(heading) => format!("<b>{}</b><br>{}", field_html(&heading), field_html(cloze)),
                None => field_html(cloze),
            }
        } else {
            let mut f = format!("<b>{}</b>", field_html(&card.front_title));
            if !card.front_prompt.is_empty() && card.front_title != card.front_prompt {
                f.push_str("<br>");
                f.push_str(&field_html(&card.front_prompt));
            }
            f
        };
        let linked = sources.get(&card.id);
        let mut back = if let Some(cloze) = &source {
            let extra = cloze_extra_text(&card.back_content, cloze);
            field_html(&extra)
        } else {
            field_html(&card.back_content)
        };
        if let Some(linked) = linked {
            let revealed_norm = source
                .as_deref()
                .map(|c| normalize_dedup_text(&cloze_plain_or_mask(c, false)));
            let back_norm = normalize_dedup_text(&plain_field(&back));
            for comment in &linked.comments {
                let cleaned = if source.is_some() {
                    cloze_plain_or_mask(comment, false)
                } else {
                    comment.clone()
                };
                let norm = normalize_dedup_text(&cleaned);
                if norm.is_empty()
                    || revealed_norm.as_deref() == Some(norm.as_str())
                    || (!back_norm.is_empty() && back_norm.contains(&norm))
                {
                    continue;
                }
                if !back.is_empty() { back.push_str("<br><br>"); }
                back.push_str(&field_html(&cleaned));
            }
        }
        let paths: Vec<&Path> = match linked {
            Some(source) => source.images.iter().map(PathBuf::as_path).collect(),
            None => card.image_path.as_deref().map(Path::new).into_iter().collect(),
        };
        let mut included = BTreeSet::new();
        for path in paths {
            let Ok(key) = path.canonicalize() else { continue };
            if !key.metadata().is_ok_and(|m| m.is_file() && m.len() > 0) || !included.insert(key.clone()) { continue; }
            let index = media.len();
            let (_, name) = media.entry(key).or_insert_with(|| {
                let extension = path.extension().and_then(|s| s.to_str())
                    .filter(|s| !s.is_empty() && s.len() <= 12 && s.bytes().all(|b| b.is_ascii_alphanumeric()))
                    .unwrap_or("png").to_ascii_lowercase();
                (index, format!("aexus-{index}.{extension}"))
            });
            let target = if source.is_some() { &mut front } else { &mut back };
            target.push_str(&format!("<div class=\"aexus-media\"><img src=\"{}\"></div>", escape_html(name)));
        }
        if options.include_source_ref {
            if let Some(page) = card.page_index.or_else(|| linked.and_then(|s| s.page_index)) {
                let title = linked.and_then(|s| s.document_title.as_deref()).unwrap_or(&options.deck_name);
                back.push_str(&format!("<div class=\"aexus-source\">📖 {} · p. {}</div>", escape_html(title), i64::from(page) + 1));
            }
        }
        let tags: Vec<_> = card.tags.iter().filter(|_| options.include_tags)
            .map(|t| t.trim().trim_start_matches('#').split_whitespace().collect::<Vec<_>>().join("_"))
            .filter(|t| !t.is_empty()).collect();
        let tag_field = if tags.is_empty() { String::new() } else { format!(" {} ", tags.join(" ")) };
        let mid = if source.is_some() { cloze_model_id } else { basic_model_id };
        let sort_field = plain_field(&front);
        let digest = sha1(sort_field.as_bytes());
        let checksum = u32::from_be_bytes([digest[0], digest[1], digest[2], digest[3]]);
        tx.execute("INSERT INTO notes VALUES (?, ?, ?, ?, -1, ?, ?, ?, ?, 0, '')",
            params![nid, native_guid(&card.id), mid, now_sec, tag_field, format!("{front}\x1f{back}"), sort_field, checksum])?;
        let ordinals = if ordinals.is_empty() { BTreeSet::from([0]) } else { ordinals };
        if source.is_some() { cloze_card_count+=ordinals.len(); }
        for ord in ordinals {
            next_card += 1;
            primary_cards.entry(&card.id).or_insert(next_card);
            let position=next_card-now_ms;
            let (kind, queue, due, interval, factor, reps, lapses, left) = if preserve_progress {
                anki_schedule(card,position,midnight)
            } else {
                (0,0,position,0,2500,0,0,0)
            };
            tx.execute("INSERT INTO cards VALUES (?, ?, ?, ?, ?, -1, ?, ?, ?, ?, ?, ?, ?, ?, 0, 0, 0, '')",
                params![next_card,nid,deck_id,ord,now_sec,kind,queue,due,interval,factor,reps,lapses,left])?;
        }
    }
    let mut log_ids = BTreeSet::new();
    if preserve_progress {
        for log in logs {
            if let Some(cid) = primary_cards.get(&log.card_id) {
                let mut id = log.reviewed_at as i64;
                while !log_ids.insert(id) { id += 1; }
                let ivl = anki_revlog_ivl(log.scheduled_days);
                let last_ivl = if log.state_before == FlashcardState::New || log.stability_before <= 0.0 {
                    0
                } else if matches!(log.state_before, FlashcardState::Learning | FlashcardState::Relearning)
                    && log.stability_before < 1.0
                {
                    anki_revlog_ivl(log.stability_before)
                } else {
                    log.stability_before.round().max(1.0) as i64
                };
                let factor = (crate::fsrs::FSRSv5Scheduler::map_difficulty_to_sm2_ease(log.difficulty_after) * 1000.0)
                    .round()
                    .max(1300.0) as i64;
                let revlog_type = anki_revlog_type(log.state_before);
                tx.execute("INSERT INTO revlog VALUES (?, ?, -1, ?, ?, ?, ?, ?, ?)",
                    params![id,cid,log.rating.raw_value(),ivl,last_ivl,factor,
                        log.duration_ms.clamp(100,60_000),revlog_type])?;
            }
        }
    }
    tx.commit()?;
    drop(conn);
    let dir = out_path.parent().filter(|p| !p.as_os_str().is_empty()).unwrap_or(Path::new("."));
    std::fs::create_dir_all(dir)?;
    let media_file_count=media.len();
    let mut archive = tempfile::NamedTempFile::new_in(dir)?;
    {
        let mut zip = ZipWriter::new(archive.as_file_mut());
        let opts = SimpleFileOptions::default().compression_method(zip::CompressionMethod::Deflated);
        zip.start_file("collection.anki2", opts)?;
        std::io::copy(&mut File::open(tmp.path())?, &mut zip)?;
        let mut manifest = BTreeMap::new();
        for (path, (idx, name)) in media {
            let number = idx.to_string();
            zip.start_file(&number, opts)?;
            std::io::copy(&mut File::open(path)?, &mut zip)?;
            manifest.insert(number, name);
        }
        zip.start_file("media", opts)?;
        zip.write_all(&serde_json::to_vec(&manifest)?)?;
        zip.finish()?;
    }
    archive.as_file().sync_all()?;
    let byte_size=archive.as_file().metadata()?.len();
    archive.persist(out_path).context("save Anki package")?;
    let card_count=(next_card-now_ms) as usize;
    Ok(ApkgReport{output_path:out_path.to_owned(),deck_name:options.deck_name.clone(),
        note_count:cards.len(),card_count,cloze_card_count,basic_card_count:card_count-cloze_card_count,
        revlog_count:log_ids.len(),media_file_count,byte_size})
}

fn field_html(input: &str) -> String {
    format_anki_html(&escape_html(input), true).replace('\u{1f}', " ")
}

fn normalize_dedup_text(s: &str) -> String {
    s.split_whitespace().collect::<Vec<_>>().join(" ")
}

fn cloze_extra_text(back_content: &str, cloze_source: &str) -> String {
    let plain_back = cloze_plain_or_mask(back_content, false);
    let trimmed_back = plain_back.trim();
    if trimmed_back.is_empty() {
        return String::new();
    }
    let revealed = cloze_plain_or_mask(cloze_source, false);
    let trimmed_revealed = revealed.trim();
    let norm_revealed = normalize_dedup_text(trimmed_revealed);
    if !norm_revealed.is_empty() && normalize_dedup_text(trimmed_back) == norm_revealed {
        return String::new();
    }
    let stripped = if !trimmed_revealed.is_empty() {
        trimmed_back
            .strip_prefix(trimmed_revealed)
            .map(str::trim)
            .unwrap_or(trimmed_back)
    } else {
        trimmed_back
    };
    let paragraphs: Vec<&str> = stripped
        .split("\n\n")
        .map(str::trim)
        .filter(|p| !p.is_empty() && (norm_revealed.is_empty() || normalize_dedup_text(p) != norm_revealed))
        .collect();
    paragraphs.join("\n\n")
}

fn plain_field(front: &str) -> String {
    static TAG: std::sync::OnceLock<regex::Regex> = std::sync::OnceLock::new();
    let tags = TAG.get_or_init(|| regex::Regex::new(r"<[^>]+>").unwrap());
    tags.replace_all(front, "").replace("&nbsp;", " ").replace("&lt;", "<").replace("&gt;", ">")
        .replace("&quot;", "\"").replace("&amp;", "&").trim().to_owned()
}

fn cloze_plain_or_mask(text: &str, mask: bool) -> String {
    let mut out = String::new();
    let mut cursor = 0;
    for tok in parse_cloze_tokens(text) {
        out.push_str(&text[cursor..tok.start]);
        if mask {
            out.push('[');
            out.push_str(tok.hint.as_deref().unwrap_or("…"));
            out.push(']');
        } else {
            out.push_str(&tok.answer);
        }
        cursor = tok.end;
    }
    out.push_str(&text[cursor..]);
    out
}

fn cloze_safe_heading(
    title: &str,
    cloze: &str,
    tokens: &[crate::cloze::ClozeToken],
) -> Option<String> {
    let raw = title.trim();
    if raw.is_empty() || raw == "挖空记忆卡" || raw == "重点回忆卡" {
        return None;
    }
    let masked_title = cloze_plain_or_mask(raw, true);
    let norm_title = masked_title
        .trim()
        .trim_end_matches('…')
        .trim_end_matches("...")
        .trim_end()
        .to_lowercase();
    if norm_title.is_empty() {
        return None;
    }
    let plain_cloze = cloze_plain_or_mask(cloze, false).trim().to_lowercase();
    let masked_cloze = cloze_plain_or_mask(cloze, true).trim().to_lowercase();
    let plain_title = cloze_plain_or_mask(raw, false)
        .trim()
        .trim_end_matches('…')
        .trim_end_matches("...")
        .trim_end()
        .to_lowercase();
    if (!plain_title.is_empty() && plain_cloze.starts_with(&plain_title))
        || masked_cloze.starts_with(&norm_title)
    {
        return None;
    }
    if tokens.iter().any(|t| {
        let ans = t.answer.trim().to_lowercase();
        !ans.is_empty() && norm_title.contains(&ans)
    }) {
        return None;
    }
    Some(masked_title)
}

fn anki_revlog_type(state_before: FlashcardState) -> i32 {
    match state_before {
        FlashcardState::New | FlashcardState::Learning => 0,
        FlashcardState::Review => 1,
        FlashcardState::Relearning => 2,
    }
}

fn anki_revlog_ivl(scheduled_days: f64) -> i64 {
    if !scheduled_days.is_finite() || scheduled_days <= 0.0 {
        return 0;
    }
    if scheduled_days < 1.0 {
        -((scheduled_days * 86_400.0).round().max(1.0) as i64)
    } else {
        scheduled_days.round().max(1.0) as i64
    }
}

fn anki_schedule(card: &Flashcard, position: i64, midnight: i64) -> (i32, i32, i64, i64, i64, i32, i32, i64) {
    if card.state == FlashcardState::New || card.reps <= 0 { return (0, 0, position, 0, 2500, 0, 0, 0); }
    let epoch = ((card.due_at / 1000.0) as i64).max(midnight);
    let factor = (card.sm2_ease_factor * 1000.0).round().max(1300.0) as i64;
    let interval = if card.scheduled_days > 0.0 { card.scheduled_days } else { card.stability };
    let (kind, queue, due, interval, left) = match card.state {
        FlashcardState::Review => (2, 2, (epoch - midnight) / 86_400, interval.round().max(1.0) as i64, 0),
        FlashcardState::Relearning => (3, 1, epoch, card.stability.round().max(1.0) as i64, 1001),
        _ => {
            let steps_left = if card.scheduled_days * 86_400.0 <= 120.0 { 2002 } else { 1001 };
            (1, 1, epoch, 0, steps_left)
        }
    };
    (kind, queue, due, interval, factor, card.reps, card.lapses, left)
}

fn native_guid(id: &str) -> String {
    const ALPHABET: &[u8] = b"0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz!#$%&()*+,-./:;<=>?@[]^_\x60{|}~";
    sha1(id.as_bytes())[..10].iter().map(|b| char::from(ALPHABET[usize::from(*b) % ALPHABET.len()])).collect()
}

// Anki/v3 interchange uses SHA-1 for note GUIDs and sort-field checksums.
fn sha1(bytes: &[u8]) -> [u8; 20] {
    let mut data = bytes.to_vec();
    let bit_length = (data.len() as u64).wrapping_mul(8);
    data.push(0x80);
    while data.len() % 64 != 56 { data.push(0); }
    data.extend_from_slice(&bit_length.to_be_bytes());
    let mut state = [0x67452301u32, 0xefcdab89, 0x98badcfe, 0x10325476, 0xc3d2e1f0];
    for chunk in data.chunks_exact(64) {
        let mut words = [0u32; 80];
        for (word, bytes) in words.iter_mut().zip(chunk.chunks_exact(4)) {
            *word = u32::from_be_bytes([bytes[0], bytes[1], bytes[2], bytes[3]]);
        }
        for i in 16..80 { words[i] = (words[i-3] ^ words[i-8] ^ words[i-14] ^ words[i-16]).rotate_left(1); }
        let [mut a, mut b, mut c, mut d, mut e] = state;
        for (i, word) in words.iter().enumerate() {
            let (f,k) = match i {
                0..=19 => ((b & c) | (!b & d), 0x5a827999),
                20..=39 => (b ^ c ^ d, 0x6ed9eba1),
                40..=59 => ((b & c) | (b & d) | (c & d), 0x8f1bbcdc),
                _ => (b ^ c ^ d, 0xca62c1d6),
            };
            let next = a.rotate_left(5).wrapping_add(f).wrapping_add(e).wrapping_add(k).wrapping_add(*word);
            e=d; d=c; c=b.rotate_left(30); b=a; a=next;
        }
        for (part, result) in state.iter_mut().zip([a,b,c,d,e]) { *part = part.wrapping_add(result); }
    }
    let mut digest = [0; 20];
    for (part, word) in digest.chunks_exact_mut(4).zip(state) { part.copy_from_slice(&word.to_be_bytes()); }
    digest
}

#[cfg(test)]
fn convert_latex_for_anki(s: &str) -> String {
    format_anki_html(s, false)
}

fn push_text_chunk(out: &mut String, chunk: &str, newlines_to_br: bool) {
    if !newlines_to_br {
        out.push_str(chunk);
        return;
    }
    let bytes = chunk.as_bytes();
    let mut i = 0;
    let mut start = 0;
    while i < bytes.len() {
        if bytes[i] == b'\r' && bytes.get(i + 1) == Some(&b'\n') {
            out.push_str(&chunk[start..i]);
            out.push_str("<br>");
            i += 2;
            start = i;
        } else if bytes[i] == b'\n' {
            out.push_str(&chunk[start..i]);
            out.push_str("<br>");
            i += 1;
            start = i;
        } else {
            i += 1;
        }
    }
    out.push_str(&chunk[start..]);
}

fn find_closing_ticks_bytes(text: &str, start: usize, ticks: usize) -> Option<usize> {
    let bytes = text.as_bytes();
    let len = bytes.len();
    let mut i = start;
    while i < len {
        if bytes[i] == b'`' {
            let run = i;
            while i < len && bytes[i] == b'`' {
                i += 1;
            }
            if i - run == ticks {
                return Some(i);
            }
        } else {
            i += 1;
        }
    }
    None
}

fn find_bracket_math_end(text: &str, start: usize) -> Option<usize> {
    let bytes = text.as_bytes();
    let len = bytes.len();
    let mut i = start;
    while i + 1 < len {
        if bytes[i] == b'\\' {
            if bytes[i + 1] == b']' {
                return Some(i);
            }
            i += 2;
            continue;
        }
        i += 1;
    }
    None
}

fn format_anki_html(s: &str, newlines_to_br: bool) -> String {
    // Convert $$...$$ to \[...\] and $...$ to \(...\) for Anki MathJax compatibility
    // without mangling currency ($10 to $20, $5，), escaped \$, inline code spans, or
    // newlines inside display math blocks.
    let mut out = String::with_capacity(s.len());
    let bytes = s.as_bytes();
    let len = bytes.len();
    let mut i = 0;
    while i < len {
        if bytes[i] == b'\\' && i + 1 < len && bytes[i + 1] == b'$' {
            out.push_str("\\$");
            i += 2;
            continue;
        }
        if bytes[i] == b'\\' && i + 1 < len && bytes[i + 1] == b'[' {
            if let Some(end) = find_bracket_math_end(s, i + 2) {
                out.push_str(&s[i..end + 2]);
                i = end + 2;
                continue;
            }
        }
        if bytes[i] == b'`' {
            let mut ticks = 0;
            while i + ticks < len && bytes[i + ticks] == b'`' {
                ticks += 1;
            }
            if let Some(close) = find_closing_ticks_bytes(s, i + ticks, ticks) {
                push_text_chunk(&mut out, &s[i..close], newlines_to_br);
                i = close;
                continue;
            }
            out.push_str(&s[i..i + ticks]);
            i += ticks;
            continue;
        }
        if bytes[i] == b'$' && i + 1 < len && bytes[i + 1] == b'$' {
            if let Some(end) = find_double_dollar_end(s, i + 2) {
                let inner = &s[i + 2..end];
                if !inner.trim().is_empty() {
                    out.push_str("\\[");
                    out.push_str(inner);
                    out.push_str("\\]");
                    i = end + 2;
                    continue;
                }
            }
        } else if bytes[i] == b'$' {
            if let Some(end) = find_single_dollar_end(s, i + 1) {
                out.push_str("\\(");
                out.push_str(&s[i + 1..end]);
                out.push_str("\\)");
                i = end + 1;
                continue;
            }
        }
        let ch_len = s[i..].chars().next().map_or(1, char::len_utf8);
        push_text_chunk(&mut out, &s[i..i + ch_len], newlines_to_br);
        i += ch_len;
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::fsrs::{FSRSv5Scheduler, ReviewAlgorithm, ReviewRating};

    #[test]
    fn latex_conversion_preserves_currency_and_escaped_dollars() {
        assert_eq!(convert_latex_for_anki("Price is $10 to $20 today"), "Price is $10 to $20 today");
        assert_eq!(convert_latex_for_anki("价格$5，公式$x^2$"), r"价格$5，公式\(x^2\)");
        assert_eq!(convert_latex_for_anki("花费 $5。计算 $a+b$"), r"花费 $5。计算 \(a+b\)");
        assert_eq!(convert_latex_for_anki(r"Escaped \$x\$ stays"), r"Escaped \$x\$ stays");
        assert_eq!(convert_latex_for_anki("Formula $x^2 + y^2$ ok"), r"Formula \(x^2 + y^2\) ok");
        assert_eq!(convert_latex_for_anki("Block $$\\frac{a}{b}$$ ok"), r"Block \[\frac{a}{b}\] ok");
        assert_eq!(convert_latex_for_anki("Code `$x$` stays"), "Code `$x$` stays");
        assert_eq!(
            field_html("line1\n$$a\n+\nb$$\nline2"),
            "line1<br>\\[a\n+\nb\\]<br>line2"
        );
    }

    #[test]
    fn apkg_export_dedups_cloze_extra_strips_markup_and_skips_revlog_without_progress() -> Result<()> {
        let scheduler = FSRSv5Scheduler::new(ReviewAlgorithm::Fsrs, 0.90);
        let mut card = Flashcard::new(
            "study",
            "Deck",
            "标题",
            "Bjork 提出 […]",
            "Bjork 提出 {{c1::合意困难}}\n\n参见 {{c2::原始论文}} 注解",
        );
        card.question_mode = FlashcardQuestionMode::Cloze;
        card.cloze_markup = "Bjork 提出 {{c1::合意困难}}".into();
        let now = 1_700_000_000_000.0;
        let p1 = scheduler.schedule(&card, ReviewRating::Good, None, 1200, now);

        let dir = tempfile::tempdir()?;
        let out = dir.path().join("no-progress.apkg");
        let report = export_apkg_with_report(
            std::slice::from_ref(&p1.updated_card),
            std::slice::from_ref(&p1.review_log),
            &BTreeMap::new(),
            &out,
            &ApkgExportOptions { include_source_ref: false, ..Default::default() },
            false,
        )?;
        assert_eq!(report.revlog_count, 0, "revlog skipped when preserve_progress is false");

        let mut zip = zip::ZipArchive::new(File::open(&out)?)?;
        let db_path = dir.path().join("collection.anki2");
        std::io::copy(&mut zip.by_name("collection.anki2")?, &mut File::create(&db_path)?)?;
        let conn = Connection::open(&db_path)?;
        let revlog_rows: i64 = conn.query_row("SELECT COUNT(*) FROM revlog", [], |r| r.get(0))?;
        assert_eq!(revlog_rows, 0);

        let flds: String = conn.query_row("SELECT flds FROM notes LIMIT 1", [], |r| r.get(0))?;
        let (front, extra) = flds.split_once('\x1f').expect("two fields");
        assert!(front.contains("{{c1::合意困难}}"));
        assert_eq!(extra, "参见 原始论文 注解");
        assert!(!extra.contains("{{c"));
        Ok(())
    }

    #[test]
    fn apkg_export_uses_anki_v11_revlog_left_factor_and_spoiler_safe_cloze() -> Result<()> {
        let scheduler = FSRSv5Scheduler::new(ReviewAlgorithm::Fsrs, 0.90);
        let mut card = Flashcard::new(
            "study",
            "Deck",
            "合意困难",
            "Bjork 提出 […] 和 […]",
            "Bjork 提出 合意困难 和 检索练习",
        );
        card.question_mode = FlashcardQuestionMode::Cloze;
        card.cloze_markup = "Bjork 提出 {{c1::合意困难}} 和 {{c2::检索练习}}".into();
        card.page_index = Some(4);
        let now = 1_700_000_000_000.0;
        let p1 = scheduler.schedule(&card, ReviewRating::Good, None, 1200, now);
        let p2 = scheduler.schedule(&p1.updated_card, ReviewRating::Good, None, 1200, now + 600_000.0);
        let p3 = scheduler.schedule(&p2.updated_card, ReviewRating::Again, None, 1200, now + 2.0 * 86_400_000.0);

        let dir = tempfile::tempdir()?;
        let out = dir.path().join("test.apkg");
        let count = export_apkg_with_history(
            std::slice::from_ref(&p3.updated_card),
            &[p1.review_log.clone(), p2.review_log.clone(), p3.review_log.clone()],
            &out,
            &ApkgExportOptions::default(),
        )?;
        assert_eq!(count, 2, "multi-group cloze exports 2 Anki cards");

        let mut zip = zip::ZipArchive::new(File::open(&out)?)?;
        let db_path = dir.path().join("collection.anki2");
        std::io::copy(&mut zip.by_name("collection.anki2")?, &mut File::create(&db_path)?)?;
        let conn = Connection::open(&db_path)?;

        let flds: String = conn.query_row("SELECT flds FROM notes LIMIT 1", [], |r| r.get(0))?;
        assert!(!flds.contains("<b>合意困难</b>"), "spoiler cloze heading omitted: {flds}");
        assert!(flds.contains("class=\"aexus-source\""), "aexus-source class used: {flds}");
        assert!(!flds.contains("mn-source"), "legacy mn-source removed: {flds}");

        let lefts: Vec<i64> = {
            let mut s = conn.prepare("SELECT left FROM cards")?;
            let rows = s.query_map([], |r| r.get(0))?.collect::<rusqlite::Result<_>>()?;
            rows
        };
        assert_eq!(lefts, vec![1001, 1001]);

        let mut rev_stmt = conn.prepare("SELECT ivl, factor, type FROM revlog ORDER BY id")?;
        let rows: Vec<(i64, i64, i32)> = rev_stmt
            .query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))?
            .collect::<rusqlite::Result<_>>()?;
        assert_eq!(rows.len(), 3);
        assert_eq!(rows[0].0, -600, "10-minute learning step uses negative seconds");
        assert_eq!(rows[0].2, 0, "New->Learn revlog.type == 0");
        assert!(rows[1].0 >= 1, "graduated review uses positive days");
        assert_eq!(rows[1].2, 0, "Learning->Learn revlog.type == 0");
        assert_eq!(rows[2].0, -600, "Relearning 10-minute step uses negative seconds");
        assert_eq!(rows[2].2, 1, "Review card lapsed has revlog.type == 1");
        let expected_factor = (FSRSv5Scheduler::map_difficulty_to_sm2_ease(p1.review_log.difficulty_after) * 1000.0)
            .round()
            .max(1300.0) as i64;
        assert_eq!(rows[0].1, expected_factor);
        Ok(())
    }
}
