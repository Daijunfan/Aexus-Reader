use super::*;
use annotations::context;
use std::{fs, io::Read, path::Path};

#[derive(Subcommand)]
pub(super) enum Action {
    Export {
        document: String,
        #[arg(long, short, alias = "output")]
        out: PathBuf,
        #[arg(long, default_value_t = 2.0)]
        scale: f64,
    },
    List {
        document: String,
        #[arg(long)]
        page: Option<i32>,
    },
    Get {
        document: String,
        id: String,
    },
    Add {
        document: String,
        #[arg(long)]
        page: i32,
        #[command(flatten)]
        fields: Fields,
    },
    FromExcerpt {
        document: String,
        excerpt: String,
        #[command(flatten)]
        fields: Fields,
    },
    Update {
        document: String,
        id: String,
        #[arg(long)]
        page: Option<i32>,
        #[command(flatten)]
        fields: Fields,
    },
    Remove {
        document: String,
        id: String,
    },
    BlockAdd {
        document: String,
        id: String,
        #[command(flatten)]
        block: BlockInput,
    },
    BlockUpdate {
        document: String,
        id: String,
        item: String,
        #[command(flatten)]
        block: BlockInput,
    },
    BlockRemove {
        document: String,
        id: String,
        item: String,
    },
    StrokeAdd {
        document: String,
        id: String,
        #[arg(long)]
        points: String,
        #[arg(long, default_value_t = 2.5)]
        width: f64,
        #[arg(long,default_value_t=0,value_parser=clap::value_parser!(i32).range(0..=15))]
        color: i32,
    },
    StrokeRemove {
        document: String,
        id: String,
        item: String,
    },
}

#[derive(clap::Args, Default)]
pub(super) struct Fields {
    #[arg(long)]
    mode: Option<String>,
    #[arg(long)]
    x: Option<f64>,
    #[arg(long)]
    y: Option<f64>,
    #[arg(long)]
    height: Option<f64>,
    #[arg(long)]
    text: Option<String>,
}

#[derive(clap::Args)]
pub(super) struct BlockInput {
    #[arg(long)]
    kind: Option<String>,
    #[arg(long)]
    text: Option<String>,
    #[arg(long)]
    image: Option<PathBuf>,
}

fn uuid() -> String {
    uuid::Uuid::new_v4().to_string().to_uppercase()
}

fn plain_block(text: String) -> CommentBlock {
    CommentBlock {
        id: uuid(),
        kind: CommentBlockKind::PlainText,
        content: text,
        image_path: None,
        drawing_strokes: Vec::new(),
        created_at: now_millis(),
    }
}

fn apply_fields(doc: &AexusDocument, note: &mut PdfExtendedNote, fields: Fields) -> Result<()> {
    if let Some(mode) = fields.mode {
        note.display_mode = serde_json::from_value(json!(mode))?;
    }
    if fields.x.is_some() || fields.y.is_some() {
        let current = if let Some(point) = note.native_anchor {
            point
        } else if fields.x.is_some() && fields.y.is_some() {
            CodablePoint { x: 0.5, y: 0.5 }
        } else {
            aexus_core::pdf_engine::native_anchor_from_viewport(
                Path::new(&doc.file_path),
                note.page_index,
                CodablePoint {
                    x: note.anchor_x,
                    y: note.anchor_y,
                },
            )?
        };
        let point = CodablePoint {
            x: fields.x.unwrap_or(current.x),
            y: fields.y.unwrap_or(current.y),
        };
        anyhow::ensure!(
            (0.0..=1.0).contains(&point.x) && (0.0..=1.0).contains(&point.y),
            "note anchor must be within 0..1"
        );
        note.set_native_anchor(point);
    }
    if let Some(height) = fields.height {
        anyhow::ensure!(
            height.is_finite() && height > 0.0,
            "minimum height must be positive"
        );
        note.minimum_height = height;
    }
    if let Some(text) = fields.text {
        if let Some(block) = note
            .blocks
            .iter_mut()
            .find(|b| b.kind == CommentBlockKind::PlainText)
        {
            block.content = text;
        } else {
            note.blocks.insert(0, plain_block(text));
        }
    }
    Ok(())
}

fn new_note(
    doc: &AexusDocument,
    owner: &str,
    page: i32,
    db: &AexusDatabase,
) -> Result<PdfExtendedNote> {
    check_page(doc, page)?;
    ai_guard::check_page(&doc.id, page)?;
    let default =
        PreferenceCatalog::get(db, "reader.extended-note-mode")?.unwrap_or_else(|| "margin".into());
    Ok(PdfExtendedNote {
        id: uuid(),
        document_id: doc.id.clone(),
        study_set_id: owner.to_owned(),
        page_index: page,
        source_excerpt_id: None,
        anchor_y: 0.5,
        display_mode: serde_json::from_value(json!(default))?,
        blocks: Vec::new(),
        revision: 0,
        ..Default::default()
    })
}

