//! Callout colors from the native ThemePalette, independent of host paper/ink.

use super::{MindMapColorTheme, MIND_MAP_THEMES};

pub(super) fn default_fill() -> String {
    MIND_MAP_THEMES[0].callout_fill.into()
}

pub(super) fn default_text() -> String {
    MIND_MAP_THEMES[0].callout_text.into()
}

pub(super) fn colors(
    theme: &'static MindMapColorTheme,
    adapted: bool,
) -> (&'static str, &'static str) {
    if adapted {
        return ("#2E3340", "#F2F4F8");
    }
    (theme.callout_fill, theme.callout_text)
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
