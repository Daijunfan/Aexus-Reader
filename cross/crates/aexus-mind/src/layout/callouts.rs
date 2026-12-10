//! Final body, text, tail, and painted bounds shared by canvas and export.

use super::callout_text::{normalized, FONT_SIZE, TEXT_INSET_X, TEXT_INSET_Y};
use super::geometry::Rect;
use super::topology::Node;
use super::{LayoutCallout, LayoutRect};
use crate::model::Point2D;

const CORNER_RADIUS: f64 = 8.;
const PAINT_OUTSET: f64 = 2.;
const TAIL_MARGIN: f64 = 13.;
const TAIL_HALF_WIDTH: f64 = 6.;
const TAIL_OVERLAP: f64 = 1.;

fn usable(rect: Rect) -> bool {
    [rect.left, rect.top, rect.right, rect.bottom]
        .into_iter()
        .all(f64::is_finite)
        && rect.width() > 0.
        && rect.height() > 0.
}

fn tail(owner: Rect, body: Rect) -> Vec<Point2D> {
    let intersects = owner.left <= body.right
        && body.left <= owner.right
        && owner.top <= body.bottom
        && body.top <= owner.bottom;
    if !usable(owner) || !usable(body) || intersects {
        return Vec::new();
    }
    let tip = Point2D::new(
        body.mid_x().clamp(owner.left, owner.right),
        body.mid_y().clamp(owner.top, owner.bottom),
    );
    let dx = tip.x - body.mid_x();
    let dy = tip.y - body.mid_y();
    if dx.abs() / body.width().max(1.) > dy.abs() / body.height().max(1.) {
        let margin = TAIL_MARGIN.min(body.height() / 2.);
        let y = tip.y.clamp(body.top + margin, body.bottom - margin);
        let x = if dx < 0. { body.left + TAIL_OVERLAP } else { body.right - TAIL_OVERLAP };
        vec![tip, Point2D::new(x, y - TAIL_HALF_WIDTH), Point2D::new(x, y + TAIL_HALF_WIDTH)]
    } else {
        let margin = TAIL_MARGIN.min(body.width() / 2.);
        let x = tip.x.clamp(body.left + margin, body.right - margin);
        let y = if dy < 0. { body.top + TAIL_OVERLAP } else { body.bottom - TAIL_OVERLAP };
        vec![tip, Point2D::new(x - TAIL_HALF_WIDTH, y), Point2D::new(x + TAIL_HALF_WIDTH, y)]
    }
}

pub(super) fn build(
    work: &[Node<'_>],
    frames: &[Rect],
    placed: Vec<(usize, Rect)>,
) -> Vec<LayoutCallout> {
    placed
        .into_iter()
        .filter_map(|(index, body)| {
            let topic = work.get(index)?.topic;
            let owner = *frames.get(index)?;
            let text = normalized(topic.callout.as_deref()?).into_owned();
            let tail = tail(owner, body);
            let bounds = tail.iter().fold(body.pad(PAINT_OUTSET), |bounds, &point| {
                bounds.union(Rect::centered(2. * PAINT_OUTSET, 2. * PAINT_OUTSET).offset(point))
            });
            Some(LayoutCallout {
                topic_id: topic.id.clone(),
                text,
                body: body.into(),
                text_rect: LayoutRect {
                    x: body.left + TEXT_INSET_X,
                    y: body.top + TEXT_INSET_Y,
                    width: body.width() - 2. * TEXT_INSET_X,
                    height: body.height() - 2. * TEXT_INSET_Y,
                },
                tail,
                bounds: bounds.into(),
                corner_radius: CORNER_RADIUS,
                font_size: FONT_SIZE,
            })
        })
        .collect()
}

#[cfg(test)]
#[path = "callout_tests.rs"]
mod tests;
