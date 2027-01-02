use crate::models::{SearchHit, SearchHitKind};
use crate::search;
use anyhow::{Context, Result};
use rusqlite::{params, params_from_iter, types::Value, Connection};
use std::borrow::Cow;
use std::collections::HashSet;

pub(crate) const FTS_CJK_LATIN_MIGRATION_KEY: &str = "fts.cjk_latin_boundaries.v1";
const FTS_MIGRATION_BATCH_SIZE: i64 = 512;

fn normalize_fts_cell(value: Value) -> (Value, bool) {
    match value {
        Value::Text(text) => match search::space_cjk_latin_boundaries(&text) {
            Cow::Owned(spaced) => (Value::Text(spaced), true),
            Cow::Borrowed(_) => (Value::Text(text), false),
        },
        other => (other, false),
    }
}

pub(crate) fn normalize_cjk_latin_boundaries(conn: &Connection, after_rowid: i64) -> Result<()> {
    let mut select = conn.prepare(
        "SELECT rowid, title, body, tags FROM aexus_fts
         WHERE rowid > ?1 ORDER BY rowid LIMIT ?2",
    )?;
    let mut update = conn.prepare(
        "UPDATE aexus_fts SET title = ?1, body = ?2, tags = ?3 WHERE rowid = ?4",
    )?;
    let mut cursor = after_rowid;
    loop {
        let mut count = 0_i64;
        let mut updates: Vec<(i64, Value, Value, Value)> = Vec::new();
        {
            let mut rows = select.query(params![cursor, FTS_MIGRATION_BATCH_SIZE])?;
            while let Some(row) = rows.next()? {
                count += 1;
                let rowid: i64 = row.get(0)?;
                cursor = rowid;
                let (title, title_changed) = normalize_fts_cell(row.get(1)?);
                let (body, body_changed) = normalize_fts_cell(row.get(2)?);
                let (tags, tags_changed) = normalize_fts_cell(row.get(3)?);
                if title_changed || body_changed || tags_changed {
                    updates.push((rowid, title, body, tags));
                }
            }
        }
        for (rowid, title, body, tags) in updates {
            update.execute(params![title, body, tags, rowid])?;
        }
        if count < FTS_MIGRATION_BATCH_SIZE {
            break;
        }
    }
    Ok(())
}

pub(crate) fn migrate_cjk_latin_boundaries(conn: &Connection) -> Result<()> {
    if super::read_setting(conn, FTS_CJK_LATIN_MIGRATION_KEY)?.is_some() {
        return Ok(());
    }
    normalize_cjk_latin_boundaries(conn, 0)?;
    conn.execute(
        "INSERT OR REPLACE INTO app_kv(key, value) VALUES(?1, '1')",
        [FTS_CJK_LATIN_MIGRATION_KEY],
    )?;
    Ok(())
}

fn bind(values: &mut Vec<Value>, value: impl Into<Value>) -> String {
    values.push(value.into());
    format!("?{}", values.len())
}

fn content_match(expression: &str) -> String {
    format!("{{title body tags}} : ({expression})")
}

fn substring(term: &str, values: &mut Vec<Value>) -> String {
    let lower = term.to_lowercase();
    let p = bind(values, lower.clone());
    let base = format!(
        "(instr(lower(coalesce(aexus_fts.title,'')),{p})>0 OR instr(lower(coalesce(aexus_fts.body,'')),{p})>0 OR instr(lower(coalesce(aexus_fts.tags,'')),{p})>0)"
    );
    let spaced = search::space_cjk_latin_boundaries(term);
    let spaced_lower = spaced.to_lowercase();
    if spaced_lower == lower {
        base
    } else {
        let ps = bind(values, spaced_lower);
        format!(
            "({base} OR instr(lower(coalesce(aexus_fts.title,'')),{ps})>0 OR instr(lower(coalesce(aexus_fts.body,'')),{ps})>0 OR instr(lower(coalesce(aexus_fts.tags,'')),{ps})>0)"
        )
    }
}

fn fts_subquery(expression: &str, values: &mut Vec<Value>) -> String {
    let p = bind(values, content_match(expression));
    format!("aexus_fts.rowid IN (SELECT rowid FROM aexus_fts WHERE aexus_fts MATCH {p})")
}

