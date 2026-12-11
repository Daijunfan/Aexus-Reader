//! Canonical identity and original branch context without layout projection.

use super::InspectorColorError;
use crate::model::{Sheet, Topic};

#[derive(Clone, Copy)]
pub(super) struct TopicContext<'a> {
    pub(super) topic: &'a Topic,
    pub(super) depth: usize,
    pub(super) branch: usize,
}

pub(super) fn topic_context<'a>(
    sheet: &'a Sheet,
    topic_id: &str,
) -> Result<TopicContext<'a>, InspectorColorError> {
    let mut pending = vec![TopicContext {
        topic: &sheet.root,
        depth: 0,
        branch: 0,
    }];
    // Native Inspector.automaticContext seeds floating roots in authored order.
    pending.extend(
        sheet
            .floating
            .iter()
            .enumerate()
            .map(|(index, topic)| TopicContext {
                topic,
                depth: 0,
                branch: index + 1,
            }),
    );
    let mut found = None;
    let mut ambiguous = false;
    while let Some(current) = pending.pop() {
        if current.topic.id.eq_ignore_ascii_case(topic_id) {
            if found.is_some() {
                ambiguous = true;
            } else {
                found = Some(current);
            }
        }
        // A full traversal detects duplicate canonical IDs and retains original
        // branch indices even when a topic is collapsed or hidden by a UI filter.
        pending.extend(
            current
                .topic
                .children
                .iter()
                .enumerate()
                .rev()
                .map(|(index, topic)| TopicContext {
                    topic,
                    depth: current.depth + 1,
                    branch: if current.depth == 0 {
                        index
                    } else {
                        current.branch
                    },
                }),
        );
    }
    if ambiguous {
        Err(InspectorColorError::AmbiguousTopic {
            topic_id: topic_id.to_owned(),
        })
    } else {
        found.ok_or_else(|| InspectorColorError::TopicNotFound {
            topic_id: topic_id.to_owned(),
        })
    }
}
