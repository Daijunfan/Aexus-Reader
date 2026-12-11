//! Shared geometry for layout solving, branch routing, and annotations.

use crate::model::Point2D;

#[derive(Debug, Clone, Copy, Default, PartialEq)]
pub(super) struct Rect {
    pub(super) left: f64,
    pub(super) top: f64,
    pub(super) right: f64,
    pub(super) bottom: f64,
}

impl Rect {
    pub(super) fn centered(w: f64, h: f64) -> Self {
        Self {
            left: -w * 0.5,
            right: w * 0.5,
            top: -h * 0.5,
            bottom: h * 0.5,
        }
    }
    pub(super) fn width(self) -> f64 {
        self.right - self.left
    }
    pub(super) fn height(self) -> f64 {
        self.bottom - self.top
    }
    pub(super) fn mid_x(self) -> f64 {
        (self.left + self.right) * 0.5
    }
    pub(super) fn mid_y(self) -> f64 {
        (self.top + self.bottom) * 0.5
    }
    pub(super) fn offset(self, p: Point2D) -> Self {
        Self {
            left: self.left + p.x,
            right: self.right + p.x,
            top: self.top + p.y,
            bottom: self.bottom + p.y,
        }
    }
    pub(super) fn union(self, other: Self) -> Self {
        Self {
            left: self.left.min(other.left),
            right: self.right.max(other.right),
            top: self.top.min(other.top),
            bottom: self.bottom.max(other.bottom),
        }
    }
    pub(super) fn pad(self, pad: f64) -> Self {
        Self {
            left: self.left - pad,
            right: self.right + pad,
            top: self.top - pad,
            bottom: self.bottom + pad,
        }
    }
}

pub(super) fn finite(point: Option<Point2D>) -> Option<Point2D> {
    point.filter(|p| p.x.is_finite() && p.y.is_finite())
}

pub(super) fn curve_point(p: &[Point2D; 4], t: f64) -> Point2D {
    let u = 1.0 - t;
    let f = |a, b, c, d| u * u * u * a + 3.0 * u * u * t * b + 3.0 * u * t * t * c + t * t * t * d;
    Point2D::new(
        f(p[0].x, p[1].x, p[2].x, p[3].x),
        f(p[0].y, p[1].y, p[2].y, p[3].y),
    )
}


impl From<Rect> for super::LayoutRect {
    fn from(rect: Rect) -> Self {
        Self { x: rect.left, y: rect.top, width: rect.width(), height: rect.height() }
    }
}

impl From<super::LayoutRect> for Rect {
    fn from(rect: super::LayoutRect) -> Self {
        Self { left: rect.x, top: rect.y, right: rect.x + rect.width, bottom: rect.y + rect.height }
    }
}