fn fallback_predicate(
    expr: &search::Expr,
    values: &mut Vec<Value>,
    needs_rust_verify: &mut bool,
) -> String {
    match expr {
        search::Expr::Atom(a) => {
            if a.needs_substring() {
                if a.has_non_ascii_cased() {
                    // SQLite lower() only folds ASCII; defer non-ASCII case folding to Rust.
                    *needs_rust_verify = true;
                    "1".into()
                } else {
                    substring(&a.text, values)
                }
            } else if let Some(fts) = a.fts() {
                // In CJK-mixed text (e.g. "高效PDF全文批注"), unicode61 glues adjacent ASCII
                // words onto surrounding CJK runs, so FTS MATCH alone misses them. Broaden
                // candidate selection with substring and enforce exact word boundaries in Rust.
                *needs_rust_verify = true;
                if a.has_non_ascii_cased() {
                    "1".into()
                } else {
                    let fts_pred = fts_subquery(&fts, values);
                    let sub_pred = substring(&a.text, values);
                    format!("({fts_pred} OR {sub_pred})")
                }
            } else {
                substring(&a.text, values)
            }
        }
        search::Expr::And(xs) => {
            let parts: Vec<String> = xs
                .iter()
                .map(|x| fallback_predicate(x, values, needs_rust_verify))
                .collect();
            format!("({})", parts.join(" AND "))
        }
        search::Expr::Or(xs) => {
            let parts: Vec<String> = xs
                .iter()
                .map(|x| fallback_predicate(x, values, needs_rust_verify))
                .collect();
            format!("({})", parts.join(" OR "))
        }
        search::Expr::Not(a, b) => {
            let left = fallback_predicate(a, values, needs_rust_verify);
            let right = fallback_predicate(b, values, needs_rust_verify);
            if *needs_rust_verify {
                // If an inner non-ASCII cased atom deferred to "1", avoid negating "1" in SQL
                // and let Rust's exact `expr.matches_text` evaluate the full tree.
                left
            } else {
                format!("({left} AND NOT ({right}))")
            }
        }
        search::Expr::Near(a, b, n) => {
            if !a.needs_substring() && !b.needs_substring() {
                if let (Some(fa), Some(fb)) = (a.fts(), b.fts()) {
                    return fts_subquery(&format!("NEAR({fa} {fb}, {n})"), values);
                }
            }
            *needs_rust_verify = true;
            let pa = fallback_predicate(&search::Expr::Atom(a.clone()), values, needs_rust_verify);
            let pb = fallback_predicate(&search::Expr::Atom(b.clone()), values, needs_rust_verify);
            format!("({pa} AND {pb})")
        }
        search::Expr::File(_) => "1".into(),
    }
}

fn file_predicate(files: &[String], values: &mut Vec<Value>) -> String {
    let mut out = String::new();
    for file in files {
        let p = bind(values, file.replace('\\', "/").to_lowercase());
        out.push_str(&format!(" AND (instr(lower(replace(d.title,char(92),'/')),{p})>0 OR instr(lower(replace(d.file_path,char(92),'/')),{p})>0 OR instr(lower(replace(CASE WHEN json_valid(d.payload_json) THEN coalesce(json_extract(d.payload_json,'$.originalFilePath'),'') ELSE '' END,char(92),'/')),{p})>0)"));
    }
    out
}

fn snippet(value: &str, highlight: Option<&regex::Regex>) -> String {
    let Some(hit) = highlight.and_then(|rx| rx.find(value)) else {
        return value
            .chars()
            .take(160)
            .collect::<String>()
            .replace(['\n', '\r'], " ");
    };
    let prefix = &value[..hit.start()];
    let begin = prefix.char_indices().rev().nth(39).map_or(0, |(i, _)| i);
    let suffix = &value[hit.end()..];
    let end = suffix
        .char_indices()
        .nth(100)
        .map_or(value.len(), |(i, _)| i + hit.end());
    format!(
        "{}{}【{}】{}{}",
        if begin > 0 { "…" } else { "" },
        &value[begin..hit.start()],
        hit.as_str(),
        &value[hit.end()..end],
        if end < value.len() { "…" } else { "" }
    )
    .replace(['\n', '\r'], " ")
}

