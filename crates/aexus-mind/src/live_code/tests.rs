use super::syntax::json_string;
use crate::model::{Skeleton, Topic};
use super::*;

#[test]
fn preserves_identity_when_reordering_renaming_and_moving() {
    let mut sheet = parse_live_code("# Book\n## A\n- Same\n- Move\n## B\n- Same\n- Rename\n",
                                     LiveCodeFormat::Markdown,None).sheet;
    let first = sheet.root.children[0].children[0].id.clone();
    let moved = sheet.root.children[0].children[1].id.clone();
    let second = sheet.root.children[1].children[0].id.clone();
    let renamed = sheet.root.children[1].children[1].id.clone();
    sheet.find_mut(&moved).unwrap().set_source_metadata(Some("ex"), Some("doc"), Some(5), None);
    sheet.relationships.push(crate::model::Relationship::new(&moved,&first,"ref"));
    let reordered = parse_live_code("# Book\n## B\n- Same\n- Renamed\n## A\n- Same\n- Move",
                                    LiveCodeFormat::Markdown,Some(&sheet)).sheet;
    assert_eq!(reordered.root.children[0].children[0].id,second);
    assert_eq!(reordered.root.children[0].children[1].id,renamed);
    let edited = parse_live_code("# Book\n## B\n- Same\n- Renamed\n- Move\n## A\n- Same",
                                 LiveCodeFormat::Markdown,Some(&reordered)).sheet;
    assert_eq!(edited.root.children[0].children[2].id,moved);
    assert_eq!(edited.find(&moved).unwrap().excerpt_id(),Some("ex"));
    assert_eq!(edited.relationships.len(),1);
    let deleted = parse_live_code("# Book\n## B\n- Same\n- Renamed\n- Move",
                                  LiveCodeFormat::Markdown,Some(&edited)).sheet;
    assert!(deleted.relationships.is_empty());
    assert!(deleted.find(&first).is_none());
}

#[test]
fn rename_and_insert_in_one_paste_preserve_sources_styles_and_edges() {
    for (format, edited) in [
        (LiveCodeFormat::Markdown,"# Root\n- X\n- B\n- C"),
        (LiveCodeFormat::Mermaid,"mindmap\n  root((Root))\n    X\n    B\n    C"),
    ] {
        let mut sheet = parse_markdown("# Root\n- A\n- B", None).sheet;
        let old = sheet.root.children[0].id.clone();
        let other = sheet.root.children[1].id.clone();
        sheet.root.children[0].set_source_metadata(Some("ex"),Some("doc"),Some(0),None);
        sheet.root.children[0].style.fill = Some("#345678".into());
        sheet.relationships.push(crate::model::Relationship::new(&old,&other,"ref"));
        let updated = parse_live_code(edited, format, Some(&sheet)).sheet;
        assert_eq!(updated.root.children.len(),3);
        assert_eq!(updated.root.children[0].id,old);
        assert_eq!(updated.root.children[1].id,other);
        assert_eq!(updated.root.children[0].excerpt_id(),Some("ex"));
        assert_eq!(updated.root.children[0].style.fill.as_deref(),Some("#345678"));
        assert_eq!(updated.relationships,sheet.relationships);
    }
}

#[test]
fn imports_markdown_sheets_without_interpreting_literal_rules() {
    for marker in ["---","***"] {
        let code = format!("---\ntitle: Index\ntheme: classic\n---\n# Alpha\n~~~\n---\n~~~\n$$\n***\n$$\n{marker}\n# Beta\n- B");
        let book = parse_markdown_workbook(&code).unwrap();
        assert_eq!(book.sheets.len(),2);
        assert_eq!(book.sheets[0].title,"Index");
        assert_eq!(book.sheets[0].root.title,"Alpha");
        assert_eq!(book.sheets[0].root.notes,"~~~\n---\n~~~");
        assert_eq!(book.sheets[0].root.equation.as_deref(),Some("***"));
        assert_eq!(book.sheets[1].title,"Beta");
        assert_eq!(book.sheets[1].root.children[0].title,"B");
        assert_eq!(book.sheets[1].theme,"classic");
        let original = Sheet::new("Current",Topic::new("Keep"));
        let result = parse_live_code(&code,LiveCodeFormat::Markdown,Some(&original));
        assert_eq!(result.sheet,original);
        assert!(!result.warnings.is_empty());
    }
}

#[test]
fn native_theme_directives_inherit_defaults_without_shifting_the_outline() {
    let mut sheet = Sheet::new("Reading",Topic::new("Reading"));
    sheet.theme = "Aurora".into();
    sheet.skeleton = Skeleton::Tree;
    assert_eq!(serialize_live_code(&sheet,LiveCodeFormat::Markdown),"---\nskeleton: tree\n---\n# Reading\n");
    for fmt in [LiveCodeFormat::Markdown,LiveCodeFormat::Mermaid] {
        let implicit = serialize_live_code(&sheet,fmt);
        assert!(!implicit.contains("theme:"));
        assert_eq!(parse_live_code(&implicit,fmt,None).sheet.theme,"aurora");
        let mut other = sheet.clone();
        other.theme = "classic".into();
        assert_eq!(parse_live_code(&implicit,fmt,Some(&other)).sheet.theme,"classic");
        let explicit = serialize_live_code(&other,fmt);
        assert!(explicit.contains("theme: classic"));
        assert_eq!(parse_live_code(&explicit,fmt,Some(&sheet)).sheet.theme,"classic");
    }
}

