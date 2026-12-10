use super::*;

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
        ExcerptAction::Pdf(action) => pdf_commands::excerpt(db, output, action)?,
        ExcerptAction::Cloze(args) => excerpt_text::cloze(db, output, args)?,
        ExcerptAction::Get { id } => {
            let ex = excerpt(db, &id)?;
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
            let owner = studyset
                .map(|id| study_set(db, &id, false).map(|s| s.id))
                .transpose()?
                .unwrap_or_default();
            let body = text
                .filter(|s| !s.trim().is_empty())
                .unwrap_or_else(|| format!("{start_ms}–{end_ms} ms"));
            let mut ex = Excerpt::new(owner, doc.id, 0, body, color);
            ex.kind = ExcerptKind::MediaClip;
            ex.media_range = Some(MediaTimeRange { start_ms, end_ms });
            let saved = db.capture_excerpt(ex, None, 0, None)?;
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
                    add_to_map != Some(true) && parent.is_none() && sheet == 0,
                    "a map target requires a study set"
                );
            }
            let mut ex = Excerpt::new(
                study.map(|s| s.id).unwrap_or_default(),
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
            let ex = db.capture_excerpt(ex, add_to_map, sheet, parent.as_deref())?;
            output.emit(&ex, || format!("Created excerpt {}", ex.id))?;
        }
        ExcerptAction::Delete { id } => {
            let id = excerpt(db, &id)?.id;
            db.delete_excerpt(&id)?;
            output.emit(&json!({ "ok": true, "id": id }), || {
                format!("Deleted excerpt {id}")
            })?;
        }
    }
    Ok(())
}
