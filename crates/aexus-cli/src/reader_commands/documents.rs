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
            return output.emit_rows(
                doc.pdf_reading_folds.as_deref().unwrap_or_default(),
                |fold| format!("{}  {}", fold.id, fold.title),
            );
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

        if let Some(range) = range {
            let (first, last) = range.pages.split_once('-').unwrap_or((&range.pages, &range.pages));
            let first: i32 = first.parse()?;
            let last: i32 = last.parse()?;
            anyhow::ensure!(
                first > 0 && first <= last && last <= doc.page_count,
                "invalid inclusive page range"
            );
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
        let result = aexus_core::toc::reset_toc(db, &doc.id, doc.updated_at)?;
        return Ok(result.items);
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
            children_at(&mut items, &path)[index].title = title;
        }
        TocEdit::Delete(item) => {
            let mut path = toc_path(&items, &item)?;
            let index = path.pop().ok_or_else(|| anyhow!("missing item"))?;
            children_at(&mut items, &path).remove(index);
        }
        TocEdit::Indent(item) => {
            let mut path = toc_path(&items, &item)?;
            let index = path.pop().ok_or_else(|| anyhow!("missing item"))?;
            anyhow::ensure!(index > 0, "first sibling cannot be indented");
            let siblings = children_at(&mut items, &path);
            let item = siblings.remove(index);
            siblings[index - 1].children.push(item);
        }
        TocEdit::Outdent(item) => {
            let mut path = toc_path(&items, &item)?;
            anyhow::ensure!(path.len() >= 2, "top-level item cannot be outdented");
            let index = path.pop().ok_or_else(|| anyhow!("missing item"))?;
            let item = children_at(&mut items, &path).remove(index);
            let parent = path.pop().ok_or_else(|| anyhow!("missing parent"))?;
            children_at(&mut items, &path).insert(parent + 1, item);
        }
        TocEdit::Reset => unreachable!(),
    }
    let result = aexus_core::toc::replace_toc_items(db, snapshot, items)?;
    Ok(result.items)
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

fn new_id() -> String {
    uuid::Uuid::new_v4().to_string().to_uppercase()
}

#[cfg(test)]
#[path = "toc_edit_tests.rs"]
mod toc_edit_tests;

include!("reorg_selection.rs");
