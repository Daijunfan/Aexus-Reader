use crate::layout::compute_sheet_layout;
use crate::model::Sheet;
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SvgExportOptions {
    pub dark_mode: bool,
    pub transparent_background: bool,
    pub padding: f64,
}

impl Default for SvgExportOptions {
    fn default() -> Self {
        Self {
            dark_mode: false,
            transparent_background: false,
            padding: 36.0,
        }
    }
}

pub fn export_sheet_svg(sheet: &Sheet, options: &SvgExportOptions) -> String {
    let layout = compute_sheet_layout(sheet, options.dark_mode);
    let min_x = layout.bounds_min_x - options.padding;
    let min_y = layout.bounds_min_y - options.padding;
    let width = (layout.bounds_max_x - layout.bounds_min_x + options.padding * 2.0).max(320.0);
    let height = (layout.bounds_max_y - layout.bounds_min_y + options.padding * 2.0).max(200.0);
    let bg = if options.dark_mode {
        "#212121"
    } else {
        "#F2F2F2"
    };

    let mut svg = String::new();
    svg.push_str(&format!(
        "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"{min_x:.1} {min_y:.1} {width:.1} {height:.1}\" width=\"{width:.0}\" height=\"{height:.0}\">\n"
    ));
    svg.push_str("<defs><style>text { font-family: -apple-system, 'PingFang SC', 'Segoe UI', sans-serif; }</style></defs>\n");
    if !options.transparent_background {
        svg.push_str(&format!(
            "<rect x=\"{min_x:.1}\" y=\"{min_y:.1}\" width=\"{width:.1}\" height=\"{height:.1}\" fill=\"{bg}\" />\n"
        ));
    }

    // Boundaries
    for b in &layout.boundaries {
        let dash = if b.line_style == "dashed" {
            " stroke-dasharray=\"6 4\""
        } else {
            ""
        };
        svg.push_str(&format!(
            "<rect x=\"{:.1}\" y=\"{:.1}\" width=\"{:.1}\" height=\"{:.1}\" rx=\"12\" fill=\"{}\" stroke=\"{}\" stroke-width=\"{:.1}\"{dash} />\n",
            b.x, b.y, b.width, b.height, b.fill_color, b.border_color, b.border_width
        ));
        if !b.title.is_empty() {
            svg.push_str(&format!(
                "<text x=\"{:.1}\" y=\"{:.1}\" font-size=\"11\" font-weight=\"600\" fill=\"{}\">{}</text>\n",
                b.x + 12.0,
                b.y - 6.0,
                b.border_color,
                escape_xml(&b.title)
            ));
        }
    }

    // Edges
    for e in &layout.edges {
        if e.points.len() < 2 {
            continue;
        }
        let d = if e.kind == "bezier" && e.points.len() == 4 {
            format!(
                "M {:.1} {:.1} C {:.1} {:.1}, {:.1} {:.1}, {:.1} {:.1}",
                e.points[0].x,
                e.points[0].y,
                e.points[1].x,
                e.points[1].y,
                e.points[2].x,
                e.points[2].y,
                e.points[3].x,
                e.points[3].y
            )
        } else {
            let mut s = format!("M {:.1} {:.1}", e.points[0].x, e.points[0].y);
            for p in &e.points[1..] {
                s.push_str(&format!(" L {:.1} {:.1}", p.x, p.y));
            }
            s
        };
        svg.push_str(&format!(
            "<path d=\"{d}\" fill=\"none\" stroke=\"{}\" stroke-width=\"{:.1}\" stroke-linecap=\"round\" stroke-linejoin=\"round\" />\n",
            e.color, e.width
        ));
    }

    // Relationships
    for r in &layout.relationships {
        svg.push_str(&format!(
            "<path d=\"M {:.1} {:.1} C {:.1} {:.1}, {:.1} {:.1}, {:.1} {:.1}\" fill=\"none\" stroke=\"{}\" stroke-width=\"{:.1}\" stroke-dasharray=\"5 4\" />\n",
            r.p0.x, r.p0.y, r.c1.x, r.c1.y, r.c2.x, r.c2.y, r.p3.x, r.p3.y, r.line_color, r.line_width
        ));
        if !r.title.is_empty() {
            let mx = (r.p0.x + r.c1.x + r.c2.x + r.p3.x) / 4.0;
            let my = (r.p0.y + r.c1.y + r.c2.y + r.p3.y) / 4.0;
            svg.push_str(&format!(
                "<text x=\"{mx:.1}\" y=\"{my:.1}\" text-anchor=\"middle\" font-size=\"11\" fill=\"{}\">{}</text>\n",
                r.line_color,
                escape_xml(&r.title)
            ));
        }
    }

    // Nodes
    for n in &layout.nodes {
        let rx = match n.shape.as_str() {
            "rectangle" => 2.0,
            "pill" | "ellipse" => n.height / 2.0,
            _ => 8.0,
        };
        svg.push_str(&format!(
            "<rect x=\"{:.1}\" y=\"{:.1}\" width=\"{:.1}\" height=\"{:.1}\" rx=\"{rx:.1}\" fill=\"{}\" stroke=\"{}\" stroke-width=\"{:.1}\" />\n",
            n.x, n.y, n.width, n.height, n.effective_fill, n.effective_border, n.border_width
        ));
        let fw = if n.bold { "600" } else { "400" };
        let tx = if n.text_alignment == "center" {
            n.x + n.width / 2.0
        } else {
            n.x + 14.0
        };
        let anchor = if n.text_alignment == "center" {
            "middle"
        } else {
            "start"
        };
        svg.push_str(&format!(
            "<text x=\"{tx:.1}\" y=\"{:.1}\" text-anchor=\"{anchor}\" font-size=\"{:.1}\" font-weight=\"{fw}\" fill=\"{}\">{}</text>\n",
            n.y + n.height / 2.0 + n.font_size * 0.36,
            n.font_size,
            n.effective_text,
            escape_xml(&n.title)
        ));
    }

    svg.push_str("</svg>\n");
    svg
}

fn escape_xml(s: &str) -> String {
    s.replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
        .replace('"', "&quot;")
}
