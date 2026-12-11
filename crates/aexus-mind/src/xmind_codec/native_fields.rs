//! Native XMind fields whose wire representation can differ from the editable value.
//! Leave unrecognized vendor data and unchanged native scalars intact.

use super::{items, object, optional, Object};
use crate::{Point2D, Topic, TopicStyle};
use serde_json::{json, Value};

pub(super) fn number(v: &Value) -> Option<f64> {
    v.as_f64().or_else(|| {
        let s = v.as_str()?.trim();
        s.strip_suffix("pt").unwrap_or(s).trim().parse().ok()
    }).filter(|n| n.is_finite())
}

pub(super) fn point(v: &Value) -> Option<Point2D> {
    Some(Point2D::new(number(&v["x"])?, number(&v["y"])?))
}

pub(super) fn set_point(raw: &mut Object, key: &str, edited: Option<Point2D>) {
    if raw.get(key).and_then(point) == edited {
        return;
    }
    let mut fields = raw.get(key).map(object).unwrap_or_default();
    if let Some(p) = edited {
        for (axis, n) in [("x", p.x), ("y", p.y)] {
            if fields.get(axis).and_then(number) != Some(n) {
                fields.insert(axis.into(), json!(n));
            }
        }
    } else {
        fields.remove("x");
        fields.remove("y");
    }
    if fields.is_empty() {
        raw.remove(key);
    } else {
        raw.insert(key.into(), Value::Object(fields));
    }
}

pub(super) fn primary(list: &[Value]) -> Option<usize> {
    list.iter().position(Value::is_object).filter(|&i| list[i]["title"].is_string())
}

pub(super) fn put_callout(children: &mut Object, topic: &Topic) {
    let mut list = children.get("callout").map_or(&[][..], items).to_vec();
    let cleared = topic.extras.get("aexus").and_then(|v| v.get("callout")).is_some_and(Value::is_null);
    let index = if cleared { None } else { primary(&list) };
    if let Some(text) = &topic.callout {
        let id = || {
            let base = format!("{}-callout", topic.id);
            let mut id = base.clone();
            let mut suffix = 1;
            while list.iter().any(|v| v["id"] == id.as_str()) {
                id = format!("{base}-{suffix}");
                suffix += 1;
            }
            id
        };
        if let Some(i) = index {
            if list[i]["id"].as_str().is_none_or(str::is_empty) {
                let new_id = id();
                list[i]["id"] = Value::String(new_id);
            }
            if list[i]["title"] != text.as_str() {
                list[i]["title"] = json!(text);
                if let Some(fields) = list[i].as_object_mut() {
                    fields.remove("titleUnedited");
                }
            }
        } else {
            let new_id = id();
            list.insert(0, json!({"id":new_id,"class":"topic","title":text}));
        }
    } else if let Some(i) = index {
        list.remove(i);
    } else {
        return;
    }
    children.insert("callout".into(), Value::Array(list));
}

fn opacity(v: &Value) -> Option<f64> {
    let value = match v.as_str().and_then(|s| s.trim().strip_suffix('%')) {
        Some(percent) => percent.parse::<f64>().ok()? / 100.0,
        None => number(v)?,
    };
    (0.0..=1.0).contains(&value).then_some(value)
}

fn weight(v: &Value) -> Option<bool> {
    match v.as_str().unwrap_or_default().trim().to_ascii_lowercase().as_str() {
        "bold" | "bolder" => Some(true),
        "normal" | "regular" => Some(false),
        _ => number(v).filter(|n| (100.0..=900.0).contains(n)).map(|n| n >= 600.0),
    }
}

fn italic(v: &Value) -> Option<bool> {
    match v.as_str()?.trim().to_ascii_lowercase().as_str() {
        "italic" | "oblique" => Some(true),
        "normal" => Some(false),
        _ => None,
    }
}

fn dash(v: &Value) -> Option<&'static str> {
    match v.as_str()?.trim().to_ascii_lowercase().as_str() {
        "solid" | "none" => Some("solid"),
        "dash" | "dashed" => Some("dashed"),
        "dot" | "dotted" => Some("dotted"),
        _ => None,
    }
}

