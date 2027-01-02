//! Bottom-up subtree envelopes followed by deterministic world-space placement.

use super::geometry::{finite, Rect};
use super::callout_text::reservation as callout_reservation;
use super::measure::text_width;
use super::topology::Node;
use crate::model::{Point2D, Sheet, Skeleton};
use std::collections::{HashMap, HashSet};

fn level_gap(compact: bool) -> f64 {
    if compact { 32.0 } else { 54.0 }
}

pub(crate) fn band_gap(mode: Skeleton, compact: bool) -> f64 {
    let level = level_gap(compact);
    match mode {
        Skeleton::Bracket | Skeleton::BracketLeft => level * 0.90,
        Skeleton::Logic | Skeleton::LogicLeft => level * 1.45,
        _ => level,
    }
}

fn band(
    nodes: &mut [Node<'_>],
    ids: &[usize],
    parent: Rect,
    right: bool,
    level: f64,
    gap: f64,
    mode: Skeleton,
) {
    let (Some(&first), Some(&last)) = (ids.first(), ids.last()) else {
        return;
    };
    let bracket = matches!(mode, Skeleton::Bracket | Skeleton::BracketLeft);
    let aligned = bracket || matches!(mode, Skeleton::Logic | Skeleton::LogicLeft);
    let mut backward: f64 = 0.0;
    if aligned {
        for &j in ids {
            let n = &nodes[j];
            backward = backward.max(if right {
                n.frame.left - n.envelope.left
            } else {
                n.envelope.right - n.frame.right
            });
        }
    }
    let mut y = 0.0;
    for &j in ids {
        let n = &mut nodes[j];
        let b = n.envelope;
        let x = match (right, aligned) {
            (true, true) => parent.right + level + backward - n.frame.left,
            (false, true) => parent.left - level - backward - n.frame.right,
            (true, false) => parent.right + level - b.left,
            (false, false) => parent.left - level - b.right,
        };
        n.offset = Point2D::new(x, y - b.top);
        y += b.height() + gap;
    }
    // A bracket encloses the whole group. Other parents align to the two
    // outer topic anchors, even when their subtrees have asymmetric bounds.
    let center = if bracket {
        (y - gap) * 0.5
    } else {
        (nodes[first].offset.y + nodes[last].offset.y) * 0.5
    };
    for &j in ids {
        nodes[j].offset.y -= center;
    }
}

const FRAME_PADDING: f64 = 14.0;
const BORDER_RESERVE: f64 = 12.0;
const HEADER_RESERVE: f64 = 18.0;

#[derive(Clone, Copy, Default)]
struct Padding {
    top: f64,
    bottom: f64,
    left: f64,
    right: f64,
}

fn top_reserve(title: &str) -> f64 {
    BORDER_RESERVE + if title.trim().is_empty() { 0.0 } else { HEADER_RESERVE }
}

pub(super) fn is_horizontal_skeleton(mode: Skeleton) -> bool {
    matches!(
        mode,
        Skeleton::Organization
            | Skeleton::OrganizationUp
            | Skeleton::TimelineHorizontal
            | Skeleton::TimelineHorizontalDown
            | Skeleton::TimelineHorizontalUp
            | Skeleton::Matrix
    )
}

pub(super) fn summary_group_is_left(
    nodes: &[Node<'_>],
    member_indices: &[usize],
    group_mid_x: f64,
    root_center_x: f64,
    free_position: bool,
) -> bool {
    if free_position {
        return group_mid_x < root_center_x;
    }
    let parent_mode = member_indices
        .first()
        .and_then(|&m| nodes[m].parent)
        .filter(|&p| member_indices.iter().all(|&m| nodes[m].parent == Some(p)))
        .map(|p| nodes[p].mode);
    match parent_mode {
        Some(
            Skeleton::Tree
            | Skeleton::Right
            | Skeleton::Logic
            | Skeleton::Bracket
            | Skeleton::FishboneLeft
            | Skeleton::MatrixColumn
            | Skeleton::TreeTable,
        ) => false,
        Some(
            Skeleton::TreeLeft
            | Skeleton::Left
            | Skeleton::LogicLeft
            | Skeleton::BracketLeft
            | Skeleton::FishboneRight,
        ) => true,
        _ => group_mid_x < root_center_x,
    }
}

fn apply_band_boundary_reserves(
    nodes: &mut [Node<'_>],
    ids: &[usize],
    horizontal: bool,
    sheet: &Sheet,
    reserves: &mut HashMap<usize, Padding>,
) {
    if ids.is_empty() || sheet.boundaries.is_empty() {
        return;
    }
    let pos_by_id: HashMap<&str, usize> = ids
        .iter()
        .enumerate()
        .map(|(pos, &idx)| (nodes[idx].topic.id.as_str(), pos))
        .collect();
    for b in &sheet.boundaries {
        if b.fixed_rect().is_some() {
            continue;
        }
        let mut first = usize::MAX;
        let mut last = 0usize;
        let mut found = false;
        for tid in &b.topics {
            if let Some(&pos) = pos_by_id.get(tid.as_str()) {
                first = first.min(pos);
                last = last.max(pos);
                found = true;
            }
        }
        if !found {
            continue;
        }
        let top_r = top_reserve(&b.title);
        if horizontal {
            let first_idx = ids[first];
            let last_idx = ids[last];
            let r_first = reserves.entry(first_idx).or_default();
            r_first.left = r_first.left.max(FRAME_PADDING + BORDER_RESERVE);
            r_first.top = r_first.top.max(top_r);
            r_first.bottom = r_first.bottom.max(BORDER_RESERVE);
            let r_last = reserves.entry(last_idx).or_default();
            r_last.right = r_last.right.max(FRAME_PADDING + BORDER_RESERVE);
            r_last.top = r_last.top.max(top_r);
            r_last.bottom = r_last.bottom.max(BORDER_RESERVE);
            for &idx in &ids[first..=last] {
                let r = reserves.entry(idx).or_default();
                r.top = r.top.max(top_r);
                r.bottom = r.bottom.max(BORDER_RESERVE);
            }
        } else {
            let r_first = reserves.entry(ids[first]).or_default();
            r_first.top = r_first.top.max(top_r);
            let r_last = reserves.entry(ids[last]).or_default();
            r_last.bottom = r_last.bottom.max(BORDER_RESERVE);
        }
    }
}

// The boundary spans both radial bands. Move each contiguous outside group
// together to retain sibling spacing and the persisted order of the topics.
fn clear_radial_boundaries(
    nodes: &mut [Node<'_>],
    ids: &[usize],
    split: usize,
    sheet: &Sheet,
    reserves: &HashMap<usize, Padding>,
) {
    if ids.len() < 2 || sheet.boundaries.is_empty() {
        return;
    }
    let order: HashMap<_, _> = ids.iter().enumerate()
        .map(|(i, &j)| (nodes[j].topic.id.as_str(), i))
        .collect();
    for boundary in &sheet.boundaries {
        if boundary.fixed_rect().is_some() {
            continue;
        }
        let mut ranges = [(usize::MAX, 0); 2];
        let mut top = f64::INFINITY;
        let mut bottom = f64::NEG_INFINITY;
        for id in &boundary.topics {
            let Some(&pos) = order.get(id.as_str()) else { continue };
            let (first, last) = &mut ranges[usize::from(pos >= split)];
            *first = (*first).min(pos);
            *last = (*last).max(pos);
            let n = &nodes[ids[pos]];
            let pad = reserves.get(&ids[pos]).copied().unwrap_or_default();
            top = top.min(n.offset.y + n.envelope.top + pad.top);
            bottom = bottom.max(n.offset.y + n.envelope.bottom - pad.bottom);
        }
        if top > bottom {
            continue;
        }
        let upper = top - FRAME_PADDING - top_reserve(&boundary.title);
        let lower = bottom + FRAME_PADDING + BORDER_RESERVE;
        for ((first, last), (start, end)) in ranges.into_iter().zip([(0, split), (split, ids.len())]) {
            if first == usize::MAX {
                continue;
            }
            let before = &ids[start..first];
            let after = &ids[last + 1..end];
            let up = before.iter().map(|&j| nodes[j].offset.y + nodes[j].envelope.bottom - upper)
                .fold(0.0, f64::max);
            let down = after.iter().map(|&j| lower - nodes[j].offset.y - nodes[j].envelope.top)
                .fold(0.0, f64::max);
            for &j in before {
                nodes[j].offset.y -= up;
            }
            for &j in after {
                nodes[j].offset.y += down;
            }
        }
    }
}

fn grid(nodes: &mut [Node<'_>], ids: &[usize], frame: Rect, transpose: bool, gap: f64, level: f64) {
    if ids.is_empty() {
        return;
    }
    let short = (ids.len() as f64).sqrt().ceil() as usize;
    let long = ids.len().div_ceil(short);
    let (cols, rows) = if transpose {
        (long, short)
    } else {
        (short, long)
    };
    let index = |i: usize| {
        if transpose {
            (i / rows, i % rows)
        } else {
            (i % cols, i / cols)
        }
    };
    let mut left = vec![0.0_f64; cols];
    let mut right = left.clone();
    let mut up = vec![0.0_f64; rows];
    let mut down = up.clone();
    for (i, &j) in ids.iter().enumerate() {
        let (c, r) = index(i);
        let b = nodes[j].envelope;
        left[c] = left[c].max(-b.left);
        right[c] = right[c].max(b.right);
        up[r] = up[r].max(nodes[j].frame.top - b.top);
        down[r] = down[r].max(b.bottom - nodes[j].frame.top);
    }
    let pad = (gap * 0.85).max(16.0);
    let widths: Vec<_> = (0..cols).map(|c| left[c] + right[c] + 2.0 * pad).collect();
    let heights: Vec<_> = (0..rows)
        .map(|r| up[r] + down[r] + 2.0 * pad + 10.0)
        .collect();
    let prefixes = |sizes: &[f64], mut pos: f64| -> Vec<f64> {
        sizes
            .iter()
            .map(|s| {
                let current = pos;
                pos += s;
                current
            })
            .collect()
    };
    let x = prefixes(
        &widths,
        if transpose {
            frame.right + level * 1.2
        } else {
            -widths.iter().sum::<f64>() / 2.0
        },
    );
    let y = prefixes(
        &heights,
        if transpose {
            -heights.iter().sum::<f64>() / 2.0
        } else {
            frame.bottom + level * 1.2
        },
    );
    for (i, &j) in ids.iter().enumerate() {
        let (c, r) = index(i);
        let p = Point2D::new(
            x[c] + pad + left[c],
            y[r] + pad + up[r] - nodes[j].frame.top,
        );
        nodes[j].offset = p;
        nodes[j].cell = Some(Rect {
            left: x[c] - p.x,
            right: x[c] + widths[c] - p.x,
            top: y[r] - p.y,
            bottom: y[r] + heights[r] - p.y,
        });
    }
}

fn stretch_table_children(
    nodes: &mut [Node<'_>],
    parent_idx: usize,
    target_lo: f64,
    target_hi: f64,
    vertical: bool,
    mode: Skeleton,
) {
    let children = nodes[parent_idx].children.clone();
    if children.is_empty() || nodes[parent_idx].mode != mode {
        return;
    }
    let mut cur_total = 0.0;
    let mut first_lo = None;
    for &c in &children {
        let cell = nodes[c].cell.unwrap_or(nodes[c].frame);
        let placed = cell.offset(nodes[c].offset);
        if first_lo.is_none() {
            first_lo = Some(if vertical { placed.left } else { placed.top });
        }
        cur_total += if vertical { cell.width() } else { cell.height() };
    }
    let target_span = target_hi - target_lo;
    if (target_span - cur_total).abs() <= 1e-9
        && first_lo.is_some_and(|lo| (lo - target_lo).abs() <= 1e-9)
    {
        return;
    }
    let delta_each = (target_span - cur_total).max(0.0) / children.len() as f64;
    let mut sub_cursor = target_lo;
    for &c in &children {
        let old_cell = nodes[c].cell.unwrap_or(nodes[c].frame);
        let old_span = if vertical {
            old_cell.width()
        } else {
            old_cell.height()
        };
        let new_slot = old_span + delta_each;
        let new_mid = sub_cursor + new_slot * 0.5;
        let (new_local_lo, new_local_hi, new_cell) = if vertical {
            let new_offset_x = new_mid - old_cell.mid_x();
            nodes[c].offset.x = new_offset_x;
            let lo = sub_cursor - new_offset_x;
            let hi = sub_cursor + new_slot - new_offset_x;
            (
                lo,
                hi,
                Rect {
                    left: lo,
                    right: hi,
                    top: old_cell.top,
                    bottom: old_cell.bottom,
                },
            )
        } else {
            let new_offset_y = new_mid - old_cell.mid_y();
            nodes[c].offset.y = new_offset_y;
            let lo = sub_cursor - new_offset_y;
            let hi = sub_cursor + new_slot - new_offset_y;
            (
                lo,
                hi,
                Rect {
                    left: old_cell.left,
                    right: old_cell.right,
                    top: lo,
                    bottom: hi,
                },
            )
        };
        nodes[c].cell = Some(new_cell);
        nodes[c].envelope = nodes[c].envelope.union(new_cell);
        if nodes[c].mode == mode && !nodes[c].children.is_empty() {
            stretch_table_children(nodes, c, new_local_lo, new_local_hi, vertical, mode);
        }
        sub_cursor += new_slot;
    }
    let mut env = nodes[parent_idx].envelope;
    if let Some(cell) = nodes[parent_idx].cell {
        env = env.union(cell);
    }
    for &c in &children {
        let child = &nodes[c];
        env = env.union(child.envelope.offset(child.offset));
        if let Some(cell) = child.cell {
            env = env.union(cell.offset(child.offset));
        }
    }
    nodes[parent_idx].envelope = env;
}

fn table(
    nodes: &mut [Node<'_>],
    owner: usize,
    ids: &[usize],
    vertical: bool,
    widths: &HashMap<(usize, usize), f64>,
    pad: f64,
) {
    let n = &nodes[owner];
    let mode = n.mode;
    let width = widths[&(n.table, n.table_depth)];
    let next = widths
        .get(&(n.table, n.table_depth + 1))
        .copied()
        .unwrap_or(width);
    let transverse = |b: Rect| if vertical { b.width() } else { b.height() };
    let child_base = |n: &Node<'_>| {
        if n.mode == mode {
            n.cell.unwrap_or(n.frame).union(n.envelope)
        } else {
            n.envelope
        }
    };
    let size = |n: &Node<'_>| transverse(child_base(n)) + if n.mode == mode { 0.0 } else { pad * 2.0 };
    let total: f64 = ids.iter().map(|&j| size(&nodes[j])).sum();
    let owner_span = transverse(n.frame) + 2.0 * pad;
    let span = owner_span.max(total);
    nodes[owner].cell = Some(if vertical {
        Rect::centered(span, width)
    } else {
        Rect::centered(width, span)
    });
    let extra = if ids.is_empty() {
        0.0
    } else {
        (span - total).max(0.0) / ids.len() as f64
    };
    let mut cursor = -span / 2.0;
    for &j in ids {
        let (local_cell, nested, has_children) = {
            let n = &mut nodes[j];
            let nested = n.mode == mode;
            let b = if nested {
                n.cell.unwrap_or(n.frame).union(n.envelope)
            } else {
                n.envelope
            };
            let raw_span = transverse(b) + if nested { 0.0 } else { pad * 2.0 };
            let slot = raw_span + extra;
            let center_slack = extra * 0.5;
            let sideways = cursor
                + center_slack
                + if nested { 0.0 } else { pad }
                - if vertical { b.left } else { b.top };
            let extent = if vertical { b.height() } else { b.width() };
            let step = if nested {
                next
            } else {
                next.max(extent + 2.0 * pad)
            };
            let advance = if nested {
                (width + step) * 0.5
            } else {
                width * 0.5 + (step - extent) * 0.5 - if vertical { b.top } else { b.left }
            };
            let p = if vertical {
                Point2D::new(sideways, advance)
            } else {
                Point2D::new(advance, sideways)
            };
            n.offset = p;
            let cell = if vertical {
                let top = if nested {
                    n.cell.map_or(width / 2.0, |c| c.top + p.y)
                } else {
                    width / 2.0
                };
                let bottom = if nested {
                    n.cell.map_or(width / 2.0 + step, |c| c.bottom + p.y)
                } else {
                    width / 2.0 + step
                };
                Rect {
                    left: cursor,
                    right: cursor + slot,
                    top,
                    bottom,
                }
            } else {
                let left = if nested {
                    n.cell.map_or(width / 2.0, |c| c.left + p.x)
                } else {
                    width / 2.0
                };
                let right = if nested {
                    n.cell.map_or(width / 2.0 + step, |c| c.right + p.x)
                } else {
                    width / 2.0 + step
                };
                Rect {
                    left,
                    right,
                    top: cursor,
                    bottom: cursor + slot,
                }
            };
            let local_cell = cell.offset(Point2D::new(-p.x, -p.y));
            n.cell = Some(local_cell);
            cursor += slot;
            (local_cell, nested, !n.children.is_empty())
        };
        if nested && has_children {
            let (lo, hi) = if vertical {
                (local_cell.left, local_cell.right)
            } else {
                (local_cell.top, local_cell.bottom)
            };
            stretch_table_children(nodes, j, lo, hi, vertical, mode);
        }
    }
}

struct SummaryReservePlan {
    members: Vec<usize>,
    parent_mode: Skeleton,
    horiz_space: f64,
    vert_space: f64,
    left: bool,
}

fn summary_initial_is_left(
    nodes: &[Node<'_>],
    member_indices: &[usize],
    free_position: bool,
) -> bool {
    let neg = member_indices.iter().filter(|&&m| nodes[m].side < 0).count();
    let pos = member_indices.iter().filter(|&&m| nodes[m].side > 0).count();
    let fallback_mid = if neg > pos { -1.0 } else { 1.0 };
    summary_group_is_left(nodes, member_indices, fallback_mid, 0.0, free_position)
}

fn apply_summary_reserves(
    plans: &[SummaryReservePlan],
    reserves: &mut HashMap<usize, Padding>,
) {
    use Skeleton::*;
    for plan in plans {
        if is_horizontal_skeleton(plan.parent_mode) {
            let above = matches!(plan.parent_mode, OrganizationUp | TimelineHorizontalUp);
            for &m in &plan.members {
                let r = reserves.entry(m).or_default();
                if above {
                    r.top = r.top.max(plan.vert_space);
                } else {
                    r.bottom = r.bottom.max(plan.vert_space);
                }
            }
        } else {
            let seen: HashSet<usize> = plan.members.iter().copied().collect();
            for &m in &seen {
                let r = reserves.entry(m).or_default();
                if plan.left {
                    r.left = r.left.max(plan.horiz_space);
                } else {
                    r.right = r.right.max(plan.horiz_space);
                }
            }
        }
    }
}

fn solve_pass(
    nodes: &mut [Node<'_>],
    sheet: &Sheet,
    gap: f64,
    level: f64,
    pad: f64,
    widths: &HashMap<(usize, usize), f64>,
    reserves: &HashMap<usize, Padding>,
) {
    use Skeleton::*;
    for i in (0..nodes.len()).rev() {
        let mut ids = std::mem::take(&mut nodes[i].children);
        let f = nodes[i].frame;
        let mode = nodes[i].mode;
        match mode {
            Mindmap | Clockwise | Counterclockwise => {
                // Topology has already assigned sides using the visible leaf weights.
                let split =
                    ids.partition_point(|&j| (nodes[j].side > 0) != (mode == Counterclockwise));
                let reverse = i == 0 || mode != Mindmap;
                if reverse {
                    ids[split..].reverse();
                }
                let g = if i == 0 && !sheet.options.compact {
                    gap.max((f.height() * 1.25).min(level * 2.0))
                } else {
                    gap
                };
                band(
                    nodes,
                    &ids[..split],
                    f,
                    mode != Counterclockwise,
                    level,
                    g,
                    mode,
                );
                band(
                    nodes,
                    &ids[split..],
                    f,
                    mode == Counterclockwise,
                    level,
                    g,
                    mode,
                );
                clear_radial_boundaries(nodes, &ids, split, sheet, reserves);
                if reverse {
                    ids[split..].reverse();
                }
            }
            Right | Left | Logic | LogicLeft | Bracket | BracketLeft => {
                let bracket = matches!(mode, Bracket | BracketLeft);
                let logic = matches!(mode, Logic | LogicLeft);
                let d = band_gap(mode, sheet.options.compact);
                let g = if bracket {
                    gap * 0.55
                } else if logic {
                    gap * 1.05
                } else {
                    gap
                };
                band(
                    nodes,
                    &ids,
                    f,
                    matches!(mode, Right | Logic | Bracket),
                    d,
                    g,
                    mode,
                );
            }
            Tree | TreeLeft => {
                let left = mode == TreeLeft;
                let backward = ids
                    .iter()
                    .map(|&j| {
                        let n = &nodes[j];
                        if left {
                            n.envelope.right - n.frame.right
                        } else {
                            n.frame.left - n.envelope.left
                        }
                    })
                    .fold(0.0, f64::max);
                let mut y = f.bottom + gap;
                for &j in &ids {
                    let n = &mut nodes[j];
                    let indent = level * 0.72 + backward;
                    n.offset = Point2D::new(
                        if left {
                            f.right - indent - n.frame.right
                        } else {
                            f.left + indent - n.frame.left
                        },
                        y - n.envelope.top,
                    );
                    y += n.envelope.height() + gap;
                }
            }
            Organization | OrganizationUp => {
                let up = mode == OrganizationUp;
                let g = gap * 1.25;
                let width = ids.iter().map(|&j| nodes[j].envelope.width()).sum::<f64>()
                    + g * ids.len().saturating_sub(1) as f64;
                let backward = ids
                    .iter()
                    .map(|&j| {
                        let n = &nodes[j];
                        if up {
                            n.envelope.bottom - n.frame.bottom
                        } else {
                            n.frame.top - n.envelope.top
                        }
                    })
                    .fold(0.0, f64::max);
                let mut x = -width / 2.0;
                for &j in &ids {
                    let n = &mut nodes[j];
                    n.offset = Point2D::new(
                        x - n.envelope.left,
                        if up {
                            f.top - level * 1.15 - backward - n.frame.bottom
                        } else {
                            f.bottom + level * 1.15 + backward - n.frame.top
                        },
                    );
                    x += n.envelope.width() + g;
                }
            }
            TimelineHorizontal
            | TimelineHorizontalDown
            | TimelineHorizontalUp
            | TimelineVertical => {
                let v = mode == TimelineVertical;
                let left_dir = !v && nodes[i].side < 0;
                let station = (gap * 1.5).max(level * 0.75);
                let clearance =
                    (level * 0.75).max((if v { f.width() } else { f.height() }) * 0.5 + gap * 0.55);
                let mut cursor = if v {
                    f.bottom + station
                } else if left_dir {
                    f.left - station
                } else {
                    f.right + station
                };
                for (order, &j) in ids.iter().enumerate() {
                    let b = nodes[j].envelope;
                    let positive = match mode {
                        TimelineHorizontalDown => true,
                        TimelineHorizontalUp => false,
                        _ => order % 2 == 0,
                    };
                    nodes[j].offset = if v {
                        Point2D::new(
                            if positive {
                                clearance - b.left
                            } else {
                                -clearance - b.right
                            },
                            cursor - b.top,
                        )
                    } else if left_dir {
                        Point2D::new(
                            cursor - b.right,
                            if positive {
                                clearance - b.top
                            } else {
                                -clearance - b.bottom
                            },
                        )
                    } else {
                        Point2D::new(
                            cursor - b.left,
                            if positive {
                                clearance - b.top
                            } else {
                                -clearance - b.bottom
                            },
                        )
                    };
                    if v {
                        cursor += b.height() + station;
                    } else if left_dir {
                        cursor -= b.width() + station;
                    } else {
                        cursor += b.width() + station;
                    }
                }
            }
            FishboneLeft | FishboneRight => {
                let dir = if mode == FishboneLeft { 1.0 } else { -1.0 };
                let clearance = (f.height() / 2.0 + gap).max(level * 1.15);
                let station = (level * 0.75).max(gap * 1.3);
                let mut cursor = f.right + station;
                for pair in ids.chunks(2) {
                    let mut leading: f64 = 0.0;
                    let mut trailing: f64 = 0.0;
                    for (order, &j) in pair.iter().enumerate() {
                        let b = nodes[j].envelope;
                        let y = if order == 0 {
                            clearance - b.top
                        } else {
                            -clearance - b.bottom
                        };
                        let shift = 0.65 * y.abs();
                        let left = if dir > 0.0 { b.left } else { -b.right };
                        let right = if dir > 0.0 { b.right } else { -b.left };
                        leading = leading.max(-left - shift);
                        trailing = trailing.max(right + shift);
                        nodes[j].offset = Point2D::new(dir * shift, y);
                    }
                    let at = cursor + leading;
                    for &j in pair {
                        nodes[j].offset.x += dir * at;
                    }
                    cursor = at + trailing + station;
                }
            }
            Matrix | MatrixColumn => grid(nodes, &ids, f, mode == MatrixColumn, gap, level),
            TreeTable | TreeTableVertical => {
                table(nodes, i, &ids, mode == TreeTableVertical, widths, pad)
            }
        }
        let mut env = nodes[i].cell.unwrap_or(f).union(f);
        if let Some(callout) = callout_reservation(nodes[i].topic, f) {
            env = env.union(callout);
        }
        for &j in &ids {
            let n = &nodes[j];
            env = env.union(n.envelope.offset(n.offset));
            if let Some(cell) = n.cell {
                env = env.union(cell.offset(n.offset));
            }
        }
        if let Some(pad_r) = reserves.get(&i) {
            env.top -= pad_r.top;
            env.bottom += pad_r.bottom;
            env.left -= pad_r.left;
            env.right += pad_r.right;
        }
        nodes[i].envelope = env;
        nodes[i].children = ids;
    }
    let root = finite(nodes[0].topic.position).unwrap_or(Point2D::new(0.0, 0.0));
    let mut occupied = nodes[0].envelope.offset(root);
    for n in nodes.iter() {
        if n.parent.is_none() || sheet.options.free_position {
            if let Some(p) = finite(n.topic.position) {
                occupied = occupied.union(n.envelope.offset(p));
            }
        }
    }
    for i in 0..nodes.len() {
        let n = &nodes[i];
        let p = if let Some(parent) = n.parent {
            let base = nodes[parent].center;
            finite(n.topic.position)
                .filter(|_| sheet.options.free_position)
                .unwrap_or(Point2D::new(base.x + n.offset.x, base.y + n.offset.y))
        } else if i == 0 {
            root
        } else if let Some(p) = finite(n.topic.position) {
            p
        } else {
            let p = Point2D::new(
                -n.envelope.mid_x(),
                occupied.bottom + level * 1.5 - n.envelope.top,
            );
            occupied = occupied.union(n.envelope.offset(p));
            p
        };
        nodes[i].center = p;
    }
}

pub(super) fn solve(nodes: &mut [Node<'_>], sheet: &Sheet) {
    use Skeleton::*;
    let gap: f64 = if sheet.options.compact { 13.0 } else { 24.0 };
    let level = level_gap(sheet.options.compact);
    let mut base_reserves: HashMap<usize, Padding> = HashMap::new();
    let idx_by_id: HashMap<&str, usize> = nodes
        .iter()
        .enumerate()
        .map(|(i, n)| (n.topic.id.as_str(), i))
        .collect();
    for b in &sheet.boundaries {
        if b.fixed_rect().is_some() {
            continue;
        }
        let h = top_reserve(&b.title);
        let member_indices: Vec<usize> = b
            .topics
            .iter()
            .filter_map(|id| idx_by_id.get(id.as_str()).copied())
            .collect();
        if member_indices.is_empty() {
            continue;
        }
        let same_parent = member_indices
            .first()
            .and_then(|&first| nodes[first].parent)
            .filter(|&p| member_indices.iter().all(|&m| nodes[m].parent == Some(p)));
        if same_parent.is_none() {
            for &m in &member_indices {
                let r = base_reserves.entry(m).or_default();
                r.top = r.top.max(h);
                r.bottom = r.bottom.max(BORDER_RESERVE);
            }
        }
    }
    for i in 0..nodes.len() {
        let mode = nodes[i].mode;
        let ids = nodes[i].children.clone();
        if ids.is_empty() {
            continue;
        }
        if matches!(mode, Mindmap | Clockwise | Counterclockwise) {
            let split = ids.partition_point(|&j| (nodes[j].side > 0) != (mode == Counterclockwise));
            let reverse = i == 0 || mode != Mindmap;
            let mut left_band = ids[split..].to_vec();
            if reverse {
                left_band.reverse();
            }
            apply_band_boundary_reserves(nodes, &ids[..split], false, sheet, &mut base_reserves);
            apply_band_boundary_reserves(nodes, &left_band, false, sheet, &mut base_reserves);
        } else {
            apply_band_boundary_reserves(
                nodes,
                &ids,
                is_horizontal_skeleton(mode) || mode == TreeTableVertical,
                sheet,
                &mut base_reserves,
            );
        }
    }
    let mut summary_plans = Vec::with_capacity(sheet.summaries.len());
    for s in &sheet.summaries {
        let members: Vec<usize> = s
            .topics
            .iter()
            .filter_map(|id| idx_by_id.get(id.as_str()).copied())
            .collect();
        if members.is_empty() {
            continue;
        }
        let label_w = text_width(&s.title, 13.0) + 18.0;
        let horiz_space = 16.0 + 24.0 + label_w + 10.0;
        let vert_space = 16.0 + 24.0 + 28.0 + 10.0;
        let parent_mode = members
            .first()
            .and_then(|&m| nodes[m].parent)
            .map(|p| nodes[p].mode)
            .unwrap_or(sheet.skeleton);
        let left = summary_initial_is_left(nodes, &members, sheet.options.free_position);
        summary_plans.push(SummaryReservePlan {
            members,
            parent_mode,
            horiz_space,
            vert_space,
            left,
        });
    }
    let pad = (gap * 0.55).max(8.0);
    let mut widths: HashMap<(usize, usize), f64> = HashMap::new();
    for n in nodes
        .iter()
        .filter(|n| matches!(n.mode, TreeTable | TreeTableVertical))
    {
        let size = |r: Rect| {
            if n.mode == TreeTableVertical {
                r.height()
            } else {
                r.width()
            }
        };
        let w = widths.entry((n.table, n.table_depth)).or_default();
        *w = w.max(size(n.frame) + 2.0 * pad);
        for &j in &n.children {
            let w = widths.entry((n.table, n.table_depth + 1)).or_default();
            *w = w.max(size(nodes[j].frame) + 2.0 * pad);
        }
    }
    let mut reserves = base_reserves.clone();
    apply_summary_reserves(&summary_plans, &mut reserves);
    solve_pass(nodes, sheet, gap, level, pad, &widths, &reserves);

    if summary_plans
        .iter()
        .any(|plan| !is_horizontal_skeleton(plan.parent_mode))
    {
        let mut subtrees: Vec<Rect> = nodes.iter().map(|n| n.frame.offset(n.center)).collect();
        for i in (0..nodes.len()).rev() {
            if let Some(p) = nodes[i].parent {
                subtrees[p] = subtrees[p].union(subtrees[i]);
            }
        }
        let root_x = nodes[0].center.x;
        let mut changed = false;
        for plan in &mut summary_plans {
            if is_horizontal_skeleton(plan.parent_mode) {
                continue;
            }
            if let Some(group) = plan
                .members
                .iter()
                .map(|&idx| subtrees[idx])
                .reduce(Rect::union)
            {
                let actual_left = summary_group_is_left(
                    nodes,
                    &plan.members,
                    group.mid_x(),
                    root_x,
                    sheet.options.free_position,
                );
                if actual_left != plan.left {
                    plan.left = actual_left;
                    changed = true;
                }
            }
        }
        if changed {
            for n in nodes.iter_mut() {
                n.cell = None;
                n.offset = Point2D::new(0.0, 0.0);
                n.center = Point2D::new(0.0, 0.0);
                n.envelope = n.frame;
            }
            let mut updated_reserves = base_reserves;
            apply_summary_reserves(&summary_plans, &mut updated_reserves);
            solve_pass(nodes, sheet, gap, level, pad, &widths, &updated_reserves);
        }
    }
}

