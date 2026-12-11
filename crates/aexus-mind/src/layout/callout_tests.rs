use super::{tail, Rect};
use crate::layout::{callout_text, compute_sheet_layout};
use crate::model::{Point2D, Sheet, Topic};

#[test]
fn tail_tracks_the_owner_and_disappears_for_overlapping_bodies() {
    let owner = Rect::centered(100., 40.);
    let above = Rect { left: 8., top: -70., right: 68., bottom: -42. };
    let points = tail(owner, above);
    assert_eq!(points, [
        Point2D::new(38., -20.),
        Point2D::new(32., -43.),
        Point2D::new(44., -43.),
    ]);
    let right = Rect { left: 70., top: -14., right: 130., bottom: 14. };
    assert_eq!(tail(owner, right), [
        Point2D::new(50., 0.),
        Point2D::new(71., -6.),
        Point2D::new(71., 6.),
    ]);
    assert!(tail(owner, owner).is_empty());
    let touching = Rect { left: 50., top: -14., right: 110., bottom: 14. };
    assert!(tail(owner, touching).is_empty());
}

#[test]
fn long_callout_has_full_body_but_bounded_solver_reservation() {
    let mut topic = Topic::new("Root");
    topic.callout = Some("A line\r\n".repeat(30));
    let body = callout_text::topic_size(&topic).expect("nonempty callout");
    assert!(body.height() > 120.);
    let frame = Rect::centered(144., 54.);
    let automatic = callout_text::reservation(&topic, frame).expect("reservation");
    assert_eq!(automatic.height(), 134.);
    assert_eq!(automatic.left, 8.);
    assert_eq!(automatic.bottom, frame.top);
    topic.callout_offset = Some(Point2D::new(4000., -4000.));
    let manual = callout_text::reservation(&topic, frame).expect("manual reservation");
    assert_eq!(manual.height(), 120.);
    assert_eq!((manual.mid_x(), manual.mid_y()), (320., -240.));
    assert_eq!(callout_text::lines("first\r\nsecond\rthird"), ["first", "second", "third"]);
}

#[test]
fn layout_emits_stable_visible_callouts_and_applies_offset_once() {
    let mut root = Topic::new("Root");
    root.position = Some(Point2D::new(40., 50.));
    root.callout = Some("Root\r\nnote".into());
    root.callout_offset = Some(Point2D::new(300., -200.));
    let mut branch = Topic::new("Branch");
    branch.callout = Some("  Visible  ".into());
    branch.collapsed = true;
    let mut hidden = Topic::new("Hidden");
    hidden.callout = Some("Hidden note".into());
    branch.children.push(hidden);
    root.children.push(branch);
    let mut blank = Topic::new("Blank");
    blank.callout = Some(" \t\r\n".into());
    root.children.push(blank);
    let mut sheet = Sheet::new("Callouts", root);
    let mut floating = Topic::new("Floating");
    floating.callout = Some("Floating note".into());
    sheet.floating.push(floating);
    let layout = compute_sheet_layout(&sheet, false);
    let ids: Vec<_> = layout.callouts.iter().map(|callout| callout.topic_id.as_str()).collect();
    assert_eq!(ids, [sheet.root.id.as_str(), sheet.root.children[0].id.as_str(), sheet.floating[0].id.as_str()]);
    let callout = &layout.callouts[0];
    let owner = layout.nodes.iter().find(|node| node.id == sheet.root.id).expect("root node");
    assert_eq!(callout.text, "Root\nnote");
    assert!((callout.body.x + callout.body.width / 2. - (owner.x + owner.width / 2.) - 300.).abs() < 1e-9);
    assert!((callout.body.y + callout.body.height / 2. - (owner.y + owner.height / 2.) + 200.).abs() < 1e-9);
    assert_eq!(callout.text_rect.x, callout.body.x + 8.);
    assert_eq!(callout.text_rect.y, callout.body.y + 5.);
    assert_eq!((callout.corner_radius, callout.font_size), (8., 11.));
    for callout in &layout.callouts {
        assert!(layout.bounds_min_x <= callout.bounds.x);
        assert!(layout.bounds_min_y <= callout.bounds.y);
        assert!(layout.bounds_max_x >= callout.bounds.x + callout.bounds.width);
        assert!(layout.bounds_max_y >= callout.bounds.y + callout.bounds.height);
        assert!(matches!(callout.tail.len(), 0 | 3));
    }
}

#[test]
fn callout_wire_keys_are_exact_and_old_layouts_default_to_empty() -> anyhow::Result<()> {
    let mut sheet = Sheet::new("Wire", Topic::new("Root"));
    sheet.root.callout = Some("Note".into());
    let layout = compute_sheet_layout(&sheet, false);
    let mut wire = serde_json::to_value(&layout)?;
    let keys: std::collections::BTreeSet<_> = wire["callouts"][0]
        .as_object().expect("callout object").keys().map(String::as_str).collect();
    assert_eq!(keys, ["topicId", "text", "body", "textRect", "tail", "bounds", "cornerRadius", "fontSize"].into_iter().collect());
    wire.as_object_mut().expect("layout object").remove("callouts");
    let old: crate::SheetLayout = serde_json::from_value(wire)?;
    assert!(old.callouts.is_empty());
    Ok(())
}
