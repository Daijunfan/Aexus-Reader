//! Callout colors from the native ThemePalette, independent of host paper/ink.

pub(super) fn default_fill() -> String {
    "#FFF6E5".into()
}

pub(super) fn default_text() -> String {
    "#25334D".into()
}

pub(super) fn colors(theme: &str, adapted: bool) -> (&'static str, &'static str) {
    if adapted {
        return ("#2E3340", "#F2F4F8");
    }
    match theme {
        "classic" => ("#FFF8DC", "#17171B"),
        "midnight" => ("#2A3142", "#E8ECF6"),
        "paper" => ("#F2EBDC", "#413A32"),
        "ocean" => ("#E5F2FC", "#163B5C"),
        "forest" => ("#EAF2E4", "#2B4935"),
        "lavender" => ("#F2ECFC", "#433666"),
        "monochrome" => ("#F2F3F5", "#252525"),
        "sunset" => ("#FFF0E6", "#613A39"),
        "morandi" => ("#ECE8E1", "#4B5354"),
        "academic" => ("#E9EFF8", "#263C63"),
        "candy" => ("#FFF0F6", "#674368"),
        "frost" => ("#FFF8E1", "#293341"),
        "neon" => ("#252B3D", "#F6F8FF"),
        "graphite" => ("#2D3138", "#F0F2F4"),
        // Native lookup falls back to Aurora for names outside its palette catalog.
        _ => ("#FFF6E5", "#25334D"),
    }
}

#[cfg(test)]
mod tests {
    use super::super::{canvas_palette, resolve_canvas, CanvasPalette};

    #[test]
    fn callout_colors_follow_palette_adaptation_and_ignore_host_ink() {
        let mut light = resolve_canvas("aurora", None, false);
        light.apply_host(Some("#ECE8DC"), Some("#113344"));
        assert_eq!((light.palette.callout_fill.as_str(), light.palette.callout_text.as_str()),
            ("#FFF6E5", "#25334D"));
        let mut adapted = resolve_canvas("aurora", None, true);
        adapted.apply_host(Some("#202020"), Some("#EEEEEE"));
        assert_eq!((adapted.palette.callout_fill.as_str(), adapted.palette.callout_text.as_str()),
            ("#2E3340", "#F2F4F8"));
        let midnight = canvas_palette("midnight", None, false);
        assert_eq!((midnight.callout_fill.as_str(), midnight.callout_text.as_str()),
            ("#2A3142", "#E8ECF6"));
        let custom = canvas_palette("aurora", Some("#222"), true);
        assert_eq!((custom.callout_fill.as_str(), custom.callout_text.as_str()),
            ("#FFF6E5", "#25334D"));
    }

    #[test]
    fn legacy_palette_json_defaults_additive_callout_colors() -> serde_json::Result<()> {
        let palette: CanvasPalette = serde_json::from_str(
            r##"{"paper":"#FFFFFF","ink":"#000000","usesHostPaper":false}"##,
        )?;
        assert_eq!(palette.callout_fill, "#FFF6E5");
        assert_eq!(palette.callout_text, "#25334D");
        Ok(())
    }
}
