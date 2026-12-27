//! Hierarchical outlines with safe traversal for both PDF backends.

use crate::models::TocItem;
use anyhow::{Context, Result};
use pdfium_render::prelude::{PdfBookmark, PdfDocument};
use std::collections::{HashMap, HashSet};

const MAX_DEPTH: usize = 256;

fn local_ids(items: &mut [TocItem], parent: &str) {
    for (index, item) in items.iter_mut().enumerate() {
        let path = if parent.is_empty() { index.to_string() } else { format!("{parent}.{index}") };
        item.id = format!("toc-{path}");
        local_ids(&mut item.children, &path);
    }
}

fn item(title: String, page_index: i32, level: i32, ordinal: usize) -> TocItem {
    let title = title.split_whitespace().collect::<Vec<_>>().join(" ");
    TocItem {
        id: String::new(),
        title: if title.is_empty() { format!("章节 {}", ordinal + 1) } else { title },
        page_index, level, anchor: None, children: Vec::new(),
    }
}

pub(super) fn pdfium_outline(document: &PdfDocument<'_>) -> Result<Vec<TocItem>> {
    fn siblings<'a>(
        mut next: Option<PdfBookmark<'a>>,
        depth: usize,
        last_page: i32,
        seen: &mut HashSet<PdfBookmark<'a>>,
    ) -> Result<Vec<TocItem>> {
        anyhow::ensure!(depth <= MAX_DEPTH, "PDF outline is nested too deeply");
        let mut items = Vec::new();
        while let Some(bookmark) = next {
            anyhow::ensure!(seen.insert(bookmark.clone()), "cyclic PDF outline");
            let page = bookmark.destination().and_then(|destination| destination.page_index().ok())
                .or_else(|| bookmark.action().and_then(|action| {
                    action.as_local_destination_action().and_then(|local| {
                        local.destination().ok().and_then(|destination| destination.page_index().ok())
                    })
                }));
            let mut entry = item(bookmark.title().unwrap_or_default(),
                page.map(i32::from).unwrap_or(0).clamp(0, last_page), depth as i32, items.len());
            if let Some(child) = bookmark.first_child() {
                entry.children = siblings(Some(child), depth + 1, last_page, seen)?;
            }
            items.push(entry);
            next = bookmark.next_sibling();
        }
        Ok(items)
    }
    let mut items = siblings(document.bookmarks().root(), 0, i32::from(document.pages().len()).max(1) - 1,
        &mut HashSet::new())?;
    local_ids(&mut items, "");
    Ok(items)
}

type Names<'a> = HashMap<Vec<u8>, &'a lopdf::Object>;

fn dereference<'a>(document: &'a lopdf::Document, mut value: &'a lopdf::Object) -> Option<&'a lopdf::Object> {
    let mut seen = HashSet::new();
    while let lopdf::Object::Reference(id) = value {
        if !seen.insert(*id) || seen.len() > MAX_DEPTH {
            return None;
        }
        value = document.get_object(*id).ok()?;
    }
    Some(value)
}

fn dictionary<'a>(document: &'a lopdf::Document, value: &'a lopdf::Object) -> Option<&'a lopdf::Dictionary> {
    dereference(document, value)?.as_dict().ok()
}

fn collect_names<'a>(
    document: &'a lopdf::Document,
    value: &'a lopdf::Object,
    names: &mut Names<'a>,
    seen: &mut HashSet<lopdf::ObjectId>,
    depth: usize,
) {
    if depth > MAX_DEPTH {
        return;
    }
    if let lopdf::Object::Reference(id) = value {
        if !seen.insert(*id) {
            return;
        }
    }
    let Some(node) = dictionary(document, value) else { return };
    if let Some(entries) = node.get(b"Names").ok()
        .and_then(|value| dereference(document, value)).and_then(|value| value.as_array().ok())
    {
        for pair in entries.chunks_exact(2) {
            if let Some(key) = dereference(document, &pair[0]).and_then(|value| value.as_str().ok()) {
                names.insert(key.to_vec(), &pair[1]);
            }
        }
    }
    if let Some(children) = node.get(b"Kids").ok()
        .and_then(|value| dereference(document, value)).and_then(|value| value.as_array().ok())
    {
        for child in children {
            collect_names(document, child, names, seen, depth + 1);
        }
    }
}

fn destination_page(
    document: &lopdf::Document,
    value: &lopdf::Object,
    names: &Names<'_>,
    pages: &HashMap<lopdf::ObjectId, i32>,
    depth: usize,
) -> Option<i32> {
    if depth > MAX_DEPTH {
        return None;
    }
    match dereference(document, value)? {
        lopdf::Object::Array(values) => {
            let page = values.first()?;
            match page {
                lopdf::Object::Reference(id) => pages.get(id).copied(),
                lopdf::Object::Integer(index) => i32::try_from(*index).ok(),
                _ => None,
            }
        }
        lopdf::Object::Name(key) | lopdf::Object::String(key, _) => {
            destination_page(document, names.get(key)?, names, pages, depth + 1)
        }
        lopdf::Object::Dictionary(node) => {
            destination_page(document, node.get(b"D").ok()?, names, pages, depth + 1)
        }
        _ => None,
    }
}

