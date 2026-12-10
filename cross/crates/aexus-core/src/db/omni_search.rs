//! A scoped Omni snapshot keeps indexed ranking, graph supplements and display order together.
mod candidates;
mod commands;
mod graph;
mod primary;
mod results;
mod scope;
mod sources;
mod supplement;
mod text;
mod types;

pub use types::{
    OmniCandidate, OmniCandidateKind, OmniDisplayEntry, OmniDisplaySource,
    OmniPrimaryPresentation, OmniQueryMode, OmniQuickCommandCandidate,
    OmniSearchBudgets, OmniSearchRequest,
    OmniSearchResult, OmniSearchScope,
};

use super::AexusDatabase;
use crate::search;
use anyhow::Result;
use results::Results;
use rusqlite::TransactionBehavior;
use scope::Scope;
use sources::Sources;

impl AexusDatabase {
    /// Evaluate every source against one deferred read snapshot. This does not
    /// materialize workbooks, update the FTS index or acquire an IMMEDIATE writer lock.
    pub fn search_omni(&self, request: &OmniSearchRequest) -> Result<OmniSearchResult> {
        commands::validate(&request.quick_commands)?;
        let query = request.query.trim();
        let plan = if query.is_empty() || query.starts_with('#') {
            None
        } else {
            Some(search::plan(query)?)
        };
        let mode = if query.is_empty() {
            OmniQueryMode::Idle
        } else if query.starts_with('#') {
            OmniQueryMode::Tags
        } else if plan.as_ref().is_some_and(|plan| plan.allows_literal_supplement) {
            OmniQueryMode::Literal
        } else {
            OmniQueryMode::Structured
        };
        self.with_conn(|conn| {
            let tx = conn.transaction_with_behavior(TransactionBehavior::Deferred)?;
            let mut results = Results::new(mode, request.budgets);
            if let Some(scope) = Scope::load(&tx, &request.scope)? {
                let mut sources = Sources::default();
                match mode {
                    OmniQueryMode::Idle => supplement::idle(
                        &tx, &scope, &mut sources, request.active_study_set_id.as_deref(), &mut results,
                    )?,
                    OmniQueryMode::Tags => supplement::Supplement::new(mode, query, None)?
                        .append(&tx, &scope, &mut sources, &mut results)?,
                    OmniQueryMode::Literal | OmniQueryMode::Structured => {
                        if let Some(plan) = plan.as_ref() {
                            let cache = primary::collect(
                                &tx, plan, &scope, request.active_study_set_id.as_deref(), &mut results,
                            )?;
                            if mode == OmniQueryMode::Structured {
                                primary::structured(&tx, plan, &scope, &mut sources, cache, &mut results)?;
                            } else {
                                drop(cache);
                                results.show_primary_prefix();
                                supplement::Supplement::new(mode, query, Some(plan))?
                                    .append(&tx, &scope, &mut sources, &mut results)?;
                            }
                        }
                    }
                }
                commands::append(&request.quick_commands, plan.as_ref(), &mut results.value);
            }
            tx.commit()?;
            Ok(results.value)
        })
    }
}

#[cfg(test)]
mod tests;
