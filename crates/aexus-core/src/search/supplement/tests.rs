use crate::search::plan;
use anyhow::Result;

#[test]
fn literal_supplement_preserves_prefix_exact_and_original_bare_terms() -> Result<()> {
    let prefix = plan("alph beta")?;
    assert!(prefix.allows_literal_supplement);
    assert!(prefix.matches_literal_supplement("Beta follows alphabet"));
    assert!(!prefix.matches_literal_supplement("alphabet subbeta"));
    let exact = plan("API")?;
    assert!(exact.matches_literal_supplement("an api reference"));
    assert!(!exact.matches_literal_supplement("apis"));
    let punctuation = plan("r-tree")?;
    assert!(punctuation.matches_literal_supplement("an R-TREE index"));
    assert!(!punctuation.matches_literal_supplement("root tree"));
    let symbol_upper = plan("C++")?;
    assert!(symbol_upper.matches_literal_supplement("Modern C++ memory model"));
    assert!(symbol_upper.matches_literal_supplement("learning c++20"));
    assert!(!symbol_upper.matches_literal_supplement("Option C only"));
    Ok(())
}

#[test]
fn literal_substrings_never_weaken_adjacent_words_or_an_exact_query() -> Result<()> {
    let mixed = plan("精读 chapter")?;
    assert!(mixed.matches_literal_supplement("持续精读验证 chapterhead"));
    assert!(!mixed.matches_literal_supplement("持续精读验证 subchapter"));
    let exact = plan("API 精读")?;
    assert!(exact.matches_literal_supplement("api 精读批注"));
    assert!(exact.matches_literal_supplement("api 持续精读"));
    assert!(!exact.matches_literal_supplement("apis 持续精读"));
    assert!(plan("%_")?.matches_literal_supplement("literal %_ symbols"));
    assert!(!plan("%_")?.matches_literal_supplement("arbitrary text"));
    Ok(())
}

#[test]
fn explicit_query_syntax_and_file_filters_never_gain_literal_supplements() -> Result<()> {
    for query in [
        "alpha AND beta", "alpha OR beta", "alpha NOT beta", "alpha NEAR beta",
        "(alpha beta)", "\"alpha beta\"", "alpha file:guide", "file:guide",
    ] {
        let plan = plan(query)?;
        assert!(!plan.allows_literal_supplement, "{query}");
        assert!(!plan.matches_literal_supplement("alpha beta guide"), "{query}");
    }
    Ok(())
}

#[test]
fn literal_words_include_combining_marks_and_compare_canonical_forms() -> Result<()> {
    for query in ["café", "cafe\u{301}"] {
        let plan = plan(query)?;
        assert!(plan.matches_literal_supplement("a CAFÉteria"));
        assert!(plan.matches_literal_supplement("a CAFE\u{301}teria"));
        assert!(!plan.matches_literal_supplement("a precafé"));
        assert!(!plan.matches_literal_supplement("plain cafe"));
    }
    for query in ["CAFÉ", "CAFE\u{301}"] {
        let plan = plan(query)?;
        assert!(plan.matches_literal_supplement("a cafe\u{301}"));
        assert!(!plan.matches_literal_supplement("a caféteria"));
    }
    let punctuation = plan("cafe\u{301}-tree")?;
    assert!(punctuation.matches_literal_supplement("an CAFÉ-TREE index"));
    assert!(!punctuation.matches_literal_supplement("cafe tree"));
    Ok(())
}
