//! SVG marker legend rendering matching Swift MindMapCodec Export.swift:1576-1592 & 2176-2197.

use super::escape_xml;
use crate::model::{Sheet, Topic};
use std::collections::HashSet;

pub const LEGEND_CARD_WIDTH: f64 = 168.0;

pub fn collect_legend_markers(sheet: &Sheet) -> Vec<String> {
    if !sheet.show_legend {
        return Vec::new();
    }
    let mut seen = HashSet::new();
    let mut markers = Vec::new();
    fn visit(topic: &Topic, seen: &mut HashSet<String>, markers: &mut Vec<String>) {
        for marker in &topic.markers {
            if seen.insert(marker.clone()) {
                markers.push(marker.clone());
                if markers.len() >= 12 {
                    return;
                }
            }
        }
        for child in &topic.children {
            visit(child, seen, markers);
            if markers.len() >= 12 {
                return;
            }
        }
    }
    visit(&sheet.root, &mut seen, &mut markers);
    if markers.len() < 12 {
        for floating in &sheet.floating {
            visit(floating, &mut seen, &mut markers);
            if markers.len() >= 12 {
                break;
            }
        }
    }
    markers
}

pub fn extra_height(markers: &[String]) -> f64 {
    if markers.is_empty() {
        0.0
    } else {
        20.0 + 22.0 + (markers.len() as f64) * 20.0 + 20.0
    }
}

pub fn display_name(id: &str) -> String {
    let lower = id.to_ascii_lowercase();
    if let Some(rest) = lower.strip_prefix("priority-") {
        if let Ok(n) = rest.parse::<u32>() {
            return format!("Priority {n}");
        }
    }
    match lower.as_str() {
        "task-start" | "task-0" => "Task 0%".to_owned(),
        "task-quarter" | "task-1" => "Task 25%".to_owned(),
        "task-half" | "task-2" => "Task 50%".to_owned(),
        "task-3quar" | "task-3" => "Task 75%".to_owned(),
        "task-done" | "task-4" => "Task Done".to_owned(),
        "symbol-check" => "Check".to_owned(),
        "symbol-cross" => "Cross".to_owned(),
        "symbol-question" | "question" => "Question".to_owned(),
        "symbol-info" => "Info".to_owned(),
        "symbol-warning" | "warning" => "Warning".to_owned(),
        _ => lower
            .split('-')
            .filter(|part| !part.is_empty())
            .map(|part| {
                let mut chars = part.chars();
                match chars.next() {
                    Some(first) => format!("{}{}", first.to_ascii_uppercase(), chars.as_str()),
                    None => String::new(),
                }
            })
            .collect::<Vec<_>>()
            .join(" "),
    }
}

