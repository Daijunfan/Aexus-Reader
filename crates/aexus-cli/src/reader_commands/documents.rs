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
        doc.format == DocumentFormat::Pdf,
        "select an available PDF document"
    );
    Ok(doc)
}

pub(super) fn fold(db: &AexusDatabase, output: &Output, action: FoldAction) -> Result<()> {
    if let FoldAction::Export(args) = action {
        return super::fold_export::run(db, output, args);
    }
    let token = match &action {
        FoldAction::List { document }
        | FoldAction::Add { document, .. }
        | FoldAction::Update { document, .. }
        | FoldAction::Remove { document, .. } => document,
        FoldAction::Export(_) => unreachable!(),
    };
    let doc = available_pdf(db, token)?;
    let mut folds = doc.pdf_reading_folds.clone().unwrap_or_default();
    let existing = match &action {
        FoldAction::Update { id, .. } | FoldAction::Remove { id, .. } => Some(select(
            id,
            folds.iter().map(|f| (f.id.as_str(), f.title.as_str())),
            "fold",
        )?),
        _ => None,
    };
    let (name, result) = match action {
        FoldAction::Export(_) => unreachable!(),
        FoldAction::List { .. } => {
            return output.emit(&folds, || {
                folds
                    .iter()
                    .map(|f| format!("{}  {}", f.id, f.title))
                    .collect::<Vec<_>>()
                    .join("\n")
            })
        }
        FoldAction::Remove { .. } => (
            "removed",
            folds.remove(existing.ok_or_else(|| anyhow!("fold missing"))?),
        ),
        FoldAction::Add { range, .. } | FoldAction::Update { range, .. } => {
            let (first, last) = range
                .pages
                .split_once('-')
                .unwrap_or((&range.pages, &range.pages));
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
            let bands = (first..=last)
                .map(|page| PdfReadingFoldBand {
                    page_index: page - 1,
                    from: if page == first { range.from } else { 0.0 },
                    to: if page == last { range.to } else { 1.0 },
                })
                .collect();
            let old = existing.map(|idx| &folds[idx]);
            let title = range
                .title
                .or_else(|| old.map(|f| f.title.clone()))
                .unwrap_or_else(|| {
                    if first == last {
                        format!("P.{first}")
                    } else {
                        format!("P.{first}–{last}")
                    }
                });
            nonempty(&title, "fold title")?;
            let fold = PdfReadingFold {
                id: old.map(|f| f.id.clone()).unwrap_or_else(new_id),
                title,
                bands,
                chapter_id: old.and_then(|f| f.chapter_id.clone()),
                collapsed: old.map(|f| f.collapsed).unwrap_or(true),
            };
            if let Some(index) = existing {
                folds[index] = fold.clone();
            } else {
                folds.push(fold.clone());
            }
            (
                if existing.is_some() {
                    "updated"
                } else {
                    "added"
                },
                fold,
            )
        }
    };
    patch_document(db, &doc, json!({"pdfReadingFolds":folds}))?;
    output.emit(&json!({"id":result.id,"documentID":doc.id,"action":name,"fold":result,"foldCount":folds.len()}),||format!("{name} {}",result.title))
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

fn set_levels(items: &mut [TocItem], level: i32) {
    for item in items {
        item.level = level;
        set_levels(&mut item.children, level + 1);
    }
}

pub(super) fn toc(db: &AexusDatabase, output: &Output, token: &str, edit: TocEdit) -> Result<()> {
    let doc = available_pdf(db, token)?;
    if matches!(&edit, TocEdit::Reset) {
        let source = aexus_core::pdf_engine::inspect_pdf(std::path::Path::new(&doc.file_path))?.2;
        patch_document(db, &doc, json!({"customToc":null}))?;
        return output.emit(&source, || {
            format!("Restored source outline ({} entries)", source.len())
        });
    }
    let mut items = match &doc.custom_toc {
        Some(items) => items.clone(),
        None => aexus_core::pdf_engine::inspect_pdf(std::path::Path::new(&doc.file_path))?.2,
    };
    match edit {
        TocEdit::Add {
            title,
            page,
            parent,
        } => {
            nonempty(&title, "TOC title")?;
            check_page(&doc, page)?;
            let parent = parent
                .map(|p| toc_path(&items, &p))
                .transpose()?
                .unwrap_or_default();
            children_at(&mut items, &parent).push(TocItem {
                id: new_id(),
                title,
                page_index: page,
                level: 0,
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
    set_levels(&mut items, 0);
    patch_document(db, &doc, json!({"customToc":items}))?;
    output.emit(&items, || {
        format!("Saved {} top-level entries", items.len())
    })
}

fn new_id() -> String {
    uuid::Uuid::new_v4().to_string().to_uppercase()
}

include!("reorg_selection.rs");
