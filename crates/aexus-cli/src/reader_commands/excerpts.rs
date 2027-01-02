use super::*;
use aexus_core::excerpt::ExcerptPlacement;

#[cfg(target_os = "windows")]
#[path = "excerpts/windows_clip.rs"]
mod windows_clip;

pub(super) fn visible_owner(db: &AexusDatabase) -> Result<impl Fn(&Excerpt) -> bool> {
    let documents: HashSet<_> = db.list_documents(false)?.into_iter().map(|d| d.id).collect();
    let studies: HashSet<_> = db.list_study_sets(false)?.into_iter().map(|s| s.id).collect();
    Ok(move |e: &Excerpt| {
        documents.contains(&e.document_id)
            && (e.study_set_id.is_empty() || studies.contains(&e.study_set_id))
    })
}

fn capture_selection(
    db: &AexusDatabase, study_id: &str, mode: ExcerptInsertionMode,
    sheet: Option<usize>, offline: bool,
) -> Result<study_workspace::MindSelection> {
    use study_workspace::MindSelection;
    let live = if offline { None } else { study_workspace::mind_selection(db, study_id) };
    let sheet = sheet.or_else(|| live.as_ref().map(|s| s.sheet_index));
    let fallback = MindSelection { sheet_index: sheet.unwrap_or_default(), topic_id: None };
    if !matches!(mode, ExcerptInsertionMode::Sibling | ExcerptInsertionMode::Child) {
        return Ok(fallback);
    }

    // Resolve IDs against the current workbook, never by title or prefix. A stale
    // focus must not hide a surviving anchor or move capture off the active sheet.
    let candidates = [
        live.and_then(|s| s.topic_id),
        db.get_kv(&format!("focused_node_{study_id}"))?,
        db.get_excerpt_anchor(study_id)?,
    ];
    if candidates.iter().all(Option::is_none) {
        return Ok(fallback);
    }
    let (_, book) = db.load_or_create_workbook(study_id)?;
    let caps = if ai_guard::is_page_restricted() {
        Some(db.with_conn(|c| excerpt_merge::all_captures(c, study_id))?)
    } else {
        None
    };
    for id in candidates.iter().flatten().filter(|id| !id.trim().is_empty()) {
        if let Some((sheet_index, id)) = excerpt_merge::locate(&book, id, false)? {
            let allowed = !ai_guard::is_page_restricted()
                || book.sheets[sheet_index]
                    .find(&id)
                    .is_some_and(|t| ai_guard::topic_allowed(t, caps.as_ref()));
            if sheet.is_none_or(|index| index == sheet_index) && allowed {
                return Ok(MindSelection { sheet_index, topic_id: Some(id) });
            }
        }
    }
    Ok(fallback)
}

fn check_parent_topic_allowed(
    db: &AexusDatabase,
    study_id: &str,
    sheet_index: usize,
    parent_id: &str,
) -> Result<()> {
    if !ai_guard::is_page_restricted() {
        return Ok(());
    }
    let (_, book) = db.load_or_create_workbook(study_id)?;
    let topic = book
        .sheets
        .get(sheet_index)
        .and_then(|s| s.find(parent_id))
        .or_else(|| {
            excerpt_merge::locate(&book, parent_id, false)
                .ok()
                .flatten()
                .and_then(|(si, tid)| book.sheets.get(si).and_then(|s| s.find(&tid)))
        });
    if let Some(topic) = topic {
        let caps = db.with_conn(|c| excerpt_merge::all_captures(c, study_id))?;
        ai_guard::check_topic_allowed(topic, Some(&caps))?;
    }
    Ok(())
}