// A managed image becomes permanent only after the note revision has been
// accepted. The NamedTempFile guard removes a failed or raced edit's copy.
fn stage_image(source: &Path, db: &AexusDatabase) -> Result<tempfile::NamedTempFile> {
    let mut input = fs::File::open(source)?;
    let mut head = [0u8; 12];
    input.read_exact(&mut head)?;
    let ext = if head.starts_with(b"\x89PNG\r\n\x1a\n") {
        ".png"
    } else if head.starts_with(b"\xff\xd8\xff") {
        ".jpg"
    } else if head.starts_with(b"GIF87a") || head.starts_with(b"GIF89a") {
        ".gif"
    } else if head.starts_with(b"RIFF") && &head[8..] == b"WEBP" {
        ".webp"
    } else {
        anyhow::bail!("image must be PNG, JPEG, GIF or WebP");
    };
    fs::create_dir_all(db.media_dir())?;
    let mut managed = tempfile::Builder::new()
        .prefix("note-")
        .suffix(ext)
        .tempfile_in(db.media_dir())?;
    managed.write_all(&head)?;
    io::copy(&mut input, &mut managed)?;
    managed.flush()?;
    Ok(managed)
}

fn update_block(
    block: &mut CommentBlock,
    input: BlockInput,
    db: &AexusDatabase,
    new_image: &mut Option<tempfile::NamedTempFile>,
) -> Result<()> {
    if let Some(kind) = input.kind.as_deref() {
        block.kind = match kind {
            "text" | "plainText" => CommentBlockKind::PlainText,
            "markdown" => CommentBlockKind::Markdown,
            "latex" => CommentBlockKind::Latex,
            "image" => CommentBlockKind::Image,
            _ => anyhow::bail!("block kind must be text, markdown, latex or image"),
        };
    } else if input.image.is_some() {
        block.kind = CommentBlockKind::Image;
    }
    if block.kind == CommentBlockKind::Image {
        if let Some(path) = input.image {
            ai_guard::deny_if_restricted(
                "doc note --image filesystem import is blocked under restricted AI policy",
            )?;
            let asset = stage_image(&path, db)?;
            block.image_path = Some(asset.path().to_string_lossy().into_owned());
            *new_image = Some(asset);
        }
        anyhow::ensure!(block.image_path.is_some(), "image block needs --image");
    } else {
        anyhow::ensure!(input.image.is_none(), "use --kind image for an image asset");
        anyhow::ensure!(input.text.is_some(), "text or formula block needs --text");
        block.image_path = None;
    }
    block.drawing_strokes.clear();
    if let Some(text) = input.text {
        block.content = text;
    }
    Ok(())
}

