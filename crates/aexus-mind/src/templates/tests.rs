use super::catalog::entries;
use anyhow::Result;
use super::*;
#[test]
fn native_catalog_materializes_every_seed_with_fresh_ids() -> Result<()> {
    assert_eq!(entries().len(), 65);
    assert_eq!(markers().as_array().unwrap().len(), 8);
    let date = |offset:i64|Some(format!("test-day-{offset}"));
    for t in entries() {
        let (meta, book) = make(&t.id,&date)?;
        assert_eq!(meta["sheetCount"], book.sheets.len() as u64);
        assert_eq!(
            meta["topicCount"],
            t.sheets.iter().map(|s| s.root.count() as u64).sum::<u64>()
        );
        for s in &book.sheets {
            for edge in &s.relationships {
                assert!(s.find(&edge.source).is_some() && s.find(&edge.target).is_some());
            }
        }
    }
    let (_, a) = make("zh-project-planning",&date)?;
    let (_, b) = make("项目规划与交付",&date)?;
    assert_eq!(a.sheets.len(), 2);
    assert_ne!(a.sheets[0].root.id, b.sheets[0].root.id);
    let schedule = &a.sheets[0].root.children[4].children[0]
        .task
        .as_ref()
        .unwrap();
    assert_eq!(schedule.assignee, "研发");
    assert!(schedule.start.is_some() && schedule.due.is_some());
    assert_eq!(
        list(Some("prójects"), Some("研发 里程碑"), None, None)?.len(),
        1
    );
    assert_eq!(
        list(None, Some("ＳＣＡＭＰＥＲ"), None, None)?[0]["id"],
        "scamper"
    );
    Ok(())
}
