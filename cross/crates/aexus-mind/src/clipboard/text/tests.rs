use crate::clipboard::parse_clipboard_forest;
use crate::live_code::{parse_live_code, LiveCodeFormat};
use crate::model::Topic;
use anyhow::Result;

fn titles(topics: &[Topic]) -> Vec<&str> {
    topics.iter().map(|topic| topic.title.as_str()).collect()
}

#[test]
fn empty_and_plain_text_use_the_native_literal_forest() -> Result<()> {
    assert!(parse_clipboard_forest(" \t\r\n\r")?.is_empty());
    let roots = parse_clipboard_forest("Mindmap ideas for Q4 planning\nTitle (v2)\n\"Quoted\"")?;
    assert_eq!(titles(&roots), ["Mindmap ideas for Q4 planning", "Title (v2)", "\"Quoted\""]);
    assert!(roots.iter().all(|topic| topic.labels.is_empty() && topic.children.is_empty()));
    Ok(())
}

#[test]
fn plain_outline_tabs_advance_to_four_column_stops() -> Result<()> {
    let roots = parse_clipboard_forest("Root\r\n \tA\r    B\r\n\t\tC\r\nOther")?;
    assert_eq!(titles(&roots), ["Root", "Other"]);
    assert_eq!(titles(&roots[0].children), ["A", "B"]);
    assert_eq!(titles(&roots[0].children[1].children), ["C"]);
    Ok(())
}

#[test]
fn markdown_keeps_all_top_level_bullets_without_title_guessing() -> Result<()> {
    let roots = parse_clipboard_forest("- Central Topic\n  - Child\n- Sheet 1\n- Third")?;
    assert_eq!(titles(&roots), ["Central Topic", "Sheet 1", "Third"]);
    assert_eq!(titles(&roots[0].children), ["Child"]);
    assert!(roots[1].children.is_empty());
    Ok(())
}

#[test]
fn markdown_headings_pop_lists_and_retain_heading_siblings() -> Result<()> {
    let roots = parse_clipboard_forest("# A\n- List\n  - Nested\n## Subheading\n#\tB\n1. Child\n2. Peer")?;
    assert_eq!(titles(&roots), ["A", "B"]);
    assert_eq!(titles(&roots[0].children), ["List", "Subheading"]);
    assert_eq!(titles(&roots[0].children[0].children), ["Nested"]);
    assert_eq!(titles(&roots[1].children), ["Child", "Peer"]);
    Ok(())
}

#[test]
fn clipboard_frontmatter_and_body_rules_do_not_create_workbook_sections() -> Result<()> {
    let roots = parse_clipboard_forest(
        "\n---\ntitle: Wrapper must not leak\ntheme: midnight\n---\n# One\n---\n# Two",
    )?;
    assert_eq!(titles(&roots), ["One", "Two"]);
    assert_eq!(roots[0].notes, "---");
    let incomplete = parse_clipboard_forest("#\n- ")?;
    assert_eq!(titles(&incomplete), ["#", "-"]);
    Ok(())
}

#[test]
fn structured_metadata_stays_on_its_actual_sibling() -> Result<()> {
    let roots = parse_clipboard_forest(
        "- [x] One (red, blue)\n  > note\n  > **Callout:** \"tip\"\n  $$\n  x + y\n  $$\n- Two",
    )?;
    assert_eq!(titles(&roots), ["One", "Two"]);
    assert_eq!(roots[0].labels, ["red", "blue"]);
    assert_eq!(roots[0].task.as_ref().map(|task| task.progress), Some(100));
    assert_eq!(roots[0].notes, "note");
    assert_eq!(roots[0].callout.as_deref(), Some("\"tip\""));
    assert_eq!(roots[0].equation.as_deref(), Some("x + y"));
    assert!(roots[1].notes.is_empty() && roots[1].callout.is_none());
    Ok(())
}

#[test]
fn mermaid_detection_preserves_its_explicit_branch_and_wrapper() -> Result<()> {
    let single = parse_clipboard_forest("%% title: Ignored for an authored root\nMiNdMaP   %% comment\n  root((Sheet 1))\n    Child")?;
    assert_eq!(titles(&single), ["Sheet 1"]);
    assert_eq!(titles(&single[0].children), ["Child"]);
    let multiple = parse_clipboard_forest("```mermaid\n%% title: \"Bundle\"\nmindmap\n  One\n    Child\n  Two\n```\nOutside fence")?;
    assert_eq!(titles(&multiple), ["Bundle"]);
    assert_eq!(titles(&multiple[0].children), ["One", "Two"]);
    assert_eq!(titles(&multiple[0].children[0].children), ["Child"]);
    assert_eq!(titles(&parse_clipboard_forest("mindmap")?), ["Central Topic"]);
    Ok(())
}