#[test]
fn duplicate_identity_hints_move_with_their_subtree() {
    let sheet = parse_live_code("# Root\n## A\n- Twin\n## B\n- Twin",LiveCodeFormat::Markdown,None).sheet;
    let code = serialize_live_code(&sheet,LiveCodeFormat::Markdown);
    let twins: Vec<_> = code.lines().filter(|l| l.starts_with("- Twin")).collect();
    assert_eq!(twins.len(),2);
    let moved = format!("# Root\n## A\n## B\n{}\n{}",twins[1],twins[0]);
    let result = parse_live_code(&moved,LiveCodeFormat::Markdown,Some(&sheet)).sheet;
    assert_eq!(result.root.children[1].children[1].id,sheet.root.children[0].children[0].id);
    assert_eq!(result.root.children[1].children[0].id,sheet.root.children[1].children[0].id);
}

#[test]
fn markdown_keeps_formula_notes_separate_from_equations() {
    let note = r"$R(t) = \frac{a}{b}$";
    let legacy = format!("# Root\n> \\{}\n", json_string(note));
    let parsed = parse_live_code(&legacy, LiveCodeFormat::Markdown, None);
    assert_eq!(parsed.sheet.root.notes, note);
    assert!(parsed.sheet.root.equation.is_none());

    for equation in [r"z = \sqrt{x}", "a + b\n= c"] {
        let mut sheet = parsed.sheet.clone();
        sheet.root.equation = Some(format!("${equation}$"));
        sheet.root.callout = Some("重点".to_owned());
        let code = serialize_live_code(&sheet, LiveCodeFormat::Markdown);
        assert!(code.contains(&format!("> {note}\n")));
        assert!(code.contains(&format!("$$\n{equation}\n$$\n")));
        let copy = parse_live_code(&code, LiveCodeFormat::Markdown, None);
        assert_eq!(copy.sheet.root.notes, note);
        assert_eq!(copy.sheet.root.equation.as_deref(), Some(equation));
        assert_eq!(copy.sheet.root.callout.as_deref(), Some("重点"));
    }
}

#[test]
fn moved_identity_hints_resolve_aliases_without_copying_floating_ids() {
    let mut sheet = parse_markdown("# Root\n## Source\n- Old\n## Destination", None).sheet;
    let source = &mut sheet.root.children[0].children[0];
    source.foreign_id = Some("Alias".into());
    source.set_source_metadata(Some("excerpt"), Some("document"), Some(2), None);
    let local = source.id.clone();
    sheet.relationships.push(crate::Relationship::new(&local, &sheet.root.id, "Link"));
    for hint in [local.to_ascii_lowercase(), "ALIAS".into()] {
        let md = format!("# Root\n## Source\n## Destination\n- New <!-- aexus-id:\"{hint}\" -->");
        let mm = format!("mindmap\n  (Root)\n    (Source)\n    (Destination)\n      %% aexus-id: \"{hint}\"\n      (New)");
        for (fmt, text) in [(LiveCodeFormat::Markdown, md), (LiveCodeFormat::Mermaid, mm)] {
            let result = parse_live_code(&text, fmt, Some(&sheet)).sheet;
            let moved = &result.root.children[1].children[0];
            assert_eq!(moved.id, local);
            assert_eq!(moved.excerpt_id(), Some("excerpt"));
            assert_eq!(result.relationships, sheet.relationships);
        }
    }
    let mut base = Sheet::new("Root", Topic::new("Root"));
    base.floating.push(Topic::new("Loose"));
    let code = format!("# Root\n- Attached <!-- aexus-id:\"{}\" -->", base.floating[0].id);
    let edited = parse_live_code(&code, LiveCodeFormat::Markdown, Some(&base)).sheet;
    assert_ne!(edited.root.children[0].id, edited.floating[0].id);
}

#[test]
fn preserves_empty_titles_literal_task_text_and_note_indentation() {
    let mut sheet = Sheet::new("Root", Topic::new("Root"));
    let mut task = Topic::new("讨论 @task");
    task.task = Some(crate::TaskInfo { progress: 50, ..Default::default() });
    task.notes = "\tTabbed\n\nIndented\t".into();
    sheet.root.children = vec![Topic::new(""), Topic::new("  中文 "), task];
    for format in [LiveCodeFormat::Markdown, LiveCodeFormat::Mermaid] {
        let output = serialize_live_code(&sheet, format);
        let copy = parse_live_code(&output, format, None).sheet;
        assert_eq!(copy.root.children.len(), 3);
        for (parsed, original) in copy.root.children.iter().zip(&sheet.root.children) {
            assert_eq!(parsed.title, original.title);
            if format == LiveCodeFormat::Markdown {
                assert_eq!(parsed.task, original.task);
                assert_eq!(parsed.notes, original.notes);
            }
        }
    }
}

