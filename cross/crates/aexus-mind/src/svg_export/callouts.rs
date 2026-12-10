//! SVG callout paint consumes the final shared layout; no placement is repeated.

use super::{escape_xml, paint};
use crate::layout::{callout_lines, LayoutCallout, LayoutNode, LayoutRect, SheetLayout, CALLOUT_LINE_HEIGHT};
use crate::model::{Point2D, Topic};
use crate::themes::{canvas_hex, dark_paper};
use std::collections::HashMap;

const BORDER_WIDTH: f64 = 1.15;
const BRANCH_BORDER_ALPHA: f64 = 0.75;
const SHADOW_BLUR: f64 = 4.0;
const SHADOW_OFFSET_Y: f64 = 1.5;
const LIGHT_SHADOW_ALPHA: f64 = 0.08;
const DARK_SHADOW_ALPHA: f64 = 0.28;

fn valid_rect(rect: LayoutRect) -> bool {
    rect.x.is_finite() && rect.y.is_finite()
        && rect.width.is_finite() && rect.width > 0.0
        && rect.height.is_finite() && rect.height > 0.0
        && (rect.x + rect.width).is_finite() && (rect.y + rect.height).is_finite()
}

fn filter_prefix(sheet_id: &str) -> String {
    // IDs must also remain valid URL fragments when authors supply non-UUID IDs.
    const HEX: &[u8; 16] = b"0123456789abcdef";
    let mut prefix = String::from("aexus-callout-shadow-");
    for byte in sheet_id.bytes() {
        prefix.push(char::from(HEX[usize::from(byte >> 4)]));
        prefix.push(char::from(HEX[usize::from(byte & 0x0f)]));
    }
    prefix
}

fn shadow(svg: &mut String, id: &str, bounds: LayoutRect, alpha: f64) -> bool {
    // Bound the blur in world coordinates using the core's body-and-tail bounds.
    let outset = SHADOW_BLUR * 3.0;
    let filter = LayoutRect {
        x: bounds.x - outset,
        y: bounds.y - outset,
        width: bounds.width + outset * 2.0,
        height: bounds.height + outset * 2.0 + SHADOW_OFFSET_Y,
    };
    if !valid_rect(filter) {
        return false;
    }
    svg.push_str(&format!(
        "<defs><filter id=\"{id}\" filterUnits=\"userSpaceOnUse\" x=\"{}\" y=\"{}\" width=\"{}\" height=\"{}\" color-interpolation-filters=\"sRGB\">",
        filter.x, filter.y, filter.width, filter.height,
    ));
    // SVG 1.1 primitives keep raster/PDF consumers independent of feDropShadow.
    svg.push_str(&format!(
        "<feGaussianBlur in=\"SourceAlpha\" stdDeviation=\"{SHADOW_BLUR}\" result=\"blur\"/><feOffset in=\"blur\" dx=\"0\" dy=\"{SHADOW_OFFSET_Y}\" result=\"offset\"/><feFlood flood-color=\"#000000\" flood-opacity=\"{alpha}\" result=\"color\"/><feComposite in=\"color\" in2=\"offset\" operator=\"in\" result=\"shadow\"/><feMerge><feMergeNode in=\"shadow\"/><feMergeNode in=\"SourceGraphic\"/></feMerge></filter></defs>"
    ));
    true
}

fn tail_path(points: &[Point2D]) -> String {
    let [tip, first, second] = points else {
        return String::new();
    };
    if !points.iter().all(|point| point.x.is_finite() && point.y.is_finite()) {
        return String::new();
    }
    format!(
        "<path d=\"M {} {} L {} {} L {} {} Z\"/>",
        tip.x, tip.y, first.x, first.y, second.x, second.y,
    )
}

fn body_rect(callout: &LayoutCallout) -> String {
    let body = callout.body;
    format!(
        "<rect x=\"{}\" y=\"{}\" width=\"{}\" height=\"{}\" rx=\"{}\"/>",
        body.x, body.y, body.width, body.height, callout.corner_radius,
    )
}