#[test]
fn markdown_fences_stay_notes_after_the_first_substantive_heading() -> Result<()> {
    let roots = parse_clipboard_forest("# Owner\n```mermaid\nmindmap\n  Inner\n```\n## Child")?;
    assert_eq!(titles(&roots), ["Owner"]);
    assert_eq!(roots[0].notes, "```mermaid\nmindmap\n  Inner\n```");
    assert_eq!(titles(&roots[0].children), ["Child"]);
    Ok(())
}

#[test]
fn native_flowchart_nodes_edges_and_entities_build_the_primary_tree() -> Result<()> {
    for header in ["flowchart LR", "graph TD"] {
        let text = format!("```mermaid\n{header}\na[\"Parent<br/>#quot;quoted#quot;\"]\na --> b[Child]\nb --> c((Leaf))\n```");
        let roots = parse_clipboard_forest(&text)?;
        assert_eq!(titles(&roots), ["Parent\n\"quoted\""]);
        assert_eq!(titles(&roots[0].children), ["Child"]);
        assert_eq!(titles(&roots[0].children[0].children), ["Leaf"]);
    }
    Ok(())
}

#[test]
fn native_flowchart_returns_first_subgraph_and_keeps_dotted_endpoints() -> Result<()> {
    let roots = parse_clipboard_forest("```mermaid\nflowchart LR\nsubgraph first[\"Bundle\"]\na[Alpha]\nb[Beta]\na -.->|\"related\"| b\nend\nsubgraph second[\"Ignored second sheet\"]\nc[Other]\nend\n```")?;
    assert_eq!(titles(&roots), ["Bundle"]);
    assert_eq!(titles(&roots[0].children), ["Alpha", "Beta"]);
    assert!(roots[0].children.iter().all(|topic| topic.children.is_empty()));
    Ok(())
}

#[test]
fn native_flowchart_cycle_projection_stops_at_visited_topics() -> Result<()> {
    let roots = parse_clipboard_forest("```mermaid\nflowchart LR\na[Alpha] --> b[Beta]\nb --> a\n```")?;
    assert_eq!(titles(&roots), ["Alpha"]);
    assert_eq!(titles(&roots[0].children), ["Beta"]);
    assert!(roots[0].children[0].children.is_empty());
    Ok(())
}

#[test]
fn clipboard_forest_does_not_change_existing_sheet_assembly_or_reuse_hints() -> Result<()> {
    let sheet = parse_live_code("- One\n- Two", LiveCodeFormat::Markdown, None).sheet;
    assert_eq!(sheet.root.title, "One");
    assert_eq!(titles(&sheet.root.children), ["Two"]);
    let roots = parse_clipboard_forest("- One\n- Two")?;
    assert_eq!(titles(&roots), ["One", "Two"]);
    let hint = "00000000-0000-0000-0000-000000000001";
    let source = format!("- One <!-- aexus-id:\"{hint}\" -->\n- Two <!-- aexus-id:\"{hint}\" -->");
    let parsed = parse_clipboard_forest(&source)?;
    assert_eq!(parsed[0].title, format!("One <!-- aexus-id:\"{hint}\" -->"));
    assert_eq!(parsed[1].title, format!("Two <!-- aexus-id:\"{hint}\" -->"));
    assert!(parsed.iter().all(|topic| topic.id != hint));
    assert_ne!(parsed[0].id, parsed[1].id);
    let source = format!("mindmap\n  One\n  %% aexus-id:\"{hint}\"\n    Two");
    let parsed = parse_clipboard_forest(&source)?;
    assert_eq!(titles(&parsed), ["One"]);
    assert_eq!(titles(&parsed[0].children), ["Two"]);
    assert_ne!(parsed[0].id, hint);
    assert_ne!(parsed[0].children[0].id, hint);
    Ok(())
}

#[test]
fn native_markdown_link_priority_and_task_precedence_are_retained() -> Result<()> {
    let roots = parse_clipboard_forest("- [Ship SDK](https://example.com/sdk#anchor) [P1] #urgent @Alice due:2026-12-15 [75%, due:2026-12-20, @Bob]")?;
    let topic = &roots[0];
    assert_eq!(topic.title, "Ship SDK");
    assert_eq!(topic.link.as_deref(), Some("https://example.com/sdk#anchor"));
    assert_eq!(topic.markers, ["priority-1"]);
    assert_eq!(topic.labels, ["urgent"]);
    let task = topic.task.as_ref().expect("the native task tokens must produce task info");
    assert_eq!(task.progress, 75);
    assert_eq!(task.due.as_deref(), Some("2026-12-15"));
    assert_eq!(task.assignee, "Alice");
    Ok(())
}

#[test]
fn native_markdown_natural_parentheses_and_explicit_groups_are_distinct() -> Result<()> {
    let roots = parse_clipboard_forest("- API Gateway (v2) @Alice due:2026-05-01 #backend\n- Topic (Draft)\n- (Draft)\n- Topic (red, blue)")?;
    assert_eq!(titles(&roots), ["API Gateway (v2)", "Topic (Draft)", "(Draft)", "Topic"]);
    assert_eq!(roots[0].labels, ["backend"]);
    assert!(roots[1].labels.is_empty() && roots[2].labels.is_empty());
    assert_eq!(roots[3].labels, ["red", "blue"]);
    let escaped = parse_clipboard_forest(r"- [Array \[v2\]](https://example.com/path#anchor) (#Needs Review, #tag 2) [P2]")?;
    assert_eq!(escaped[0].title, "Array [v2]");
    assert_eq!(escaped[0].link.as_deref(), Some("https://example.com/path#anchor"));
    assert_eq!(escaped[0].labels, ["Needs Review", "tag 2"]);
    assert_eq!(escaped[0].markers, ["priority-2"]);
    Ok(())
}