fn reconcile_cloze_spans_for_updated_text(
    old_text: &str,
    new_text: &str,
    spans: Vec<ClozeSpan>,
) -> Vec<ClozeSpan> {
    if spans.is_empty() || old_text == new_text {
        return spans;
    }
    if aexus_review::cloze::has_cloze_markup(new_text) {
        return Vec::new();
    }
    let mut ordered = spans;
    ordered.sort_by_key(|s| (s.location, s.length));
    let mut updated = Vec::with_capacity(ordered.len());
    let mut search_from = 0usize;
    for mut span in ordered {
        if span.answer_text.is_empty() || search_from >= new_text.len() {
            continue;
        }
        let Some(rel) = new_text[search_from..].find(span.answer_text.as_str()) else {
            continue;
        };
        let abs_start = search_from + rel;
        let abs_end = abs_start + span.answer_text.len();
        let Ok(location) = i32::try_from(new_text[..abs_start].encode_utf16().count()) else {
            continue;
        };
        let Ok(length) = i32::try_from(span.answer_text.encode_utf16().count()) else {
            continue;
        };
        span.location = location;
        span.length = length;
        search_from = abs_end;
        updated.push(span);
    }
    updated
}

/// Only an explicit --parent has legacy Child semantics.
pub(super) fn capture(
    db: &AexusDatabase, study: Option<&StudySet>, excerpt: Excerpt, add: Option<bool>,
    sheet: Option<usize>, parent: Option<&str>, offline: bool,
) -> Result<Excerpt> {
    if add == Some(true) || parent.is_some() {
        ai_guard::check_capability(
            aexus_core::ai_policy::AiCapability::Mindmap,
            "excerpt create --add-to-map/--parent",
        )?;
    }
    let Some(study) = study else {
        return db.capture_excerpt(excerpt, add, sheet.unwrap_or_default(), parent);
    };
    if let Some(parent_id) = parent {
        check_parent_topic_allowed(db, &study.id, sheet.unwrap_or_default(), parent_id)?;
    }
    let effective_add = if add.is_none()
        && parent.is_none()
        && !ai_guard::allows_capability(aexus_core::ai_policy::AiCapability::Mindmap)
    {
        Some(false)
    } else {
        add
    };
    let saved = if parent.is_none() && effective_add.unwrap_or(study.auto_add_to_mind_map) {
        let mode = ExcerptInsertionMode::from_preference(
            PreferenceCatalog::get(db, "excerpt.default-insertion-mode")?,
        );
        let selection = capture_selection(db, &study.id, mode, sheet, offline)?;
        db.capture_excerpt_with_mode(excerpt, effective_add, ExcerptPlacement {
            sheet_index: selection.sheet_index,
            target_id: selection.topic_id.as_deref(),
            mode: Some(mode),
        })
    } else {
        db.capture_excerpt(excerpt, effective_add, sheet.unwrap_or_default(), parent)
    }?;
    // The write is committed. Never report it as failed if the editor closed or changed study.
    let _ = study_workspace::optional_live(
        db, offline, "study.reload-workspace", json!({"studySetID":study.id}),
    );
    Ok(saved)
}

