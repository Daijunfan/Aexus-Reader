use super::*;
use crate::models::CodablePoint;
use serde_json::json;

fn rect(y: f64, height: f64) -> CodableRect {
    CodableRect { x: 0.25, y, width: 0.5, height, is_normalized: true }
}

#[test]
fn pending_lines_require_positive_area_in_the_visible_page() {
    let lines = [rect(0.125, 0.125), rect(0.5, 0.125)];
    let hit = |r: CodableRect| lines.iter().any(|line| overlaps(line, &r));
    assert!(!hit(rect(0.25, 0.25))); // gap, touching both edges
    assert!(!hit(rect(0.55, 0.)));
    assert!(!hit(CodableRect { x: 0.75, ..lines[0] }));
    assert!(hit(rect(0.5, 0.25)));
    assert!(hit(rect(0.625, -0.125)));
    assert!(!overlaps(&rect(-0.5, 0.375), &rect(-0.25, 0.5)));
}

#[test]
fn annotation_prefers_real_rect_then_uses_finite_points_in_its_declared_units() -> anyhow::Result<()> {
    let mut mark: PageAnnotation = serde_json::from_value(json!({
        "id":"stroke", "documentID":"pdf", "studySetID":"", "pageIndex":0,
        "kind":"inkPen", "createdAt":1, "rect":rect(0.5, -0.001)
    }))?;
    mark.points = vec![CodablePoint { x: 0.25, y: 0.125 }, CodablePoint { x: f64::NAN, y: 1. }];
    assert_eq!(annotation_bounds(&mark), Some(mark.rect));
    mark.rect.width = 0.;
    assert_eq!(annotation_bounds(&mark), Some(CodableRect {
        x: 0.25, y: 0.125, width: 0.005, height: 0.005, is_normalized: true,
    }));
    mark.rect.is_normalized = false;
    assert_eq!(annotation_bounds(&mark), Some(CodableRect {
        x: 0.25, y: 0.125, width: 2., height: 2., is_normalized: false,
    }));
    mark.points.clear();
    assert!(annotation_bounds(&mark).is_none());
    Ok(())
}

#[test]
fn finite_components_do_not_permit_overflowed_corners() {
    assert!(!finite_edges(&rect(f64::MAX, f64::MAX)));
    assert!(!finite_edges(&CodableRect { x: -f64::MAX, width: -f64::MAX, ..rect(0., 1.) }));
    assert!(finite_edges(&rect(1., -1.)));
}
