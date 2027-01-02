use super::*;

#[derive(Subcommand)]
pub(super) enum FoldAction {
    Export(super::fold_export::Args),
    List {
        document: String,
    },
    Add {
        document: String,
        #[command(flatten)]
        range: FoldRange,
    },
    Update {
        document: String,
        id: String,
        #[command(flatten)]
        range: FoldRange,
    },
    Remove {
        document: String,
        id: String,
    },
}

#[derive(clap::Args)]
pub(super) struct FoldRange {
    /// One-based page number or inclusive first-last range.
    #[arg(long)]
    pages: String,
    #[arg(long, default_value_t = 0.0)]
    from: f64,
    #[arg(long, default_value_t = 1.0)]
    to: f64,
    #[arg(long)]
    title: Option<String>,
}

fn available_pdf(db: &AexusDatabase, token: &str) -> Result<AexusDocument> {
    let doc = document(db, token, false)?;
    anyhow::ensure!(
        doc.format == DocumentFormat::Pdf && !doc.is_trashed,
        "select an available PDF document"
    );
    Ok(doc)
}

pub(super) fn fold(db: &AexusDatabase, output: &Output, action: FoldAction) -> Result<()> {
    let (token, requested, range) = match action {
        FoldAction::Export(args) => return super::fold_export::run(db, output, args),
        FoldAction::List { document } => {
            let doc = available_pdf(db, &document)?;
            let folds: Vec<_> = doc
                .pdf_reading_folds
                .as_deref()
                .unwrap_or_default()
                .iter()
                .filter(|fold| {
                    fold.bands
                        .iter()
                        .all(|b| ai_guard::allows_page(Some(&doc.id), b.page_index))
                })
                .cloned()
                .collect();
            return output.emit_rows(&folds, |fold| format!("{}  {}", fold.id, fold.title));
        }
        FoldAction::Add { document, range } => (document, None, Some(range)),
        FoldAction::Update { document, id, range } => (document, Some(id), Some(range)),
        FoldAction::Remove { document, id } => (document, Some(id), None),
    };

    // The first CLI lookup binds identity only; editable fields come from the guard snapshot.
    let (document_id, fold_id) = {
        let initial = available_pdf(db, &token)?;
        let fold_id = if let Some(selector) = requested.as_deref() {
            let folds = initial.pdf_reading_folds.as_deref().unwrap_or_default();
            let index = select(
                selector,
                folds.iter().map(|fold| (fold.id.as_str(), fold.title.as_str())),
                "fold",
            )?;
            folds.get(index).ok_or_else(|| anyhow!("fold missing"))?.id.clone()
        } else {
            new_id()
        };
        (initial.id, fold_id)
    };

    let same_id = |left: &str, right: &str| {
        match (uuid::Uuid::parse_str(left), uuid::Uuid::parse_str(right)) {
            (Ok(left), Ok(right)) => left == right,
            _ => left == right,
        }
    };
    let (name, result, updated) = (|| -> Result<_> {
        let snapshot = aexus_core::document_folds::capture_fold_snapshot(db, &document_id, &fold_id)?;
        let doc = &snapshot.document;
        anyhow::ensure!(
            doc.id == document_id
                && snapshot.expected.document_id() == document_id
                && same_id(snapshot.expected.fold_id(), &fold_id),
            "document changed; retry"
        );
        anyhow::ensure!(
            doc.format == DocumentFormat::Pdf && !doc.is_trashed,
            "select an available PDF document"
        );
        let folds = doc.pdf_reading_folds.as_deref().unwrap_or_default();
        let old = if let Some(selector) = requested.as_deref() {
            let index = select(
                selector,
                folds.iter().map(|fold| (fold.id.as_str(), fold.title.as_str())),
                "fold",
            ).map_err(|_| anyhow!("document changed; retry"))?;
            let selected = folds.get(index).ok_or_else(|| anyhow!("document changed; retry"))?;
            anyhow::ensure!(same_id(&selected.id, &fold_id), "document changed; retry");
            Some(selected)
        } else {
            anyhow::ensure!(
                !folds.iter().any(|fold| same_id(&fold.id, snapshot.expected.fold_id())),
                "document changed; retry"
            );
            None
        };

        if let Some(prev) = old {
            for band in &prev.bands {
                ai_guard::check_page(&doc.id, band.page_index)?;
            }
        }
        if let Some(range) = range {
            let (first, last) = range.pages.split_once('-').unwrap_or((&range.pages, &range.pages));
            let first: i32 = first.parse()?;
            let last: i32 = last.parse()?;
            anyhow::ensure!(
                first > 0 && first <= last && last <= doc.page_count,
                "invalid inclusive page range"
            );
            for page in first..=last {
                ai_guard::check_page(&doc.id, page - 1)?;
            }
            anyhow::ensure!(
                (0.0..=1.0).contains(&range.from) && (0.0..=1.0).contains(&range.to),
                "fold fractions must be within 0..1"
            );
            let end = if first == last { range.to } else { 1.0 };
            anyhow::ensure!(
                end - range.from >= 0.005 && range.to >= 0.005,
                "each boundary must cover at least 0.5% of its page"
            );
            let bands = (first..=last).map(|page| PdfReadingFoldBand {
                page_index: page - 1,
                from: if page == first { range.from } else { 0.0 },
                to: if page == last { range.to } else { 1.0 },
            }).collect();
            let title = range.title
                .or_else(|| old.map(|fold| fold.title.clone()))
                .unwrap_or_else(|| {
                    if first == last { format!("P.{first}") }
                    else { format!("P.{first}–{last}") }
                });
            nonempty(&title, "fold title")?;
            let fold = PdfReadingFold {
                id: old.map(|fold| fold.id.clone()).unwrap_or_else(|| fold_id.clone()),
                title,
                bands,
                chapter_id: old.and_then(|fold| fold.chapter_id.clone()),
                collapsed: old.map(|fold| fold.collapsed).unwrap_or(true),
            };
            let updated = aexus_core::document_folds::upsert_fold(db, &snapshot.expected, fold.clone())?;
            Ok((if old.is_some() { "updated" } else { "added" }, fold, updated))
        } else {
            let removed = old.ok_or_else(|| anyhow!("fold missing"))?.clone();
            let updated = aexus_core::document_folds::remove_fold(db, &snapshot.expected)?;
            Ok(("removed", removed, updated))
        }
    })().map_err(|error| {
        if error.downcast_ref::<aexus_core::document_folds::FoldConflict>().is_some() {
            anyhow!("document changed; retry")
        } else {
            error
        }
    })?;
    let fold_count = updated.pdf_reading_folds.as_ref().map_or(0, Vec::len);
    output.emit(
        &json!({"id":result.id,"documentID":updated.id,"action":name,"fold":result,"foldCount":fold_count}),
        || format!("{name} {}", result.title),
    )
}

