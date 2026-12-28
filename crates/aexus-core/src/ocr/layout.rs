use super::OcrTextLine;
use std::cmp::Ordering;

fn is_cjk(ch: char) -> bool {
    matches!(
        ch,
        '\u{3000}'..='\u{303F}'
            | '\u{3040}'..='\u{30FF}'
            | '\u{3400}'..='\u{4DBF}'
            | '\u{4E00}'..='\u{9FFF}'
            | '\u{AC00}'..='\u{D7AF}'
            | '\u{F900}'..='\u{FAFF}'
            | '\u{FF00}'..='\u{FFEF}'
    )
}

fn should_insert_space(prev_last: char, next_first: char) -> bool {
    if prev_last.is_whitespace() || next_first.is_whitespace() {
        return false;
    }
    if is_cjk(prev_last) && is_cjk(next_first) {
        return false;
    }
    if matches!(
        prev_last,
        '(' | '[' | '{' | '/' | '—' | '–' | '（' | '【' | '《' | '「' | '『'
    ) {
        return false;
    }
    if matches!(
        next_first,
        '.' | ',' | ';' | ':' | '!' | '?' | ')' | ']' | '}' | '%' | '。' | '，' | '；' | '：' | '！' | '？' | '）' | '】' | '》' | '」' | '』'
    ) {
        return false;
    }
    if is_cjk(prev_last) || is_cjk(next_first) {
        return false;
    }
    true
}

fn starts_block_marker(text: &str) -> bool {
    let t = text.trim_start();
    if t.starts_with("- ")
        || t.starts_with("* ")
        || t.starts_with("• ")
        || t.starts_with("· ")
        || t.starts_with("# ")
        || t.starts_with("## ")
        || t.starts_with("第")
    {
        return true;
    }
    let digits = t.bytes().take_while(u8::is_ascii_digit).count();
    digits > 0
        && digits <= 3
        && t.as_bytes()
            .get(digits)
            .is_some_and(|&b| b == b'.' || b == b')')
        && t.as_bytes()
            .get(digits + 1)
            .is_some_and(u8::is_ascii_whitespace)
}

fn ends_terminal_punctuation(text: &str) -> bool {
    text.trim_end()
        .chars()
        .last()
        .is_some_and(|ch| matches!(ch, '.' | '!' | '?' | '。' | '！' | '？' | '；' | ':' | '：'))
}

fn sanitize_lines(raw_lines: Vec<OcrTextLine>) -> Vec<OcrTextLine> {
    raw_lines
        .into_iter()
        .filter_map(|mut line| {
            let trimmed = line.text.trim();
            if trimmed.is_empty() {
                return None;
            }
            line.text = trimmed.to_owned();
            line.x = if line.x.is_finite() {
                line.x.clamp(0.0, 1.0)
            } else {
                0.0
            };
            line.y = if line.y.is_finite() {
                line.y.clamp(0.0, 1.0)
            } else {
                0.0
            };
            line.width = if line.width.is_finite() {
                line.width.clamp(0.0, 1.0 - line.x)
            } else {
                0.0
            };
            line.height = if line.height.is_finite() {
                line.height.clamp(0.0, 1.0 - line.y)
            } else {
                0.0
            };
            Some(line)
        })
        .collect()
}

fn median_height(lines: &[OcrTextLine]) -> f64 {
    let mut heights: Vec<f64> = lines
        .iter()
        .map(|l| l.height)
        .filter(|&h| h > 0.0005)
        .collect();
    if heights.is_empty() {
        return 0.02;
    }
    heights.sort_by(|a, b| a.partial_cmp(b).unwrap_or(Ordering::Equal));
    heights[heights.len() / 2]
}

fn is_full_width_span(line: &OcrTextLine) -> bool {
    let right = line.x + line.width;
    line.width >= 0.56 || (line.x < 0.40 && right > 0.60)
}

