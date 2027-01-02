mod records;
use crate::{AexusDatabase, ExcerptInsertionMode, ThemePreset};
use anyhow::{bail, ensure, Context, Result};
use rusqlite::params;
use serde::{Deserialize, Serialize};
use std::collections::HashMap;

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PreferenceDef {
    pub key: &'static str,
    pub category: &'static str,
    pub default_value: &'static str,
    pub description: &'static str,
}

pub struct PreferenceCatalog;
enum Rule {
    Bool,
    Integer(i64, i64),
    Number(f64, f64),
    Choice(&'static [&'static str]),
    UrlTemplate,
    OcrLanguages,
    Text(usize),
    JsonArray,
}
macro_rules! catalog {
    ($(($key:literal,$storage:literal,$category:literal,$default:expr,$description:literal,$rule:expr)),+ $(,)?) => {
        impl PreferenceCatalog {
            pub const ALL: &'static [PreferenceDef] = &[
                $(PreferenceDef{key:$key,category:$category,default_value:$default,description:$description}),+
            ];
            pub fn storage_key(key:&str)->Option<&'static str>{
                match key {$($key=>Some($storage),)+ _=>None}
            }
            fn rule(key:&str)->Option<Rule>{match key{$($key=>Some($rule),)+_=>None}}
        }
    };
}
// Public keys and the original v3 storage keys must both address the same setting.
catalog! {
    ("theme", "theme_preset", "theme", ThemePreset::DEFAULT.as_str(), "Global reading theme preset", Rule::Choice(ThemePreset::KEYS)),
    ("history.auto-versions", "history.auto_versions", "history", "false", "Auto snapshot versions on idle/leave", Rule::Bool),
    ("reader.extended-note-mode", "reader.extended_note_mode", "reader", "embedded", "Extended note layout mode", Rule::Choice(&["embedded", "margin"])),
    ("reader.extended-note-margin-width", "reader.extended_note_margin_width", "reader", "0", "Extended note margin column width in points", Rule::Number(0.000, 4096.000)),
    ("reader.display-mode", "reader.display_mode", "reader", "continuous", "PDF/document display mode", Rule::Choice(&["continuous", "singlePage", "twoPage"])),
    ("reader.two-page-continuous", "reader.two_page_continuous", "reader", "false", "Continuous two-page scroll", Rule::Bool),
    ("reader.hand-double-click-note", "reader.hand_double_click_note", "reader", "false", "Double click with hand tool creates extended note", Rule::Bool),
    ("reader.tool-mode", "reader.tool_mode", "reader", "selectText", "Active reader tool", Rule::Choice(&["selectText", "extendNote", "rectExcerpt", "lassoExcerpt", "ocrBox", "pen", "highlighter", "eraser", "shapeRect", "shapeArrow", "textbox", "hand"])),
    ("reader.zoom", "reader.zoom_scale", "reader", "1.0", "Reader zoom scale (0.25-5.0)", Rule::Number(0.250, 5.000)),
    ("reader.preserve-image-colors", "reader.preserve_image_colors", "reader", "true", "Preserve natural image colors in dark themes", Rule::Bool),
    ("reader.shows-progress", "reader.shows_progress", "reader", "true", "Show bottom floating page progress bar", Rule::Bool),
    ("reader.library-visible", "reader.library_visible", "reader", "false", "Library sidebar visibility", Rule::Bool),
    ("reader.shows-tabs", "reader.shows_tabs", "reader", "true", "Show document tabs", Rule::Bool),
    ("reader.immersive", "reader.immersive", "reader", "false", "Immersive distraction-free mode", Rule::Bool),
    ("reader.shows-annotations", "reader.shows_annotations", "reader", "true", "Render ink and shape annotations", Rule::Bool),
    ("reader.brightness", "reader.brightness", "reader", "1.0", "Reading paper brightness (0.25-1.0)", Rule::Number(0.250, 1.000)),
    ("reader.epub-font", "reader.epub_font", "reader", "system", "EPUB font family", Rule::Choice(&["system", "serif", "sans", "rounded", "monospaced"])),
    ("reader.epub-font-size", "reader.epub_font_size", "reader", "16.0", "EPUB font size (10-40)", Rule::Number(10.000, 40.000)),
    ("reader.epub-line-spacing", "reader.epub_line_spacing", "reader", "1.5", "EPUB line height (1.0-2.4)", Rule::Number(1.000, 2.400)),
    ("reader.epub-paragraph-spacing", "reader.epub_paragraph_spacing", "reader", "0.6", "EPUB paragraph spacing (0-2.0)", Rule::Number(0.000, 2.000)),
    ("reader.epub-margin", "reader.epub_margin", "reader", "52.0", "EPUB page margin (16-100)", Rule::Number(16.000, 100.000)),
    ("reader.epub-justified", "reader.epub_justified", "reader", "true", "EPUB justified text alignment", Rule::Bool),
    ("reader.navigator-visible", "reader.navigator_visible", "reader", "true", "Reader navigator drawer visibility", Rule::Bool),
    ("reader.navigator-tab", "reader.navigator_tab", "reader", "toc", "Active reader navigator tab", Rule::Choice(&["toc", "thumbnails", "bookmarks", "annotations", "excerpts"])),
    ("reader.inspector-visible", "reader.inspector_visible", "reader", "false", "Mind map format inspector visibility", Rule::Bool),
    ("study.link-mode", "study.link_mode", "study", "both", "Document-to-map linkage direction", Rule::Choice(&["both", "documentToMap", "mapToDocument", "none"])),
    ("reader.pen-dock", "reader.readerPenBoxDockEdge", "reader", "top", "Floating pen dock visibility", Rule::Choice(&["top", "trailing", "leading", "bottom"])),
    ("reader.pen-width", "reader.readerStrokeLineWidth", "reader", "2.6", "Ink pen stroke width", Rule::Number(1.000, 12.000)),
    ("reader.highlighter-width", "reader.readerHighlighterLineWidth", "reader", "14.0", "Highlighter stroke width", Rule::Number(8.000, 28.000)),
    ("reader.stroke-opacity", "reader.readerStrokeOpacity", "reader", "0.92", "Ink stroke opacity", Rule::Number(0.250, 1.000)),
    ("excerpt.color", "excerpt.color_index", "excerpt", "0", "Default excerpt color index (0-15)", Rule::Integer(0, 15)),
    ("excerpt.default-insertion-mode", "excerpt.default_insertion_mode", "excerpt", "sibling", "Default excerpt insertion mode", Rule::Choice(&["sibling", "child", "root", "floating"])),
    ("excerpt.recall-mask", "excerpt.recall_mask_enabled", "excerpt", "false", "Recall mask overlay mode", Rule::Bool),
    ("excerpt.fill-style", "reader.readerExcerptFillStyle", "excerpt", "borderAndFill", "Excerpt fill style", Rule::Choice(&["borderAndFill", "fillOnly", "borderOnly"])),
    ("excerpt.continuous", "reader.readerContinuousExcerptMode", "excerpt", "false", "Continuous excerpt mode", Rule::Bool),
    ("excerpt.auto-horizontal-expand", "reader.readerAutoHorizontalExpandRect", "excerpt", "false", "Auto expand rect selection horizontally", Rule::Bool),
    ("excerpt.bind-ink-to-card", "reader.readerBindInkToFocusedCard", "excerpt", "false", "Bind nearby ink strokes to card", Rule::Bool),
    ("map.tool-mode", "mindmap.tool_mode", "map", "select", "Active mind map canvas tool", Rule::Choice(&["select", "pan", "lasso", "connectLink", "createFrame"])),
    ("map.zoom", "mindmap.zoom_scale", "map", "1.0", "Mind map canvas zoom", Rule::Number(0.150, 4.000)),
    ("map.show-grid", "com.aexus.reader.mindmap.showGrid", "map", "false", "Show subtle dot grid on mind map", Rule::Bool),
    ("research.browser.provider", "research.browser.provider", "research", "text", "browser provider", Rule::Choice(&["video", "dictionary", "text", "academic", "questions", "images", "translation", "pdf"])),
    ("research.browser.locked", "research.browser.locked", "research", "false", "browser locked", Rule::Bool),
    ("research.browser.template.video", "research.browser.template.video", "research", "https://search.bilibili.com/all?keyword=%s", "Research search URL template", Rule::UrlTemplate),
    ("research.browser.template.dictionary", "research.browser.template.dictionary", "research", "https://www.youdao.com/result?word=%s&lang=en", "Research search URL template", Rule::UrlTemplate),
    ("research.browser.template.text", "research.browser.template.text", "research", "https://www.bing.com/search?q=%s", "Research search URL template", Rule::UrlTemplate),
    ("research.browser.template.academic", "research.browser.template.academic", "research", "https://scholar.google.com/scholar?q=%s", "Research search URL template", Rule::UrlTemplate),
    ("research.browser.template.questions", "research.browser.template.questions", "research", "https://www.zhihu.com/search?type=content&q=%s", "Research search URL template", Rule::UrlTemplate),
    ("research.browser.template.images", "research.browser.template.images", "research", "https://www.bing.com/images/search?q=%s", "Research search URL template", Rule::UrlTemplate),
    ("research.browser.template.translation", "research.browser.template.translation", "research", "https://translate.google.com/?sl=auto&tl=zh-CN&text=%s&op=translate", "Research search URL template", Rule::UrlTemplate),
    ("research.browser.template.pdf", "research.browser.template.pdf", "research", "https://www.bing.com/search?q=%s%20filetype%3Apdf", "Research search URL template", Rule::UrlTemplate),
    ("review.algorithm", "review_algorithm", "review", "fsrs", "Spaced repetition algorithm (fsrs|sm2)", Rule::Choice(&["fsrs", "sm2"])),
    ("review.desired-retention", "review.fsrs.desiredRetention", "review", "0.90", "FSRS target retention (0.70-0.97)", Rule::Number(0.700, 0.970)),
    ("review.speech.speed", "review.speech.speed", "review", "1", "Speech rate multiplier", Rule::Number(0.5, 2.0)),
    ("review.speech.language", "review.speech.language", "review", "auto", "Review TTS language", Rule::Choice(&["auto", "en-US", "zh-CN", "pt-PT", "fr-FR", "de-DE", "it-IT", "es-ES", "ru-RU", "ja-JP", "ko-KR"])),
    ("language", "ui.language", "ui", "zh-CN", "Application language", Rule::Choice(&["zh-CN","en-US"])),
    ("review.cloze-mode", "review.cloze-mode", "review", "step", "Cloze reveal mode", Rule::Choice(&["step","group","all"])),
    ("reader.ocr-languages", "reader.ocr_languages", "reader", "auto", "Preferred offline OCR recognition languages", Rule::OcrLanguages),
    ("reader.ocr-mode", "reader.ocr_mode", "reader", "accurate", "Offline OCR recognition mode (accurate|fast)", Rule::Choice(&["accurate", "fast"])),
    ("reader.ocr-merge-lines", "reader.ocr_merge_lines", "reader", "true", "Smart-merge wrapped OCR lines and hyphens", Rule::Bool),
    ("study.title-links", "study.title_links", "study", "true", "Enable automatic title links and concept backlinks in study cards", Rule::Bool),
    ("study.auto-excerpt-as-title", "study.auto_excerpt_as_title", "study", "false", "Automatically set new excerpts as mind map card titles", Rule::Bool),
    ("ai.sidebar-open", "ai.sidebar_open", "ai", "false", "AI agent sidebar visibility", Rule::Bool),
    ("ai.sidebar-width", "ai.sidebar_width", "ai", "380", "AI agent sidebar width in pixels (300-720)", Rule::Integer(300, 720)),
    ("ai.default-engine", "ai.default_engine", "ai", "auto", "Default external AI CLI engine id", Rule::Text(128)),
    ("ai.default-model", "ai.default_model", "ai", "", "Default AI model override", Rule::Text(256)),
    ("ai.custom-engines", "ai.custom_engines", "ai", "[]", "Custom external AI CLI engine profiles (JSON array)", Rule::JsonArray),
    ("library.sort", "library.sort", "library", "recent", "Library shelf sort field", Rule::Choice(&["recent", "created", "name", "updated", "progress", "size", "pages"])),
    ("library.sort-asc", "library.sort_asc", "library", "false", "Sort library shelf in ascending order", Rule::Bool),
    ("library.show-tags", "library.show_tags", "library", "true", "Show document tags on library shelf cards", Rule::Bool),
}

