use super::xml;
use aexus_mind::{Sheet, Topic, Workbook};
use std::fmt::Write;

fn plain(s: &str) -> String {
    s.replace("\r\n", " ").replace(['\n', '\r'], " ")
}
fn inline(s: &str) -> String {
    let mut out = String::new();
    for ch in plain(s).chars() {
        if "`*[]<>|".contains(ch) {
            out.push('\\');
        }
        out.push(ch);
    }
    out
}
fn normalized(sheet: &Sheet) -> Sheet {
    fn roll(t: &mut Topic) -> (i64, i64) {
        let (sum, n) = t
            .children
            .iter_mut()
            .map(roll)
            .fold((0, 0), |(s, n), (a, b)| (s + a, n + b));
        if let Some(task) = t.task.as_mut() {
            if n == 0 {
                return (i64::from(task.progress.clamp(0, 100)), 1);
            }
            task.progress = ((sum + n / 2) / n) as i32;
        }
        (sum, n)
    }
    let mut sheet = sheet.clone();
    roll(&mut sheet.root);
    for t in &mut sheet.floating {
        roll(t);
    }
    sheet
}

fn md_title(t: &Topic, checkbox: bool) -> String {
    let mut out = String::new();
    let title = inline(&t.title);
    if checkbox {
        if let Some(task) = &t.task {
            out.push_str(if task.progress >= 100 { "[x] " } else { "[ ] " });
        }
    }
    if let Some(link) = t.link.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
        let url = link
            .replace(' ', "%20")
            .replace('(', "%28")
            .replace(')', "%29");
        let _ = write!(
            out,
            "[{}]({url})",
            if title.is_empty() { "Link" } else { &title }
        );
    } else {
        out.push_str(&title);
    }
    if !t.labels.is_empty() {
        let _ = write!(
            out,
            " ({})",
            t.labels
                .iter()
                .map(|s| inline(s))
                .collect::<Vec<_>>()
                .join(", ")
        );
    }
    if let Some(task) = &t.task {
        let mut fields = vec![format!("{}%", task.progress.clamp(0, 100))];
        if let Some(d) = task.due.as_deref().filter(|s| !s.trim().is_empty()) {
            fields.push(format!("due: {d}"));
        }
        if !task.assignee.trim().is_empty() {
            fields.push(format!("@{}", inline(task.assignee.trim())));
        }
        let _ = write!(out, " [{}]", fields.join(", "));
    }
    out
}
fn md_node(out: &mut String, t: &Topic, prefix: &str, indent: &str, list: bool) {
    let _ = writeln!(out, "{prefix}{}", md_title(t, list));
    if !t.notes.is_empty() {
        for s in t.notes.replace("\r\n", "\n").split('\n') {
            let _ = writeln!(out, "{indent}>{}{}", if s.is_empty() { "" } else { " " }, s);
        }
    }
    if let Some(eq) = t
        .equation
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
    {
        let eq = eq
            .strip_prefix("$$")
            .and_then(|s| s.strip_suffix("$$"))
            .or_else(|| eq.strip_prefix('$').and_then(|s| s.strip_suffix('$')))
            .unwrap_or(eq);
        let _ = writeln!(out, "{indent}$$\n{indent}{}\n{indent}$$", eq.trim());
    }
    if let Some(call) = t
        .callout
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
    {
        for (i, s) in call.replace("\r\n", "\n").split('\n').enumerate() {
            let _ = writeln!(
                out,
                "{indent}> {}{s}",
                if i == 0 { "**Callout:** " } else { "" }
            );
        }
    }
}
fn md_list(out: &mut String, topics: &[Topic], depth: usize) {
    for t in topics {
        let indent = "  ".repeat(depth);
        md_node(out, t, &format!("{indent}- "), &format!("{indent}  "), true);
        md_list(out, &t.children, depth + 1);
    }
}
fn markdown(out: &mut String, s: &Sheet, multi: bool) {
    let heading = multi || s.title != s.root.title;
    if heading {
        let _ = writeln!(out, "# {}\n", inline(&s.title));
    }
    md_node(out, &s.root, if heading { "## " } else { "# " }, "", false);
    out.push('\n');
    for child in &s.root.children {
        md_node(out, child, if heading { "### " } else { "## " }, "", false);
        md_list(out, &child.children, 0);
        out.push('\n');
    }
    if !s.floating.is_empty() {
        out.push_str(if heading {
            "### Floating Topics\n\n"
        } else {
            "## Floating Topics\n\n"
        });
        md_list(out, &s.floating, 0);
        out.push('\n');
    }
}
fn csv_field(s: &str) -> String {
    if s.contains([',', '"', '\n', '\r']) {
        format!("\"{}\"", s.replace('"', "\"\""))
    } else {
        s.to_owned()
    }
}
fn csv(out: &mut String, s: &Sheet, t: &Topic, path: &mut Vec<String>, depth: usize) {
    path.push(t.title.clone());
    let task = t.task.as_ref();
    let row = [
        s.title.clone(),
        depth.to_string(),
        path.join(" / "),
        t.title.clone(),
        t.notes.clone(),
        t.labels.join("; "),
        t.markers.join("; "),
        t.link.clone().unwrap_or_default(),
        task.map(|x| x.progress.clamp(0, 100).to_string())
            .unwrap_or_default(),
        task.and_then(|x| x.start.clone()).unwrap_or_default(),
        task.and_then(|x| x.due.clone()).unwrap_or_default(),
        task.map(|x| x.assignee.clone()).unwrap_or_default(),
        t.callout.clone().unwrap_or_default(),
        t.equation.clone().unwrap_or_default(),
    ];
    let _ = writeln!(
        out,
        "{}",
        row.iter()
            .map(|s| csv_field(s))
            .collect::<Vec<_>>()
            .join(",")
    );
    for child in &t.children {
        csv(out, s, child, path, depth + 1);
    }
    path.pop();
}
fn text_node(out: &mut String, t: &Topic, depth: usize) {
    let indent = "\t".repeat(depth);
    out.push_str(&indent);
    if let Some(task) = &t.task {
        let pct = task.progress.clamp(0, 100);
        let _ = write!(
            out,
            "{} {} ({pct}%)",
            if pct == 100 { "[x]" } else { "[ ]" },
            plain(&t.title)
        );
    } else {
        out.push_str(&plain(&t.title));
    }
    if let Some(link) = t.link.as_deref().filter(|s| !s.is_empty()) {
        let _ = write!(out, " <{link}>");
    }
    if !t.labels.is_empty() {
        let _ = write!(out, " [{}]", t.labels.join(", "));
    }
    out.push('\n');
    if !t.notes.is_empty() {
        for line in t.notes.replace("\r\n", "\n").split('\n') {
            let _ = writeln!(out, "{indent}  Note: {line}");
        }
    }
    if let Some(eq) = t.equation.as_deref().filter(|s| !s.is_empty()) {
        let _ = writeln!(out, "{indent}  Equation: {eq}");
    }
    if let Some(call) = t.callout.as_deref().filter(|s| !s.is_empty()) {
        let _ = writeln!(out, "{indent}  Callout: {}", plain(call));
    }
    for child in &t.children {
        text_node(out, child, depth + 1);
    }
}
fn html_node(out: &mut String, t: &Topic) {
    out.push_str("<li>");
    if let Some(task) = &t.task {
        let _ = write!(
            out,
            "<input type=\"checkbox\" disabled{}> ",
            if task.progress >= 100 { " checked" } else { "" }
        );
    }
    let title = xml(&t.title);
    if let Some(link) = t.link.as_deref().filter(|s| !s.is_empty()) {
        let allowed = link.split_once(':').is_none_or(|(scheme, _)| {
            matches!(
                scheme.to_ascii_lowercase().as_str(),
                "https" | "http" | "mailto" | "file" | "xmind" | "xap"
            )
        });
        if allowed {
            let _ = write!(out, "<a href=\"{}\">{title}</a>", xml(link));
        } else {
            out.push_str(&title);
        }
    } else {
        out.push_str(&title);
    }
    for label in &t.labels {
        let _ = write!(out, " <span class=\"label\">{}</span>", xml(label));
    }
    if let Some(task) = &t.task {
        let mut parts = vec![format!("{}%", task.progress.clamp(0, 100))];
        if let Some(due) = task.due.as_deref().filter(|s| !s.is_empty()) {
            parts.push(format!("due {}", xml(due)));
        }
        if !task.assignee.is_empty() {
            parts.push(format!("@{}", xml(&task.assignee)));
        }
        let _ = write!(out, " <span class=\"task\">{}</span>", parts.join(" · "));
    }
    if !t.notes.is_empty() {
        let _ = write!(
            out,
            "<blockquote>{}</blockquote>",
            xml(&t.notes).replace('\n', "<br>")
        );
    }
    if let Some(call) = &t.callout {
        let _ = write!(
            out,
            "<blockquote class=\"callout\">{}</blockquote>",
            xml(call)
        );
    }
    if let Some(eq) = &t.equation {
        let _ = write!(out, "<code>{}</code>", xml(eq));
    }
    if !t.children.is_empty() {
        out.push_str("<ul>");
        for child in &t.children {
            html_node(out, child);
        }
        out.push_str("</ul>");
    }
    out.push_str("</li>\n");
}
fn free_node(
    out: &mut String,
    s: &Sheet,
    t: &Topic,
    position: Option<&str>,
    sheet_root: bool,
    branch_positions: bool,
    floating: bool,
) {
    let _ = write!(
        out,
        "<node ID=\"ID_{}\" TEXT=\"{}\"",
        xml(&t.id),
        xml(&t.title)
    );
    if let Some(side) = position {
        let _ = write!(out, " POSITION=\"{side}\"");
    }
    if floating {
        out.push_str(" _aexusFloating=\"true\"");
    }
    if t.collapsed {
        out.push_str(" FOLDED=\"true\"");
    }
    for (key, value) in [
        ("LINK", t.link.as_ref()),
        ("BACKGROUND_COLOR", t.style.fill.as_ref()),
        ("COLOR", t.style.text_color.as_ref()),
    ] {
        if let Some(v) = value.filter(|v| !v.is_empty()) {
            let _ = write!(out, " {key}=\"{}\"", xml(v));
        }
    }
    out.push_str(">\n");
    if !t.notes.is_empty() {
        let _ = writeln!(
            out,
            "<richcontent TYPE=\"NOTE\"><html><body><p>{}</p></body></html></richcontent>",
            xml(&t.notes)
        );
    }
    for marker in &t.markers {
        let _ = writeln!(out, "<icon BUILTIN=\"{}\"/>", xml(marker));
    }
    for rel in s.relationships.iter().filter(|r| r.source == t.id) {
        let _ = writeln!(
            out,
            "<arrowlink DESTINATION=\"ID_{}\" MIDDLE_LABEL=\"{}\"/>",
            xml(&rel.target),
            xml(&rel.title)
        );
    }
    for (i, child) in t.children.iter().enumerate() {
        let side = branch_positions.then_some(if i < t.children.len().div_ceil(2) {
            "right"
        } else {
            "left"
        });
        free_node(out, s, child, side, false, false, false);
    }
    if sheet_root {
        for t in &s.floating {
            free_node(
                out,
                s,
                t,
                branch_positions.then_some("right"),
                false,
                false,
                true,
            );
        }
    }
    out.push_str("</node>\n");
}