pub(super) fn render(
    svg: &mut String,
    layout: &SheetLayout,
    topics: &HashMap<&str, &Topic>,
    nodes: &HashMap<&str, &LayoutNode>,
) {
    if layout.callouts.is_empty() {
        return;
    }
    let palette = &layout.canvas_palette;
    let ink = paint(&palette.ink, "currentColor");
    let paper = paint(&palette.paper, "white");
    let default_fill = paint(&palette.callout_fill, paper);
    let default_text = paint(&palette.callout_text, ink);
    let shadow_alpha = if dark_paper(&palette.paper) {
        DARK_SHADOW_ALPHA
    } else {
        LIGHT_SHADOW_ALPHA
    };
    let prefix = filter_prefix(&layout.sheet_id);
    for (index, callout) in layout.callouts.iter().enumerate() {
        if !valid_rect(callout.body) || !valid_rect(callout.text_rect)
            || !callout.corner_radius.is_finite() || callout.corner_radius < 0.0
            || !callout.font_size.is_finite() || callout.font_size <= 0.0
        {
            continue;
        }
        let style = topics.get(callout.topic_id.as_str()).and_then(|topic| topic.callout_style.as_ref());
        let custom_fill = style.and_then(|style| style.fill.as_deref()).and_then(canvas_hex);
        let custom_text = style.and_then(|style| style.text_color.as_deref()).and_then(canvas_hex);
        let fill = custom_fill.as_deref().unwrap_or(default_fill);
        let text = custom_text.as_deref().unwrap_or(default_text);
        let branch = nodes.get(callout.topic_id.as_str())
            .map_or(ink, |node| paint(&node.branch_color, ink));
        let custom_border = style.and_then(|style| style.border.as_deref()).and_then(canvas_hex);
        let border = custom_border.as_deref().unwrap_or(branch);
        let border_alpha = if custom_border.is_some() { 1.0 } else { BRANCH_BORDER_ALPHA };
        let body = body_rect(callout);
        let tail = tail_path(&callout.tail);
        let filter_id = format!("{prefix}-{index}");
        svg.push_str(&format!("<g data-callout-id=\"{}\">", escape_xml(&callout.topic_id)));
        let filter = if shadow(svg, &filter_id, callout.bounds, shadow_alpha) {
            format!(" filter=\"url(#{filter_id})\"")
        } else {
            String::new()
        };
        svg.push_str(&format!("<g fill=\"{fill}\" stroke=\"none\"{filter}>"));
        svg.push_str(&tail);
        svg.push_str(&body);
        svg.push_str("</g>");
        svg.push_str(&format!(
            "<g fill=\"none\" stroke=\"{border}\" stroke-opacity=\"{border_alpha}\" stroke-width=\"{BORDER_WIDTH}\">"
        ));
        svg.push_str(&tail);
        // Fill the body again before its stroke so the tail's inner seam disappears.
        svg.push_str(&format!("<g fill=\"{fill}\">"));
        svg.push_str(&body);
        svg.push_str("</g></g>");
        // Anchor each real line to the supplied text rectangle. The SVG root owns
        // font fallback; the host renderer still performs shaping for those fonts.
        svg.push_str(&format!(
            "<text fill=\"{text}\" font-size=\"{}\" font-weight=\"400\" font-style=\"normal\" text-anchor=\"start\" dominant-baseline=\"text-before-edge\" xml:space=\"preserve\">",
            callout.font_size,
        ));
        for (line_index, line) in callout_lines(&callout.text).iter().enumerate() {
            let y = callout.text_rect.y + line_index as f64 * CALLOUT_LINE_HEIGHT;
            svg.push_str(&format!(
                "<tspan x=\"{}\" y=\"{y}\">{}</tspan>",
                callout.text_rect.x, escape_xml(line),
            ));
        }
        svg.push_str("</text></g>\n");
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::layout::layout_with_assets_for_export;
    use crate::model::{Sheet, TopicStyle};
    use crate::svg_export::{export_sheet_svg, SvgExportOptions};
    use quick_xml::{events::Event, Reader};

    fn callout_markup(svg: &str) -> &str {
        svg.split_once("<g data-callout-id=")
            .expect("the public SVG export must render the visible callout").1
    }

    fn assert_well_formed(svg: &str) {
        let mut reader = Reader::from_str(svg);
        loop {
            match reader.read_event().expect("export must be well-formed XML") {
                Event::Start(element) | Event::Empty(element) => {
                    for attribute in element.attributes() {
                        attribute.expect("SVG attributes must be well-formed");
                    }
                }
                Event::Eof => break,
                _ => {}
            }
        }
    }

    #[test]
    fn public_export_preserves_multiline_text_and_callout_style() {
        let mut root = Topic::new("Owner");
        root.id = "owner \"<&".into();
        root.callout = Some("alpha & <one>\r\nsecond \"quoted\"\r第三行".into());
        root.callout_offset = Some(Point2D::new(140.0, -100.0));
        root.callout_style = Some(Box::new(TopicStyle {
            fill: Some("#123456".into()),
            border: Some("#FEDCBA".into()),
            text_color: Some("#ABCDEF".into()),
            font_size: Some(99.0),
            bold: Some(true),
            ..TopicStyle::default()
        }));
        let mut sheet = Sheet::new("Callouts", root);
        sheet.id = "sheet <&\"".into();
        let svg = export_sheet_svg(&sheet, &SvgExportOptions::default());
        assert_well_formed(&svg);
        let markup = callout_markup(&svg);
        assert!(markup.starts_with("\"owner &quot;&lt;&amp;\">"));
        assert!(markup.contains(">alpha &amp; &lt;one&gt;</tspan>"));
        assert!(markup.contains(">second &quot;quoted&quot;</tspan>"));
        assert!(markup.contains(">第三行</tspan>"));
        assert_eq!(markup.matches("<tspan ").count(), 3);
        assert!(markup.contains("fill=\"#123456\""));
        assert!(markup.contains("stroke=\"#FEDCBA\" stroke-opacity=\"1\""));
        assert!(markup.contains("fill=\"#ABCDEF\" font-size=\"11\" font-weight=\"400\""));
        assert!(!markup.contains("foreignObject"));
        assert!(!markup.contains('\r'));
    }

    #[test]
    fn public_export_accepts_native_hex_and_rejects_css_style_colors() {
        let mut root = Topic::new("Owner");
        root.callout = Some("Colors".into());
        root.callout_style = Some(Box::new(TopicStyle {
            fill: Some("12ab9f".into()),
            border: Some("red".into()),
            text_color: Some("rgb(0, 0, 0)".into()),
            ..TopicStyle::default()
        }));
        let mut sheet = Sheet::new("Colors", root);
        let layout = layout_with_assets_for_export(&sheet, false, None);
        let svg = export_sheet_svg(&sheet, &SvgExportOptions::default());
        let markup = callout_markup(&svg);
        assert!(markup.contains("fill=\"#12AB9F\""));
        let node = layout.nodes.iter().find(|node| node.id == sheet.root.id).expect("owner node");
        assert!(markup.contains(&format!("stroke=\"{}\" stroke-opacity=\"0.75\"", node.branch_color)));
        assert!(markup.contains(&format!("fill=\"{}\" font-size=\"11\"", layout.canvas_palette.callout_text)));
        sheet.root.callout_style = Some(Box::new(TopicStyle {
            fill: Some("red".into()),
            border: Some("abc".into()),
            text_color: Some("1234".into()),
            ..TopicStyle::default()
        }));
        let svg = export_sheet_svg(&sheet, &SvgExportOptions::default());
        let markup = callout_markup(&svg);
        assert!(markup.contains(&format!("fill=\"{}\"", layout.canvas_palette.callout_fill)));
        assert!(markup.contains("stroke=\"#AABBCC\" stroke-opacity=\"1\""));
        assert!(markup.contains("fill=\"#11223344\" font-size=\"11\""));
    }

    #[test]
    fn public_export_uses_resolved_callout_palette_and_shadow_appearance() {
        for (theme, dark) in [("aurora", false), ("aurora", true), ("midnight", false)] {
            let mut root = Topic::new("Owner");
            root.callout = Some("Palette".into());
            let mut sheet = Sheet::new("Palette", root);
            sheet.theme = theme.into();
            let options = SvgExportOptions { dark_mode: dark, ..SvgExportOptions::default() };
            let layout = layout_with_assets_for_export(&sheet, dark, None);
            let svg = export_sheet_svg(&sheet, &options);
            let markup = callout_markup(&svg);
            assert!(markup.contains(&format!("fill=\"{}\"", layout.canvas_palette.callout_fill)));
            assert!(markup.contains(&format!("fill=\"{}\" font-size=\"11\"", layout.canvas_palette.callout_text)));
            assert!(markup.contains("stroke-opacity=\"0.75\""));
            let alpha = if dark_paper(&layout.canvas_palette.paper) { "0.28" } else { "0.08" };
            assert!(markup.contains(&format!("flood-opacity=\"{alpha}\"")));
            assert!(markup.contains("stdDeviation=\"4\""));
            assert!(markup.contains("dy=\"1.5\""));
        }
    }

    #[test]
    fn public_export_reuses_final_geometry_and_omits_collapsed_descendants() {
        let mut hidden = Topic::new("Hidden child");
        hidden.callout = Some("hidden-callout-text".into());
        let mut root = Topic::with_children("Owner", vec![hidden]);
        root.collapsed = true;
        root.callout = Some("Visible".into());
        root.callout_offset = Some(Point2D::new(180.0, -120.0));
        let sheet = Sheet::new("Geometry", root);
        let layout = layout_with_assets_for_export(&sheet, false, None);
        assert_eq!(layout.callouts.len(), 1);
        let callout = &layout.callouts[0];
        let svg = export_sheet_svg(&sheet, &SvgExportOptions::default());
        let markup = callout_markup(&svg);
        let body = callout.body;
        assert!(markup.contains(&format!(
            "<rect x=\"{}\" y=\"{}\" width=\"{}\" height=\"{}\" rx=\"8\"/>",
            body.x, body.y, body.width, body.height,
        )));
        assert_eq!(callout.tail.len(), 3);
        let [tip, first, second] = callout.tail.as_slice() else {
            panic!("a separated manual callout must retain its shared triangle");
        };
        assert!(markup.contains(&format!(
            "M {} {} L {} {} L {} {} Z",
            tip.x, tip.y, first.x, first.y, second.x, second.y,
        )));
        assert!(markup.contains(&format!(
            "<tspan x=\"{}\" y=\"{}\">Visible</tspan>",
            callout.text_rect.x, callout.text_rect.y,
        )));
        assert_eq!(svg.matches("data-callout-id=").count(), 1);
        assert!(!svg.contains("hidden-callout-text"));
    }
}