impl ExcerptInsertionMode {
    pub fn from_preference(value: Option<String>) -> Self {
        value
            .and_then(|mode| Self::deserialize(serde_json::Value::String(mode)).ok())
            .unwrap_or_default()
    }
}

impl PreferenceCatalog {
    fn definition(key: &str) -> Option<&'static PreferenceDef> {
        let key = key.trim();
        Self::ALL.iter().find(|def| {
            def.key.eq_ignore_ascii_case(key)
                || Self::storage_key(def.key).is_some_and(|name| name.eq_ignore_ascii_case(key))
        })
    }
    pub fn default_for(key: &str) -> Option<&'static str> {
        Self::definition(key).map(|def| def.default_value)
    }
    pub fn validate(key: &str, value: &str) -> Result<String> {
        let key = Self::definition(key)
            .with_context(|| format!("unknown preference {key}"))?
            .key;
        let mut value = value.trim();
        ensure!(
            value.len() <= 16384 && !value.contains('\0'),
            "invalid preference text"
        );
        match key {
            "theme" => {
                return ThemePreset::from_str_loose(value)
                    .map(|preset| preset.as_str().to_owned())
                    .context("invalid theme preset");
            }
            "language" => {
                let locale = value.replace('_', "-").to_ascii_lowercase();
                if locale == "en" || locale.starts_with("en-") {
                    return Ok("en-US".into());
                }
                if locale == "zh" || locale.starts_with("zh-") {
                    return Ok("zh-CN".into());
                }
                bail!("unsupported interface language {value}");
            }
            "review.algorithm" => {
                return Ok(aexus_review::ReviewAlgorithm::from_str_opt(value)
                    .context("unknown scheduling algorithm")?
                    .as_str()
                    .into())
            }
            // Both the original named speech rates and the desktop rate slider are supported.
            "review.speech.speed" => {
                value = match value {
                    "default" => "1",
                    "slow" => "0.75",
                    "fast" => "1.2",
                    "very-fast" => "1.4",
                    _ => value,
                }
            }
            "reader.pen-dock" => {
                value = match value {
                    "false" => "top",
                    "true" => "trailing",
                    _ => value,
                }
            }
            "excerpt.fill-style" if value == "highlight" => value = "borderAndFill",
            _ => {}
        }
        match Self::rule(key).with_context(|| format!("unknown preference {key}"))? {
            Rule::Bool => match value.to_ascii_lowercase().as_str() {
                "true" | "yes" | "1" | "on" => Ok("true".into()),
                "false" | "no" | "0" | "off" => Ok("false".into()),
                _ => bail!("{key} expects true or false"),
            },
            Rule::Integer(min, max) => {
                let number: i64 = value.parse()?;
                ensure!(
                    (min..=max).contains(&number),
                    "{key} expects an integer from {min} to {max}"
                );
                Ok(number.to_string())
            }
            Rule::Number(min, max) => {
                let n: f64 = value.parse()?;
                ensure!(
                    n.is_finite() && (min..=max).contains(&n),
                    "{key} expects a number from {min} to {max}"
                );
                Ok(n.to_string())
            }
            Rule::Choice(options) => options
                .iter()
                .find(|opt| opt.eq_ignore_ascii_case(value))
                .map(|s| s.to_string())
                .with_context(|| format!("{key} expects one of {}", options.join(", "))),
            Rule::UrlTemplate => {
                let lower = value.to_ascii_lowercase();
                ensure!(
                    lower.starts_with("https://") || lower.starts_with("http://"),
                    "research template requires an HTTP(S) URL"
                );
                let authority = value
                    .split_once("://")
                    .map(|(_, s)| s.split(['/', '?', '#']).next().unwrap_or(""))
                    .unwrap_or("");
                ensure!(
                    !authority.is_empty()
                        && !authority.contains('@')
                        && !authority.contains("%s")
                        && !value.chars().any(|c| c.is_control() || c.is_whitespace())
                        && value.contains("%s"),
                    "research template requires a host and a %s placeholder"
                );
                Ok(value.to_string())
            }
            Rule::OcrLanguages => {
                if value.is_empty() || value.eq_ignore_ascii_case("auto") {
                    return Ok("auto".into());
                }
                let tags = crate::ocr::normalize_language_tags(&[value.to_owned()])?;
                ensure!(tags.len() <= 8, "too many OCR languages");
                if tags.is_empty() {
                    Ok("auto".into())
                } else {
                    Ok(tags.join("+"))
                }
            }
            Rule::Text(max_len) => {
                ensure!(
                    value.len() <= max_len && !value.chars().any(char::is_control),
                    "{key} exceeds {max_len} bytes or contains control characters"
                );
                Ok(value.to_owned())
            }
            Rule::JsonArray => {
                let parsed: serde_json::Value = serde_json::from_str(value)
                    .with_context(|| format!("{key} expects a JSON array"))?;
                ensure!(parsed.is_array(), "{key} expects a JSON array");
                Ok(serde_json::to_string(&parsed)?)
            }
        }
    }
    fn read_value(key: &str, raw: &str) -> Option<String> {
        Self::validate(key, raw).ok().or_else(|| {
            if key != "review.desired-retention" {
                return None;
            }
            let value = raw.trim().parse::<f64>().ok()?;
            value
                .is_finite()
                .then(|| value.clamp(0.70, 0.97).to_string())
        })
    }
    fn effective(map: &HashMap<String, String>, def: &PreferenceDef) -> String {
        let native = Self::storage_key(def.key).unwrap_or(def.key);
        [native, def.key]
            .iter()
            .filter_map(|k| map.get(*k))
            .find_map(|v| Self::read_value(def.key, v))
            .unwrap_or_else(|| def.default_value.to_owned())
    }
    pub fn values(db: &AexusDatabase) -> Result<HashMap<String, String>> {
        let mut keys = Vec::with_capacity(Self::ALL.len() * 2);
        for def in Self::ALL {
            keys.push(def.key);
            if let Some(storage) = Self::storage_key(def.key).filter(|storage| *storage != def.key)
            {
                keys.push(storage);
            }
        }
        let map = db.with_conn(|conn| {
            let slots = vec!["?"; keys.len()].join(",");
            let mut stmt = conn.prepare_cached(&format!(
                "SELECT key,value FROM app_kv WHERE key IN ({slots})"
            ))?;
            let rows = stmt.query_map(rusqlite::params_from_iter(keys.iter()), |r| {
                Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?))
            })?;
            Ok(rows.collect::<rusqlite::Result<HashMap<_, _>>>()?)
        })?;
        Ok(Self::ALL
            .iter()
            .map(|def| (def.key.into(), Self::effective(&map, def)))
            .collect())
    }
    pub fn get(db: &AexusDatabase, key: &str) -> Result<Option<String>> {
        db.with_conn(|conn| Self::get_in(conn, key))
    }
    pub fn get_in(conn: &rusqlite::Connection, key: &str) -> Result<Option<String>> {
        let Some(def) = Self::definition(key) else {
            return Ok(None);
        };
        let key = def.key;
        let Some(storage) = Self::storage_key(key) else {
            return Ok(None);
        };
        let mut stmt = conn.prepare_cached(
            "SELECT value FROM app_kv WHERE key IN (?1,?2) ORDER BY (key=?1) DESC",
        )?;
        let mut rows = stmt.query(params![storage, key])?;
        while let Some(row) = rows.next()? {
            let raw: String = row.get(0)?;
            if let Some(value) = Self::read_value(key, &raw) {
                return Ok(Some(value));
            }
        }
        Ok(Self::default_for(key).map(str::to_owned))
    }
    pub fn set(db: &AexusDatabase, key: &str, value: &str) -> Result<String> {
        db.with_transaction(|conn| Self::set_in(conn, key, value))
    }

    /// Write inside the caller's transaction, including the storage aliases and revision.
    pub fn set_in(conn: &rusqlite::Connection, key: &str, value: &str) -> Result<String> {
        ensure!(!conn.is_autocommit(), "set_in requires a write transaction");
        let key = Self::definition(key).context("unknown preference")?.key;
        let normalized = Self::validate(key, value)?;
        Self::persist(conn, key, &normalized)?;
        Ok(normalized)
    }

    /// Reset one named setting or the complete declared catalog in one commit.
    pub fn reset(db: &AexusDatabase, key: Option<&str>) -> Result<Vec<(String, String)>> {
        let chosen: &[PreferenceDef] = match key {
            Some(key) => std::slice::from_ref(Self::definition(key).context("unknown preference")?),
            None => Self::ALL,
        };
        db.with_transaction(|conn| {
            let mut result = Vec::with_capacity(chosen.len());
            for def in chosen {
                let value = Self::validate(def.key, def.default_value)?;
                Self::persist(conn, def.key, &value)?;
                result.push((def.key.to_owned(), value));
            }
            Ok(result)
        })
    }

    fn persist(conn: &rusqlite::Connection, key: &str, value: &str) -> Result<()> {
        let storage = Self::storage_key(key).context("unknown preference")?;
        let save = |k: &str, v: &str| {
            conn.execute(
                "INSERT INTO app_kv(key,value) VALUES(?1,?2) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
                params![k, v],
            )
        };
        let stored = if key == "review.speech.speed" { records::native_speed(value).unwrap_or(value) } else { value };
        save(storage, stored)?;
        if key != storage { save(key, value)?; }
        save(&format!("settings.revision.{key}"), &uuid::Uuid::new_v4().to_string())?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn library_sort_and_show_tags_preferences_validate_and_persist() -> Result<()> {
        let db = AexusDatabase::open_in_memory()?;
        for field in ["recent", "created", "name", "updated", "progress", "size", "pages"] {
            let saved = PreferenceCatalog::set(&db, "library.sort", field)?;
            assert_eq!(saved, field);
            assert_eq!(PreferenceCatalog::get(&db, "library.sort")?.as_deref(), Some(field));
        }
        assert!(PreferenceCatalog::validate("library.sort", "invalid").is_err());

        assert_eq!(PreferenceCatalog::set(&db, "library.sort-asc", "true")?, "true");
        assert_eq!(PreferenceCatalog::set(&db, "library.show-tags", "false")?, "false");

        let values = PreferenceCatalog::values(&db)?;
        assert_eq!(values.get("library.sort").map(String::as_str), Some("pages"));
        assert_eq!(values.get("library.sort-asc").map(String::as_str), Some("true"));
        assert_eq!(values.get("library.show-tags").map(String::as_str), Some("false"));
        assert!(PreferenceCatalog::records(&db)?
            .iter()
            .any(|rec| rec["key"] == "library.sort" && rec["value"] == "pages"));
        Ok(())
    }
}
