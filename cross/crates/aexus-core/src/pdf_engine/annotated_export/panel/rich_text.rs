use super::super::page::{text_width, Canvas, Color, Face};
#[derive(Clone, Copy, Default)]
struct Style {
    bold: bool,
    italic: bool,
    code: bool,
}
impl Style {
    fn face(self) -> Face {
        if self.code {
            Face::Code
        } else {
            match (self.bold, self.italic) {
                (true, true) => Face::BoldItalic,
                (true, false) => Face::Bold,
                (false, true) => Face::Italic,
                (false, false) => Face::Regular,
            }
        }
    }
}
#[derive(Clone)]
struct Run {
    text: String,
    face: Face,
}
#[derive(Clone)]
pub(super) struct RichLine {
    runs: Vec<Run>,
    size: f64,
}
impl RichLine {
    pub fn height(&self) -> f64 {
        (self.size * 1.27).ceil()
    }
    pub fn text(&self) -> String {
        self.runs.iter().map(|r| r.text.as_str()).collect()
    }
    pub fn draw(&self, canvas: &mut Canvas, mut x: f64, top: f64, color: Color) {
        canvas.color(color, false);
        canvas.color(color, true);
        for r in &self.runs {
            canvas.styled_text(x, top - self.size, self.size, &r.text, r.face);
            x += text_width(&r.text, self.size, r.face);
        }
    }
}
fn run(out: &mut Vec<Run>, s: &str, face: Face) {
    if s.is_empty() {
        return;
    }
    if let Some(r) = out.last_mut().filter(|r| r.face == face) {
        r.text.push_str(s);
    } else {
        out.push(Run {
            text: s.to_owned(),
            face,
        });
    }
}
fn escaped_end(text: &str, delimiter: &str) -> Option<usize> {
    let mut from = 0;
    while let Some(k) = text[from..].find(delimiter) {
        let start = from + k;
        let slashes = text[..start]
            .bytes()
            .rev()
            .take_while(|b| *b == b'\\')
            .count();
        if slashes % 2 == 0
            && !text[..start]
                .chars()
                .next_back()
                .is_some_and(char::is_whitespace)
        {
            return Some(start);
        }
        from = start + delimiter.len();
    }
    None
}
fn spans(input: &str, style: Style, depth: usize, out: &mut Vec<Run>) {
    if depth >= 24 {
        run(out, input, style.face());
        return;
    }
    let mut i = 0;
    let mut plain = 0;
    while i < input.len() {
        let tail = &input[i..];
        let Some(ch) = tail.chars().next() else { break };
        let step = ch.len_utf8();
        let mut next = None;
        if ch == '\\' {
            if let Some(c) = tail[step..]
                .chars()
                .next()
                .filter(|c| c.is_ascii_punctuation())
            {
                run(out, &input[plain..i], style.face());
                run(out, &tail[step..step + c.len_utf8()], style.face());
                next = Some(i + step + c.len_utf8());
            }
        } else if ch == '`' {
            let count = tail.bytes().take_while(|b| *b == b'`').count();
            let delimiter = &tail[..count];
            let mut offset = count;
            while let Some(k) = tail[offset..].find(delimiter) {
                let pos = offset + k;
                let mut end = pos + count;
                while tail.as_bytes().get(end) == Some(&b'`') {
                    end += 1;
                }
                if end == pos + count {
                    let code = tail[count..pos].replace('\n', " ");
                    let code = if code.starts_with(' ')
                        && code.ends_with(' ')
                        && !code.trim().is_empty()
                    {
                        &code[1..code.len() - 1]
                    } else {
                        &code
                    };
                    run(out, &input[plain..i], style.face());
                    run(out, code, Face::Code);
                    next = Some(i + end);
                    break;
                }
                offset = end;
            }
        } else if ch == '*' || ch == '_' {
            let count = tail.chars().take_while(|&c| c == ch).count().min(3);
            let after = &tail[count..];
            let intra = ch == '_'
                && input[..i]
                    .chars()
                    .next_back()
                    .is_some_and(char::is_alphanumeric)
                && after.chars().next().is_some_and(char::is_alphanumeric);
            if !intra && !after.chars().next().is_none_or(char::is_whitespace) {
                let d = &tail[..count];
                if let Some(end) = escaped_end(after, d).filter(|&n| n > 0) {
                    run(out, &input[plain..i], style.face());
                    let mut nested = style;
                    nested.bold |= count >= 2;
                    nested.italic |= count != 2;
                    spans(&after[..end], nested, depth + 1, out);
                    next = Some(i + count + end + count);
                }
            }
        } else if ch == '[' {
            if let Some(label_end) = tail.find("](") {
                let dest = &tail[label_end + 2..];
                let mut balance = 1usize;
                let mut escape = false;
                for (k, c) in dest.char_indices() {
                    if escape {
                        escape = false;
                        continue;
                    }
                    match c {
                        '\\' => escape = true,
                        '(' => balance += 1,
                        ')' => {
                            balance -= 1;
                            if balance == 0 {
                                run(out, &input[plain..i], style.face());
                                spans(&tail[1..label_end], style, depth + 1, out);
                                next = Some(i + label_end + 2 + k + 1);
                                break;
                            }
                        }
                        _ => {}
                    }
                }
            }
        }
        if let Some(end) = next {
            i = end;
            plain = end;
        } else {
            i += step;
        }
    }
    run(out, &input[plain..], style.face());
}
// Native extended-note Markdown interprets inline presentation intents and preserves
// source whitespace. Wrap in PDF logical points using the same faces used to paint.
pub(super) fn layout(text: &str, size: f64, width: f64) -> Vec<RichLine> {
    let mut styled = Vec::new();
    spans(text, Style::default(), 0, &mut styled);
    let mut lines = Vec::new();
    let mut current = Vec::new();
    let mut x = 0.;
    let flush = |lines: &mut Vec<RichLine>, current: &mut Vec<Run>, x: &mut f64| {
        lines.push(RichLine {
            runs: std::mem::take(current),
            size,
        });
        *x = 0.;
    };
    for segment in styled {
        let mut chars = segment.text.char_indices().peekable();
        while let Some((start, ch)) = chars.next() {
            if ch == '\r' {
                continue;
            }
            if ch == '\n' {
                flush(&mut lines, &mut current, &mut x);
                continue;
            }
            let ascii_word = ch.is_ascii_alphanumeric() || ch == '\'';
            let mut end = start + ch.len_utf8();
            if ascii_word {
                while let Some(&(i, c)) = chars.peek() {
                    if !c.is_ascii_alphanumeric() && c != '\'' {
                        break;
                    }
                    end = i + c.len_utf8();
                    chars.next();
                }
            }
            let piece = &segment.text[start..end];
            let w = text_width(piece, size, segment.face);
            if x > 0. && x + w > width {
                flush(&mut lines, &mut current, &mut x);
            }
            if w <= width || piece.chars().count() == 1 {
                run(&mut current, piece, segment.face);
                x += w;
            } else {
                for c in piece.chars() {
                    let mut buf = [0; 4];
                    let enc = c.encode_utf8(&mut buf);
                    let adv = text_width(enc, size, segment.face);
                    if x > 0. && x + adv > width {
                        flush(&mut lines, &mut current, &mut x);
                    }
                    run(&mut current, enc, segment.face);
                    x += adv;
                }
            }
        }
    }
    if !current.is_empty() || text.ends_with('\n') {
        flush(&mut lines, &mut current, &mut x);
    }
    lines
}