fn kind(raw: &str) -> Option<SearchHitKind> {
    Some(match raw {
        "documentPage" => SearchHitKind::DocumentPage,
        "ocrText" => SearchHitKind::OcrText,
        "excerpt" => SearchHitKind::Excerpt,
        "mindMapNode" => SearchHitKind::MindMapNode,
        "comment" => SearchHitKind::Comment,
        "flashcard" => SearchHitKind::Flashcard,
        _ => return None,
    })
}

/// Candidate restrictions are applied before ranking and pagination.
#[derive(Clone, Copy, Default)]
pub(super) struct IndexedScope<'a> {
    pub study_set_id: Option<&'a str>,
    pub document_id: Option<&'a str>,
    pub mounted_document_ids: &'a [String],
}

const INDEXED_BATCH_SIZE: i64 = 128;

#[derive(Clone, Copy)]
enum OwnerValidation {
    Columns,
    Payload,
}

#[derive(Clone, Copy)]
struct ScanPolicy {
    validation: OwnerValidation,
    first_batch_size: i64,
}

impl OwnerValidation {
    fn predicate(self, alias: &str) -> String {
        match self {
            Self::Columns => String::new(),
            Self::Payload => format!(
                " AND CASE WHEN json_valid({alias}.payload_json) THEN
                 json_type({alias}.payload_json,'$.id')='text'
                 AND json_extract({alias}.payload_json,'$.id')={alias}.id
                 AND coalesce(json_type({alias}.payload_json,'$.isTrashed'),'false')='false'
                 ELSE 0 END"
            ),
        }
    }
}

fn kind_name(kind: SearchHitKind) -> &'static str {
    match kind {
        SearchHitKind::DocumentPage => "documentPage",
        SearchHitKind::OcrText => "ocrText",
        SearchHitKind::Excerpt => "excerpt",
        SearchHitKind::MindMapNode => "mindMapNode",
        SearchHitKind::Comment => "comment",
        SearchHitKind::Flashcard => "flashcard",
    }
}

fn restrict_scope(
    predicates: &mut Vec<String>,
    values: &mut Vec<Value>,
    scope: IndexedScope<'_>,
    kinds: &[SearchHitKind],
    validation: OwnerValidation,
) -> Result<()> {
    if let Some(study) = scope.study_set_id {
        let study = bind(values, study.to_owned());
        let owner = validation.predicate("scoped_study");
        predicates.push(format!(
            "EXISTS(SELECT 1 FROM study_sets scoped_study
             WHERE scoped_study.id={study} AND scoped_study.is_trashed=0{owner})"
        ));
        if scope.mounted_document_ids.is_empty() {
            predicates.push(format!("aexus_fts.study_set_id={study}"));
        } else {
            let mounted = bind(values, serde_json::to_string(scope.mounted_document_ids)?);
            predicates.push(format!(
                "(aexus_fts.study_set_id={study} OR (coalesce(aexus_fts.study_set_id,'')=''
                 AND aexus_fts.document_id IN (SELECT value FROM json_each({mounted}))))"
            ));
        }
    }
    if let Some(document) = scope.document_id {
        let document = bind(values, document.to_owned());
        predicates.push(format!("d.id={document}"));
    }
    if !kinds.is_empty() {
        let kinds = kinds.iter().map(|kind| bind(values, kind_name(*kind).to_owned()))
            .collect::<Vec<_>>().join(",");
        predicates.push(format!("aexus_fts.entity_kind IN ({kinds})"));
    }
    Ok(())
}

