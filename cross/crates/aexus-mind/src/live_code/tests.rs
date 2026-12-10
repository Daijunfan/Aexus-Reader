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
