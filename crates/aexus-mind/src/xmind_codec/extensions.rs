//! Read and update interoperability extensions without changing the exact
//! task progress stored in the app-specific representation.

use super::{items, native_fields::number, object, optional, Object};
use crate::{TaskInfo, Topic};
use serde_json::{json, Value};

const MATH: &str = "org.xmind.ui.mathjax";
const TASK: &str = "org.xmind.ui.task";
const TODO: &str = "org.xmind.ui.todo";

fn formula(v: &Value) -> Option<&str> {
    v.as_str().or_else(|| v["content"].as_str()).filter(|s| !s.is_empty())
}

fn math_content(v: &Value) -> Option<&str> {
    formula(v).or_else(|| items(v).iter().find_map(formula))
}

pub(super) fn equation(v: &Value) -> Option<String> {
    items(&v["extensions"]).iter().filter(|entry| entry["provider"] == MATH)
        .find_map(|entry| math_content(&entry["content"])).map(str::to_owned)
}

fn completed(s: &str) -> bool {
    matches!(s.trim().to_ascii_lowercase().as_str(), "done" | "checked" | "completed" | "true")
}

fn task_content(v: &Value) -> Option<TaskInfo> {
    let scalar = v.as_str().filter(|s| !s.trim().is_empty());
    if !v.is_object() && scalar.is_none() && !v.is_boolean() {
        return None;
    }
    let progress = number(&v["progress"]).map(|n| n.round().clamp(0.0, 100.0) as i64)
        .unwrap_or_else(|| {
            let done = scalar.or_else(|| v["status"].as_str()).map(completed)
                .or_else(|| v.as_bool()).or_else(|| v["done"].as_bool()).unwrap_or(false);
            if done { 100 } else { 0 }
        });
    let field = |names: &[&str]| names.iter().find_map(|&key| v[key].as_str()).map(str::to_owned);
    Some(TaskInfo {
        progress,
        start: field(&["start", "startDate"]),
        due: field(&["due", "end", "dueDate"]),
        assignee: field(&["assignee"]).unwrap_or_default(),
        ..TaskInfo::default()
    })
}

fn task_provider(entry: &Value) -> bool {
    matches!(entry["provider"].as_str(), Some(TASK | TODO))
}

pub(super) fn task(v: &Value) -> Option<TaskInfo> {
    items(&v["extensions"]).iter().filter(|entry| task_provider(entry))
        .find_map(|entry| task_content(&entry["content"]))
        .or_else(|| task_content(&v["todo"]))
}

fn set_math(value: &mut Value, equation: &str) {
    if value.is_string() {
        *value = json!(equation);
    } else if value.is_object() {
        value["content"] = json!(equation);
    } else if let Some(rows) = value.as_array_mut() {
        if let Some(row) = rows.iter_mut().find(|row| formula(row).is_some()) {
            set_math(row, equation);
        } else {
            rows.push(json!({"name":"mathjax", "content":equation}));
        }
    }
}

fn set_task(content: &mut Value, task: &TaskInfo) {
    let mut fields = object(content);
    let progress = task.progress.clamp(0, 100);
    fields.insert("progress".into(), json!(progress));
    fields.insert("status".into(), json!(if progress == 100 { "done" } else { "todo" }));
    if fields.contains_key("done") { fields.insert("done".into(), json!(progress == 100)); }
    for (name, value) in [("start", task.start.as_deref()), ("startDate", task.start.as_deref()),
                          ("due", task.due.as_deref()), ("end", task.due.as_deref()),
                          ("dueDate", task.due.as_deref()), ("assignee", Some(task.assignee.as_str()))] {
        if matches!(name, "dueDate" | "startDate") && !fields.contains_key(name) { continue; }
        optional(&mut fields, name, json!(value.filter(|s| !s.is_empty())));
    }
    *content = Value::Object(fields);
}

pub(super) fn write(raw: &mut Object, topic: &Topic) {
    // Non-array extensions belong to an unknown producer. Leave those untouched.
    if raw.get("extensions").is_some_and(|v| !v.is_array() && !v.is_null()) {
        return;
    }
    let equation = topic.equation.as_deref().filter(|s| !s.is_empty());
    let mut has_math = false;
    let mut has_task = false;
    let mut list = match raw.remove("extensions") {
        Some(Value::Array(list)) => list,
        value => {
            if let Some(v) = value { raw.insert("extensions".into(), v); }
            Vec::new()
        }
    };
    list.retain_mut(|entry| {
        if entry["provider"] == MATH {
            if let Some(old) = math_content(&entry["content"]) {
                let Some(text) = equation else { return false };
                has_math = true;
                if old != text { set_math(&mut entry["content"], text); }
            }
        } else if task_provider(entry) {
            if let Some(old) = task_content(&entry["content"]) {
                let Some(task) = topic.task.as_ref() else { return false };
                has_task = true;
                if &old != task { set_task(&mut entry["content"], task); }
            }
        }
        true
    });
    if let Some(text) = equation.filter(|_| !has_math) {
        list.push(json!({"provider":MATH, "content":[{"name":"mathjax","content":text}]}));
    }
    let legacy = raw.get("todo").and_then(task_content);
    if let Some(task) = &topic.task {
        if !has_task {
            let mut content = Value::Null;
            set_task(&mut content, task);
            list.push(json!({"provider":TASK, "content":content}));
        }
        if legacy.as_ref().is_some_and(|old| old != task) {
            if let Some(value) = raw.get_mut("todo") { set_task(value, task); }
        }
    } else if legacy.is_some() {
        raw.remove("todo");
    }
    if !list.is_empty() {
        raw.insert("extensions".into(), Value::Array(list));
    }
}
