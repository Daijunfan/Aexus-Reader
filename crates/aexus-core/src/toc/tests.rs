use super::*;
use crate::models::{VirtualPdfLayout, VirtualPdfPage};

fn document() -> AexusDocument {
    let mut document = AexusDocument::new("TOC fixture", "not-opened.pdf", DocumentFormat::Pdf, 3, 0);
    document.id = "DOC".into();
    document
}

fn item(id: &str, page_index: i32, level: i32) -> TocItem {
    TocItem { id: id.into(), title: id.into(), page_index, level, anchor: None, children: Vec::new() }
}

#[test]
fn missing_payload_resolves_heuristic_and_assigns_stable_paths() -> Result<()> {
    let document = document();
    let items = resolve_with_source(&document, WorkspaceToc::default(), || {
        let mut headings = heuristic::PdfHeadings::new()?;
        headings.push_page(0, ["First title", "1.2 Nested heading"]);
        let mut items = headings.finish();
        assign_source_ids(&document.id, &mut items);
        Ok(items)
    })?;
    assert_eq!(items[0].title, "First title");
    assert_eq!(items[0].id, "source-toc:DOC:0");
    assert_eq!(items[0].children[0].id, "source-toc:DOC:0.0");
    assert_eq!(items[0].children[0].level, 1);
    Ok(())
}

#[test]
fn legacy_payload_empty_remains_empty_without_loading_source() -> Result<()> {
    let mut document = document();
    document.custom_toc = Some(Vec::new());
    let workspace = WorkspaceToc {
        virtual_items: None,
        custom_items: vec![item("legacy-must-not-reappear", 1, 0)],
    };
    let items = resolve_with_source(&document, workspace, || {
        panic!("an existing cross-platform complete edit must not be regenerated")
    })?;
    assert!(items.is_empty());
    Ok(())
}