#[test]
fn escaped_metadata_remains_literal_and_plain_text_never_claims_metadata() -> Result<()> {
    let roots = parse_clipboard_forest(r"- Escaped \#tag \@Alice due\:2026-01-01 \[P1\] \(red\, blue\)")?;
    assert_eq!(roots[0].title, "Escaped #tag @Alice due:2026-01-01 [P1] (red, blue)");
    assert!(roots[0].labels.is_empty() && roots[0].markers.is_empty() && roots[0].task.is_none());
    let plain = parse_clipboard_forest("[x] Literal @Alice #tag")?;
    assert_eq!(plain[0].title, "[x] Literal @Alice #tag");
    assert!(plain[0].task.is_none() && plain[0].labels.is_empty());
    assert_eq!(titles(&parse_clipboard_forest("One\u{2028}Two\u{0085}Three")?), ["One", "Two", "Three"]);
    Ok(())
}

#[test]
fn native_multiline_alerts_and_callout_lines_keep_notes_separate() -> Result<()> {
    let roots = parse_clipboard_forest("- A\n  > [!NOTE]\n  > first\n  > second\n\n  > ordinary note\n  Callout: tail\n- B\n  > **Callout:** raw\n  > continuation")?;
    assert_eq!(roots[0].callout.as_deref(), Some("NOTE\nfirst\nsecond\ntail"));
    assert_eq!(roots[0].notes, "ordinary note");
    assert_eq!(roots[1].callout.as_deref(), Some("raw\ncontinuation"));
    assert!(roots[1].notes.is_empty());
    Ok(())
}

#[test]
fn native_fence_indentation_and_math_whitespace_stay_in_their_domains() -> Result<()> {
    let roots = parse_clipboard_forest("# Root\n```rust\n  code\n # literal\n```\n$$\n  x\n    y\n$$\n# Sibling")?;
    assert_eq!(titles(&roots), ["Root", "Sibling"]);
    assert_eq!(roots[0].notes, "```rust\n  code\n # literal\n```");
    assert_eq!(roots[0].equation.as_deref(), Some("x\ny"));
    let leading = parse_clipboard_forest("```rust\n# ignored inside fence\n```\n- Real")?;
    assert_eq!(titles(&leading), ["Real"]);
    Ok(())
}

#[test]
fn native_mermaid_quotes_shapes_and_icons_do_not_create_extra_topics() -> Result<()> {
    let roots = parse_clipboard_forest("mindmap\n  root(((\"中央\")))\n    \"API(v2)\"\n    节点[\"Array [v2]\"]\n    node{{\"Hex\"}} ::icon(fa fa-star)\n      ::icon(fa fa-flag)\n    :::urgent\n    child))Cloud((")?;
    assert_eq!(titles(&roots), ["中央"]);
    assert_eq!(roots[0].style.shape, "ellipse");
    assert_eq!(titles(&roots[0].children), ["API(v2)", "Array [v2]", "Hex", "Cloud"]);
    assert_eq!(roots[0].children[1].style.shape, "rectangle");
    assert_eq!(roots[0].children[2].style.shape, "hexagon");
    assert_eq!(roots[0].children[2].markers, ["star-yellow", "flag-red"]);
    assert_eq!(roots[0].children[3].style.shape, "cloud");
    assert!(roots[0].children.iter().all(|topic| topic.children.is_empty()));
    Ok(())
}

#[test]
fn native_flowchart_multiple_parents_follow_first_depth_first_attachment() -> Result<()> {
    let roots = parse_clipboard_forest("```mermaid\n%% title: 'Primary'\nflowchart LR\na[Alpha]\nb[Beta]\na --> c[Child]\nb --> c\n```")?;
    assert_eq!(titles(&roots), ["Primary"]);
    assert_eq!(titles(&roots[0].children), ["Alpha", "Beta"]);
    assert_eq!(titles(&roots[0].children[0].children), ["Child"]);
    assert!(roots[0].children[1].children.is_empty());
    Ok(())
}

#[test]
fn native_detection_keeps_unfenced_flowchart_and_graph_literal() -> Result<()> {
    for header in ["flowchart LR", "graph TD"] {
        let roots = parse_clipboard_forest(&format!("{header}\na[Alpha] --> b[Beta]"))?;
        assert_eq!(titles(&roots), [header, "a[Alpha] --> b[Beta]"]);
        assert!(roots.iter().all(|topic| topic.children.is_empty()));
    }
    Ok(())
}