fn merge_visual_lines(mut items: Vec<OcrTextLine>) -> Vec<OcrTextLine> {
    items.sort_by(|a, b| {
        a.y.partial_cmp(&b.y)
            .unwrap_or(Ordering::Equal)
            .then_with(|| a.x.partial_cmp(&b.x).unwrap_or(Ordering::Equal))
    });
    let mut groups: Vec<Vec<OcrTextLine>> = Vec::new();
    for item in items {
        let mut target_idx = None;
        for (idx, group) in groups.iter().enumerate() {
            let g_top = group.iter().map(|l| l.y).fold(f64::INFINITY, f64::min);
            let g_bottom = group
                .iter()
                .map(|l| l.y + l.height)
                .fold(0.0_f64, f64::max);
            let g_height = (g_bottom - g_top).max(0.001);
            let overlap = (g_bottom.min(item.y + item.height) - g_top.max(item.y)).max(0.0);
            let min_h = g_height.min(item.height.max(0.001));
            if overlap >= 0.55 * min_h {
                target_idx = Some(idx);
                break;
            }
        }
        if let Some(idx) = target_idx {
            groups[idx].push(item);
        } else {
            groups.push(vec![item]);
        }
    }
    let mut merged = Vec::with_capacity(groups.len());
    for mut group in groups {
        group.sort_by(|a, b| a.x.partial_cmp(&b.x).unwrap_or(Ordering::Equal));
        let mut text = String::new();
        let mut min_x = f64::INFINITY;
        let mut min_y = f64::INFINITY;
        let mut max_r = 0.0_f64;
        let mut max_b = 0.0_f64;
        let mut conf_sum = 0.0_f64;
        let mut conf_count = 0usize;
        for seg in group {
            min_x = min_x.min(seg.x);
            min_y = min_y.min(seg.y);
            max_r = max_r.max(seg.x + seg.width);
            max_b = max_b.max(seg.y + seg.height);
            if seg.confidence >= 0.0 {
                conf_sum += seg.confidence;
                conf_count += 1;
            }
            if !text.is_empty() {
                if let (Some(last), Some(first)) = (text.chars().last(), seg.text.chars().next()) {
                    if should_insert_space(last, first) {
                        text.push(' ');
                    }
                }
            }
            text.push_str(&seg.text);
        }
        merged.push(OcrTextLine {
            text,
            x: min_x,
            y: min_y,
            width: (max_r - min_x).max(0.0),
            height: (max_b - min_y).max(0.0),
            confidence: if conf_count > 0 {
                conf_sum / conf_count as f64
            } else {
                -1.0
            },
        });
    }
    merged.sort_by(|a, b| {
        a.y.partial_cmp(&b.y)
            .unwrap_or(Ordering::Equal)
            .then_with(|| a.x.partial_cmp(&b.x).unwrap_or(Ordering::Equal))
    });
    merged
}

fn find_column_split(items: &[OcrTextLine]) -> Option<f64> {
    if items.len() < 4 {
        return None;
    }
    let mut best: Option<(f64, usize)> = None;
    for step in 38..=62 {
        let split = f64::from(step) / 100.0;
        let mut left = 0usize;
        let mut right = 0usize;
        let mut crossing = 0usize;
        for item in items {
            let r = item.x + item.width;
            if r <= split + 0.025 {
                left += 1;
            } else if item.x >= split - 0.025 {
                right += 1;
            } else {
                crossing += 1;
            }
        }
        if left >= 2 && right >= 2 && crossing == 0 {
            let balance = left.min(right);
            if best.is_none_or(|(b_split, b_bal)| {
                balance > b_bal
                    || (balance == b_bal && (split - 0.5).abs() < (b_split - 0.5).abs())
            }) {
                best = Some((split, balance));
            }
        }
    }
    best.map(|(split, _)| split)
}

fn order_band(band: Vec<OcrTextLine>) -> Vec<Vec<OcrTextLine>> {
    if let Some(split) = find_column_split(&band) {
        let mut left = Vec::new();
        let mut right = Vec::new();
        for item in band {
            if item.x + item.width * 0.5 <= split {
                left.push(item);
            } else {
                right.push(item);
            }
        }
        let mut columns = Vec::new();
        if !left.is_empty() {
            columns.push(merge_visual_lines(left));
        }
        if !right.is_empty() {
            columns.push(merge_visual_lines(right));
        }
        return columns;
    }
    vec![merge_visual_lines(band)]
}

fn join_column_lines(lines: &[OcrTextLine], h_med: f64, join_paragraphs: bool) -> String {
    if lines.is_empty() {
        return String::new();
    }
    if !join_paragraphs {
        return lines
            .iter()
            .map(|l| l.text.as_str())
            .collect::<Vec<_>>()
            .join("\n");
    }
    let col_max_width = lines
        .iter()
        .map(|l| l.width)
        .fold(0.0_f64, f64::max)
        .max(0.15);
    let mut out = String::new();
    for (idx, line) in lines.iter().enumerate() {
        if idx == 0 {
            out.push_str(&line.text);
            continue;
        }
        let prev = &lines[idx - 1];
        let gap = line.y - (prev.y + prev.height);
        let paragraph_break = gap > 1.45 * h_med
            || starts_block_marker(&line.text)
            || (prev.width < col_max_width * 0.68 && ends_terminal_punctuation(&prev.text));
        if paragraph_break {
            out.push('\n');
            out.push_str(&line.text);
            continue;
        }
        let prev_chars: Vec<char> = prev.text.chars().collect();
        let hyphen_wrap = prev_chars.len() >= 2
            && prev_chars[prev_chars.len() - 1] == '-'
            && prev_chars[prev_chars.len() - 2].is_ascii_alphabetic()
            && line
                .text
                .chars()
                .next()
                .is_some_and(|ch| ch.is_ascii_lowercase());
        if hyphen_wrap {
            out.pop();
            out.push_str(&line.text);
            continue;
        }
        if let (Some(last), Some(first)) = (out.chars().last(), line.text.chars().next()) {
            if should_insert_space(last, first) {
                out.push(' ');
            }
        }
        out.push_str(&line.text);
    }
    out
}

