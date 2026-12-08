use anyhow::{anyhow, Result};
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PreferenceDef {
    pub key: &'static str,
    pub category: &'static str,
    pub default_value: &'static str,
    pub description: &'static str,
}

pub struct PreferenceCatalog;

impl PreferenceCatalog {
    pub const ALL: &'static [PreferenceDef] = &[
        PreferenceDef { key: "theme", category: "theme", default_value: "lightWhite", description: "Global reading theme preset" },
        PreferenceDef { key: "reader.extended-note-mode", category: "reader", default_value: "margin", description: "Extended note layout mode" },
        PreferenceDef { key: "reader.extended-note-margin-width", category: "reader", default_value: "260", description: "Extended note margin column width in points" },
        PreferenceDef { key: "reader.display-mode", category: "reader", default_value: "continuous", description: "PDF/document display mode" },
        PreferenceDef { key: "reader.two-page-continuous", category: "reader", default_value: "false", description: "Continuous two-page scroll" },
        PreferenceDef { key: "reader.hand-double-click-note", category: "reader", default_value: "true", description: "Double click with hand tool creates extended note" },
        PreferenceDef { key: "reader.tool-mode", category: "reader", default_value: "selectText", description: "Active reader tool" },
        PreferenceDef { key: "reader.zoom", category: "reader", default_value: "1.0", description: "Reader zoom scale (0.25-5.0)" },
        PreferenceDef { key: "reader.preserve-image-colors", category: "reader", default_value: "true", description: "Preserve natural image colors in dark themes" },
        PreferenceDef { key: "reader.shows-progress", category: "reader", default_value: "true", description: "Show bottom floating page progress bar" },
        PreferenceDef { key: "reader.library-visible", category: "reader", default_value: "true", description: "Library sidebar visibility" },
        PreferenceDef { key: "reader.shows-tabs", category: "reader", default_value: "true", description: "Show document tabs" },
        PreferenceDef { key: "reader.immersive", category: "reader", default_value: "false", description: "Immersive distraction-free mode" },
        PreferenceDef { key: "reader.shows-annotations", category: "reader", default_value: "true", description: "Render ink and shape annotations" },
        PreferenceDef { key: "reader.brightness", category: "reader", default_value: "1.0", description: "Reading paper brightness (0.25-1.0)" },
        PreferenceDef { key: "reader.epub-font", category: "reader", default_value: "system", description: "EPUB font family" },
        PreferenceDef { key: "reader.epub-font-size", category: "reader", default_value: "16", description: "EPUB font size (10-40)" },
        PreferenceDef { key: "reader.epub-line-spacing", category: "reader", default_value: "1.65", description: "EPUB line height (1.0-2.4)" },
        PreferenceDef { key: "reader.epub-paragraph-spacing", category: "reader", default_value: "0.8", description: "EPUB paragraph spacing (0-2.0)" },
        PreferenceDef { key: "reader.epub-margin", category: "reader", default_value: "48", description: "EPUB page margin (16-100)" },
        PreferenceDef { key: "reader.epub-justified", category: "reader", default_value: "true", description: "EPUB justified text alignment" },
        PreferenceDef { key: "reader.navigator-visible", category: "reader", default_value: "false", description: "Reader navigator drawer visibility" },
        PreferenceDef { key: "reader.navigator-tab", category: "reader", default_value: "toc", description: "Active reader navigator tab" },
        PreferenceDef { key: "reader.inspector-visible", category: "reader", default_value: "false", description: "Mind map format inspector visibility" },
        PreferenceDef { key: "reader.pen-dock", category: "reader", default_value: "false", description: "Floating pen dock visibility" },
        PreferenceDef { key: "reader.pen-width", category: "reader", default_value: "2.5", description: "Ink pen stroke width" },
        PreferenceDef { key: "reader.highlighter-width", category: "reader", default_value: "14.0", description: "Highlighter stroke width" },
        PreferenceDef { key: "reader.stroke-opacity", category: "reader", default_value: "0.85", description: "Ink stroke opacity" },
        PreferenceDef { key: "study.link-mode", category: "study", default_value: "both", description: "Document-to-map linkage direction" },
        PreferenceDef { key: "history.auto-versions", category: "history", default_value: "true", description: "Auto snapshot versions on idle/leave" },
        PreferenceDef { key: "excerpt.color", category: "excerpt", default_value: "1", description: "Default excerpt color index (0-15)" },
        PreferenceDef { key: "excerpt.recall-mask", category: "excerpt", default_value: "false", description: "Recall mask overlay mode" },
        PreferenceDef { key: "excerpt.fill-style", category: "excerpt", default_value: "highlight", description: "Excerpt fill style" },
        PreferenceDef { key: "excerpt.continuous", category: "excerpt", default_value: "true", description: "Continuous excerpt mode" },
        PreferenceDef { key: "excerpt.auto-horizontal-expand", category: "excerpt", default_value: "false", description: "Auto expand rect selection horizontally" },
        PreferenceDef { key: "excerpt.bind-ink-to-card", category: "excerpt", default_value: "true", description: "Bind nearby ink strokes to card" },
        PreferenceDef { key: "map.tool-mode", category: "map", default_value: "select", description: "Active mind map canvas tool" },
        PreferenceDef { key: "map.zoom", category: "map", default_value: "1.0", description: "Mind map canvas zoom" },
        PreferenceDef { key: "map.show-grid", category: "map", default_value: "false", description: "Show subtle dot grid on mind map" },
        PreferenceDef { key: "review.algorithm", category: "review", default_value: "fsrs", description: "Spaced repetition algorithm (fsrs|sm2)" },
        PreferenceDef { key: "review.desired-retention", category: "review", default_value: "0.90", description: "FSRS target retention (0.70-0.97)" },
        PreferenceDef { key: "review.speech.speed", category: "review", default_value: "1.0", description: "Review TTS reading speed" },
        PreferenceDef { key: "review.speech.language", category: "review", default_value: "zh-CN", description: "Review TTS language" },
    ];

    pub fn validate(key: &str, value: &str) -> Result<String> {
        let trimmed = value.trim();
        match key {
            "theme" => {
                let preset = crate::models::ThemePreset::from_str_loose(trimmed)
                    .ok_or_else(|| anyhow!("invalid theme preset: {trimmed}"))?;
                Ok(preset.as_str().to_string())
            }
            "reader.zoom" | "map.zoom" => {
                let v: f64 = trimmed.parse().map_err(|_| anyhow!("invalid zoom number"))?;
                if !v.is_finite() || !(0.25..=5.0).contains(&v) {
                    return Err(anyhow!("zoom must be in 0.25..=5.0"));
                }
                Ok(format!("{v:.3}"))
            }
            "reader.brightness" => {
                let v: f64 = trimmed.parse().map_err(|_| anyhow!("invalid brightness"))?;
                if !v.is_finite() || !(0.25..=1.0).contains(&v) {
                    return Err(anyhow!("brightness must be in 0.25..=1.0"));
                }
                Ok(format!("{v:.3}"))
            }
            "review.desired-retention" => {
                let v: f64 = trimmed.parse().map_err(|_| anyhow!("invalid retention"))?;
                if !v.is_finite() || !(0.70..=0.97).contains(&v) {
                    return Err(anyhow!("desired retention must be in 0.70..=0.97"));
                }
                Ok(format!("{v:.3}"))
            }
            "review.algorithm" => {
                let algo = aexus_review::ReviewAlgorithm::from_str_opt(trimmed)
                    .ok_or_else(|| anyhow!("invalid review algorithm: {trimmed}"))?;
                Ok(algo.as_str().to_string())
            }
            "excerpt.color" => {
                let c: i32 = trimmed.parse().map_err(|_| anyhow!("invalid color index"))?;
                if !(0..=15).contains(&c) {
                    return Err(anyhow!("color index must be 0..=15"));
                }
                Ok(c.to_string())
            }
            "reader.epub-font-size" => {
                let v: f64 = trimmed.parse().map_err(|_| anyhow!("invalid epub font size"))?;
                if !v.is_finite() || !(10.0..=40.0).contains(&v) {
                    return Err(anyhow!("epub font size must be 10..=40"));
                }
                Ok(format!("{v:.1}"))
            }
            "reader.epub-line-spacing" => {
                let v: f64 = trimmed.parse().map_err(|_| anyhow!("invalid line spacing"))?;
                if !v.is_finite() || !(1.0..=2.4).contains(&v) {
                    return Err(anyhow!("line spacing must be 1.0..=2.4"));
                }
                Ok(format!("{v:.2}"))
            }
            "reader.epub-margin" => {
                let v: f64 = trimmed.parse().map_err(|_| anyhow!("invalid margin"))?;
                if !v.is_finite() || !(16.0..=100.0).contains(&v) {
                    return Err(anyhow!("margin must be 16..=100"));
                }
                Ok(format!("{v:.0}"))
            }
            _ => Ok(trimmed.to_string()),
        }
    }

    pub fn default_for(key: &str) -> Option<&'static str> {
        Self::ALL
            .iter()
            .find(|d| d.key == key)
            .map(|d| d.default_value)
    }
}