pub(super) fn run(
    db: &AexusDatabase,
    output: &Output,
    action: ExcerptAction,
    offline: bool,
) -> Result<()> {
    match action {
        ExcerptAction::CommentAdd(args) => {
            let rec = graph_actions::excerpt_comment(db, args)?;
            output.emit(&rec, || rec.to_string())?;
        }
        ExcerptAction::JumpSource(args) => source_jump::run(db, output, args, offline)?,
        ExcerptAction::Merge(args) => {
            let result = excerpt_merge::run(db, args)?;
            output.emit(&result, || format!("Merged excerpts into {}", result["id"]))?;
        }
        ExcerptAction::Pdf(action) => pdf_commands::excerpt(db, output, action, offline)?,
        ExcerptAction::Cloze(args) => excerpt_text::cloze(db, output, args)?,
        ExcerptAction::Get { id } => {
            let ex = excerpt(db, &id)?;
            ai_guard::check_page(&ex.document_id, ex.page_index)?;
            output.emit(&ex, || format!("{}  {}", ex.id, ex.text))?;
        }
        ExcerptAction::Color {
            id,
            color,
            explicit_color,
        } => {
            let color = explicit_color
                .or(color)
                .ok_or_else(|| anyhow!("color is required"))?;
            anyhow::ensure!((0..=15).contains(&color), "color must be 0..=15");
            let old = excerpt(db, &id)?;
            ai_guard::check_page(&old.document_id, old.page_index)?;
            let mut ex = old.clone();
            ex.color_index = color;
            ex.updated_at = now_millis();
            db.edit_excerpt_if_current(&old, &ex)?;
            output.emit(&ex, || format!("{}  {}", ex.id, color))?;
        }
        ExcerptAction::CreateClip {
            doc,
            studyset,
            start_ms,
            end_ms,
            text,
            color,
        } => {
            let doc = document(db, &doc, false)?;
            ai_guard::check_page(&doc.id, 0)?;
            anyhow::ensure!(
                doc.format == DocumentFormat::Media,
                "select a local media document"
            );
            let info = doc
                .media_info
                .as_ref()
                .ok_or_else(|| anyhow!("missing media metadata"))?;
            anyhow::ensure!(
                start_ms >= 0 && end_ms > start_ms && end_ms <= info.duration_ms,
                "clip outside the media duration"
            );
            anyhow::ensure!((0..=15).contains(&color), "color must be 0..=15");
            let study = studyset.map(|id| study_set(db, &id, false)).transpose()?;
            let body = text
                .filter(|s| !s.trim().is_empty())
                .unwrap_or_else(|| format!("{start_ms}–{end_ms} ms"));
            let mut ex = Excerpt::new(study.as_ref().map_or("", |s| &s.id), doc.id, 0, body, color);
            ex.kind = ExcerptKind::MediaClip;
            ex.media_range = Some(MediaTimeRange { start_ms, end_ms });
            let saved = capture(db, study.as_ref(), ex, None, None, None, offline)?;
            output.emit(&saved, || format!("{}  {}", saved.id, saved.text))?;
        }
        ExcerptAction::ExportClip { id, out } => {
            let ex = excerpt(db, &id)?;
            let doc = document(db, &ex.document_id, false)?;
            let range = ex
                .media_range
                .as_ref()
                .ok_or_else(|| anyhow!("excerpt has no media time range"))?;
            anyhow::ensure!(
                doc.format == DocumentFormat::Media
                    && ex.kind == ExcerptKind::MediaClip
                    && range.start_ms >= 0
                    && range.end_ms > range.start_ms,
                "invalid media excerpt"
            );
            let parent = out
                .parent()
                .filter(|p| !p.as_os_str().is_empty())
                .unwrap_or(std::path::Path::new("."));
            let ext = out
                .extension()
                .and_then(|e| e.to_str())
                .unwrap_or("")
                .to_ascii_lowercase();
            anyhow::ensure!(
                matches!(
                    ext.as_str(),
                    "m4a" | "mp3" | "wav" | "flac" | "mp4" | "mov" | "webm" | "mkv"
                ),
                "select a supported audio/video output extension"
            );
            anyhow::ensure!(!out.exists(), "output already exists");
            let stage = tempfile::Builder::new()
                .prefix("aexus-clip-")
                .suffix(&format!(".{ext}"))
                .tempfile_in(parent)?;
            let file = stage.into_temp_path();
            let start = format!("{:.3}", range.start_ms as f64 / 1000.0);
            let duration = format!("{:.3}", (range.end_ms - range.start_ms) as f64 / 1000.0);
            let mut command = std::process::Command::new("ffmpeg");
            #[cfg(target_os = "windows")]
            {
                use std::os::windows::process::CommandExt;
                command.creation_flags(windows_clip::CREATE_NO_WINDOW);
            }
            command
                .args(["-nostdin", "-v", "error", "-y", "-i"])
                .arg(&doc.file_path)
                .args(["-ss", &start, "-t", &duration]);
            if matches!(ext.as_str(), "m4a" | "mp3" | "wav" | "flac") {
                command.arg("-vn");
            }
            let encoder = "FFmpeg";
            let result = command.arg(&*file).output();
            #[cfg(target_os = "macos")]
            let (encoder, result) = {
                let native = doc.media_info.as_ref().and_then(|info| {
                    let preset = match (info.has_video, ext.as_str()) {
                        (false, "m4a") => "PresetAppleM4A",
                        (true, "mp4" | "mov") => "PresetHighestQuality",
                        _ => return None,
                    };
                    Some((preset, info.duration_ms))
                });
                match (result.as_ref().err().map(io::Error::kind), native) {
                    (Some(io::ErrorKind::NotFound), Some((preset, source_duration))) => {
                        anyhow::ensure!(range.end_ms <= source_duration, "clip outside the media duration");
                        let output = std::process::Command::new("/usr/bin/avconvert")
                            .arg("--source")
                            .arg(&doc.file_path)
                            .args(["--preset", preset, "--output"])
                            .arg(&*file)
                            .args(["--start", &start, "--duration", &duration, "--replace"])
                            .output();
                        ("avconvert", output)
                    }
                    _ => (encoder, result),
                }
            };
            #[cfg(target_os = "windows")]
            let (encoder, result) = match (result.as_ref().err(), doc.media_info.as_ref()) {
                (Some(error), Some(info))
                    if error.kind() == io::ErrorKind::NotFound
                        && matches!((info.has_video, ext.as_str()), (false, "m4a") | (true, "mp4" | "mov")) =>
                {
                    anyhow::ensure!(
                        range.end_ms <= info.duration_ms,
                        "clip outside the media duration"
                    );
                    windows_clip::export(
                        std::path::Path::new(&doc.file_path),
                        file.as_ref(),
                        &ext,
                        range.start_ms,
                        range.end_ms,
                    )?
                }
                _ => (encoder, result),
            };
            let result = result
                .map_err(|e| anyhow!("could not start the local {encoder} encoder: {e}"))?;
            anyhow::ensure!(
                result.status.success(),
                "{encoder}: {}",
                String::from_utf8_lossy(&result.stderr).trim()
            );
            anyhow::ensure!(
                std::fs::metadata(&file)?.len() > 0,
                "encoder returned an empty file"
            );
            file.persist_noclobber(&out)?;
            output.emit(
                &json!({"id":ex.id,"out":out,"startMs":range.start_ms,"endMs":range.end_ms}),
                || format!("Exported {}", out.display()),
            )?;
        }
        ExcerptAction::List {
            studyset,
            doc,
            all_scopes,
            page,
            color,
            tag,
            kind,
        } => {
            let studyset = studyset
                .map(|s| study_set(db, &s, false).map(|s| s.id))
                .transpose()?;
            let doc = doc
                .map(|d| document(db, &d, false).map(|d| d.id))
                .transpose()?;
            let owner = studyset
                .as_deref()
                .or_else(|| (doc.is_some() && !all_scopes).then_some(""));
            let visible = visible_owner(db)?;
            let kind = kind
                .map(|s| serde_json::from_value::<ExcerptKind>(json!(s)))
                .transpose()?;
            let mut list = db.list_excerpts(owner, doc.as_deref())?;
            list.retain(|ex| {
                visible(ex)
                    && ai_guard::allows_page(Some(&ex.document_id), ex.page_index)
                    && page.is_none_or(|value| ex.page_index == value)
                    && color.is_none_or(|value| ex.color_index == value)
                    && kind.is_none_or(|value| ex.kind == value)
                    && tag.as_ref().is_none_or(|value| {
                        ex.tags.iter().any(|t| t == value.trim_start_matches('#'))
                    })
            });
            output.emit_rows(&list, |e| {
                format!("{}  [P.{}] {}", e.id, e.page_index + 1, e.text)
            })?;
        }
        ExcerptAction::Create {
            studyset,
            doc,
            page,
            text,
            color,
            rect,
            cloze,
            add_to_map,
            auto_node,
            sheet,
            parent,
        } => {
            let add_to_map = add_to_map.or(auto_node.then_some(true));
            let study = studyset.map(|id| study_set(db, &id, false)).transpose()?;
            let doc = document(db, &doc, false)?;
            check_page(&doc, page)?;
            ai_guard::check_page(&doc.id, page)?;
            let text = if let Some(text) = text {
                text
            } else {
                use std::io::{IsTerminal, Read};
                anyhow::ensure!(
                    !io::stdin().is_terminal(),
                    "supply --text or pipe excerpt text on stdin"
                );
                let mut text = String::new();
                io::stdin().read_to_string(&mut text)?;
                text
            };
            nonempty(&text, "excerpt text")?;
            anyhow::ensure!((0..=15).contains(&color), "color must be 0..=15");
            if let Some(s) = &study {
                anyhow::ensure!(
                    s.document_ids.contains(&doc.id),
                    "document is outside the chosen study set"
                );
            } else {
                anyhow::ensure!(
                    add_to_map != Some(true) && parent.is_none() && sheet.unwrap_or_default() == 0,
                    "a map target requires a study set"
                );
            }
            let mut ex = Excerpt::new(
                study.as_ref().map_or("", |s| &s.id),
                doc.id,
                page,
                text,
                color,
            );
            ex.rects = rect
                .iter()
                .map(|raw| annotations::rect(raw))
                .collect::<Result<_>>()?;
            if let Some(answer) = cloze {
                nonempty(&answer, "cloze answer")?;
                let start = ex
                    .text
                    .find(&answer)
                    .ok_or_else(|| anyhow!("cloze answer is absent from excerpt"))?;
                let span = ClozeSpan {
                    id: uuid::Uuid::new_v4().to_string().to_uppercase(),
                    cloze_index: 1,
                    location: i32::try_from(ex.text[..start].encode_utf16().count())?,
                    length: i32::try_from(answer.encode_utf16().count())?,
                    answer_text: answer,
                    hint: None,
                };
                ex.cloze_spans.push(span);
            }
            let ex = capture(db, study.as_ref(), ex, add_to_map, sheet, parent.as_deref(), offline)?;
            output.emit(&ex, || format!("Created excerpt {}", ex.id))?;
        }
        ExcerptAction::Update {
            id,
            text,
            color,
            tag_add,
            tag_remove,
            tags,
        } => {
            anyhow::ensure!(
                text.is_some()
                    || color.is_some()
                    || tags.is_some()
                    || !tag_add.is_empty()
                    || !tag_remove.is_empty(),
                "supply at least one field to update (--text, --color, --tags, --tag-add, --tag-remove)"
            );
            let old = excerpt(db, &id)?;
            ai_guard::check_page(&old.document_id, old.page_index)?;
            let mut ex = old.clone();
            if let Some(new_text) = text {
                let next_text = nonempty(&new_text, "excerpt text")?.to_owned();
                ex.cloze_spans = reconcile_cloze_spans_for_updated_text(
                    &old.text,
                    &next_text,
                    ex.cloze_spans,
                );
                ex.text = next_text;
            }
            if let Some(c) = color {
                ex.color_index = c;
            }
            if let Some(explicit_tags) = tags {
                let mut seen = HashSet::new();
                ex.tags = explicit_tags
                    .into_iter()
                    .map(|s| s.trim().trim_start_matches('#').trim().to_owned())
                    .filter(|s| !s.is_empty() && seen.insert(s.clone()))
                    .collect();
            } else if !tag_add.is_empty() || !tag_remove.is_empty() {
                let drop: HashSet<String> = tag_remove
                    .into_iter()
                    .map(|s| s.trim().trim_start_matches('#').trim().to_owned())
                    .filter(|s| !s.is_empty())
                    .collect();
                ex.tags.retain(|t| !drop.contains(t));
                for raw in tag_add {
                    let clean = raw.trim().trim_start_matches('#').trim().to_owned();
                    if !clean.is_empty() && !ex.tags.contains(&clean) {
                        ex.tags.push(clean);
                    }
                }
            }
            ex.updated_at = now_millis();
            db.edit_excerpt_if_current(&old, &ex)?;
            output.emit(&ex, || format!("Updated excerpt {}", ex.id))?;
        }
        ExcerptAction::Attach {
            id,
            sheet,
            parent,
            mode,
        } => {
            ai_guard::check_capability(
                aexus_core::ai_policy::AiCapability::Mindmap,
                "excerpt attach",
            )?;
            let ex = excerpt(db, &id)?;
            ai_guard::check_page(&ex.document_id, ex.page_index)?;
            anyhow::ensure!(
                !ex.study_set_id.is_empty(),
                "excerpt does not belong to a study set"
            );
            let (sheet_index, target_id) = if let Some(raw_parent) = parent.as_deref() {
                let (_, book) = db.load_or_create_workbook(&ex.study_set_id)?;
                let (si, tid) = resolve_topic(&book, raw_parent)?;
                if ai_guard::is_page_restricted() {
                    let topic = book.sheets[si]
                        .find(&tid)
                        .ok_or_else(|| anyhow!("parent topic disappeared"))?;
                    let caps = db.with_conn(|c| excerpt_merge::all_captures(c, &ex.study_set_id))?;
                    ai_guard::check_topic_allowed(topic, Some(&caps))?;
                }
                (si, Some(tid))
            } else {
                (sheet, None)
            };
            let insertion_mode = mode
                .as_deref()
                .map(|m| match m.trim().to_ascii_lowercase().as_str() {
                    "child" => Ok(ExcerptInsertionMode::Child),
                    "sibling" => Ok(ExcerptInsertionMode::Sibling),
                    "root" => Ok(ExcerptInsertionMode::Root),
                    "floating" => Ok(ExcerptInsertionMode::Floating),
                    _ => Err(anyhow!("unknown insertion mode: {m} (expected child, sibling, root, floating)")),
                })
                .transpose()?;
            let attached = db.attach_existing_excerpt_with_mode(
                &ex.id,
                ex.updated_at,
                ExcerptPlacement {
                    sheet_index,
                    target_id: target_id.as_deref(),
                    mode: insertion_mode,
                },
            )?;
            let _ = study_workspace::optional_live(
                db,
                offline,
                "study.reload-workspace",
                json!({"studySetID": attached.study_set_id}),
            );
            output.emit(&attached, || format!("Attached excerpt {}", attached.id))?;
        }
        ExcerptAction::Delete { id } => {
            let ex = excerpt(db, &id)?;
            ai_guard::check_page(&ex.document_id, ex.page_index)?;
            let id = ex.id;
            db.delete_excerpt(&id)?;
            output.emit(&json!({ "ok": true, "id": id }), || {
                format!("Deleted excerpt {id}")
            })?;
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample_span(answer: &str, location: i32) -> ClozeSpan {
        ClozeSpan {
            id: "span-1".into(),
            cloze_index: 1,
            location,
            length: i32::try_from(answer.encode_utf16().count()).unwrap(),
            answer_text: answer.into(),
            hint: Some("hint".into()),
        }
    }

    #[test]
    fn reconcile_cloze_spans_recomputes_utf16_offsets_and_drops_stale_spans() {
        let old = "The quick brown fox";
        let shifted = "🔥 Note: The quick brown fox";
        let spans = vec![sample_span("brown", 10)];
        let updated = reconcile_cloze_spans_for_updated_text(old, shifted, spans.clone());
        assert_eq!(updated.len(), 1);
        // "🔥" is 2 UTF-16 code units + " Note: The quick " (17) = 19
        assert_eq!(updated[0].location, 19);
        assert_eq!(updated[0].length, 5);

        let cleared = reconcile_cloze_spans_for_updated_text(old, "Totally new sentence", spans.clone());
        assert!(cleared.is_empty());

        let inline_cleared =
            reconcile_cloze_spans_for_updated_text(old, "The quick {{c1::brown}} fox", spans);
        assert!(inline_cleared.is_empty());
    }
}
