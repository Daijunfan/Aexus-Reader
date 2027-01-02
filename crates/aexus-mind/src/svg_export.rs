mod callouts;
mod legend;

use crate::image_asset::{image_data, ImageData, Resources};
use crate::layout::layout_with_assets_for_export;
use crate::model::{Sheet, Workbook};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;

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

/// Produce a portable, self-contained document using the same geometry as the interactive canvas.
pub fn export_sheet_svg(sheet: &Sheet, options: &SvgExportOptions) -> String {
    render_sheet(sheet, options, None, true)
}

/// Include images referenced through the workbook archive's in-memory resource table.
pub fn export_workbook_sheet_svg(
    book: &Workbook,
    sheet: &Sheet,
    options: &SvgExportOptions,
) -> String {
    render_sheet(sheet, options, Some(&book.resources), true)
}

/// A single authored page for a multi-sheet artboard or a PDF page.
/// The caller owns the outer artboard, including its white matte when the format requires it.
pub fn export_workbook_sheet_layer_svg(book: &Workbook, sheet: &Sheet, options: &SvgExportOptions) -> String {
    render_sheet(sheet, options, Some(&book.resources), false)
}

fn render_sheet(
    sheet: &Sheet,
    options: &SvgExportOptions,
    resources: Option<&Resources>,
    white_artboard: bool,
) -> String {
    let layout = layout_with_assets_for_export(sheet, options.dark_mode, resources);
    let legend_markers = legend::collect_legend_markers(sheet);
    let legend_extra = legend::extra_height(&legend_markers);
    let padding = options.padding.max(0.0);
    let min_x = layout.bounds_min_x - padding;
    let min_y = layout.bounds_min_y - padding;
    let min_legend_w = if legend_markers.is_empty() {
        1.0
    } else {
        legend::LEGEND_CARD_WIDTH + padding * 2.0
    };
    let width = (layout.bounds_max_x - min_x + padding).max(min_legend_w);
    let height = (layout.bounds_max_y - min_y + padding + legend_extra).max(1.0);
    let bg = paint(&layout.canvas_palette.paper, "white");
    let ink = paint(&layout.canvas_palette.ink, "currentColor");
    let mut svg = format!("<svg xmlns=\"http://www.w3.org/2000/svg\" xmlns:xlink=\"http://www.w3.org/1999/xlink\" width=\"{width:.2}\" height=\"{height:.2}\" viewBox=\"{min_x:.2} {min_y:.2} {width:.2} {height:.2}\" font-family=\"-apple-system,Segoe UI,PingFang SC,Microsoft YaHei,sans-serif\"><title>{}</title>\n", escape_xml(&sheet.title));
    if !options.transparent_background {
        if white_artboard {
            svg.push_str(&format!("<rect x=\"{min_x}\" y=\"{min_y}\" width=\"{width}\" height=\"{height}\" fill=\"#FFFFFF\"/>\n"));
        }
        svg.push_str(&format!("<rect x=\"{min_x}\" y=\"{min_y}\" width=\"{width}\" height=\"{height}\" fill=\"{bg}\"/>\n"));
    }
    for b in &layout.boundaries {
        let radius = if b.shape == "rectangle" { 0 } else { 12 };
        svg.push_str(&format!("<rect x=\"{}\" y=\"{}\" width=\"{}\" height=\"{}\" rx=\"{radius}\" fill=\"{}\" stroke=\"{}\" stroke-width=\"{}\" {}/>\n",
            b.x,b.y,b.width,b.height,paint(&b.fill_color,"none"),paint(&b.border_color,ink),b.border_width,dash(&b.line_style)));
        if !b.title.trim().is_empty() {
            let lines = split_title_lines(b.title.trim());
            let x = b.x + 6.0;
            let line_height = 14.0;
            let width = lines.iter().map(|line| measure(line, 11.0)).fold(0.0_f64, f64::max) + 12.0;
            let height = (lines.len() as f64 * line_height + 5.0).max(19.0);
            let rect_y = b.y - height - 2.0;
            svg.push_str(&format!(
                "<rect x=\"{x}\" y=\"{rect_y}\" width=\"{width}\" height=\"{height}\" rx=\"4\" fill=\"{}\"/>",
                paint(&b.border_color, ink)
            ));
            push_multiline_text(
                &mut svg,
                &lines,
                x + 6.0,
                rect_y + 13.0,
                line_height,
                &format!("font-size=\"11\" font-weight=\"600\" fill=\"{ink}\""),
            );
        }
    }
    let geometry=crate::structure_geometry::compute(&layout,sheet.options.compact);
    let by_id:HashMap<_,_>=layout.nodes.iter().map(|n|(n.id.as_str(),n)).collect();
    for d in &geometry.decorations {
        let color=by_id.get(d.owner.as_str()).map(|n|paint(&n.branch_color,ink)).unwrap_or(ink);
        if let Some(r)=d.rect {
            svg.push_str(&format!("<rect x=\"{}\" y=\"{}\" width=\"{}\" height=\"{}\" stroke=\"{color}\" fill=\"none\" stroke-width=\"1\"/>\n",r.x,r.y,r.width,r.height));
        }
        if d.points.len()>=2{
            let coords=d.points.iter().map(|p|format!("{},{}",p.x,p.y)).collect::<Vec<_>>().join(" ");
            svg.push_str(&format!("<polyline points=\"{coords}\" fill=\"none\" stroke=\"{color}\" stroke-width=\"1.5\" stroke-linecap=\"round\" stroke-linejoin=\"round\"/>\n"));
        }
    }
    for path in &geometry.connections {
        let e=&layout.edges[path.edge_index];
        let Some(first) = path.points.first() else {
            continue;
        };
        let color = paint(&e.color, ink);
        if e.tapered && dash(&e.dash).is_empty() {
            if let Some(outline) = tapered_branch(e) {
                svg.push_str(&format!("<path d=\"{outline}\" fill=\"{color}\"/>\n"));
                continue;
            }
        }
        let mut d = format!("M {} {}", first.x, first.y);
        if path.kind == "cubic" && path.points.len() == 4 {
            d.push_str(" C");
            for p in &path.points[1..] {
                d.push_str(&format!(" {} {}", p.x, p.y));
            }
        } else {
            for p in &path.points[1..] {
                d.push_str(&format!(" L {} {}", p.x, p.y));
            }
        }
        svg.push_str(&format!("<path d=\"{d}\" fill=\"none\" stroke=\"{color}\" stroke-width=\"{}\" {} stroke-linecap=\"round\" stroke-linejoin=\"round\"/>\n",e.width,dash(&e.dash)));
    }
    for r in &layout.relationships {
        let color = paint(&r.line_color, ink);
        svg.push_str(&format!("<path d=\"M {} {} C {} {},{} {},{} {}\" fill=\"none\" stroke=\"{color}\" stroke-width=\"{}\" {}/>\n",
            r.p0.x,r.p0.y,r.c1.x,r.c1.y,r.c2.x,r.c2.y,r.p3.x,r.p3.y,r.line_width,dash(&r.line_style)));
        arrow(&mut svg, &r.start_arrow, r.p0, r.c1, color);
        arrow(&mut svg, &r.end_arrow, r.p3, r.c2, color);
        if !r.title.is_empty() {
            let x = (r.p0.x + 3.0 * r.c1.x + 3.0 * r.c2.x + r.p3.x) / 8.0;
            let y = (r.p0.y + 3.0 * r.c1.y + 3.0 * r.c2.y + r.p3.y) / 8.0;
            let lines = split_title_lines(&r.title);
            let line_height = 14.0;
            let w = lines.iter().map(|line| measure(line, 11.0)).fold(0.0_f64, f64::max) + 14.0;
            let h = (lines.len() as f64 * line_height + 7.0).max(21.0);
            let rect_y = y - h / 2.0;
            let first_y = rect_y + (h - lines.len() as f64 * line_height) / 2.0 + 11.0;
            svg.push_str(&format!(
                "<rect x=\"{}\" y=\"{rect_y}\" width=\"{w}\" height=\"{h}\" rx=\"4\" fill=\"{bg}\" stroke=\"{color}\"/>",
                x - w / 2.0
            ));
            push_multiline_text(
                &mut svg,
                &lines,
                x,
                first_y,
                line_height,
                &format!("text-anchor=\"middle\" font-size=\"11\" fill=\"{ink}\""),
            );
        }
    }
    for s in &layout.summaries {
        let horizontal = s.is_horizontal();
        let base_shape = s.brace_shape.strip_suffix(":h").unwrap_or(&s.brace_shape);
        let lines = split_title_lines(&s.title);
        let summary_line_height = 15.0;
        let summary_first_y = s.label_y - (lines.len().saturating_sub(1) as f64 * summary_line_height) / 2.0;
        if horizontal {
            let y = s.brace_x;
            let left = s.brace_y1;
            let right = s.brace_y2;
            let mid = (left + right) / 2.0;
            let step = if s.label_y >= y { 8.0 } else { -8.0 };
            let a = y + step;
            let b = a + step;
            let path = match base_shape {
                "square" | "bracket" => format!("M {left} {y} V {a} H {right} V {y} M {mid} {a} V {b}"),
                "angled" | "angle" => format!("M {left} {y} L {mid} {b} L {right} {y}"),
                "round" => format!("M {left} {y} Q {mid} {b} {right} {y}"),
                _ => format!(
                    "M {left} {y} Q {left} {a} {} {a} T {mid} {b} Q {mid} {a} {} {a} T {right} {y}",
                    (left + mid) / 2.0,
                    (mid + right) / 2.0
                ),
            };
            svg.push_str(&format!("<path d=\"{path}\" fill=\"none\" stroke=\"{}\"/>", paint(&s.line_color, ink)));
            push_multiline_text(
                &mut svg,
                &lines,
                s.label_x,
                summary_first_y,
                summary_line_height,
                &format!("text-anchor=\"middle\" font-size=\"12\" fill=\"{ink}\""),
            );
            continue;
        }
        let x = s.brace_x;
        let top = s.brace_y1;
        let bottom = s.brace_y2;
        let mid = (top + bottom) / 2.0;
        let step = if s.label_x >= x { 8.0 } else { -8.0 };
        let a = x + step;
        let b = a + step;
        let path = match base_shape {
            "square" => format!("M {x} {top} H {a} V {bottom} H {x}"),
            "angled" => format!("M {x} {top} L {a} {mid} L {x} {bottom}"),
            "round" => format!("M {x} {top} Q {b} {mid} {x} {bottom}"),
            _ => format!(
                "M {x} {top} Q {a} {top} {a} {} T {b} {mid} Q {a} {mid} {a} {} T {x} {bottom}",
                (top + mid) / 2.0,
                (mid + bottom) / 2.0
            ),
        };
        let anchor = if step > 0.0 { "start" } else { "end" };
        svg.push_str(&format!("<path d=\"{path}\" fill=\"none\" stroke=\"{}\"/>", paint(&s.line_color, ink)));
        push_multiline_text(
            &mut svg,
            &lines,
            s.label_x,
            summary_first_y,
            summary_line_height,
            &format!("text-anchor=\"{anchor}\" font-size=\"12\" fill=\"{ink}\""),
        );
    }
    let mut stack: Vec<_> = std::iter::once(&sheet.root)
        .chain(&sheet.floating)
        .collect();
    let mut topics = HashMap::new();
    while let Some(topic) = stack.pop() {
        topics.insert(topic.id.as_str(), topic);
        if !topic.collapsed {
            stack.extend(&topic.children);
        }
    }
    // Multiple topics can refer to the same large archive image. Embed the bytes once.
    let mut symbols = HashMap::new();
    for n in &layout.nodes {
        let topic = topics.get(n.id.as_str()).copied();
        let family = topic
            .and_then(|t| t.style.font_name.as_deref())
            .or(sheet.global_font.as_deref());
        let symbol = n
            .image_rect
            .and_then(|_| image_data(topic?, resources))
            .and_then(|asset| embed_image(&mut svg, &mut symbols, asset));
        node(&mut svg, n, family, symbol, ink);
    }
    callouts::render(&mut svg, &layout, &topics, &by_id);
    legend::render(
        &mut svg,
        &legend_markers,
        &legend::LegendFrame {
            min_x,
            min_y,
            height,
            padding,
            bg,
            ink,
            transparent: options.transparent_background,
        },
    );
    svg.push_str("</svg>\n");
    svg
}