fn indexed_hit(
    row: &rusqlite::Row<'_>,
    ranked: bool,
    plan: &search::SearchPlan,
    highlight: &mut Option<regex::Regex>,
) -> Result<Option<SearchHit>> {
    let kind_name: String = row.get(0)?;
    let Some(kind) = kind(&kind_name) else { return Ok(None) };
    let entity_id: String = row.get(1)?;
    let title: String = row.get(5)?;
    let value: String = row.get(6)?;
    let text = if ranked && !value.is_empty() {
        value
    } else {
        if highlight.is_none() && !plan.parsed.raw_terms.is_empty() {
            let pattern = plan.parsed.raw_terms.iter().map(|term| regex::escape(term))
                .collect::<Vec<_>>().join("|");
            *highlight = Some(regex::RegexBuilder::new(&pattern).case_insensitive(true).build()?);
        }
        snippet(if value.is_empty() { &title } else { &value }, highlight.as_ref())
    };
    Ok(Some(SearchHit {
        id: format!("{kind_name}:{entity_id}"),
        kind,
        entity_id,
        study_set_id: row.get(2)?,
        document_id: row.get(3)?,
        page_index: row.get(4)?,
        title,
        snippet: text,
        tags: row.get::<_, String>(7)?.split_whitespace().map(str::to_owned).collect(),
        score: row.get(8)?,
    }))
}

