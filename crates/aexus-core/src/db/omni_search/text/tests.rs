use super::{clipped, plain, Highlighter};
use anyhow::Result;

#[test]
fn projection_preserves_invalid_nested_and_escaped_cloze_text() {
    for (raw, expected) in [
        ("before {{c1::答案::提示}} after {{C0::zero}}", "before 答案 after zero"),
        ("{{c2::x^{2} + {y}::hint}}", "x^{2} + {y}"),
        (r"\{{c1::literal}} {{c2::real}}", r"\{{c1::literal}} real"),
        (r"\\{{c1::real}}", r"\\real"),
        (r"{{c1::a\}}b}}", r"a\}}b"),
        ("{{c1::outer {{c2::inner}} tail}} {{c3::done}}", "{{c1::outer {{c2::inner}} tail}} done"),
        ("{{c9223372036854775808::overflow}} {{c1::ok}}", "{{c9223372036854775808::overflow}} ok"),
        ("{{c1::::hint}} {{c2::ok}}", "{{c1::::hint}} ok"),
        ("{{c-1::invalid}} {{c2::ok}}", "{{c-1::invalid}} ok"),
        ("{{c1::outer {{c2::inner}}", "{{c1::outer {{c2::inner}}"),
        ("==kept== {{1::kept}}", "==kept== {{1::kept}}"),
        ("plain 👩🏽‍🚀 e\u{301}", "plain 👩🏽‍🚀 e\u{301}"),
    ] {
        assert_eq!(plain(raw), expected, "{raw}");
    }
}

#[test]
fn snippets_clip_after_projection_at_extended_grapheme_boundaries() -> Result<()> {
    let grapheme = "👩🏽‍🚀";
    let body = grapheme.repeat(321);
    let raw = format!("{{{{c1::{body}::hint}}}}");
    assert_eq!(clipped(&raw), format!("{}…", grapheme.repeat(320)));
    assert_eq!(clipped(&grapheme.repeat(320)), grapheme.repeat(320));
    assert_eq!(clipped(""), "");
    assert_eq!(Highlighter::new("absent")?.snippet(&raw), grapheme.repeat(120));
    assert_eq!(Highlighter::new("")?.snippet("a\nb"), "a\nb");
    Ok(())
}

#[test]
fn highlighted_windows_bound_context_and_large_matches() -> Result<()> {
    let raw = format!("{}NeedLE{}", "甲".repeat(35), "乙".repeat(55));
    assert_eq!(Highlighter::new("needle")?.snippet(&raw),
        format!("…{}【NeedLE】{}…", "甲".repeat(28), "乙".repeat(44)));
    let query = "界".repeat(200);
    assert_eq!(Highlighter::new(&query)?.snippet(&format!("头{query}尾")),
        format!("头【{}】…", "界".repeat(160)));
    assert_eq!(Highlighter::new("needle")?.snippet("a\nneedle\nb"), "a 【needle】 b");
    assert_eq!(Highlighter::new(".+")?.snippet("a .+ b"), "a 【.+】 b");
    assert_eq!(Highlighter::new(".+")?.snippet("ordinary"), "ordinary");
    Ok(())
}

#[test]
fn canonical_highlights_preserve_original_bytes_and_whole_graphemes() -> Result<()> {
    let decomposed = "Cafe\u{301}-x";
    assert_eq!(Highlighter::new("Café-x")?.snippet(&format!("前 {decomposed} 后")),
        format!("前 【{decomposed}】 后"));
    assert_eq!(Highlighter::new("Cafe\u{301}-x")?.snippet("前 CAFÉ-x 后"), "前 【CAFÉ-x】 后");
    assert_eq!(Highlighter::new("\u{301}")?.snippet("e\u{301}"), "e\u{301}");
    assert_eq!(Highlighter::new("👩")?.snippet("👩🏽‍🚀 👩"), "👩🏽‍🚀 【👩】");
    assert_eq!(Highlighter::new("\r")?.snippet("a\r\nb"), "a\r\nb");
    Ok(())
}
