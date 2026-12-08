use super::*;

#[derive(clap::Args)]
pub(super) struct Args {
    /// Search terms, optionally preceded by the native 'query' subcommand.
    terms: Vec<String>,
    #[arg(long)]
    names: bool,
    #[arg(long, default_value="all", value_parser=["all","doc","ocr","excerpt","node","card"])]
    scope: String,
    #[arg(long)]
    doc: Option<String>,
    #[arg(long)]
    studyset: Option<String>,
    #[arg(long, default_value_t = 30)]
    limit: usize,
}

pub(super) fn run(db: &AexusDatabase, output: &Output, args: Args) -> Result<()> {
    let Args {
        terms,
        names,
        scope,
        doc,
        studyset,
        limit,
    } = args;
    let query = if terms.len() > 1 && terms.first().is_some_and(|t| t == "query") {
        terms[1..].join(" ")
    } else {
        terms.join(" ")
    };
    anyhow::ensure!(
        !names || scope == "all" || scope == "doc",
        "--names searches filenames; select --scope doc or all"
    );
    let doc = doc.map(|id| document(db, &id, false)).transpose()?;
    let study = studyset.map(|id| study_set(db, &id, false)).transpose()?;
    let documents = db.list_documents(false)?;
    let in_scope = |id: &str| {
        doc.as_ref().map_or(true, |d| d.id == id)
            && study
                .as_ref()
                .map_or(true, |s| s.document_ids.iter().any(|d| d == id))
    };
    if names {
        let needle = query.trim().to_lowercase();
        let docs: Vec<_> = documents
            .iter()
            .filter(|d| in_scope(&d.id))
            .filter(|d| {
                let filename = d
                    .original_file_path
                    .as_deref()
                    .unwrap_or(&d.file_path)
                    .rsplit(['/', '\\'])
                    .next()
                    .unwrap_or_default();
                d.title.to_lowercase().contains(&needle)
                    || filename.to_lowercase().contains(&needle)
            })
            .take(limit)
            .collect();
        return output.emit(&docs, || {
            docs.iter()
                .map(|d| format!("{}  {}", d.id, d.title))
                .collect::<Vec<_>>()
                .join("\n")
        });
    }
    nonempty(&query, "search query")?;
    let live_docs: HashSet<_> = documents.iter().map(|d| d.id.as_str()).collect();
    let live_studies: HashSet<_> = db
        .list_study_sets(false)?
        .into_iter()
        .map(|s| s.id)
        .collect();
    if doc.is_none() && study.is_none() && scope == "all" {
        let hits = db.search_full_text(&query, limit)?;
        return output.emit(&hits, || {
            hits.iter()
                .map(|h| format!("[{:?}] {} — {}", h.kind, h.title, h.snippet))
                .collect::<Vec<_>>()
                .join("\n")
        });
    }
    let count: usize = db.with_conn(|conn| {
        Ok(conn.query_row("SELECT count(*) FROM aexus_fts", [], |row| {
            row.get::<_, i64>(0)
        })? as usize)
    })?;
    let hits: Vec<_> = db
        .search_full_text(&query, count.max(1))?
        .into_iter()
        .filter(|h| match scope.as_str() {
            "doc" => h.kind == SearchHitKind::DocumentPage,
            "ocr" => h.kind == SearchHitKind::OcrText,
            "excerpt" => h.kind == SearchHitKind::Excerpt,
            "node" => h.kind == SearchHitKind::MindMapNode,
            "card" => h.kind == SearchHitKind::Flashcard,
            _ => true,
        })
        .filter(|h| {
            h.document_id
                .as_ref()
                .map_or(true, |id| live_docs.contains(id.as_str()))
                && h.study_set_id
                    .as_ref()
                    .map_or(true, |id| live_studies.contains(id))
                && doc
                    .as_ref()
                    .map_or(true, |d| h.document_id.as_ref() == Some(&d.id))
                && study.as_ref().map_or(true, |s| {
                    h.study_set_id.as_ref().map_or_else(
                        || {
                            h.document_id
                                .as_ref()
                                .is_some_and(|id| s.document_ids.contains(id))
                        },
                        |owner| owner == &s.id,
                    )
                })
        })
        .take(limit)
        .collect();
    output.emit(&hits, || {
        hits.iter()
            .map(|h| format!("[{:?}] {} — {}", h.kind, h.title, h.snippet))
            .collect::<Vec<_>>()
            .join("\n")
    })?;
    Ok(())
}