fn marker_svg_glyph(id: &str) -> String {
    const TONES: [&str; 9] = [
        "#E94E50", "#F38B39", "#F5BE3C", "#42B77A", "#4C91EA", "#9C72DF", "#8B95A5", "#728094",
        "#728094",
    ];
    let lower = id.to_ascii_lowercase();
    let key = match lower.as_str() {
        "star-yellow" => "star",
        "smiley" => "smiley-smile",
        "question" => "symbol-question",
        "warning" => "symbol-warning",
        "task-3quarter" | "task-three-quarter" | "task-3" => "task-3quar",
        "task-0" => "task-start",
        "task-1" => "task-quarter",
        "task-2" => "task-half",
        "task-4" | "task-complete" | "task-completed" => "task-done",
        "task-1eighth" => "task-1oct",
        "task-3eighth" => "task-3oct",
        "task-5eighth" => "task-5oct",
        "task-7eighth" => "task-7oct",
        "symbol-right" => "symbol-check",
        "symbol-wrong" => "symbol-cross",
        other => other,
    };

    if let Some(num_str) = key.strip_prefix("priority-") {
        if let Ok(n) = num_str.parse::<usize>() {
            if (1..=9).contains(&n) {
                let fill = TONES[n - 1];
                return format!(
                    "<circle cx=\"10\" cy=\"10\" r=\"8.2\" fill=\"{fill}\"/>\
                     <text x=\"10\" y=\"13.8\" text-anchor=\"middle\" font-size=\"11.5\" font-weight=\"600\" fill=\"#FFFFFF\">{n}</text>"
                );
            }
        }
    }

    const PROGRESS: [&str; 9] = [
        "task-start",
        "task-1oct",
        "task-quarter",
        "task-3oct",
        "task-half",
        "task-5oct",
        "task-3quar",
        "task-7oct",
        "task-done",
    ];
    if let Some(step) = PROGRESS.iter().position(|&k| k == key) {
        if step == 8 {
            return "<circle cx=\"10\" cy=\"10\" r=\"8.2\" fill=\"#46B780\"/>\
                    <path d=\"M5.8 10.2 L8.6 13 L14.2 7.2\" fill=\"none\" stroke=\"#FFFFFF\" stroke-width=\"1.8\" stroke-linecap=\"round\" stroke-linejoin=\"round\"/>"
                .to_owned();
        }
        let body = if step == 0 {
            "<path d=\"M8.2 6.5 L13.1 10 L8.2 13.5 Z\" fill=\"#46B780\"/>".to_owned()
        } else {
            let angle = -std::f64::consts::FRAC_PI_2 + (step as f64) * std::f64::consts::FRAC_PI_4;
            let ex = 10.0 + 6.1 * angle.cos();
            let ey = 10.0 + 6.1 * angle.sin();
            let large_arc = if step > 4 { 1 } else { 0 };
            format!(
                "<path d=\"M10 10 L10 3.9 A6.1 6.1 0 {large_arc} 1 {ex:.2} {ey:.2} Z\" fill=\"#46B780\"/>"
            )
        };
        return format!(
            "<circle cx=\"10\" cy=\"10\" r=\"7.3\" fill=\"#46B780\" fill-opacity=\"0.08\" stroke=\"#46B780\" stroke-width=\"1.45\"/>{body}"
        );
    }

    if let Some(color_name) = key.strip_prefix("flag-") {
        let fill = match color_name {
            "red" => "#E94E50",
            "orange" => "#F38B39",
            "yellow" => "#F5BE3C",
            "green" => "#42B77A",
            "blue" => "#4C91EA",
            "purple" => "#9C72DF",
            _ => "#8291A8",
        };
        return format!(
            "<circle cx=\"10\" cy=\"10\" r=\"8.2\" fill=\"{fill}\"/>\
             <path d=\"M6.4 5.2 Q8.4 4.6 10.2 5.6 Q12.2 6.2 14 5.2 V11.2 Q12.2 12.2 10.2 11.6 Q8.4 10.6 6.4 11.2 Z\" fill=\"#FFFFFF\"/>\
             <path d=\"M6.1 5 V15.1\" fill=\"none\" stroke=\"#FFFFFF\" stroke-width=\"1.25\" stroke-linecap=\"round\"/>"
        );
    }

    if key == "star" || key.starts_with("star-") {
        let fill = match key.strip_prefix("star-") {
            Some("red") => "#E94E50",
            Some("blue") => "#4C91EA",
            Some("green") => "#42B77A",
            Some("purple") => "#9C72DF",
            _ => "#F5BE3C",
        };
        return format!(
            "<circle cx=\"10\" cy=\"10\" r=\"8.2\" fill=\"{fill}\"/>\
             <polygon points=\"10,4.5 11.5,8 15.3,8.3 12.4,10.8 13.3,14.5 10,12.5 6.7,14.5 7.6,10.8 4.7,8.3 8.5,8\" fill=\"#FFFFFF\"/>"
        );
    }

    let arrow_angle = match key {
        "arrow-right" => Some(0),
        "arrow-up" => Some(-90),
        "arrow-down" => Some(90),
        "arrow-left" => Some(180),
        "arrow-up-right" => Some(-45),
        "arrow-down-right" => Some(45),
        _ => None,
    };
    if let Some(angle) = arrow_angle {
        return format!(
            "<g transform=\"rotate({angle} 10 10)\"><path d=\"M2.7 8 H10.3 V4.6 Q10.3 3.8 11.2 4.2 L17.2 9.4 Q18 10 17.2 10.6 L11.2 15.8 Q10.3 16.2 10.3 15.4 V12 H2.7 Z\" fill=\"#4C91EA\"/></g>"
        );
    }

    if key.starts_with("smiley-") {
        let brows = if key == "smiley-angry" {
            "<path d=\"M5.1 5.6 L7.7 6.6 M12.3 6.6 L14.9 5.6\" fill=\"none\" stroke=\"#694D22\" stroke-width=\"1.1\" stroke-linecap=\"round\"/>"
        } else {
            ""
        };
        let mouth = match key {
            "smiley-laugh" => "<path d=\"M5.7 10.8 H14.3 Q10 19 5.7 10.8 Z\" fill=\"#694D22\"/>",
            "smiley-surprise" => "<ellipse cx=\"10\" cy=\"12.55\" rx=\"1.6\" ry=\"2.15\" fill=\"#694D22\"/>",
            "smiley-neutral" => "<path d=\"M6.8 12.7 H13.2\" fill=\"none\" stroke=\"#694D22\" stroke-width=\"1.35\" stroke-linecap=\"round\"/>",
            "smiley-sad" | "smiley-angry" => "<path d=\"M6.7 13.8 Q10 9.5 13.3 13.8\" fill=\"none\" stroke=\"#694D22\" stroke-width=\"1.35\" stroke-linecap=\"round\"/>",
            _ => "<path d=\"M6.5 11.2 Q10 16.4 13.5 11.2\" fill=\"none\" stroke=\"#694D22\" stroke-width=\"1.35\" stroke-linecap=\"round\"/>",
        };
        return format!(
            "<circle cx=\"10\" cy=\"10\" r=\"8.2\" fill=\"#F5BE3C\"/>\
             <circle cx=\"6.4\" cy=\"7.3\" r=\"0.9\" fill=\"#694D22\"/>\
             <circle cx=\"13.6\" cy=\"7.3\" r=\"0.9\" fill=\"#694D22\"/>{brows}{mouth}"
        );
    }

    match key {
        "symbol-check" => "<circle cx=\"10\" cy=\"10\" r=\"8.2\" fill=\"#46B780\"/><path d=\"M5.8 10.2 L8.6 13 L14.2 7.2\" fill=\"none\" stroke=\"#FFFFFF\" stroke-width=\"1.8\" stroke-linecap=\"round\" stroke-linejoin=\"round\"/>".to_owned(),
        "symbol-cross" => "<circle cx=\"10\" cy=\"10\" r=\"8.2\" fill=\"#E94E50\"/><path d=\"M6.8 6.8 L13.2 13.2 M13.2 6.8 L6.8 13.2\" fill=\"none\" stroke=\"#FFFFFF\" stroke-width=\"1.8\" stroke-linecap=\"round\"/>".to_owned(),
        "symbol-question" => "<circle cx=\"10\" cy=\"10\" r=\"8.2\" fill=\"#4594E8\"/><text x=\"10\" y=\"14\" text-anchor=\"middle\" font-size=\"12\" font-weight=\"600\" fill=\"#FFFFFF\">?</text>".to_owned(),
        "symbol-info" => "<circle cx=\"10\" cy=\"10\" r=\"8.2\" fill=\"#4594E8\"/><circle cx=\"10\" cy=\"5.6\" r=\"0.9\" fill=\"#FFFFFF\"/><path d=\"M10 8.5 V14\" fill=\"none\" stroke=\"#FFFFFF\" stroke-width=\"1.7\" stroke-linecap=\"round\"/>".to_owned(),
        "important" => "<circle cx=\"10\" cy=\"10\" r=\"8.2\" fill=\"#E94E50\"/><circle cx=\"10\" cy=\"14.2\" r=\"0.9\" fill=\"#FFFFFF\"/><path d=\"M10 5.6 V10.9\" fill=\"none\" stroke=\"#FFFFFF\" stroke-width=\"1.7\" stroke-linecap=\"round\"/>".to_owned(),
        "symbol-warning" => "<path d=\"M8.8 3 Q10 .8 11.2 3 L17.8 14.9 Q19 17 16.5 17 H3.5 Q1 17 2.2 14.9 Z\" fill=\"#F5BE3C\"/><path d=\"M10 6.8 V11.3\" fill=\"none\" stroke=\"#493A20\" stroke-width=\"1.65\" stroke-linecap=\"round\"/><circle cx=\"10\" cy=\"14.1\" r=\"0.9\" fill=\"#493A20\"/>".to_owned(),
        "idea" => "<path d=\"M7.4 13.7 V12.5 Q4.7 9.7 4.7 7.3 Q4.7 2 10 2 Q15.3 2 15.3 7.3 Q15.3 9.7 12.6 12.5 V13.7 Z\" fill=\"#F5BE3C\"/><path d=\"M7.7 15.6 H12.3 M8.7 17.5 H11.3\" fill=\"none\" stroke=\"#718096\" stroke-width=\"1.45\" stroke-linecap=\"round\"/>".to_owned(),
        "people" => "<circle cx=\"13.9\" cy=\"6.3\" r=\"2.5\" fill=\"#8FB7EB\"/><path d=\"M10.5 16.6 H17.8 Q17.8 9.5 14.2 9.5 Q10.5 9.5 10.5 16.6 Z\" fill=\"#8FB7EB\"/><circle cx=\"7.35\" cy=\"6.15\" r=\"3.25\" fill=\"#4C91EA\"/><path d=\"M1.8 17 H12.9 Q12.9 10.1 7.35 10.1 Q1.8 10.1 1.8 17 Z\" fill=\"#4C91EA\"/>".to_owned(),
        "heart" => "<path d=\"M10 17.3 C4.5 13.1 1.2 10.1 2.5 6.4 C4 1.7 8 2 10 5.4 C12 2 16 1.7 17.5 6.4 C18.8 10.1 15.5 13.1 10 17.3 Z\" fill=\"#E94E50\"/>".to_owned(),
        "clock" => "<circle cx=\"10\" cy=\"10\" r=\"7.3\" fill=\"#4594E8\" fill-opacity=\"0.08\" stroke=\"#4594E8\" stroke-width=\"1.45\"/><path d=\"M10 5.8 V10 L13.2 11.7\" fill=\"none\" stroke=\"#4594E8\" stroke-width=\"1.45\" stroke-linecap=\"round\"/>".to_owned(),
        "lock" => "<path d=\"M6.1 8.6 V6 C6.1 .8 13.9 .8 13.9 6 V8.6\" fill=\"none\" stroke=\"#718096\" stroke-width=\"1.6\" stroke-linecap=\"round\"/><rect x=\"3.7\" y=\"7.7\" width=\"12.6\" height=\"9.7\" rx=\"2.2\" fill=\"#718096\"/><circle cx=\"10\" cy=\"11.7\" r=\"1\" fill=\"#FFFFFF\"/><path d=\"M10 12.2 V14.1\" fill=\"none\" stroke=\"#FFFFFF\" stroke-width=\"1.1\" stroke-linecap=\"round\"/>".to_owned(),
        "lightning" => "<path d=\"M11.6 1.8 L3 11.5 H8.8 L8.1 18.2 L17 8.4 H11.2 Z\" fill=\"#F5BE3C\"/>".to_owned(),
        _ => "<path d=\"M3 3.2 H11.1 L17.4 9.5 Q18.2 10.3 17.4 11.1 L11.1 17.4 Q10.4 18.2 9.6 17.4 L3 10.8 Z\" fill=\"#8291A8\"/><circle cx=\"6.25\" cy=\"6.45\" r=\"1.25\" fill=\"#FFFFFF\"/>".to_owned(),
    }
}

