use crate::{
    parse_live_code, read_xmind_file, serialize_live_code, write_xmind_file,
    LiveCodeFormat, Sheet, TaskInfo, Topic, Workbook,
};
use anyhow::{Context, Result};
use serde_json::{json, Value};
use std::fs::File;

fn task_topic(progress: i64) -> Topic {
    let mut topic = Topic::new("Task");
    topic.task = Some(TaskInfo { progress, ..TaskInfo::default() });
    topic
}

fn markdown_task(output: &str) -> Result<Value> {
    let heading = output.lines().find(|line| line.starts_with("# "))
        .context("Markdown must contain the authored root heading")?;
    let (_, task) = heading.rsplit_once(" @task")
        .context("Lossless task metadata must use the JSON task form")?;
    Ok(serde_json::from_str(task)?)
}

#[test]
fn xmind_files_keep_native_integer_tasks_on_attached_and_floating_topics() -> Result<()> {
    let mut root = task_topic(i64::MIN);
    root.task.as_mut().context("root task")?.native_fields
        .insert("vendorTask".into(), json!({"counter": u64::MAX}));
    root.children.push(task_topic(i64::MAX));
    root.children.push(Topic::new("No task"));
    let mut sheet = Sheet::new("Tasks", root);
    sheet.floating.push(task_topic(-9_007_199_254_740_992));
    let book = Workbook::single_sheet(sheet);
    let directory = tempfile::tempdir()?;
    let path = directory.path().join("task-progress.xmind");
    write_xmind_file(&book, &path)?;

    let mut archive = zip::ZipArchive::new(File::open(&path)?)?;
    let content: Value = serde_json::from_reader(archive.by_name("content.json")?)?;
    let root = &content[0]["rootTopic"];
    for (topic, expected) in [
        (root, i64::MIN),
        (&root["children"]["attached"][0], i64::MAX),
        (&root["children"]["detached"][0], -9_007_199_254_740_992),
    ] {
        assert_eq!(topic["aexus"]["task"]["progress"].as_i64(), Some(expected));
    }
    assert_eq!(root["aexus"]["task"]["vendorTask"]["counter"].as_u64(), Some(u64::MAX));
    assert!(root["children"]["attached"][1]["aexus"]["task"].is_null());

    let decoded = read_xmind_file(&path)?;
    assert_eq!(decoded.sheets[0].root.task, book.sheets[0].root.task);
    assert_eq!(decoded.sheets[0].root.children[0].task, book.sheets[0].root.children[0].task);
    assert_eq!(decoded.sheets[0].floating[0].task, book.sheets[0].floating[0].task);
    assert!(decoded.sheets[0].root.children[1].task.is_none());
    Ok(())
}

#[test]
fn markdown_preserves_native_progress_outside_the_percentage_domain() -> Result<()> {
    for progress in [-1, 101, i64::MIN, i64::MAX, -9_007_199_254_740_992, 9_007_199_254_740_992] {
        let sheet = Sheet::new("Tasks", task_topic(progress));
        let output = serialize_live_code(&sheet, LiveCodeFormat::Markdown);
        assert_eq!(markdown_task(&output)?["progress"].as_i64(), Some(progress));
        let parsed = parse_live_code(&output, LiveCodeFormat::Markdown, None);
        assert_eq!(parsed.sheet.root.task, sheet.root.task);
    }
    Ok(())
}

#[test]
fn markdown_preserves_task_extensions_even_with_an_ordinary_percentage() -> Result<()> {
    let mut topic = task_topic(50);
    topic.task.as_mut().context("task")?.native_fields
        .insert("vendorTask".into(), json!({"counter": u64::MAX, "labels": ["keep"]}));
    let sheet = Sheet::new("Tasks", topic);
    let output = serialize_live_code(&sheet, LiveCodeFormat::Markdown);
    let native = markdown_task(&output)?;
    assert_eq!(native["progress"].as_i64(), Some(50));
    assert_eq!(native["vendorTask"]["counter"].as_u64(), Some(u64::MAX));
    let parsed = parse_live_code(&output, LiveCodeFormat::Markdown, None);
    assert_eq!(parsed.sheet.root.task, sheet.root.task);
    Ok(())
}

#[test]
fn markdown_escaped_task_fields_keep_native_json_numbers() -> Result<()> {
    let mut topic = task_topic(50);
    topic.task.as_mut().context("task")?.assignee = "A,B]\n\"quoted\"".into();
    let sheet = Sheet::new("Tasks", topic);
    let output = serialize_live_code(&sheet, LiveCodeFormat::Markdown);
    assert_eq!(markdown_task(&output)?["progress"].as_i64(), Some(50));
    let parsed = parse_live_code(&output, LiveCodeFormat::Markdown, None);
    assert_eq!(parsed.sheet.root.task, sheet.root.task);
    Ok(())
}

#[test]
fn ordinary_markdown_task_syntax_remains_unchanged() -> Result<()> {
    for (progress, expected) in [
        (0, "# [ ] Task"),
        (50, "# [ ] Task [50%]"),
        (100, "# [x] Task"),
    ] {
        let sheet = Sheet::new("Tasks", task_topic(progress));
        let output = serialize_live_code(&sheet, LiveCodeFormat::Markdown);
        let heading = output.lines().find(|line| line.starts_with("# ")).context("root heading")?;
        assert_eq!(heading, expected);
        assert!(!output.contains(" @task"));
        let parsed = parse_live_code(&output, LiveCodeFormat::Markdown, None);
        assert_eq!(parsed.sheet.root.task, sheet.root.task);
    }
    Ok(())
}
