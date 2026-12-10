use super::types::{
    OmniDisplayEntry, OmniDisplaySource, OmniQueryMode, OmniQuickCommandCandidate,
    OmniSearchResult, COMMAND_LIMIT,
};
use crate::search::SearchPlan;
use anyhow::{ensure, Result};
use std::collections::HashSet;

#[cfg(test)]
mod tests;

const MAX_CANDIDATES: usize = 128;
const MAX_ID_BYTES: usize = 256;
const MAX_TEXT_BYTES: usize = 4096;
const MAX_TOTAL_TEXT_BYTES: usize = 256 * 1024;

pub(super) fn validate(candidates: &[OmniQuickCommandCandidate]) -> Result<()> {
    ensure!(candidates.len() <= MAX_CANDIDATES, "快捷指令候选超过 128 条");
    let mut ids = HashSet::with_capacity(candidates.len());
    let mut total = 0;
    for candidate in candidates {
        ensure!(
            !candidate.id.trim().is_empty() && candidate.id.len() <= MAX_ID_BYTES,
            "快捷指令 ID 为空或超过 256 字节"
        );
        ensure!(ids.insert(candidate.id.as_str()), "快捷指令 ID 重复");
        ensure!(candidate.text.len() <= MAX_TEXT_BYTES, "快捷指令文本超过 4096 字节");
        total += candidate.text.len();
    }
    ensure!(total <= MAX_TOTAL_TEXT_BYTES, "快捷指令候选文本超过 256 KiB");
    Ok(())
}

pub(super) fn append(
    candidates: &[OmniQuickCommandCandidate],
    plan: Option<&SearchPlan>,
    result: &mut OmniSearchResult,
) {
    if !matches!(result.query_mode, OmniQueryMode::Idle | OmniQueryMode::Literal) {
        return;
    }
    for candidate in candidates {
        if result.quick_command_ids.len() == COMMAND_LIMIT {
            break;
        }
        let matches = result.query_mode == OmniQueryMode::Idle
            || plan.is_some_and(|plan| plan.matches_literal_supplement(&candidate.text));
        if matches {
            let index = result.quick_command_ids.len();
            result.quick_command_ids.push(candidate.id.clone());
            result.display_order.push(OmniDisplayEntry {
                source: OmniDisplaySource::QuickCommand, index,
            });
        }
    }
}
