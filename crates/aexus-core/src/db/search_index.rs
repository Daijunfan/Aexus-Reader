use crate::models::{SearchHit, SearchHitKind};
use crate::search::{self, Atom, Expr};
use anyhow::Result;
use rusqlite::{functions::FunctionFlags, params_from_iter, types::Value, Connection};
use std::collections::HashSet;

fn bind(values: &mut Vec<Value>, value: impl Into<Value>) -> String {
    values.push(value.into());
    format!("?{}", values.len())
}

fn content_match(expression: &str) -> String {
    format!("{{title body tags}} : ({expression})")
}

fn substring(atom: &Atom, values: &mut Vec<Value>) -> String {
    let p = bind(values, atom.text.to_lowercase());
    format!("(instr(lower(coalesce(aexus_fts.title,'')),{p})>0 OR instr(lower(coalesce(aexus_fts.body,'')),{p})>0 OR instr(lower(coalesce(aexus_fts.tags,'')),{p})>0)")
}

fn match_atom(expression: String, values: &mut Vec<Value>) -> String {
    let p = bind(values, content_match(&expression));
    format!("aexus_fts.rowid IN (SELECT rowid FROM aexus_fts WHERE aexus_fts MATCH {p})")
}

fn predicate(expr: &Expr, values: &mut Vec<Value>, needs_near: &mut bool) -> String {
    match expr {
        Expr::Atom(a) => {
            if a.literal {
                return substring(a, values);
            }
            let fts = match_atom(a.fts().expect("nonliteral atom"), values);
            if a.needs_substring() {
                format!("({fts} OR {})", substring(a, values))
            } else {
                fts
            }
        }
        Expr::Near(a, b, n) if a.needs_substring() || b.needs_substring() => {
            *needs_near = true;
            let a_text = bind(values, a.text.clone());
            let a_exact = bind(values, i64::from(a.exact));
            let b_text = bind(values, b.text.clone());
            let b_exact = bind(values, i64::from(b.exact));
            let distance = bind(values, i64::from(*n));
            let parts=["title","body","tags"].map(|col|format!("aexus_search_near(coalesce(aexus_fts.{col},''),{a_text},{a_exact},{b_text},{b_exact},{distance})"));
            format!("({})", parts.join(" OR "))
        }
        Expr::Near(_, _, _) => match_atom(expr.fts().expect("NEAR operands are atoms"), values),
        Expr::Not(a, b) => format!(
            "({} AND NOT ({}))",
            predicate(a, values, needs_near),
            predicate(b, values, needs_near)
        ),
        Expr::And(xs) | Expr::Or(xs) => {
            let glue = if matches!(expr, Expr::And(_)) {
                " AND "
            } else {
                " OR "
            };
            let parts: Vec<_> = xs
                .iter()
                .map(|n| predicate(n, values, needs_near))
                .collect();
            format!("({})", parts.join(glue))
        }
        Expr::File(_) => unreachable!("file scope extracted by parser"),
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

pub(super) fn search(conn: &Connection, raw_query: &str, limit: usize) -> Result<Vec<SearchHit>> {
    if limit == 0 || raw_query.trim().is_empty() {
        return Ok(vec![]);
    }
    let plan = search::plan(raw_query)?;
    let mut values = Vec::new();
    let mut needs_near = false;
    let ranked = plan
        .expression
        .as_ref()
        .is_some_and(|e| !e.needs_substring());
    let clause = match &plan.expression {
        Some(_) if ranked => format!(
            "aexus_fts MATCH {}",
            bind(&mut values, content_match(&plan.parsed.fts_expression))
        ),
        Some(e) => predicate(e, &mut values, &mut needs_near),
        None => "1".to_string(),
    };
    if needs_near {
        conn.create_scalar_function(
            "aexus_search_near",
            6,
            FunctionFlags::SQLITE_UTF8 | FunctionFlags::SQLITE_DETERMINISTIC,
            |ctx| {
                let source: String = ctx.get(0)?;
                let a = Atom {
                    text: ctx.get(1)?,
                    exact: ctx.get::<bool>(2)?,
                    literal: false,
                };
                let b = Atom {
                    text: ctx.get(3)?,
                    exact: ctx.get::<bool>(4)?,
                    literal: false,
                };
                Ok(search::near_text(&source, &a, &b, ctx.get::<u32>(5)?))
            },
        )?;
    }
    let files = file_predicate(&plan.parsed.file_filters, &mut values);
    let (body, score, order) = if ranked {
        (
            "coalesce(snippet(aexus_fts,6,'【','】','…',24),'')",
            "-bm25(aexus_fts)",
            "bm25(aexus_fts) ASC,",
        )
    } else {
        ("coalesce(aexus_fts.body,'')", "0.0", "")
    };
    // A document-local entity needs a live document. A graph or card only needs its
    // live study; its optional source document may have been removed independently.
    let sql=format!("SELECT entity_kind, entity_id, s.id, d.id,
          CASE WHEN d.id IS NULL OR aexus_fts.page_index < 0 THEN NULL ELSE aexus_fts.page_index END,
          coalesce(aexus_fts.title,''), {body}, coalesce(aexus_fts.tags,''), {score}
        FROM aexus_fts
        LEFT JOIN documents d ON d.id = nullif(aexus_fts.document_id,'') AND d.is_trashed=0
        LEFT JOIN study_sets s ON s.id = nullif(aexus_fts.study_set_id,'') AND s.is_trashed=0
        WHERE ({clause}) AND aexus_fts.entity_id IS NOT NULL AND aexus_fts.entity_kind IS NOT NULL AND (
            (s.id IS NOT NULL OR (coalesce(aexus_fts.study_set_id,'')='' AND entity_kind IN ('excerpt','ocrText','documentPage')))
            AND (d.id IS NOT NULL OR entity_kind IN ('mindMapNode','comment','flashcard'))
        ) {files}
        ORDER BY {order} entity_kind,entity_id,aexus_fts.rowid");
    let rx = if plan.parsed.raw_terms.is_empty() {
        None
    } else {
        Some(
            regex::RegexBuilder::new(
                &plan
                    .parsed
                    .raw_terms
                    .iter()
                    .map(|s| regex::escape(s))
                    .collect::<Vec<_>>()
                    .join("|"),
            )
            .case_insensitive(true)
            .build()?,
        )
    };
    let mut stmt = conn.prepare(&sql)?;
    let mut rows = stmt.query(params_from_iter(values.iter()))?;
    let mut hits = Vec::new();
    let mut seen = HashSet::new();
    while hits.len() < limit {
        let Some(row) = rows.next()? else {
            break;
        };
        let kind_name: String = row.get(0)?;
        let Some(kind) = kind(&kind_name) else {
            continue;
        };
        let eid: String = row.get(1)?;
        let id = format!("{kind_name}:{eid}");
        if !seen.insert(id.clone()) {
            continue;
        }
        let title: String = row.get(5)?;
        let value: String = row.get(6)?;
        let text = if ranked && !value.is_empty() {
            value
        } else {
            snippet(if value.is_empty() { &title } else { &value }, rx.as_ref())
        };
        hits.push(SearchHit {
            id,
            kind,
            entity_id: eid,
            study_set_id: row.get(2)?,
            document_id: row.get(3)?,
            page_index: row.get(4)?,
            title,
            snippet: text,
            tags: row
                .get::<_, String>(7)?
                .split_whitespace()
                .map(str::to_string)
                .collect(),
            score: row.get(8)?,
        });
    }
    drop(rows);
    drop(stmt);
    if hits.len() >= limit {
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
    Ok(hits)
}