fn tokens(v: &Value) -> impl Iterator<Item = &str> {
    v.as_str().unwrap_or_default().split(|c: char| c == ',' || c.is_whitespace())
        .filter(|s| !s.is_empty())
}

fn decoration(v: &Value) -> Option<(bool, bool)> {
    let mut underline = false;
    let mut strike = false;
    let mut none = false;
    for token in tokens(v) {
        match token.to_ascii_lowercase().as_str() {
            "underline" => underline = true,
            "line-through" | "strikethrough" => strike = true,
            "none" => none = true,
            _ => {}
        }
    }
    (none || underline || strike).then_some((underline, strike))
}

pub(super) fn read_style(props: &Value, style: &mut TopicStyle) {
    style.font_size = number(&props["fo:font-size"]).or(style.font_size);
    style.bold = weight(&props["fo:font-weight"]).or(style.bold);
    style.italic = italic(&props["fo:font-style"]).or(style.italic);
    style.fixed_width = number(&props["svg:width"]).or(style.fixed_width);
    style.fill_opacity = opacity(&props["svg:fill-opacity"]).or(style.fill_opacity);
    style.border_width = super::relationship_width(&props["border-line-width"]).or(style.border_width);
    if let Some(width) = number(&props["line-width"]) {
        style.line_width = width;
    }
    if let Some((underline, strike)) = decoration(&props["fo:text-decoration"]) {
        style.underline = Some(underline);
        style.strikethrough = Some(strike);
    }
    for (key, field) in [("border-line-pattern", &mut style.border_dash), ("line-pattern", &mut style.branch_dash)] {
        if let Some(pattern) = dash(&props[key]) {
            *field = Some(pattern.into());
        }
    }
}

pub(super) fn write_style(props: &mut Object, style: &TopicStyle) {
    let font_size = props.get("fo:font-size").and_then(number);
    let width = props.get("svg:width").and_then(number);
    let border = props.get("border-line-width").and_then(super::relationship_width);
    let fill = props.get("svg:fill-opacity").and_then(opacity);
    for (key, old, next, points) in [
        ("fo:font-size", font_size, style.font_size, true),
        ("svg:width", width, style.fixed_width, false),
        ("border-line-width", border, style.border_width, true),
        ("svg:fill-opacity", fill, style.fill_opacity, false),
    ] {
        if old != next {
            optional(props, key, next.map_or(Value::Null, |n| {
                if points { json!(format!("{n}pt")) } else { json!(n) }
            }));
        }
    }
    let line = props.get("line-width").and_then(number);
    if line.unwrap_or(2.0) != style.line_width {
        props.insert("line-width".into(), json!(style.line_width.to_string()));
    }
    let bold = props.get("fo:font-weight").and_then(weight);
    let slant = props.get("fo:font-style").and_then(italic);
    for (key, old, next, enabled) in [
        ("fo:font-weight", bold, style.bold, "bold"),
        ("fo:font-style", slant, style.italic, "italic"),
    ] {
        if old != next {
            optional(props, key, json!(next.map(|yes| if yes { enabled } else { "normal" })));
        }
    }
    for (key, next) in [("border-line-pattern", &style.border_dash), ("line-pattern", &style.branch_dash)] {
        if props.get(key).and_then(dash) != next.as_deref() {
            optional(props, key, json!(next.as_deref().map(|s| match s {
                "dotted" => "dot", "dashed" => "dash", other => other,
            })));
        }
    }
    let key = "fo:text-decoration";
    let old = props.get(key).unwrap_or(&Value::Null);
    let prior = decoration(old);
    let next = (style.underline, style.strikethrough);
    if (prior.map(|p| p.0), prior.map(|p| p.1)) != next {
        let mut keep: Vec<_> = tokens(old).filter(|s| !matches!(
            s.to_ascii_lowercase().as_str(), "underline" | "line-through" | "strikethrough" | "none"
        )).collect();
        if next.0 == Some(true) { keep.push("underline"); }
        if next.1 == Some(true) { keep.push("line-through"); }
        if keep.is_empty() && (next.0 == Some(false) || next.1 == Some(false)) {
            keep.push("none");
        }
        let encoded = (!keep.is_empty()).then(|| keep.join(" "));
        optional(props, key, json!(encoded));
    }
}
