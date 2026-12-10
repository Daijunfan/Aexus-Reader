use super::{append, validate, MAX_CANDIDATES, MAX_ID_BYTES, MAX_TEXT_BYTES, MAX_TOTAL_TEXT_BYTES};
use crate::db::omni_search::types::{
    OmniDisplayEntry, OmniDisplaySource, OmniQueryMode, OmniQuickCommandCandidate,
    OmniSearchBudgets, OmniSearchRequest, OmniSearchResult,
};
use crate::search;
use anyhow::Result;
use serde_json::json;

fn command(id: impl Into<String>, text: impl Into<String>) -> OmniQuickCommandCandidate {
    OmniQuickCommandCandidate { id: id.into(), text: text.into() }
}

#[test]
fn command_validation_checks_the_complete_input_without_truncation() -> Result<()> {
    validate(&[])?;
    let valid: Vec<_> = (0..MAX_CANDIDATES).map(|index| command(index.to_string(), "")).collect();
    validate(&valid)?;
    let mut too_many = valid.clone();
    too_many.push(command("last", "text"));
    assert!(validate(&too_many).is_err());
    let long_id = "x".repeat(MAX_ID_BYTES + 1);
    for id in ["", " \n ", long_id.as_str()] {
        assert!(validate(&[command(id, "text")]).is_err());
    }
    validate(&[command("x".repeat(MAX_ID_BYTES), "y".repeat(MAX_TEXT_BYTES))])?;
    assert!(validate(&[command("x", "界".repeat(MAX_TEXT_BYTES / 3 + 1))]).is_err());
    assert!(validate(&[command("same", "first"), command("same", "last")]).is_err());
    let count = MAX_TOTAL_TEXT_BYTES / MAX_TEXT_BYTES;
    let mut total: Vec<_> = (0..count).map(|index|
        command(index.to_string(), "x".repeat(MAX_TEXT_BYTES))).collect();
    validate(&total)?;
    total.push(command("extra", "x"));
    assert!(validate(&total).is_err());
    Ok(())
}

#[test]
fn matching_precedes_the_output_budget_and_keeps_input_order() -> Result<()> {
    let mut commands: Vec<_> = (0..20).map(|index| command(format!("miss{index}"), "other")).collect();
    commands.extend((0..19).map(|index| command(format!("match{index}"), "open alphabet beta")));
    validate(&commands)?;
    let plan = search::plan("alph beta")?;
    let mut result = OmniSearchResult::empty(OmniQueryMode::Literal);
    append(&commands, Some(&plan), &mut result);
    assert_eq!(result.quick_command_ids,
        (0..16).map(|index| format!("match{index}")).collect::<Vec<_>>());
    assert_eq!(result.display_order, (0..16).map(|index| OmniDisplayEntry {
        source: OmniDisplaySource::QuickCommand, index,
    }).collect::<Vec<_>>());
    Ok(())
}

#[test]
fn idle_commands_preserve_order_while_structured_and_tag_modes_have_none() -> Result<()> {
    let commands: Vec<_> = (0..20).map(|index| command(index.to_string(), "alpha")).collect();
    let mut result = OmniSearchResult::empty(OmniQueryMode::Idle);
    append(&commands, None, &mut result);
    assert_eq!(result.quick_command_ids, (0..16).map(|index| index.to_string()).collect::<Vec<_>>());
    for mode in [OmniQueryMode::Structured, OmniQueryMode::Tags] {
        let mut result = OmniSearchResult::empty(mode);
        append(&commands, Some(&search::plan("alpha")?), &mut result);
        assert!(result.quick_command_ids.is_empty());
        assert!(result.display_order.is_empty());
    }
    let mut literal = OmniSearchResult::empty(OmniQueryMode::Literal);
    append(&commands, None, &mut literal);
    assert!(literal.quick_command_ids.is_empty());
    Ok(())
}

#[test]
fn request_wire_keeps_default_budgets_independent_and_query_required() -> Result<()> {
    assert!(serde_json::from_value::<OmniSearchRequest>(json!({})).is_err());
    let request: OmniSearchRequest = serde_json::from_value(json!({
        "query": "alpha", "budgets": {"primaryPerKind": 0},
        "activeStudySetId": "study", "scope": {"documentId": "document"}
    }))?;
    assert_eq!(request.budgets.primary_per_kind, 0);
    assert_eq!(request.budgets.outlines, 120);
    assert_eq!(request.budgets.node_tags, 60);
    assert_eq!(request.budgets.document_tags, 60);
    assert!(request.quick_commands.is_empty());
    assert_eq!(request.active_study_set_id.as_deref(), Some("study"));
    assert_eq!(request.scope.document_id.as_deref(), Some("document"));
    let idle = request.budgets.effective(OmniQueryMode::Idle);
    assert_eq!(idle, OmniSearchBudgets { primary_per_kind: 0, outlines: 10, node_tags: 8, document_tags: 0 });
    let oversized = OmniSearchBudgets {
        primary_per_kind: usize::MAX, outlines: usize::MAX,
        node_tags: usize::MAX, document_tags: usize::MAX,
    };
    assert_eq!(oversized.effective(OmniQueryMode::Literal), OmniSearchBudgets::default());
    Ok(())
}