pub struct LegendFrame<'a> {
    pub min_x: f64,
    pub min_y: f64,
    pub height: f64,
    pub padding: f64,
    pub bg: &'a str,
    pub ink: &'a str,
    pub transparent: bool,
}

pub fn render(svg: &mut String, markers: &[String], frame: &LegendFrame<'_>) {
    if markers.is_empty() {
        return;
    }
    let row_h = 20.0;
    let header_h = 22.0;
    let pad_x = 12.0;
    let pad_y = 10.0;
    let card_h = pad_y * 2.0 + header_h + (markers.len() as f64) * row_h;
    let card_x = frame.min_x + frame.padding;
    let card_y = (frame.min_y + frame.height - card_h - 16.0).max(frame.min_y + frame.padding);
    let card_fill = if frame.transparent { "#FFFFFF" } else { frame.bg };
    let ink = frame.ink;

    svg.push_str(&format!(
        "<g data-semantic=\"marker-legend\">\
         <rect x=\"{card_x:.2}\" y=\"{card_y:.2}\" width=\"{LEGEND_CARD_WIDTH:.2}\" height=\"{card_h:.2}\" rx=\"10\" fill=\"{card_fill}\" fill-opacity=\"0.95\" stroke=\"{ink}\" stroke-opacity=\"0.14\" stroke-width=\"1\"/>\
         <text x=\"{:.2}\" y=\"{:.2}\" font-size=\"11\" font-weight=\"600\" fill=\"{ink}\" fill-opacity=\"0.85\">Legend</text>",
        card_x + pad_x,
        card_y + pad_y + 12.0,
    ));

    let mut ly = card_y + pad_y + header_h;
    for marker_id in markers {
        let icon_x = card_x + pad_x;
        let icon_y = ly + 2.5;
        let glyph = marker_svg_glyph(marker_id);
        let title = escape_xml(&display_name(marker_id));
        svg.push_str(&format!(
            "<svg x=\"{icon_x:.2}\" y=\"{icon_y:.2}\" width=\"15\" height=\"15\" viewBox=\"0 0 20 20\">{glyph}</svg>\
             <text x=\"{:.2}\" y=\"{:.2}\" font-size=\"11\" font-weight=\"400\" fill=\"{ink}\" fill-opacity=\"0.82\">{title}</text>",
            icon_x + 22.0,
            ly + 14.0,
        ));
        ly += row_h;
    }
    svg.push_str("</g>\n");
}