fn visit_indexed_pass(
    conn: &Connection,
    plan: &search::SearchPlan,
    scope: IndexedScope<'_>,
    kinds: &[SearchHitKind],
    ranked: bool,
    policy: ScanPolicy,
    visit: &mut impl FnMut(SearchHit) -> Result<bool>,
) -> Result<bool> {
    let mut values = Vec::new();
    let mut predicates = Vec::new();
    let mut needs_rust_verify = false;
    if ranked {
        if plan.parsed.fts_expression.is_empty()
            || plan
                .expression
                .as_ref()
                .is_some_and(|expr| !expr.safe_for_fts_pass())
        {
            return Ok(true);
        }
        predicates.push(format!(
            "aexus_fts MATCH {}",
            bind(&mut values, content_match(&plan.parsed.fts_expression))
        ));
    } else if let Some(expr) = &plan.expression {
        if !expr.needs_fallback() {
            return Ok(true);
        }
        predicates.push(fallback_predicate(expr, &mut values, &mut needs_rust_verify));
    }
    restrict_scope(&mut predicates, &mut values, scope, kinds, policy.validation)?;
    let clause = if predicates.is_empty() { "1".into() } else { predicates.join(" AND ") };
    let files = file_predicate(&plan.parsed.file_filters, &mut values);
    let (body, score, order) = if ranked {
        (
            "coalesce(snippet(aexus_fts,6,'【','】','…',24),'')",
            "-bm25(aexus_fts)",
            "bm25(aexus_fts) ASC,",
        )
    } else {
        ("coalesce(aexus_fts.body,'')", "0.5", "")
    };
    let batch = format!("?{}", values.len() + 1);
    let offset = format!("?{}", values.len() + 2);
    let document_owner = policy.validation.predicate("d");
    let study_owner = policy.validation.predicate("s");
    // A document-local entity needs a live document. A graph or card only needs its
    // live study; its optional source document may have been removed independently.
    let sql = format!("SELECT entity_kind, entity_id, s.id, d.id,
          CASE WHEN d.id IS NULL OR aexus_fts.page_index < 0 THEN NULL ELSE aexus_fts.page_index END,
          coalesce(aexus_fts.title,''), {body}, coalesce(aexus_fts.tags,''), {score}
        FROM aexus_fts
        LEFT JOIN documents d ON d.id = nullif(aexus_fts.document_id,'') AND d.is_trashed=0{document_owner}
        LEFT JOIN study_sets s ON s.id = nullif(aexus_fts.study_set_id,'') AND s.is_trashed=0{study_owner}
        WHERE ({clause}) AND aexus_fts.entity_id IS NOT NULL AND aexus_fts.entity_kind IS NOT NULL AND (
            (s.id IS NOT NULL OR (coalesce(aexus_fts.study_set_id,'')='' AND entity_kind IN ('excerpt','ocrText','documentPage')))
            AND (d.id IS NOT NULL OR entity_kind IN ('mindMapNode','comment','flashcard'))
        ) {files}
        ORDER BY {order} entity_kind,entity_id,aexus_fts.rowid LIMIT {batch} OFFSET {offset}");
    let mut statement = conn.prepare(&sql)?;
    let mut highlight = None;
    let mut scanned = 0_i64;
    let mut batch_size = policy.first_batch_size;
    loop {
        let pagination = [Value::Integer(batch_size), Value::Integer(scanned)];
        let mut rows = statement.query(params_from_iter(values.iter().chain(pagination.iter())))?;
        let mut read = 0_i64;
        while let Some(row) = rows.next()? {
            read += 1;
            if needs_rust_verify {
                if let Some(expr) = &plan.expression {
                    let row_title: String = row.get(5)?;
                    let row_body: String = row.get(6)?;
                    let row_tags: String = row.get(7)?;
                    let combined = format!("{row_title}\n{row_body}\n{row_tags}");
                    if !expr.matches_text(&combined) {
                        continue;
                    }
                }
            }
            let Some(hit) = indexed_hit(row, ranked, plan, &mut highlight)? else { continue };
            if !visit(hit)? {
                return Ok(false);
            }
        }
        if read < batch_size {
            return Ok(true);
        }
        scanned = scanned.checked_add(read).context("search candidate offset out of range")?;
        // Rejected or duplicate rows must not turn a small requested limit into
        // repeated one-row OFFSET scans while filling the same unique-hit budget.
        batch_size = INDEXED_BATCH_SIZE;
    }
}

/// Stream ranked hits, then only the plan's permitted literal fallback. Returning
/// false stops immediately; callers can reject stale graph candidates and continue.
pub(super) fn visit_indexed_hits(
    conn: &Connection,
    plan: &search::SearchPlan,
    scope: IndexedScope<'_>,
    kinds: &[SearchHitKind],
    visit: impl FnMut(SearchHit) -> Result<bool>,
) -> Result<()> {
    let policy = ScanPolicy {
        validation: OwnerValidation::Payload,
        first_batch_size: INDEXED_BATCH_SIZE,
    };
    visit_indexed_hits_with_policy(conn, plan, scope, kinds, policy, visit)
}

fn visit_indexed_hits_with_policy(
    conn: &Connection,
    plan: &search::SearchPlan,
    scope: IndexedScope<'_>,
    kinds: &[SearchHitKind],
    policy: ScanPolicy,
    mut visit: impl FnMut(SearchHit) -> Result<bool>,
) -> Result<()> {
    for ranked in [true, false] {
        if !visit_indexed_pass(conn, plan, scope, kinds, ranked, policy, &mut visit)? {
            break;
        }
    }
    Ok(())
}

pub(super) fn indexed_hits(
    conn: &Connection,
    plan: &search::SearchPlan,
    scope: IndexedScope<'_>,
    kinds: &[SearchHitKind],
    limit: usize,
) -> Result<Vec<SearchHit>> {
    collect_indexed_hits(conn, plan, scope, kinds, limit, OwnerValidation::Payload)
}

fn collect_indexed_hits(
    conn: &Connection,
    plan: &search::SearchPlan,
    scope: IndexedScope<'_>,
    kinds: &[SearchHitKind],
    limit: usize,
    validation: OwnerValidation,
) -> Result<Vec<SearchHit>> {
    let mut hits = Vec::new();
    if limit == 0 {
        return Ok(hits);
    }
    let mut seen = HashSet::new();
    let policy = ScanPolicy {
        validation,
        first_batch_size: i64::try_from(limit.min(INDEXED_BATCH_SIZE as usize))?,
    };
    visit_indexed_hits_with_policy(conn, plan, scope, kinds, policy, |hit| {
        if seen.insert(hit.id.clone()) {
            hits.push(hit);
        }
        Ok(hits.len() < limit)
    })?;
    Ok(hits)
}

pub(super) fn search(conn: &Connection, raw_query: &str, limit: usize) -> Result<Vec<SearchHit>> {
    if limit == 0 || raw_query.trim().is_empty() {
        return Ok(vec![]);
    }
    let plan = search::plan(raw_query)?;
    let mut hits = collect_indexed_hits(
        conn, &plan, IndexedScope::default(), &[], limit, OwnerValidation::Columns,
    )?;
    if hits.len() == limit {
        return Ok(hits);
    }
    // Also return a routable hit for an image, an audio file or an unindexed PDF
    // when its real title, tags, or file: scope matches. Keep FTS results first.
    let mut values = Vec::new();
    let files = file_predicate(&plan.parsed.file_filters, &mut values);
    let sql=format!("SELECT d.id,d.title,d.format,CASE WHEN json_valid(d.payload_json) THEN coalesce(json_extract(d.payload_json,'$.currentPage'),0) ELSE 0 END,
        CASE WHEN json_valid(d.payload_json) THEN json_extract(d.payload_json,'$.tags') END,
        CASE WHEN json_valid(d.payload_json) THEN coalesce(json_extract(d.payload_json,'$.pageCount'),1) ELSE 1 END
        FROM documents d WHERE d.is_trashed=0 {files} ORDER BY d.updated_at DESC,d.id");
    let mut stmt = conn.prepare(&sql)?;
    let mut rows = stmt.query(params_from_iter(values.iter()))?;
    while hits.len() < limit {
        let Some(row) = rows.next()? else {
            break;
        };
        let did: String = row.get(0)?;
        let title: String = row.get(1)?;
        let format: String = row.get(2)?;
        let tags: Vec<String> = row
            .get::<_, Option<String>>(4)?
            .and_then(|s| serde_json::from_str(&s).ok())
            .unwrap_or_default();
        let mut meta = title.clone();
        meta.push(' ');
        meta.push_str(&tags.join(" "));
        if plan
            .expression
            .as_ref()
            .is_some_and(|e| !e.matches_text(&meta))
        {
            continue;
        }
        if hits.iter().any(|h| {
            h.document_id.as_deref() == Some(&did) && matches!(h.kind, SearchHitKind::DocumentPage)
        }) {
            continue;
        }
        let count = row.get::<_, i32>(5)?.max(1);
        let page = row.get::<_, i32>(3)?.clamp(0, count - 1);
        hits.push(SearchHit {
            id: format!("doc:{did}"),
            kind: SearchHitKind::DocumentPage,
            entity_id: did.clone(),
            document_id: Some(did),
            study_set_id: None,
            page_index: Some(page),
            title,
            snippet: format!("{} · {} 页", format.to_uppercase(), count),
            tags,
            score: 0.0,
        });
    }
    if hits.len() < limit && plan.parsed.file_filters.is_empty() {
        let mut stmt = conn.prepare(
            "SELECT s.id, s.title,
                CASE WHEN json_valid(s.payload_json) THEN json_extract(s.payload_json,'$.tags') END,
                CASE WHEN json_valid(s.payload_json) THEN coalesce(json_array_length(s.payload_json,'$.documentIDs'),0) ELSE 0 END
             FROM study_sets s WHERE s.is_trashed=0 ORDER BY s.updated_at DESC, s.id",
        )?;
        let mut rows = stmt.query([])?;
        while hits.len() < limit {
            let Some(row) = rows.next()? else {
                break;
            };
            let sid: String = row.get(0)?;
            let title: String = row.get(1)?;
            let tags: Vec<String> = row
                .get::<_, Option<String>>(2)?
                .and_then(|s| serde_json::from_str(&s).ok())
                .unwrap_or_default();
            let mut meta = title.clone();
            meta.push(' ');
            meta.push_str(&tags.join(" "));
            if plan
                .expression
                .as_ref()
                .is_some_and(|e| !e.matches_text(&meta))
            {
                continue;
            }
            if hits.iter().any(|h| {
                h.study_set_id.as_deref() == Some(&sid)
                    && matches!(h.kind, SearchHitKind::MindMapNode)
            }) {
                continue;
            }
            let doc_count: i64 = row.get(3)?;
            hits.push(SearchHit {
                id: format!("study:{sid}"),
                kind: SearchHitKind::MindMapNode,
                entity_id: sid.clone(),
                document_id: None,
                study_set_id: Some(sid),
                page_index: None,
                title,
                snippet: format!("学习集 · {doc_count} 份文档"),
                tags,
                score: 0.0,
            });
        }
    }
    Ok(hits)
}

#[cfg(test)]
mod tests;