fn embed_image<'a>(
    svg: &mut String,
    symbols: &mut HashMap<&'a str, usize>,
    asset: ImageData<'a>,
) -> Option<usize> {
    if let Some(&id) = symbols.get(asset.encoded) {
        return Some(id);
    }
    // Only base64 characters may enter an SVG attribute. Resource paths and URLs never do.
    let body = asset.encoded.trim_end_matches('=');
    if !asset.encoded.as_bytes().chunks_exact(4).remainder().is_empty()
        || asset.encoded.len() - body.len() > 2
        || !body
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, b'+' | b'/'))
    {
        return None;
    }
    let id = symbols.len();
    symbols.insert(asset.encoded, id);
    let (width, height) = (asset.width, asset.height);
    svg.push_str(&format!("<defs><symbol id=\"image-{id}\" viewBox=\"0 0 {width} {height}\" preserveAspectRatio=\"xMidYMid meet\"><image width=\"{width}\" height=\"{height}\" xlink:href=\"data:{};base64,", asset.mime));
    svg.push_str(asset.encoded);
    svg.push_str("\"/></symbol></defs>\n");
    Some(id)
}

fn tapered_branch(edge: &crate::LayoutEdge) -> Option<String> {
    use crate::Point2D;
    let points = if let [a, b, c, d] = edge.points.as_slice() {
        if edge.kind == "bezier" {
            (0..=24)
                .map(|i| {
                    let t = f64::from(i) / 24.0;
                    let u = 1.0 - t;
                    Point2D::new(
                        u * u * u * a.x
                            + 3.0 * u * u * t * b.x
                            + 3.0 * u * t * t * c.x
                            + t * t * t * d.x,
                        u * u * u * a.y
                            + 3.0 * u * u * t * b.y
                            + 3.0 * u * t * t * c.y
                            + t * t * t * d.y,
                    )
                })
                .collect()
        } else {
            edge.points.clone()
        }
    } else {
        edge.points.clone()
    };
    if points.len() < 2 {
        return None;
    }
    let mut top = Vec::with_capacity(points.len());
    let mut bottom = Vec::with_capacity(points.len());
    for (i, p) in points.iter().enumerate() {
        let before = &points[i.saturating_sub(1)];
        let after = &points[(i + 1).min(points.len() - 1)];
        let dx = after.x - before.x;
        let dy = after.y - before.y;
        let length = dx.hypot(dy);
        if length < 1e-6 {
            continue;
        }
        let t = i as f64 / (points.len() - 1) as f64;
        let width = (edge.width * (1.8 * (1.0 - t) + 0.22 * t)).max(0.2);
        top.push(Point2D::new(
            p.x - dy * width / length,
            p.y + dx * width / length,
        ));
        bottom.push(Point2D::new(
            p.x + dy * width / length,
            p.y - dx * width / length,
        ));
    }
    if top.len() < 2 {
        return None;
    }
    let mut path = String::new();
    for (i, p) in top.iter().chain(bottom.iter().rev()).enumerate() {
        path.push_str(&format!(
            "{} {:.2} {:.2} ",
            if i == 0 { "M" } else { "L" },
            p.x,
            p.y
        ));
    }
    path.push('Z');
    Some(path)
}

