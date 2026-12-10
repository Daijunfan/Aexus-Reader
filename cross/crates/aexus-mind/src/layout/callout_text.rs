//! Portable callout text measurement and the deliberately smaller solver reserve.
//! Wrapping shares the layout's system-font advances; host shaping still needs
//! comparison with CoreText for fallback fonts, ligatures, and complex scripts.

use super::geometry::{finite, Rect};
use super::measure::callout_character_width;
use crate::model::{Point2D, Topic};
use std::borrow::Cow;

pub(super) const FONT_SIZE: f64 = 11.;
pub(super) const TEXT_INSET_X: f64 = 8.;
pub(super) const TEXT_INSET_Y: f64 = 5.;
pub(crate) const LINE_HEIGHT: f64 = (1980. + 432.) * FONT_SIZE / 2048.;
const MAX_WIDTH: f64 = 240.;
const TEXT_WIDTH: f64 = MAX_WIDTH - 2. * TEXT_INSET_X;
const MIN_WIDTH: f64 = 60.;
const MIN_HEIGHT: f64 = 28.;
const RESERVE_HEIGHT: f64 = 120.;
const RESERVE_GAP: f64 = 14.;
const RESERVE_OFFSET_X: f64 = 320.;
const RESERVE_OFFSET_Y: f64 = 240.;
const RESERVE_LEFT: f64 = 8.;

pub(super) fn normalized(text: &str) -> Cow<'_, str> {
    if text.contains('\r') {
        Cow::Owned(text.replace("\r\n", "\n").replace('\r', "\n"))
    } else {
        Cow::Borrowed(text)
    }
}

fn break_after(c: char) -> bool {
    c.is_whitespace()
        || matches!(c, '-' | '/')
        || matches!(c as u32, 0x2e80..=0x9fff | 0xf900..=0xfaff | 0x20000..=0x323af)
}

/// Visit borrowed line slices in one pass. Explicit empty lines remain visible;
/// whitespace at an automatic wrap is consumed without changing the stored text.
fn visit_lines(text: &str, mut emit: impl FnMut(&str)) {
    for paragraph in text.split('\n') {
        let mut start = 0;
        let mut width = 0.;
        let mut last_break: Option<(usize, f64)> = None;
        let mut emitted = false;
        let mut wrapped = false;
        for (at, c) in paragraph.char_indices() {
            let advance = callout_character_width(c);
            if width + advance > TEXT_WIDTH && at > start {
                let (split, consumed) = last_break
                    .filter(|(split, _)| *split > start)
                    .unwrap_or((at, width));
                emit(paragraph[start..split].trim_end());
                emitted = true;
                wrapped = true;
                start = split;
                width = (width - consumed).max(0.);
                last_break = None;
                if width + advance > TEXT_WIDTH && at > start {
                    emit(paragraph[start..at].trim_end());
                    start = at;
                    width = 0.;
                }
            }
            if wrapped && at == start && c.is_whitespace() {
                start = at + c.len_utf8();
                continue;
            }
            width += advance;
            if break_after(c) {
                last_break = Some((at + c.len_utf8(), width));
            }
        }
        if start < paragraph.len() || !emitted {
            emit(paragraph[start..].trim_end());
        }
    }
}

pub(crate) fn lines(text: &str) -> Vec<String> {
    let text = normalized(text);
    let mut lines = Vec::new();
    visit_lines(&text, |line| lines.push(line.to_owned()));
    lines
}

pub(super) fn size(text: &str) -> Rect {
    let text = normalized(text);
    let mut width: f64 = 0.;
    let mut count = 0usize;
    visit_lines(&text, |line| {
        width = width.max(line.chars().map(callout_character_width).sum());
        count += 1;
    });
    Rect::centered(
        (width.ceil() + 2. * TEXT_INSET_X + 2.).clamp(MIN_WIDTH, MAX_WIDTH),
        ((LINE_HEIGHT * count as f64).ceil() + 2. * TEXT_INSET_Y + 2.).max(MIN_HEIGHT),
    )
}

pub(super) fn topic_size(topic: &Topic) -> Option<Rect> {
    let text = topic.callout.as_deref()?;
    if text.chars().all(char::is_whitespace) {
        return None;
    }
    Some(size(text))
}

pub(super) fn reservation(topic: &Topic, frame: Rect) -> Option<Rect> {
    let size = topic_size(topic)?;
    let (width, height) = (size.width(), size.height().min(RESERVE_HEIGHT));
    if let Some(offset) = finite(topic.callout_offset) {
        return Some(Rect::centered(width, height).offset(Point2D::new(
            offset.x.clamp(-RESERVE_OFFSET_X, RESERVE_OFFSET_X),
            offset.y.clamp(-RESERVE_OFFSET_Y, RESERVE_OFFSET_Y),
        )));
    }
    Some(Rect {
        left: RESERVE_LEFT,
        top: frame.top - height - RESERVE_GAP,
        right: RESERVE_LEFT + width,
        bottom: frame.top,
    })
}
