use super::*;
use lopdf::{content::Content, content::Operation, dictionary, Document, Object, Stream};

fn write_heading_pdf(path: &Path, title: &str) -> Result<()> {
    let mut document = Document::with_version("1.5");
    let pages = document.new_object_id();
    let font = document.add_object(dictionary! {
        "Type" => "Font", "Subtype" => "Type1", "BaseFont" => "Helvetica",
    });
    let content = Content {
        operations: vec![
            Operation::new("BT", vec![]),
            Operation::new("Tf", vec![Object::Name(b"F1".to_vec()), 24.into()]),
            Operation::new("Td", vec![50.into(), 700.into()]),
            Operation::new("Tj", vec![Object::string_literal(title)]),
            Operation::new("ET", vec![]),
        ],
    };
    let contents = document.add_object(Stream::new(dictionary! {}, content.encode()?));
    let page = document.add_object(dictionary! {
        "Type" => "Page", "Parent" => pages, "Contents" => contents,
        "MediaBox" => vec![0.into(), 0.into(), 600.into(), 800.into()],
        "Resources" => dictionary! { "Font" => dictionary! { "F1" => font } },
    });
    document.objects.insert(pages, dictionary! {
        "Type" => "Pages", "Kids" => vec![Object::Reference(page)], "Count" => 1,
    }.into());
    let catalog = document.add_object(dictionary! { "Type" => "Catalog", "Pages" => pages });
    document.trailer.set("Root", catalog);
    document.save(path)?;
    Ok(())
}

#[test]
fn lopdf_source_reads_replaced_file_and_native_only_stays_empty() -> Result<()> {
    let directory = tempfile::tempdir()?;
    let path = directory.path().join("source.pdf");
    write_heading_pdf(&path, "Chapter 1 Original")?;
    let original = source_lopdf(&path, true)?;
    assert_eq!(original.len(), 1);
    assert_eq!(original[0].title, "Chapter 1 Original");

    write_heading_pdf(&path, "Chapter 2 Replaced source")?;
    let replaced = source_lopdf(&path, true)?;
    assert_eq!(replaced.len(), 1);
    assert_eq!(replaced[0].title, "Chapter 2 Replaced source");
    assert!(source_lopdf(&path, false)?.is_empty());
    Ok(())
}

#[test]
fn native_only_request_bypasses_a_warm_heuristic_tree() -> Result<()> {
    let directory = tempfile::tempdir()?;
    let path = directory.path().join("source.pdf");
    write_heading_pdf(&path, "Chapter 1 Heuristic heading")?;
    let stamp = SourceStamp::read(&path).context("missing fixture source stamp")?;
    let cached = vec![TocItem {
        id: "cached".into(), title: "Warm heuristic tree".into(), page_index: 0,
        level: 0, anchor: None, children: Vec::new(),
    }];
    toc_cache::remember(&path, Some(stamp), &cached)?;
    assert!(source_pdf_toc(&path, false)?.is_empty());
    Ok(())
}