fn node(
    svg: &mut String,
    n: &crate::layout::LayoutNode,
    family: Option<&str>,
    image_id: Option<usize>,
    ink: &str,
) {
    let w = n.width;
    let h = n.height;
    let fill = paint(&n.effective_fill, "none");
    let text = paint(&n.effective_text, ink);
    let border = paint(&n.effective_border, "none");
    svg.push_str(&format!("<g transform=\"translate({} {})\"><title>{}</title><g fill=\"{fill}\" fill-opacity=\"{}\" stroke=\"{border}\" stroke-width=\"{}\" {}>",n.x,n.y,escape_xml(&n.title),n.fill_opacity.clamp(0.0,1.0),n.border_width,dash(&n.border_dash)));
    let mid = w * 0.5;
    let cy = h * 0.5;
    let cut = (h * 0.25).min(w * 0.2);
    match n.shape.to_ascii_lowercase().as_str() {
        "none" | "text" | "plaintext" => {}
        "ellipse" | "oval" | "circle" => svg.push_str(&format!("<ellipse cx=\"{mid}\" cy=\"{cy}\" rx=\"{mid}\" ry=\"{cy}\"/>")),
        "diamond" | "rhombus" => svg.push_str(&format!("<path d=\"M {mid} 0 L {w} {cy} {mid} {h} 0 {cy} Z\"/>")),
        "parallelogram" => svg.push_str(&format!("<path d=\"M {cut} 0 H {w} L {} {h} H 0 Z\"/>",w-cut)),
        "hexagon" => svg.push_str(&format!("<path d=\"M {cut} 0 H {} L {w} {cy} {} {h} H {cut} L 0 {cy} Z\"/>",w-cut,w-cut)),
        "underline" | "line" => svg.push_str(&format!("<path d=\"M 0 {h} H {w}\"/>")),
        "bracket" => svg.push_str(&format!("<path d=\"M {cut} 0 H 0 V {h} H {cut} M {} 0 H {w} V {h} H {}\" fill=\"none\"/>",w-cut,w-cut)),
        "callout" | "speech" => svg.push_str(&format!("<path d=\"M 0 0 H {w} V {} H {} l -8 7 v -7 H 0 Z\"/>",h-7.0,cut+12.0)),
        "cloud" => svg.push_str(&format!("<svg width=\"{w}\" height=\"{h}\" viewBox=\"0 0 100 100\" preserveAspectRatio=\"none\"><path vector-effect=\"non-scaling-stroke\" d=\"M9 68 C-2 68 -2 21 15 21 C13 -1 31 -3 38 12 C43 -2 58 -3 65 12 C72 -3 89 1 87 21 C104 20 103 62 92 69 C96 91 78 101 68 89 C62 103 45 102 40 89 C31 102 9 98 9 68 Z\"/></svg>")),
        shape => {
            let radius = match shape { "rectangle" | "rect" | "square" => 0.0, "pill" | "capsule" => cy, _ => 8.0 };
            svg.push_str(&format!("<rect width=\"{w}\" height=\"{h}\" rx=\"{radius}\"/>"));
        }
    }
    svg.push_str("</g>");
    if let (Some(image), Some(id)) = (n.image_rect, image_id) {
        svg.push_str(&format!(
            "<use x=\"{}\" y=\"{}\" width=\"{}\" height=\"{}\" xlink:href=\"#image-{id}\"/>",
            image.x, image.y, image.width, image.height
        ));
    }
    let content = n.text_content_rect;
    let (w, h, padding) = if let Some(area) = content {
        svg.push_str(&format!(
            "<svg x=\"{}\" y=\"{}\" width=\"{}\" height=\"{}\" overflow=\"hidden\">",
            area.x, area.y, area.width, area.height
        ));
        (area.width, area.height, 0.0)
    } else {
        (w, h, 10.0)
    };
    let mid = w / 2.0;
    let cy = h / 2.0;
    let badges: Vec<_> = n
        .labels
        .iter()
        .chain(n.markers.iter())
        .map(String::as_str)
        .collect();
    let gutter = if n.has_source { 16.0 } else { 0.0 };
    let available = (w - 2.0 * padding - gutter).max(n.font_size);
    let (anchor, x) = match n.text_alignment.as_str() {
        "right" => ("end", w - padding - gutter),
        "center" => ("middle", (w - gutter) / 2.0),
        _ => ("start", padding),
    };
    let font = n.font_size.clamp(6.0, 144.0);
    let title_scale = n.title_width_scale.unwrap_or(1.0);
    let title_font = font * title_scale;
    let title_transform = if n.title_width_scale.is_some() {
        format!(" transform=\"translate({x} 0) scale({title_scale} 1) translate({} 0)\"", -x)
    } else { String::new() };
    let line_height = font * 1.24;
    let equation = n.equation.as_deref().filter(|s| !s.is_empty());
    let badge_height = if badges.is_empty() { 0.0 } else { 17.0 };
    let equation_height = if equation.is_some() { font + 8.0 } else { 0.0 };
    let metadata = badge_height + equation_height;
    let lines = wrap(
        &n.title,
        title_font,
        available,
        ((h - metadata - 4.0) / line_height).floor().clamp(1.0, 8.0) as usize,
    );
    let top = (h - metadata - lines.len() as f64 * line_height) / 2.0 + font;
    let weight = if n.bold { "700" } else { "400" };
    let italic = if n.italic { "italic" } else { "normal" };
    let decoration = match (n.underline, n.strikethrough) {
        (true, true) => "underline line-through",
        (true, false) => "underline",
        (false, true) => "line-through",
        _ => "none",
    };
    let family = family
        .map(|f| format!(" font-family=\"{}\"", escape_xml(f)))
        .unwrap_or_default();
    svg.push_str(&format!("<text text-anchor=\"{anchor}\" fill=\"{text}\" font-size=\"{font}\" font-weight=\"{weight}\" font-style=\"{italic}\" text-decoration=\"{decoration}\"{family}{title_transform}>"));
    for (i, line) in lines.iter().enumerate() {
        svg.push_str(&format!(
            "<tspan x=\"{x}\" y=\"{}\">{}</tspan>",
            top + i as f64 * line_height,
            escape_xml(line)
        ));
    }
    svg.push_str("</text>");
    if let Some(equation) = equation {
        let lines = wrap(equation, font * 0.87, w - 16.0, 1);
        if let Some(line) = lines.first() {
            svg.push_str(&format!("<text x=\"{mid}\" y=\"{}\" text-anchor=\"middle\" font-family=\"Cambria Math,STIX Two Math,serif\" font-style=\"italic\" font-size=\"{}\" fill=\"{text}\">{}</text>",h-badge_height-5.0,font*0.87,escape_xml(line)));
        }
    }
    let mut x = padding;
    for badge in badges {
        let width = measure(badge, 10.0) + 9.0;
        if x + width > w {
            break;
        }
        svg.push_str(&format!("<rect x=\"{x}\" y=\"{}\" width=\"{width}\" height=\"14\" rx=\"4\" fill=\"{text}\" opacity=\".12\"/><text x=\"{}\" y=\"{}\" font-size=\"10\" fill=\"{text}\">{}</text>",h-19.0,x+4.0,h-8.0,escape_xml(badge)));
        x += width + 3.0;
    }
    if n.has_source {
        svg.push_str(&format!("<path transform=\"translate({} {})\" d=\"M1 0 H7 L10 3 V11 H1 Z M7 0 V3 H10 M3 6 H8 M3 8 H7\" fill=\"none\" stroke=\"{text}\"/>",w-15.0,cy-6.0));
    }
    if let Some(progress) = n.task_progress {
        let length = (w - 12.0) * f64::from(progress.clamp(0, 100)) / 100.0;
        svg.push_str(&format!(
            "<path d=\"M6 {} h{length}\" stroke=\"{text}\" stroke-width=\"2\"/>",
            h - 3.0
        ));
    }
    if content.is_some() {
        svg.push_str("</svg>");
    }
    svg.push_str("</g>\n");
}

