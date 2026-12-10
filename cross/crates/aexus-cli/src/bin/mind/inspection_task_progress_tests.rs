use super::{rows, Query};
use aexus_mind::{Sheet, TaskInfo, Topic};
use serde_json::json;

#[test]
fn task_rows_share_one_progress_wire_value_at_both_levels() {
    for (progress, expected) in [
        (0, json!(0)),
        (50, json!(50)),
        (100, json!(100)),
        (-9_007_199_254_740_991, json!(-9_007_199_254_740_991_i64)),
        (9_007_199_254_740_991, json!(9_007_199_254_740_991_i64)),
        (-9_007_199_254_740_992, json!("-9007199254740992")),
        (9_007_199_254_740_992, json!("9007199254740992")),
        (i64::MIN, json!("-9223372036854775808")),
        (i64::MAX, json!("9223372036854775807")),
    ] {
        let mut topic = Topic::new("Task");
        topic.task = Some(TaskInfo { progress, ..TaskInfo::default() });
        let sheet = Sheet::new("Tasks", topic);
        let mut result = Vec::new();
        rows(&sheet, &Query::Tasks, &mut result);
        assert_eq!(result.len(), 1);
        assert_eq!(result[0]["progress"], expected);
        assert_eq!(result[0]["task"]["progress"], expected);
    }
}
