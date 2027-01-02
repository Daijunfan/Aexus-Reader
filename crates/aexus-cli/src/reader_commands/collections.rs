use super::*;

#[derive(clap::Args)]
pub(super) struct DocumentList {
    #[arg(long, alias = "all", conflicts_with = "trash")]
    trashed: bool,
    #[arg(long)]
    trash: bool,
    #[arg(long)]
    folder: Option<String>,
    #[arg(long)]
    tag: Option<String>,
    #[arg(long, aliases=["type","ext"])]
    doc_format: Option<String>,
    #[arg(long)]
    pinned: bool,
    #[arg(long)]
    search: Option<String>,
    #[arg(long, default_value="updated", value_parser=["updated","title","name","created","recent","progress","size","pages"])]
    sort: String,
    #[arg(long)]
    asc: bool,
    #[arg(long)]
    limit: Option<usize>,
}

pub(super) fn documents(db: &AexusDatabase, args: &DocumentList) -> Result<Vec<AexusDocument>> {
    let folder = args
        .folder
        .as_deref()
        .map(|token| destination(db, token))
        .transpose()?;
    let term = args.search.as_deref().unwrap_or("").to_lowercase();
    let tag = args.tag.as_deref().map(|t| t.trim_start_matches('#'));
    let redact_paths = ai_guard::should_redact_paths();
    let mut docs = db.list_documents(args.trash || args.trashed)?;
    docs.retain(|d| {
        (!args.trash || d.is_trashed)
            && (!args.pinned || d.is_pinned)
            && folder.as_ref().is_none_or(|f| &d.folder_id == f)
            && tag.is_none_or(|t| d.tags.iter().any(|tag| tag == t))
            && args.doc_format.as_deref().is_none_or(|fmt| {
                let source = d.original_file_path.as_deref().unwrap_or(&d.file_path);
                d.format.as_str().eq_ignore_ascii_case(fmt)
                    || std::path::Path::new(source)
                        .extension()
                        .and_then(|s| s.to_str())
                        .is_some_and(|e| e.eq_ignore_ascii_case(fmt))
            })
            && (term.is_empty()
                || d.title.to_lowercase().contains(&term)
                || (!redact_paths
                    && (d.file_path.to_lowercase().contains(&term)
                        || d.original_file_path
                            .as_ref()
                            .is_some_and(|p| p.to_lowercase().contains(&term))))
                || d.tags.iter().any(|t| t.to_lowercase().contains(&term)))
    });
    docs.sort_by(|a, b| {
        let order = match args.sort.as_str() {
            "title" | "name" => a.title.to_lowercase().cmp(&b.title.to_lowercase()),
            "created" => a.created_at.total_cmp(&b.created_at),
            "recent" => a
                .last_opened_at
                .unwrap_or(a.updated_at)
                .total_cmp(&b.last_opened_at.unwrap_or(b.updated_at)),
            "progress" => a.reading_progress.total_cmp(&b.reading_progress),
            "size" => a.file_size.cmp(&b.file_size),
            "pages" => a.page_count.cmp(&b.page_count),
            _ => a.updated_at.total_cmp(&b.updated_at),
        };
        (if args.asc { order } else { order.reverse() }).then_with(|| a.id.cmp(&b.id))
    });
    if let Some(n) = args.limit {
        docs.truncate(n);
    }
    Ok(docs)
}

pub(super) fn trash(db: &AexusDatabase, out: &Output) -> Result<()> {
    let mut docs: Vec<_> = db
        .list_documents(true)?
        .into_iter()
        .filter(|d| d.is_trashed)
        .collect();
    for d in &mut docs {
        ai_guard::sanitize_document(d);
    }
    let studies: Vec<_> = db
        .list_study_sets(true)?
        .into_iter()
        .filter(|s| s.is_trashed)
        .collect();
    let count = docs.len() + studies.len();
    out.emit(
        &json!({"trashedDocuments":docs,"trashedStudySets":studies,"totalTrashedCount":count}),
        || format!("{count} items in trash"),
    )
}