fn split_title_lines(title: &str) -> Vec<&str> {
    title
        .split('\n')
        .map(|line| line.trim_end_matches('\r'))
        .collect()
}

fn push_multiline_text(
    svg: &mut String,
    lines: &[&str],
    x: f64,
    first_y: f64,
    line_height: f64,
    attrs: &str,
) {
    if lines.len() <= 1 {
        let text = lines.first().copied().unwrap_or("");
        svg.push_str(&format!(
            "<text x=\"{x}\" y=\"{first_y}\" {attrs}>{}</text>\n",
            escape_xml(text)
        ));
    } else {
        svg.push_str(&format!("<text {attrs}>"));
        for (i, line) in lines.iter().enumerate() {
            svg.push_str(&format!(
                "<tspan x=\"{x}\" y=\"{}\">{}</tspan>",
                first_y + i as f64 * line_height,
                escape_xml(line)
            ));
        }
        svg.push_str("</text>\n");
    }
}

fn char_width(c: char, font: f64) -> f64 {
    if c.is_ascii() {
        font * 0.56
    } else {
        font
    }
}

fn measure(text: &str, font: f64) -> f64 {
    text.chars().map(|c| char_width(c, font)).sum()
}

fn wrap(title: &str, font: f64, limit: f64, max: usize) -> Vec<String> {
    let mut lines = vec![String::new()];
    let mut width = 0.0;
    for c in title.chars() {
        let advance = char_width(c, font);
        if c == '\n' || (width > 0.0 && width + advance > limit) {
            if lines.len() == max {
                if let Some(last) = lines.last_mut() {
                    while !last.is_empty() && measure(last, font) + font > limit {
                        last.pop();
                    }
                    last.push('…');
                }
                break;
            }
            lines.push(String::new());
            width = 0.0;
            if c == '\n' {
                continue;
            }
        }
        if let Some(line) = lines.last_mut() {
            line.push(c);
        }
        width += advance;
    }
    lines
}