#[cfg(test)]
mod tests {
    use crate::model::{Sheet, Topic};
    use crate::svg_export::{export_sheet_svg, SvgExportOptions};

    #[test]
    fn svg_export_renders_marker_legend_when_enabled() {
        let mut root = Topic::new("Root");
        root.markers.push("priority-1".into());
        let mut child = Topic::new("Child");
        child.collapsed = true;
        child.markers.push("task-half".into());
        let mut hidden_grandchild = Topic::new("Collapsed Child");
        hidden_grandchild.markers.push("people".into());
        hidden_grandchild.markers.push("lock".into());
        child.children.push(hidden_grandchild);
        root.children.push(child);

        let mut sheet = Sheet::new("Legend Sheet", root);
        sheet.show_legend = false;
        let without_legend = export_sheet_svg(&sheet, &SvgExportOptions::default());
        assert!(!without_legend.contains("data-semantic=\"marker-legend\""));

        sheet.show_legend = true;
        let with_legend = export_sheet_svg(&sheet, &SvgExportOptions::default());
        assert!(with_legend.contains("data-semantic=\"marker-legend\""));
        assert!(with_legend.contains("Legend"));
        assert!(with_legend.contains("Priority 1"));
        assert!(with_legend.contains("Task 50%"));
        assert!(with_legend.contains("People"));
        assert!(with_legend.contains("Lock"));
        assert!(with_legend.contains("#8FB7EB"));
        assert!(with_legend.contains("rect x=\"3.7\" y=\"7.7\""));
    }
}