pub(super) fn lopdf_outline(document: &lopdf::Document) -> Result<Vec<TocItem>> {
    let catalog = document.catalog()?;
    let Some(root) = catalog.get(b"Outlines").ok().and_then(|value| dictionary(document, value)) else {
        return Ok(Vec::new());
    };
    let Some(first) = root.get(b"First").ok() else { return Ok(Vec::new()) };
    let mut names = Names::new();
    if let Some(legacy) = catalog.get(b"Dests").ok().and_then(|value| dictionary(document, value)) {
        for (key, value) in legacy.iter() {
            names.insert(key.clone(), value);
        }
    }
    if let Some(tree) = catalog.get(b"Names").ok().and_then(|value| dictionary(document, value))
        .and_then(|node| node.get(b"Dests").ok())
    {
        collect_names(document, tree, &mut names, &mut HashSet::new(), 0);
    }
    let pages = document.get_pages().into_iter()
        .map(|(number, id)| Ok((id, i32::try_from(number - 1)?)))
        .collect::<Result<HashMap<_, _>>>()?;
    let last_page = i32::try_from(pages.len())?.max(1) - 1;
    fn siblings<'a>(
        document: &'a lopdf::Document,
        mut next: Option<&'a lopdf::Object>,
        names: &Names<'a>,
        pages: &HashMap<lopdf::ObjectId, i32>,
        seen: &mut HashSet<lopdf::ObjectId>,
        depth: usize,
        last_page: i32,
    ) -> Result<Vec<TocItem>> {
        anyhow::ensure!(depth <= MAX_DEPTH, "PDF outline is nested too deeply");
        let mut items = Vec::new();
        while let Some(value) = next {
            if let lopdf::Object::Reference(id) = value {
                anyhow::ensure!(seen.insert(*id), "cyclic PDF outline");
            }
            let node = dictionary(document, value).context("invalid PDF outline node")?;
            let title = node.get(b"Title").ok().and_then(|value| dereference(document, value))
                .and_then(|value| lopdf::decode_text_string(value).ok()).unwrap_or_default();
            let destination = node.get(b"Dest").ok().or_else(|| {
                let action = node.get(b"A").ok().and_then(|value| dictionary(document, value))?;
                (action.get(b"S").ok()?.as_name().ok()? == b"GoTo")
                    .then(|| action.get(b"D").ok()).flatten()
            });
            let page = destination.and_then(|value| destination_page(document, value, names, pages, 0))
                .unwrap_or(0).clamp(0, last_page);
            let mut entry = item(title, page, depth as i32, items.len());
            if let Ok(first) = node.get(b"First") {
                entry.children = siblings(document, Some(first), names, pages, seen, depth + 1, last_page)?;
            }
            items.push(entry);
            next = node.get(b"Next").ok();
        }
        Ok(items)
    }
    let mut items = siblings(document, Some(first), &names, &pages, &mut HashSet::new(), 0, last_page)?;
    local_ids(&mut items, "");
    Ok(items)
}

#[cfg(test)]
mod tests {
    use super::*;
    use lopdf::{dictionary, Document, Object};

    fn fixture() -> (Document, lopdf::ObjectId) {
        let mut document = Document::with_version("1.5");
        let pages = document.new_object_id();
        let first_page = document.add_object(dictionary! { "Type" => "Page", "Parent" => pages });
        let second_page = document.add_object(dictionary! { "Type" => "Page", "Parent" => pages });
        document.objects.insert(pages, dictionary! {
            "Type" => "Pages", "Kids" => vec![Object::Reference(first_page), Object::Reference(second_page)],
            "Count" => 2,
        }.into());
        let child = document.add_object(dictionary! {
            "Title" => Object::string_literal(" "),
            "A" => dictionary! { "S" => "GoTo", "D" => Object::Name(b"named".to_vec()) },
        });
        let sibling = document.add_object(dictionary! { "Title" => Object::string_literal(" ") });
        let parent = document.add_object(dictionary! {
            "Title" => Object::string_literal(" Parent "),
            "Dest" => vec![Object::Reference(second_page), Object::Name(b"Fit".to_vec())],
            "First" => child, "Next" => sibling,
        });
        let outlines = document.add_object(dictionary! { "First" => parent, "Last" => sibling });
        let catalog = document.add_object(dictionary! {
            "Type" => "Catalog", "Pages" => pages, "Outlines" => outlines,
            "Dests" => dictionary! {
                "named" => vec![Object::Reference(first_page), Object::Name(b"Fit".to_vec())],
            },
        });
        document.trailer.set("Root", catalog);
        (document, parent)
    }

    #[test]
    fn embedded_outline_preserves_hierarchy_named_destinations_and_empty_labels() -> Result<()> {
        let (document, _) = fixture();
        let items = lopdf_outline(&document)?;
        assert_eq!(items.len(), 2);
        assert_eq!((items[0].title.as_str(), items[0].page_index), ("Parent", 1));
        assert_eq!(items[0].children[0].title, "章节 1");
        assert_eq!((items[0].children[0].page_index, items[0].children[0].level), (0, 1));
        assert_eq!(items[0].children[0].id, "toc-0.0");
        assert_eq!((items[1].title.as_str(), items[1].page_index), ("章节 2", 0));
        Ok(())
    }

    #[test]
    fn outline_collapses_multiline_titles_and_numbers_blank_bookmarks() -> Result<()> {
        let (mut document, parent) = fixture();
        document.get_object_mut(parent)?.as_dict_mut()?.set(
            "Title", Object::string_literal("  Part\r\n  II\t  Methods  "),
        );
        let items = lopdf_outline(&document)?;
        assert_eq!(items[0].title, "Part II Methods");
        assert_eq!(items[1].title, "章节 2");
        Ok(())
    }

    #[test]
    fn cyclic_outline_returns_an_error_without_unbounded_traversal() -> Result<()> {
        let (mut document, parent) = fixture();
        document.objects.get_mut(&parent).and_then(|value| value.as_dict_mut().ok())
            .context("missing fixture parent")?.set("Next", parent);
        assert!(lopdf_outline(&document).is_err());
        Ok(())
    }
}