fn arrow(svg: &mut String, style: &str, p: crate::Point2D, c: crate::Point2D, color: &str) {
    let angle = (p.y - c.y).atan2(p.x - c.x).to_degrees();
    let element = match style {
        "" | "none" => return,
        "circle" | "dot" => "<circle cx=\"-3\" r=\"3\"/>",
        "diamond" => "<path d=\"M0 0 L-4 -3 -8 0 -4 3Z\"/>",
        _ => "<path d=\"M0 0 L-8 -3 -6 0 -8 3Z\"/>",
    };
    svg.push_str(&format!(
        "<g transform=\"translate({} {}) rotate({angle})\" fill=\"{color}\">{element}</g>",
        p.x, p.y
    ));
}

fn dash(style: &str) -> &'static str {
    match style {
        "dash" | "dashed" => "stroke-dasharray=\"6 4\"",
        "dot" | "dotted" => "stroke-dasharray=\"1 3\"",
        _ => "",
    }
}

fn paint<'a>(input: &'a str, fallback: &'a str) -> &'a str {
    let value = input.trim();
    let hex = value.strip_prefix('#').is_some_and(|digits| {
        matches!(digits.len(), 3 | 4 | 6 | 8) && digits.bytes().all(|b| b.is_ascii_hexdigit())
    });
    let rgb = ["rgb(", "rgba(", "hsl(", "hsla("].iter().any(|prefix| {
        value
            .strip_prefix(*prefix)
            .and_then(|s| s.strip_suffix(')'))
            .is_some_and(|args| {
                args.bytes()
                    .all(|b| b.is_ascii_digit() || b".,% -+/".contains(&b))
            })
    });
    if hex || rgb || (!value.is_empty() && value.bytes().all(|b| b.is_ascii_alphabetic())) {
        value
    } else {
        fallback
    }
}