pub(super) enum TocEdit {
    Add {
        title: String,
        page: i32,
        parent: Option<String>,
    },
    Rename {
        item: String,
        title: String,
    },
    Delete(String),
    Indent(String),
    Outdent(String),
    Reset,
}

// Store paths as sibling indices. A title is accepted only after resolving it
// across the complete tree, including collapsed descendants.
fn toc_path(items: &[TocItem], token: &str) -> Result<Vec<usize>> {
    fn visit<'a>(
        items: &'a [TocItem],
        prefix: &mut Vec<usize>,
        rows: &mut Vec<(Vec<usize>, &'a TocItem)>,
    ) {
        for (i, item) in items.iter().enumerate() {
            prefix.push(i);
            rows.push((prefix.clone(), item));
            visit(&item.children, prefix, rows);
            prefix.pop();
        }
    }
    let mut rows = Vec::new();
    visit(items, &mut Vec::new(), &mut rows);
    let i = select(
        token,
        rows.iter().map(|(_, t)| (t.id.as_str(), t.title.as_str())),
        "TOC item",
    )?;
    Ok(rows[i].0.clone())
}

fn children_at<'a>(mut list: &'a mut Vec<TocItem>, path: &[usize]) -> &'a mut Vec<TocItem> {
    for &i in path {
        list = &mut list[i].children;
    }
    list
}