/// Sort raw OCR observations into natural reading order (supporting multi-column academic
/// layouts with full-width headers/footers) and optionally join wrapped lines into paragraphs.
pub fn sort_and_join_ocr_lines(
    raw_lines: Vec<OcrTextLine>,
    join_paragraphs: bool,
) -> (String, Vec<OcrTextLine>) {
    let mut lines = sanitize_lines(raw_lines);
    if lines.is_empty() {
        return (String::new(), Vec::new());
    }
    let h_med = median_height(&lines);
    lines.sort_by(|a, b| {
        a.y.partial_cmp(&b.y)
            .unwrap_or(Ordering::Equal)
            .then_with(|| a.x.partial_cmp(&b.x).unwrap_or(Ordering::Equal))
    });

    let mut sections: Vec<Vec<OcrTextLine>> = Vec::new();
    let mut pending_narrow: Vec<OcrTextLine> = Vec::new();
    let mut pending_wide: Vec<OcrTextLine> = Vec::new();
    for line in lines {
        if is_full_width_span(&line) {
            if !pending_narrow.is_empty() {
                sections.extend(order_band(std::mem::take(&mut pending_narrow)));
            }
            pending_wide.push(line);
        } else {
            if !pending_wide.is_empty() {
                sections.push(merge_visual_lines(std::mem::take(&mut pending_wide)));
            }
            pending_narrow.push(line);
        }
    }
    if !pending_wide.is_empty() {
        sections.push(merge_visual_lines(pending_wide));
    }
    if !pending_narrow.is_empty() {
        sections.extend(order_band(pending_narrow));
    }

    let mut ordered_lines = Vec::new();
    let mut section_texts = Vec::new();
    for section in sections {
        if section.is_empty() {
            continue;
        }
        let text = join_column_lines(&section, h_med, join_paragraphs);
        if !text.is_empty() {
            section_texts.push(text);
        }
        ordered_lines.extend(section);
    }
    (section_texts.join("\n"), ordered_lines)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn mk(text: &str, x: f64, y: f64, width: f64, height: f64) -> OcrTextLine {
        OcrTextLine {
            text: text.into(),
            x,
            y,
            width,
            height,
            confidence: 0.95,
        }
    }

    #[test]
    fn two_column_academic_page_orders_header_left_right_footer() {
        let raw = vec![
            mk("Title of Academic Paper", 0.12, 0.05, 0.76, 0.03),
            mk("Right col line 1", 0.54, 0.16, 0.36, 0.02),
            mk("Left col line 1", 0.08, 0.16, 0.36, 0.02),
            mk("Right col line 2.", 0.54, 0.19, 0.25, 0.02),
            mk("Left col line 2.", 0.08, 0.19, 0.24, 0.02),
            mk("Page 4 Footer", 0.15, 0.92, 0.70, 0.02),
        ];
        let (text, ordered) = sort_and_join_ocr_lines(raw, false);
        assert_eq!(
            ordered.iter().map(|l| l.text.as_str()).collect::<Vec<_>>(),
            vec![
                "Title of Academic Paper",
                "Left col line 1",
                "Left col line 2.",
                "Right col line 1",
                "Right col line 2.",
                "Page 4 Footer",
            ]
        );
        assert_eq!(
            text,
            "Title of Academic Paper\nLeft col line 1\nLeft col line 2.\nRight col line 1\nRight col line 2.\nPage 4 Footer"
        );
    }

    #[test]
    fn merges_same_line_fragments_repairs_hyphens_and_preserves_paragraph_gaps() {
        let raw = vec![
            mk("trans-", 0.10, 0.10, 0.38, 0.02),
            mk("former", 0.10, 0.125, 0.16, 0.02),
            mk("architecture.", 0.27, 0.125, 0.21, 0.02),
            mk("中文第一行断", 0.10, 0.22, 0.40, 0.02),
            mk("行自动合并。", 0.10, 0.245, 0.22, 0.02),
        ];
        let (text, _) = sort_and_join_ocr_lines(raw, true);
        assert_eq!(text, "transformer architecture.\n中文第一行断行自动合并。");
    }
}