/// Escape XML text and attributes while retaining tab, carriage return, and newline controls.
pub fn escape_xml(value: &str) -> String {
    value
        .chars()
        .filter(|c| !c.is_control() || matches!(c, '\t' | '\r' | '\n'))
        .collect::<String>()
        .replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
        .replace('"', "&quot;")
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::model::{Boundary, Relationship};

    #[test]
    fn svg_export_wraps_multiline_boundary_and_relationship_titles_with_tspan() {
        let mut sheet = Sheet::blank_mind_map("Multiline", "Root");
        let a = sheet.root.children[0].id.clone();
        let b = sheet.root.children[1].id.clone();
        sheet
            .boundaries
            .push(Boundary::new(vec![a.clone(), b.clone()], "Group Line 1\nGroup Line 2"));
        sheet
            .relationships
            .push(Relationship::new(&a, &b, "Rel Line 1\nRel Line 2\nRel Line 3"));

        let svg = export_sheet_svg(&sheet, &SvgExportOptions::default());
        assert!(svg.contains(">Group Line 1</tspan><tspan"));
        assert!(svg.contains(">Group Line 2</tspan></text>"));
        assert!(svg.contains(">Rel Line 1</tspan><tspan"));
        assert!(svg.contains(">Rel Line 2</tspan><tspan"));
        assert!(svg.contains(">Rel Line 3</tspan></text>"));
        assert!(svg.contains("height=\"33\"")); // 2 * 14 + 5 for boundary
        assert!(svg.contains("height=\"49\"")); // 3 * 14 + 7 for relationship
    }
}