#[test]
fn mermaid_icons_classes_and_tabs_do_not_create_phantom_topics() {
    let mut base = parse_markdown("# Root\n- A", None).sheet;
    base.root.children[0].markers.push("flag-red".into());
    let code = "\u{feff}mindmap\n  root((Root))\n    (A)\n    ::icon(fa fa-star)\n    :::hot\n\t  (B)::icon(fa fa-check)";
    let sheet = parse_live_code(code, LiveCodeFormat::Mermaid, Some(&base)).sheet;
    assert_eq!(sheet.topic_count(), 3);
    let a = &sheet.root.children[0];
    assert_eq!(a.markers, ["flag-red", "star-yellow"]);
    assert_eq!(a.children[0].title, "B");
    assert_eq!(a.children[0].markers, ["task-done"]);
}

#[test]
fn longer_closing_fence_and_literal_math_preserve_following_children() {
    let code = "# Root\n~~~py\n    x\n~~~~\n$$\n~~~\n$$\n## Child";
    let result = parse_live_code(code, LiveCodeFormat::Markdown, None);
    assert_eq!(result.sheet.root.notes, "~~~py\n    x\n~~~~");
    assert_eq!(result.sheet.root.equation.as_deref(), Some("~~~"));
    assert_eq!(result.sheet.root.children[0].title, "Child");
}

#[test]
fn roundtrips_markdown_and_mermaid() {
    let md = LIVE_CODE_TEMPLATES[0].code;
    let parsed = parse_live_code(md, LiveCodeFormat::Markdown, None);
    assert_eq!(parsed.sheet.skeleton, Skeleton::Tree);
    assert_eq!(parsed.sheet.root.title, "主动精读与认知重构");
    assert_eq!(parsed.sheet.root.children.len(), 1);
    assert_eq!(parsed.sheet.root.children[0].children.len(), 3);
    let re_md = serialize_live_code(&parsed.sheet, LiveCodeFormat::Markdown);
    assert!(re_md.contains("skeleton: tree"));
    assert!(re_md.contains("哈佛实验, 重点"));

    let mmd = serialize_live_code(&parsed.sheet, LiveCodeFormat::Mermaid);
    let parsed_mmd = parse_live_code(&mmd, LiveCodeFormat::Mermaid, Some(&parsed.sheet));
    assert_eq!(parsed_mmd.sheet.root.title, "主动精读与认知重构");
}

#[test]
fn markdown_allows_deleting_task_checkbox_and_markers_while_preserving_other_fields() {
    let mut base = parse_markdown("# Root\n- Item", None).sheet;
    let item = &mut base.root.children[0];
    item.task = Some(crate::TaskInfo {
        progress: 0,
        due: Some("2026-06-01".into()),
        assignee: "ada".into(),
        ..Default::default()
    });
    item.markers = vec!["flag-red".into(), "star-yellow".into()];
    item.style.fill = Some("#123456".into());
    item.link = Some("https://example.com".into());

    let serialized = serialize_live_code(&base, LiveCodeFormat::Markdown);
    assert!(serialized.contains("[ ] Item"));
    assert!(serialized.contains("@markers[\"flag-red\",\"star-yellow\"]"));

    // Round-trip preserves task, markers, and canvas-only fields.
    let roundtrip = parse_live_code(&serialized, LiveCodeFormat::Markdown, Some(&base)).sheet;
    assert_eq!(roundtrip.root.children[0].task, base.root.children[0].task);
    assert_eq!(roundtrip.root.children[0].markers, base.root.children[0].markers);
    assert_eq!(roundtrip.root.children[0].style.fill.as_deref(), Some("#123456"));
    assert_eq!(roundtrip.root.children[0].link.as_deref(), Some("https://example.com"));

    // Bare checkbox toggle still preserves due/assignee metadata.
    let toggled = parse_live_code(
        "# Root\n- [x] Item @markers[\"flag-red\"]",
        LiveCodeFormat::Markdown,
        Some(&base),
    )
    .sheet;
    let toggled_task = toggled.root.children[0].task.as_ref().unwrap();
    assert_eq!(toggled_task.progress, 100);
    assert_eq!(toggled_task.due.as_deref(), Some("2026-06-01"));
    assert_eq!(toggled_task.assignee, "ada");
    assert_eq!(toggled.root.children[0].markers, vec!["flag-red"]);

    // Explicitly removing checkbox and markers clears them without resurrecting prior state.
    let cleared = parse_live_code("# Root\n- Item", LiveCodeFormat::Markdown, Some(&base)).sheet;
    assert!(cleared.root.children[0].task.is_none());
    assert!(cleared.root.children[0].markers.is_empty());
    assert_eq!(cleared.root.children[0].style.fill.as_deref(), Some("#123456"));
    assert_eq!(cleared.root.children[0].link.as_deref(), Some("https://example.com"));
}