fn edit_toc(db: &AexusDatabase, token: &str, edit: TocEdit) -> Result<Vec<TocItem>> {
    let doc = available_pdf(db, token)?;
    if matches!(&edit, TocEdit::Reset) {
        if ai_guard::is_page_restricted() {
            let snap = aexus_core::toc::capture_toc_snapshot(db, &doc.id)?;
            ai_guard::check_toc_tree(&doc.id, snap.items())?;
        }
        let result = aexus_core::toc::reset_toc(db, &doc.id, doc.updated_at)?;
        return Ok(ai_guard::filter_toc_items(&doc.id, result.items));
    }
    let snapshot = aexus_core::toc::capture_toc_snapshot(db, &doc.id)?;
    let doc = snapshot.document();
    anyhow::ensure!(
        doc.format == DocumentFormat::Pdf && !doc.is_trashed,
        "select an available PDF document"
    );
    let mut items = snapshot.items().to_vec();
    match edit {
        TocEdit::Add {
            title,
            page,
            parent,
        } => {
            nonempty(&title, "TOC title")?;
            check_page(doc, page)?;
            ai_guard::check_page(&doc.id, page)?;
            let parent = parent
                .map(|p| toc_path(&items, &p))
                .transpose()?
                .unwrap_or_default();
            children_at(&mut items, &parent).push(TocItem {
                id: new_id(),
                title,
                page_index: page,
                level: 0,
                anchor: None,
                children: Vec::new(),
            });
        }
        TocEdit::Rename { item, title } => {
            nonempty(&title, "TOC title")?;
            let mut path = toc_path(&items, &item)?;
            let index = path.pop().ok_or_else(|| anyhow!("missing item"))?;
            let target = &mut children_at(&mut items, &path)[index];
            ai_guard::check_page(&doc.id, target.page_index)?;
            target.title = title;
        }
        TocEdit::Delete(item) => {
            let mut path = toc_path(&items, &item)?;
            let index = path.pop().ok_or_else(|| anyhow!("missing item"))?;
            let siblings = children_at(&mut items, &path);
            ai_guard::check_toc_tree(&doc.id, std::slice::from_ref(&siblings[index]))?;
            siblings.remove(index);
        }
        TocEdit::Indent(item) => {
            let mut path = toc_path(&items, &item)?;
            let index = path.pop().ok_or_else(|| anyhow!("missing item"))?;
            anyhow::ensure!(index > 0, "first sibling cannot be indented");
            let siblings = children_at(&mut items, &path);
            ai_guard::check_toc_tree(&doc.id, std::slice::from_ref(&siblings[index]))?;
            ai_guard::check_page(&doc.id, siblings[index - 1].page_index)?;
            let item = siblings.remove(index);
            siblings[index - 1].children.push(item);
        }
        TocEdit::Outdent(item) => {
            let mut path = toc_path(&items, &item)?;
            anyhow::ensure!(path.len() >= 2, "top-level item cannot be outdented");
            let index = path.pop().ok_or_else(|| anyhow!("missing item"))?;
            {
                let siblings = children_at(&mut items, &path);
                ai_guard::check_toc_tree(&doc.id, std::slice::from_ref(&siblings[index]))?;
            }
            let item = children_at(&mut items, &path).remove(index);
            let parent = path.pop().ok_or_else(|| anyhow!("missing parent"))?;
            children_at(&mut items, &path).insert(parent + 1, item);
        }
        TocEdit::Reset => unreachable!(),
    }
    let doc_id = doc.id.clone();
    let result = aexus_core::toc::replace_toc_items(db, snapshot, items)?;
    Ok(ai_guard::filter_toc_items(&doc_id, result.items))
}

pub(super) fn toc(db: &AexusDatabase, output: &Output, token: &str, edit: TocEdit) -> Result<()> {
    let reset = matches!(&edit, TocEdit::Reset);
    let items = edit_toc(db, token, edit).map_err(|error| {
        if error.downcast_ref::<aexus_core::toc::TocConflict>().is_some() {
            anyhow!("document changed; retry")
        } else {
            error
        }
    })?;
    output.emit(&items, || {
        if reset {
            format!("Restored source outline ({} entries)", items.len())
        } else {
            format!("Saved {} top-level entries", items.len())
        }
    })
}

#[derive(serde::Deserialize)]
#[serde(rename_all = "camelCase")]
struct TocReplaceEntry {
    #[serde(default)]
    id: Option<String>,
    title: String,
    #[serde(default)]
    page_index: Option<i32>,
    #[serde(default)]
    page: Option<i32>,
    #[serde(default)]
    page_number: Option<i32>,
    #[serde(default)]
    anchor: Option<String>,
    #[serde(default)]
    children: Vec<TocReplaceEntry>,
}

