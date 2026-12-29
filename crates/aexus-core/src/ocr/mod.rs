mod layout;
mod preprocess;
mod worker;

use anyhow::{ensure, Result};
use serde::{Deserialize, Serialize};
use std::path::Path;
use std::sync::OnceLock;

pub use layout::sort_and_join_ocr_lines;
pub use preprocess::{
    adaptive_page_ocr_scale, adaptive_region_ocr_scale, prepare_page_image_for_ocr,
    prepare_region_image, save_ocr_png_fast,
};
pub use worker::{OcrCancelHandle, OcrSession};

fn default_join_paragraphs() -> bool {
    true
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum OcrRecognitionMode {
    #[default]
    Accurate,
    Fast,
}

impl OcrRecognitionMode {
    pub fn from_pref(raw: &str) -> Self {
        if raw.trim().eq_ignore_ascii_case("fast") {
            Self::Fast
        } else {
            Self::Accurate
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct OcrOptions {
    pub languages: Vec<String>,
    pub mode: OcrRecognitionMode,
    #[serde(default = "default_join_paragraphs")]
    pub join_paragraphs: bool,
}

impl Default for OcrOptions {
    fn default() -> Self {
        Self {
            languages: Vec::new(),
            mode: OcrRecognitionMode::Accurate,
            join_paragraphs: true,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OcrTextLine {
    pub text: String,
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
    pub confidence: f64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OcrResult {
    pub text: String,
    pub engine: String,
    /// Mean confidence of recognized lines. -1 when the platform exposes no confidence scores.
    pub confidence: f64,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub lines: Vec<OcrTextLine>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OcrLanguageOption {
    pub tag: String,
    pub name_zh: String,
    pub name_en: String,
}

pub fn normalize_language_tags(languages: &[String]) -> Result<Vec<String>> {
    let mut tags = Vec::new();
    for entry in languages {
        for raw_part in entry.split(['+', ',']) {
            let trimmed = raw_part.trim();
            if trimmed.is_empty() || trimmed.eq_ignore_ascii_case("auto") {
                continue;
            }
            let tag = trimmed.replace('_', "-");
            let mut parts = tag.split('-');
            ensure!(
                parts.next().is_some_and(|p| {
                    (2..=8).contains(&p.len()) && p.bytes().all(|b| b.is_ascii_alphabetic())
                }) && parts.all(|p| {
                    !p.is_empty() && p.len() <= 8 && p.bytes().all(|b| b.is_ascii_alphanumeric())
                }),
                "invalid OCR language tag: {trimmed}"
            );
            if !tags.iter().any(|v: &String| v.eq_ignore_ascii_case(&tag)) {
                tags.push(tag);
            }
        }
    }
    Ok(tags)
}

pub fn run_offline_ocr(image_path: &Path) -> Result<OcrResult> {
    run_offline_ocr_with_options(image_path, &OcrOptions::default())
}

pub fn run_offline_ocr_with_languages(
    image_path: &Path,
    languages: &[String],
) -> Result<OcrResult> {
    let options = OcrOptions {
        languages: languages.to_vec(),
        ..OcrOptions::default()
    };
    run_offline_ocr_with_options(image_path, &options)
}

pub fn run_offline_ocr_with_options(
    image_path: &Path,
    options: &OcrOptions,
) -> Result<OcrResult> {
    let normalized = OcrOptions {
        languages: normalize_language_tags(&options.languages)?,
        mode: options.mode,
        join_paragraphs: options.join_paragraphs,
    };
    ensure!(
        image_path.is_file(),
        "OCR input is missing: {}",
        image_path.display()
    );
    let mut session = OcrSession::new(normalized)?;
    session.recognize(image_path)
}

pub fn list_supported_ocr_languages() -> Vec<OcrLanguageOption> {
    static CACHE: OnceLock<Vec<OcrLanguageOption>> = OnceLock::new();
    CACHE
        .get_or_init(|| {
            let platform_tags = worker::discover_platform_languages();
            build_language_catalog(&platform_tags)
        })
        .clone()
}

fn build_language_catalog(platform_tags: &[String]) -> Vec<OcrLanguageOption> {
    let mut catalog = vec![
        OcrLanguageOption {
            tag: "auto".into(),
            name_zh: "自动".into(),
            name_en: "Auto".into(),
        },
        OcrLanguageOption {
            tag: "zh-Hans+en".into(),
            name_zh: "中英".into(),
            name_en: "ZH + EN".into(),
        },
        OcrLanguageOption {
            tag: "zh-Hant+en".into(),
            name_zh: "繁英".into(),
            name_en: "ZH-Hant + EN".into(),
        },
        OcrLanguageOption {
            tag: "en".into(),
            name_zh: "English".into(),
            name_en: "English".into(),
        },
        OcrLanguageOption {
            tag: "ja".into(),
            name_zh: "日本語".into(),
            name_en: "Japanese".into(),
        },
        OcrLanguageOption {
            tag: "ko".into(),
            name_zh: "한국어".into(),
            name_en: "Korean".into(),
        },
    ];
    let extras: &[(&str, &str, &str)] = &[
        ("fr", "法语", "French"),
        ("de", "德语", "German"),
        ("es", "西班牙语", "Spanish"),
        ("it", "意大利语", "Italian"),
        ("pt", "葡萄牙语", "Portuguese"),
        ("ru", "俄语", "Russian"),
    ];
    for &(prefix, zh, en) in extras {
        let supported = platform_tags.iter().any(|tag| {
            let lower = tag.to_ascii_lowercase();
            lower == prefix || lower.starts_with(&format!("{prefix}-"))
        });
        if supported {
            catalog.push(OcrLanguageOption {
                tag: prefix.into(),
                name_zh: zh.into(),
                name_en: en.into(),
            });
        }
    }
    catalog
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn normalize_language_tags_splits_compound_presets_and_rejects_invalid() -> Result<()> {
        assert!(normalize_language_tags(&["auto".into()])?.is_empty());
        assert_eq!(
            normalize_language_tags(&["zh-Hans+en".into(), "EN".into()])?,
            vec!["zh-Hans".to_owned(), "en".to_owned()]
        );
        assert_eq!(
            normalize_language_tags(&["zh_Hant,ja".into()])?,
            vec!["zh-Hant".to_owned(), "ja".to_owned()]
        );
        assert!(normalize_language_tags(&["bad!tag".into()]).is_err());
        assert!(normalize_language_tags(&["x".into()]).is_err());
        Ok(())
    }

    #[test]
    fn language_catalog_includes_core_presets_and_platform_extras() {
        let catalog = build_language_catalog(&["en-US".into(), "fr-FR".into(), "de-DE".into()]);
        assert_eq!(catalog[0].tag, "auto");
        assert_eq!(catalog[1].tag, "zh-Hans+en");
        assert!(catalog.iter().any(|item| item.tag == "fr"));
        assert!(catalog.iter().any(|item| item.tag == "de"));
        assert!(!catalog.iter().any(|item| item.tag == "ru"));
    }
}