#[test]
fn virtual_empty_is_authoritative_over_payload_and_legacy_custom() -> Result<()> {
    let mut document = document();
    document.custom_toc = Some(vec![item("payload", 0, 0)]);
    let custom = serde_json::to_string(&vec![item("legacy", 1, 0)])?;
    let workspace = WorkspaceToc::from_json(Some(r#"{"version":1,"items":[]}"#), Some(&custom));
    let items = resolve_with_source(&document, workspace, || {
        panic!("an authoritative virtual outline must not open the source")
    })?;
    assert!(items.is_empty());
    Ok(())
}

#[test]
fn legacy_custom_merge_is_stable_before_clamping_and_preserves_child_order() -> Result<()> {
    let document = document();
    let mut same_page = item("source-same", 1, 9);
    same_page.children = vec![item("child-later", 2, 8), item("child-earlier", 0, 8)];
    let source = vec![item("source-later", 8, 9), same_page];
    let workspace = WorkspaceToc {
        virtual_items: None,
        custom_items: vec![item("custom-same", 1, 7), item("custom-negative", -4, 7)],
    };
    let items = resolve_with_source(&document, workspace, || Ok(source))?;
    assert_eq!(items.iter().map(|item| item.id.as_str()).collect::<Vec<_>>(),
        ["custom-negative", "source-same", "custom-same", "source-later"]);
    assert_eq!(items.iter().map(|item| item.page_index).collect::<Vec<_>>(), [0, 1, 1, 2]);
    assert!(items.iter().all(|item| item.level == 0));
    assert_eq!(items[1].children.iter().map(|item| item.id.as_str()).collect::<Vec<_>>(),
        ["child-later", "child-earlier"]);
    assert!(items[1].children.iter().all(|item| item.level == 1));
    Ok(())
}

#[test]
fn invalid_overrides_do_not_erase_source_or_sort_it_without_custom_entries() -> Result<()> {
    let document = document();
    for json in [r#"{"version":2,"items":[]}"#, r#"{"version":1}"#, r#"[]"#, "not JSON"] {
        let workspace = WorkspaceToc::from_json(Some(json), Some("not JSON"));
        let items = resolve_with_source(&document, workspace, || {
            Ok(vec![item("last-page-first", 8, 7), item("first-page-last", 0, 7)])
        })?;
        assert_eq!(items[0].id, "last-page-first");
        assert_eq!(items[0].page_index, 2);
        assert_eq!(items[1].page_index, 0);
    }
    Ok(())
}

#[test]
fn non_pdf_ignores_virtual_and_retains_original_levels_and_page_indexes() -> Result<()> {
    let mut document = document();
    document.format = DocumentFormat::Markdown;
    let workspace = WorkspaceToc {
        virtual_items: Some(Vec::new()),
        custom_items: vec![item("custom", 20, 6)],
    };
    let items = resolve_with_source(&document, workspace, || Ok(vec![item("source", -2, 4)]))?;
    assert_eq!((items[0].page_index, items[0].level), (-2, 4));
    assert_eq!((items[1].page_index, items[1].level), (20, 6));
    Ok(())
}

#[test]
fn virtual_page_indexes_already_use_destination_order_and_are_not_remapped() -> Result<()> {
    let mut document = document();
    document.virtual_pdf = Some(VirtualPdfLayout {
        pages: [40, 1, 40].into_iter().enumerate().map(|(index, page_index)| VirtualPdfPage {
            id: format!("virtual-{index}"), document_id: "SOURCE".into(),
            page_index, source_excerpt_ids: Vec::new(),
        }).collect(),
    });
    let workspace = WorkspaceToc {
        virtual_items: Some(vec![item("third-destination-page", 2, 5)]),
        custom_items: vec![item("must-not-append", 0, 0)],
    };
    let items = resolve_with_source(&document, workspace, || panic!("virtual override is complete"))?;
    assert_eq!(items.len(), 1);
    assert_eq!((items[0].page_index, items[0].level), (2, 0));
    Ok(())
}

#[test]
fn incomplete_native_setting_items_invalidate_the_entire_override() -> Result<()> {
    let document = document();
    let incomplete = r#"{"id":"bad","title":"Missing hierarchy","pageIndex":0}"#;
    let virtual_json = format!(r#"{{"version":1,"items":[{incomplete}]}}"#);
    let custom_json = format!("[{incomplete}]");
    let workspace = WorkspaceToc::from_json(Some(&virtual_json), Some(&custom_json));
    let items = resolve_with_source(&document, workspace, || Ok(vec![item("source", 1, 0)]))?;
    assert_eq!(items.len(), 1);
    assert_eq!(items[0].id, "source");
    Ok(())
}

#[test]
fn complete_payload_preserves_order_and_excludes_legacy_for_every_format() -> Result<()> {
    for format in [DocumentFormat::Pdf, DocumentFormat::Markdown, DocumentFormat::Epub] {
        let mut document = document();
        document.format = format;
        document.custom_toc = Some(vec![item("payload-later", 8, 7), item("payload-first", 0, 6)]);
        let workspace = WorkspaceToc {
            virtual_items: None,
            custom_items: vec![item("legacy-must-not-append", 0, 0)],
        };
        let items = resolve_with_source(&document, workspace, || panic!("payload is complete"))?;
        assert_eq!(items.iter().map(|entry| entry.id.as_str()).collect::<Vec<_>>(),
            ["payload-later", "payload-first"]);
        if format == DocumentFormat::Pdf {
            assert_eq!((items[0].page_index, items[0].level), (2, 0));
        } else {
            assert_eq!((items[0].page_index, items[0].level), (8, 7));
        }
    }
    Ok(())
}

#[test]
fn source_resolves_library_relative_utf16_and_retains_native_format_rules() -> Result<()> {
    let directory = tempfile::tempdir()?;
    let db = AexusDatabase::open(directory.path().join("reader.sqlite"))?;
    let mut bytes = vec![0xff, 0xfe];
    for unit in "# Relative source\n## Nested".encode_utf16() {
        bytes.extend_from_slice(&unit.to_le_bytes());
    }
    std::fs::write(directory.path().join("source.md"), &bytes)?;
    let mut document = AexusDocument::new("Source", "source.md", DocumentFormat::Markdown, 1, 0);
    let source = load_source_toc(&db, &document)?;
    assert_eq!(source[0].title, "Relative source");
    assert_eq!(source[0].children[0].title, "Nested");
    assert_eq!(source[0].id, format!("source-toc:{}:0", document.id));
    assert_eq!(load_source_toc_without_heuristic(&db, &document)?, source);

    document.file_path = "source.txt".into();
    std::fs::write(directory.path().join("source.txt"), &bytes)?;
    assert!(load_source_toc(&db, &document)?.is_empty());
    assert!(load_source_toc_without_heuristic(&db, &document)?.is_empty());
    for format in [DocumentFormat::Image, DocumentFormat::Media] {
        document.format = format;
        document.file_path = "file-not-opened-for-this-format".into();
        assert!(load_source_toc(&db, &document)?.is_empty());
        assert!(load_source_toc_without_heuristic(&db, &document)?.is_empty());
    }
    Ok(())
}