pub(super) fn run(
    db: &AexusDatabase,
    output: &Output,
    study: Option<&str>,
    expected: Option<i32>,
    action: Action,
) -> Result<()> {
    if let Action::Export {
        document,
        out: path,
        scale,
    } = action
    {
        return super::fold_export::notes(
            db,
            output,
            document,
            study.map(str::to_owned),
            path,
            scale,
        );
    }
    let token = match &action {
        Action::Export { .. } => unreachable!(),
        Action::List { document, .. }
        | Action::Get { document, .. }
        | Action::Add { document, .. }
        | Action::Update { document, .. }
        | Action::FromExcerpt { document, .. }
        | Action::Remove { document, .. }
        | Action::BlockAdd { document, .. }
        | Action::BlockUpdate { document, .. }
        | Action::BlockRemove { document, .. }
        | Action::StrokeAdd { document, .. }
        | Action::StrokeRemove { document, .. } => document,
    };
    let (doc, study) = context(db, token, study)?;
    let owner = study.as_ref().map(|s| s.id.as_str()).unwrap_or("");
    let mut rows = db.list_extended_notes(owner, &doc.id)?;
    if let Action::List { page, .. } = &action {
        if let Some(page) = page {
            check_page(&doc, *page)?;
            ai_guard::check_page(&doc.id, *page)?;
            rows.retain(|r| r.page_index == *page);
        } else {
            rows.retain(|r| ai_guard::allows_page(Some(&doc.id), r.page_index));
        }
        return output.emit_rows(&rows, |n| {
            format!("{}  P.{}  rev {}", n.id, n.page_index + 1, n.revision)
        });
    }
    let mut note = match &action {
        Action::Get { id, .. }
        | Action::Update { id, .. }
        | Action::Remove { id, .. }
        | Action::BlockAdd { id, .. }
        | Action::BlockUpdate { id, .. }
        | Action::BlockRemove { id, .. }
        | Action::StrokeAdd { id, .. }
        | Action::StrokeRemove { id, .. } => {
            let i = select(id, rows.iter().map(|n| (n.id.as_str(), "")), "note")?;
            rows.swap_remove(i)
        }
        Action::Add { page, .. } => new_note(&doc, owner, *page, db)?,
        Action::FromExcerpt { excerpt, .. } => {
            let excerpts = db.list_excerpts(Some(owner), Some(&doc.id))?;
            let i = select(
                excerpt,
                excerpts.iter().map(|e| (e.id.as_str(), e.text.as_str())),
                "excerpt",
            )?;
            let ex = &excerpts[i];
            ai_guard::check_page(&doc.id, ex.page_index)?;
            if let Some(note) = rows
                .iter()
                .find(|n| n.source_excerpt_id.as_ref() == Some(&ex.id))
            {
                anyhow::ensure!(
                    expected.is_none_or(|r| r == note.revision),
                    "note revision conflict"
                );
                return output.emit(note, || note.id.clone());
            }
            let mut note = new_note(&doc, owner, ex.page_index, db)?;
            note.source_excerpt_id = Some(ex.id.clone());
            note.anchor_y = ex
                .rects
                .first()
                .filter(|r| r.is_normalized)
                .map(|r| r.y.clamp(0., 1.))
                .unwrap_or(0.5);
            if !ex.text.is_empty() {
                note.blocks.push(plain_block(ex.text.clone()));
            }
            note
        }
        Action::List { .. } | Action::Export { .. } => unreachable!(),
    };
    ai_guard::check_page(&doc.id, note.page_index)?;
    anyhow::ensure!(
        expected.is_none_or(|r| r == note.revision),
        "note revision conflict: current {}",
        note.revision
    );
    let mut image = None;
    match action {
        Action::Get { .. } => {
            return output.emit(&note, || {
                format!(
                    "{}  P.{}  rev {}",
                    note.id,
                    note.page_index + 1,
                    note.revision
                )
            })
        }
        Action::Add { fields, .. } | Action::FromExcerpt { fields, .. } => {
            apply_fields(&doc, &mut note, fields)?
        }
        Action::Update { fields, page, .. } => {
            if let Some(page) = page {
                check_page(&doc, page)?;
                ai_guard::check_page(&doc.id, page)?;
                note.page_index = page;
            }
            apply_fields(&doc, &mut note, fields)?;
        }
        Action::Remove { .. } => {
            db.delete_extended_note_if_revision(&note.id, Some(note.revision))?;
            let mut receipt = json!({"id": note.id, "documentID": note.document_id, "deleted": true});
            if !note.study_set_id.is_empty() {
                receipt["studySetID"] = json!(note.study_set_id);
            }
            return output.emit(&receipt, || format!("Removed {}", note.id));
        }
        Action::BlockAdd { block, .. } => {
            let mut entry = plain_block(String::new());
            update_block(&mut entry, block, db, &mut image)?;
            note.blocks.push(entry);
        }
        Action::BlockUpdate { item, block, .. } => {
            let i = select(
                &item,
                note.blocks.iter().map(|b| (b.id.as_str(), "")),
                "block",
            )?;
            update_block(&mut note.blocks[i], block, db, &mut image)?;
        }
        Action::BlockRemove { item, .. } => {
            let i = select(
                &item,
                note.blocks.iter().map(|b| (b.id.as_str(), "")),
                "block",
            )?;
            note.blocks.remove(i);
        }
        Action::StrokeRemove { item, .. } => {
            // Older v4 notes may hold drawings as comment blocks. Recognize both
            // representations within the selected note until the next native save.
            let entries: Vec<_> = note
                .strokes
                .iter()
                .map(|s| s.id.as_str())
                .chain(
                    note.blocks
                        .iter()
                        .filter(|b| b.kind == CommentBlockKind::Drawing)
                        .map(|b| b.id.as_str()),
                )
                .collect();
            let index = select(&item, entries.iter().map(|id| (*id, "")), "stroke")?;
            let id = entries[index].to_owned();
            note.strokes.retain(|s| s.id != id);
            note.blocks
                .retain(|b| b.kind != CommentBlockKind::Drawing || b.id != id);
        }
        Action::StrokeAdd {
            points,
            width,
            color,
            ..
        } => {
            anyhow::ensure!(
                width.is_finite() && width > 0.0,
                "stroke width must be positive"
            );
            note.strokes.push(PdfNoteStroke {
                id: uuid(),
                points: annotations::points(&points)?,
                color_index: color,
                width,
                extensions: Default::default(),
            });
        }
        Action::List { .. } | Action::Export { .. } => unreachable!(),
    }
    let source = if note.revision == 0 {
        note.source_excerpt_id.clone()
    } else {
        None
    };
    let kept = image
        .map(|asset| asset.keep().map(|(_, path)| path))
        .transpose()?;
    let saved = match db.save_extended_note_checked(note) {
        Ok(note) => note,
        Err(err) => {
            if let Some(path) = kept {
                let _ = fs::remove_file(path);
            }
            let existing = if let Some(source) = source {
                db.list_extended_notes(owner, &doc.id)?
                    .into_iter()
                    .find(|n| n.source_excerpt_id.as_ref() == Some(&source))
            } else {
                None
            };
            if let Some(note) = existing {
                anyhow::ensure!(
                    expected.is_none_or(|r| r == note.revision),
                    "note revision conflict"
                );
                note
            } else {
                return Err(err);
            }
        }
    };
    output.emit(&saved, || {
        format!(
            "{}  P.{}  rev {}",
            saved.id,
            saved.page_index + 1,
            saved.revision
        )
    })
}