pub(super) fn document(book: &Workbook, format: &str) -> String {
    let mut out = String::new();
    let multi = book.sheets.len() > 1;
    match format{
        "csv"=>out.push_str("Sheet,Depth,Path,Title,Notes,Labels,Markers,Link,TaskProgress,TaskStart,TaskDue,TaskAssignee,Callout,Equation\n"),
        "html"|"htm"=>{let _=write!(out,"<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\"><title>{}</title><style>body{{font:16px/1.6 system-ui,sans-serif;color:#1F2329;background:#fff;max-width:820px;margin:40px auto;padding:0 24px}}.label,.task{{font-size:.8em;background:#eef2f6;padding:2px 5px;border-radius:4px}}blockquote{{white-space:pre-wrap;border-inline-start:3px solid #cdd3da;padding-inline-start:12px}}</style></head><body>\n",xml(&book.sheets[0].root.title));}
        "mm"|"freemind"=>{out.push_str("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<map version=\"1.0.1\">\n");
            if multi{let _=writeln!(out,"<node ID=\"ID_WORKBOOK\" TEXT=\"{}\">",xml(&book.sheets[0].title));}
            for (i,s) in book.sheets.iter().enumerate(){
                let side=multi.then_some(if i<book.sheets.len().div_ceil(2){"right"}else{"left"});
                free_node(&mut out,s,&s.root,side,true,!multi,false);
            }
            if multi{out.push_str("</node>\n");}out.push_str("</map>\n");return out;}
        _=>{}
    }
    for (i, s) in book.sheets.iter().enumerate() {
        let s = normalized(s);
        match format {
            "md" | "markdown" => {
                if i > 0 {
                    out.push_str("\n---\n\n");
                }
                markdown(&mut out, &s, multi);
            }
            "txt" | "text" => {
                if i > 0 {
                    out.push_str("\n========================================\n\n");
                }
                if multi || s.title != s.root.title {
                    let _ = writeln!(
                        out,
                        "{}\n{}\n",
                        s.title,
                        "-".repeat(s.title.chars().count().clamp(3, 40))
                    );
                }
                for t in std::iter::once(&s.root).chain(&s.floating) {
                    text_node(&mut out, t, 0);
                }
            }
            "html" | "htm" => {
                if i > 0 {
                    out.push_str("<hr>");
                }
                let _ = write!(out, "<section><h1>{}</h1><ul>", xml(&s.title));
                html_node(&mut out, &s.root);
                out.push_str("</ul>");
                if !s.floating.is_empty() {
                    out.push_str("<h2>Floating Topics</h2><ul>");
                    for t in &s.floating {
                        html_node(&mut out, t);
                    }
                    out.push_str("</ul>");
                }
                out.push_str("</section>\n");
            }
            "csv" => {
                csv(&mut out, &s, &s.root, &mut vec![], 0);
                for t in &s.floating {
                    csv(&mut out, &s, t, &mut vec!["Floating".into()], 0);
                }
            }
            _ => {}
        }
    }
    if matches!(format, "html" | "htm") {
        out.push_str("</body></html>\n");
    }
    out
}
