//! Print the Rust-owned static UI catalog without opening a library or application.

use aexus_core::{highlight_palette, theme_palette, HighlightSwatch, ThemePalette, ThemePreset};
use aexus_mind::Skeleton;
use serde::Serialize;
use std::io::{self, Write};

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct UiContracts {
    schema_version: u32,
    default_theme: &'static str,
    themes: Vec<ThemeContract>,
    highlights: &'static [HighlightSwatch],
    skeleton_keys: Vec<&'static str>,
}

#[derive(Serialize)]
struct ThemeContract {
    key: &'static str,
    aliases: &'static [&'static str],
    palette: ThemePalette,
}

fn main() -> anyhow::Result<()> {
    let contract = UiContracts {
        schema_version: 1,
        default_theme: ThemePreset::default().as_str(),
        themes: ThemePreset::ALL.iter().copied().map(|preset| ThemeContract {
            key: preset.as_str(),
            aliases: preset.aliases(),
            palette: theme_palette(preset),
        }).collect(),
        highlights: highlight_palette(),
        skeleton_keys: Skeleton::ALL.into_iter().map(Skeleton::as_key).collect(),
    };
    let stdout = io::stdout();
    let mut stdout = stdout.lock();
    serde_json::to_writer(&mut stdout, &contract)?;
    stdout.write_all(b"\n")?;
    stdout.flush()?;
    Ok(())
}
