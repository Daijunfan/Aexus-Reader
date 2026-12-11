use crate::MindMapNode;
use std::collections::{BTreeMap, HashMap};

/// Native layout measures descendants bottom-up. Hidden descendants and rootless cycles retain their source positions.
pub(super) fn arrange(nodes: &mut [MindMapNode], ordered_roots: bool) {
    let ids: HashMap<String, usize> = nodes
        .iter()
        .enumerate()
        .map(|(i, n)| (n.id.clone(), i))
        .collect();
    let mut children = vec![Vec::<usize>::new(); nodes.len()];
    let mut roots: BTreeMap<Option<String>, Vec<usize>> = BTreeMap::new();
    let mut order: Vec<_> = (0..nodes.len()).collect();
    order.sort_by_key(|&i| nodes[i].sort_order);
    for i in order {
        let n = &nodes[i];
        if let Some(parent) = n
            .parent_id
            .as_ref()
            .and_then(|id| ids.get(id))
            .copied()
            .filter(|&p| nodes[p].child_mind_map_owner_id == n.child_mind_map_owner_id)
        {
            children[parent].push(i);
        } else {
            roots
                .entry(n.child_mind_map_owner_id.clone())
                .or_default()
                .push(i);
        }
    }
    let mut spans = vec![(0., 0.); nodes.len()];
    for roots in roots.values_mut() {
        if !ordered_roots {
            roots.sort_by(|&a, &b| {
                children[a]
                    .is_empty()
                    .cmp(&children[b].is_empty())
                    .then_with(|| nodes[a].y.total_cmp(&nodes[b].y))
            });
        }
        let mut visible = roots.clone();
        let mut next = 0;
        while next < visible.len() {
            let i = visible[next];
            if !nodes[i].is_collapsed {
                visible.extend_from_slice(&children[i]);
            }
            next += 1;
        }
        for &i in visible.iter().rev() {
            let n = &nodes[i];
            let h = if n.is_collapsed || children[i].is_empty() {
                0.
            } else {
                children[i].iter().map(|&k| spans[k].0).sum::<f64>()
                    + (children[i].len() - 1) as f64 * 16.
            };
            spans[i] = (n.height.max(40.).max(h), h);
        }
        let mut top = 64.;
        let mut positions = Vec::new();
        for &i in roots.iter() {
            positions.push((i, 72., top));
            top += spans[i].0 + 84.;
        }
        while let Some((i, x, y)) = positions.pop() {
            let n = &mut nodes[i];
            n.x = x;
            n.y = y + (spans[i].0 - n.height) * 0.5;
            if n.is_collapsed {
                continue;
            }
            let x = x + n.width + 58.;
            let mut child_y = y + (spans[i].0 - spans[i].1) * 0.5;
            for &k in &children[i] {
                positions.push((k, x, child_y));
                child_y += spans[k].0 + 16.;
            }
        }
    }
}