pub(super) fn resolve_trash_selection(
    db: &AexusDatabase,
    doc_tokens: &[String],
    study_tokens: &[String],
) -> Result<aexus_core::db::TrashSelection> {
    let mut document_ids = std::collections::BTreeSet::new();
    for token in doc_tokens {
        let doc = document(db, token, true)?;
        anyhow::ensure!(doc.is_trashed, "document '{}' is not in trash", doc.id);
        document_ids.insert(doc.id);
    }
    let mut study_set_ids = std::collections::BTreeSet::new();
    for token in study_tokens {
        let study = study_set(db, token, true)?;
        anyhow::ensure!(study.is_trashed, "study set '{}' is not in trash", study.id);
        study_set_ids.insert(study.id);
    }
    Ok(aexus_core::db::TrashSelection {
        document_ids,
        study_set_ids,
    })
}

pub(super) fn restore(
    db: &AexusDatabase,
    out: &Output,
    doc_tokens: &[String],
    study_tokens: &[String],
) -> Result<()> {
    if !doc_tokens.is_empty() || !study_tokens.is_empty() {
        let selection = resolve_trash_selection(db, doc_tokens, study_tokens)?;
        let restored = db.restore_trash(&selection)?;
        let doc_ids: Vec<&String> = selection.document_ids.iter().collect();
        let study_ids: Vec<&String> = selection.study_set_ids.iter().collect();
        return out.emit(
            &json!({
                "restoredDocumentIDs": doc_ids,
                "restoredStudySetIDs": study_ids,
                "restoredDocumentCount": selection.document_ids.len(),
                "restoredStudySetCount": selection.study_set_ids.len(),
                "restoredCount": restored,
            }),
            || {
                format!(
                    "Restored {} documents and {} study sets",
                    selection.document_ids.len(),
                    selection.study_set_ids.len()
                )
            },
        );
    }
    let (docs, studies) = db.with_conn(|conn|{
        let transaction = conn.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        // JSON setters retain unknown properties from native and future projects.
        let time = now_millis();
        let restore = |sql:&str| transaction.execute(sql,[time]);
        let docs = restore("UPDATE documents SET is_trashed=0, updated_at=?1, payload_json=json_set(payload_json,'$.isTrashed',json('false'),'$.updatedAt',?1) WHERE is_trashed=1")?;
        let sets = restore("UPDATE study_sets SET is_trashed=0, updated_at=?1,payload_json=json_set(payload_json,'$.isTrashed',json('false'),'$.updatedAt',?1) WHERE is_trashed=1")?;
        transaction.commit()?;
        Ok((docs,sets))
    })?;
    out.emit(
        &json!({"restoredDocumentCount":docs,"restoredStudySetCount":studies}),
        || format!("Restored {docs} documents and {studies} study sets"),
    )
}

pub(super) fn folders(db: &AexusDatabase, out: &Output, tree: bool) -> Result<()> {
    let folders = db.list_folders()?;
    if !tree {
        return out.emit_rows(&folders, |f| format!("{}  {}", f.id, f.name));
    }
    let by_id: BTreeMap<_, _> = folders.iter().map(|f| (f.id.as_str(), f)).collect();
    let mut rows = Vec::new();
    for folder in &folders {
        let mut path = vec![folder.name.as_str()];
        let mut cursor = folder.parent_id.as_deref();
        let mut seen = HashSet::from([folder.id.as_str()]);
        while let Some(id) = cursor {
            anyhow::ensure!(seen.insert(id), "folder cycle in {}", folder.name);
            let parent = by_id
                .get(id)
                .ok_or_else(|| anyhow!("missing parent of {}", folder.name))?;
            path.push(&parent.name);
            cursor = parent.parent_id.as_deref();
        }
        path.reverse();
        rows.push(json!({"id":folder.id,"name":folder.name,"parentID":folder.parent_id,"depth":path.len()-1,"path":path}));
    }
    rows.sort_by(|a, b| {
        a["path"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(|n| n.as_str())
            .cmp(
                b["path"]
                    .as_array()
                    .into_iter()
                    .flatten()
                    .filter_map(|n| n.as_str()),
            )
    });
    out.emit_rows(&rows, |r| {
        format!(
            "{}{}",
            "  ".repeat(r["depth"].as_u64().unwrap_or(0) as usize),
            r["name"].as_str().unwrap_or("")
        )
    })
}
