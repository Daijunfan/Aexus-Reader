use super::{encode, read};
use aexus_mind::{Point2D, Sheet, TaskInfo, Topic, Workbook};
use anyhow::Result;
use serde_json::{json, Value};

const SAFE_INTEGER: i64 = 9_007_199_254_740_991;

fn task_topic(title: &str, progress: i64) -> Topic {
    let mut topic = Topic::new(title);
    let mut task = TaskInfo { progress, ..TaskInfo::default() };
    task.native_fields.insert("vendor".into(), json!({"progress": "opaque"}));
    topic.task = Some(task);
    topic
}

#[test]
fn native_workbook_restores_int64_tasks_in_roots_children_and_floating_topics() -> Result<()> {
    for progress in [
        i64::MIN, -SAFE_INTEGER - 2, -SAFE_INTEGER - 1, -SAFE_INTEGER,
        0, SAFE_INTEGER, SAFE_INTEGER + 1, SAFE_INTEGER + 2, i64::MAX,
    ] {
        let mut root = task_topic("Root", progress);
        root.position = Some(Point2D::new(12.5, -3.0));
        root.extras.insert("task".into(), json!({"progress": "vendor string"}));
        root.native_fields.insert("vendor".into(), json!({
            "children": [{"task": {"progress": "leave nested vendor data alone"}}],
        }));
        root.children.push(task_topic("Child", i64::MIN));
        let mut sheet = Sheet::new("Tasks", root);
        let mut floating = task_topic("Floating", i64::MAX);
        floating.children.push(task_topic("Floating child", SAFE_INTEGER + 1));
        sheet.floating.push(floating);
        let book = Workbook::single_sheet(sheet);

        let wire = serde_json::to_value(&book)?;
        let expected = if (-SAFE_INTEGER..=SAFE_INTEGER).contains(&progress) {
            json!(progress)
        } else {
            json!(progress.to_string())
        };
        assert_eq!(wire["sheets"][0]["root"]["task"]["progress"], expected);
        let received: Workbook = serde_json::from_value(wire)?;
        let bytes = encode(&received)?;
        let native: Value = serde_json::from_slice(&bytes)?;
        for (pointer, expected) in [
            ("/sheets/0/root/task/progress", progress),
            ("/sheets/0/root/children/0/task/progress", i64::MIN),
            ("/sheets/0/floating/0/task/progress", i64::MAX),
            ("/sheets/0/floating/0/children/0/task/progress", SAFE_INTEGER + 1),
        ] {
            assert_eq!(native.pointer(pointer).and_then(Value::as_i64), Some(expected));
        }
        let native_root = &native["sheets"][0]["root"];
        assert_eq!(native_root["position"], json!([12.5, -3.0]));
        assert_eq!(native_root["task"]["vendor"], json!({"progress": "opaque"}));
        assert_eq!(native_root["extras"]["task"], json!({"progress": "vendor string"}));
        assert_eq!(native_root["vendor"], json!({
            "children": [{"task": {"progress": "leave nested vendor data alone"}}],
        }));
        assert_eq!(read(&bytes)?, received);
    }
    Ok(())
}