fn convert_toc_entries(
    doc: &AexusDocument,
    entries: Vec<TocReplaceEntry>,
    one_based: bool,
    depth: usize,
) -> Result<Vec<TocItem>> {
    anyhow::ensure!(depth <= 64, "TOC nesting exceeds maximum depth (64)");
    let mut out = Vec::with_capacity(entries.len());
    for entry in entries {
        let title = nonempty(&entry.title, "TOC title")?.to_owned();
        let raw_page = if one_based {
            let p = entry
                .page_number
                .or(entry.page)
                .or(entry.page_index)
                .ok_or_else(|| anyhow!("TOC entry '{title}' is missing page/pageIndex"))?;
            anyhow::ensure!(p >= 1, "one-based TOC page must be >= 1 for '{title}'");
            p - 1
        } else if let Some(p) = entry.page_index.or(entry.page) {
            p
        } else if let Some(p) = entry.page_number {
            anyhow::ensure!(p >= 1, "TOC pageNumber must be >= 1 for '{title}'");
            p - 1
        } else {
            anyhow::bail!("TOC entry '{title}' is missing pageIndex/page");
        };
        check_page(doc, raw_page)?;
        ai_guard::check_page(&doc.id, raw_page)?;
        let id = entry
            .id
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(str::to_owned)
            .unwrap_or_else(new_id);
        let children = convert_toc_entries(doc, entry.children, one_based, depth + 1)?;
        out.push(TocItem {
            id,
            title,
            page_index: raw_page,
            level: depth as i32,
            anchor: entry.anchor,
            children,
        });
    }
    Ok(out)
}

pub(super) fn toc_replace(
    db: &AexusDatabase,
    output: &Output,
    token: &str,
    items_json: Option<String>,
    stdin_flag: bool,
    one_based: bool,
) -> Result<()> {
    let raw = if let Some(json_str) = items_json {
        json_str
    } else {
        use std::io::{IsTerminal, Read};
        anyhow::ensure!(
            stdin_flag || !io::stdin().is_terminal(),
            "supply --items <json> or pipe TOC JSON on stdin"
        );
        let mut buf = String::new();
        io::stdin().read_to_string(&mut buf)?;
        buf
    };
    let parsed_value: serde_json::Value =
        serde_json::from_str(raw.trim()).context("invalid TOC JSON payload")?;
    let entries_val = if parsed_value.is_array() {
        parsed_value
    } else if let Some(arr) = parsed_value.get("items") {
        arr.clone()
    } else {
        anyhow::bail!("TOC payload must be a JSON array or an object with an 'items' array");
    };
    let entries: Vec<TocReplaceEntry> =
        serde_json::from_value(entries_val).context("invalid TOC item structure")?;

    let doc = available_pdf(db, token)?;
    let snapshot = aexus_core::toc::capture_toc_snapshot(db, &doc.id)?;
    let live_doc = snapshot.document();
    anyhow::ensure!(
        live_doc.format == DocumentFormat::Pdf && !live_doc.is_trashed,
        "select an available PDF document"
    );
    if ai_guard::is_page_restricted() {
        ai_guard::check_toc_tree(&live_doc.id, snapshot.items())?;
    }
    let toc_items = convert_toc_entries(live_doc, entries, one_based, 0)?;
    let result = aexus_core::toc::replace_toc_items(db, snapshot, toc_items).map_err(|error| {
        if error.downcast_ref::<aexus_core::toc::TocConflict>().is_some() {
            anyhow!("document changed; retry")
        } else {
            error
        }
    })?;
    let visible_items = ai_guard::filter_toc_items(&result.document.id, result.items);
    let count = count_toc_items(&visible_items);
    output.emit(
        &json!({
            "documentID": result.document.id,
            "count": count,
            "items": visible_items,
        }),
        || format!("Replaced TOC with {count} entries"),
    )
}

fn count_toc_items(items: &[TocItem]) -> usize {
    items
        .iter()
        .map(|item| 1 + count_toc_items(&item.children))
        .sum()
}

fn new_id() -> String {
    uuid::Uuid::new_v4().to_string().to_uppercase()
}

#[cfg(test)]
#[path = "toc_edit_tests.rs"]
mod toc_edit_tests;

include!("reorg_selection.rs");
