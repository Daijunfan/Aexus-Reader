//! Domain service for capturing excerpts and publishing their optional image assets.

mod image_asset;

#[cfg(test)]
mod tests;

use crate::db::{RecordedExcerptCommit, StudyHistoryError, StudyHistoryResult, StudyHistoryScope};
use crate::models::{
    CodableRect, Excerpt, ExcerptInsertionMode, ExcerptKind, MediaTimeRange, ReaderTextGeometryAnchor,
};
use crate::AexusDatabase;
use serde::{Deserialize, Serialize};

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CreateExcerptInput {
    pub study_set_id: String,
    pub document_id: String,
    pub page_index: i32,
    pub text: String,
    pub color_index: i32,
    pub rects: Vec<CodableRect>,
    pub text_geometry_anchor: Option<ReaderTextGeometryAnchor>,
    pub kind: Option<ExcerptKind>,
    pub media_range: Option<MediaTimeRange>,
    pub auto_add_to_mind_map: Option<bool>,
    pub image_png_base64: Option<String>,
    #[serde(default, alias = "targetTopicId")]
    pub target_parent_topic_id: Option<String>,
    #[serde(default)]
    pub insertion_mode: Option<ExcerptInsertionMode>,
    pub sheet_index: Option<usize>,
}

#[derive(Debug, Default)]
pub struct ExcerptPlacement<'a> {
    pub sheet_index: usize,
    pub target_id: Option<&'a str>,
    pub mode: Option<ExcerptInsertionMode>,
}

impl CreateExcerptInput {
    fn placement(&self) -> ExcerptPlacement<'_> {
        ExcerptPlacement {
            sheet_index: self.sheet_index.unwrap_or_default(),
            target_id: self.target_parent_topic_id.as_deref(),
            mode: self.insertion_mode,
        }
    }
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CreateExcerptOutput {
    pub excerpt: Excerpt,
    pub linked_topic_id: Option<String>,
}

#[derive(Debug, thiserror::Error)]
pub enum CreateExcerptError {
    #[error("页码或摘录颜色无效")]
    InvalidLocationOrColor,
    #[error("无效媒体时间范围")]
    InvalidMediaRange,
    #[error("摘录图像过大")]
    ImageTooLarge,
    #[error("摘录图片需要 PNG 格式")]
    InvalidImageFormat,
    #[error("摘录图片尺寸超出限制")]
    InvalidImageDimensions,
    #[error(transparent)]
    Base64(#[from] base64::DecodeError),
    #[error(transparent)]
    Image(#[from] image::ImageError),
    #[error(transparent)]
    Io(#[from] std::io::Error),
    #[error(transparent)]
    Persistence(#[from] tempfile::PathPersistError),
    #[error(transparent)]
    Database(#[from] anyhow::Error),
}

/// Validate and capture an excerpt with its optional image and linked map topic.
///
/// This synchronous service performs file and database I/O. Hosts should invoke it
/// on their blocking worker. A failed database transaction removes the newly
/// published image; existing media and source records are never modified here.
pub fn create_excerpt(
    db: &AexusDatabase,
    mut input: CreateExcerptInput,
) -> Result<CreateExcerptOutput, CreateExcerptError> {
    let (excerpt, image) = prepare(db, &mut input)?;
    let excerpt = db.capture_excerpt_with_mode(excerpt, input.auto_add_to_mind_map, input.placement())?;
    if let Some(image) = image {
        image.retain();
    }
    Ok(CreateExcerptOutput {
        linked_topic_id: excerpt.linked_node_id.clone(),
        excerpt,
    })
}

/// A recorded capture always adds a topic. Document-only captures use create_excerpt.
pub fn create_excerpt_recorded(
    db: &AexusDatabase,
    scope: &StudyHistoryScope,
    expected_revision: i64,
    history_group_id: &str,
    mut input: CreateExcerptInput,
) -> StudyHistoryResult<RecordedExcerptCommit> {
    if input.auto_add_to_mind_map == Some(false) {
        return Err(StudyHistoryError::InvalidEdit { message: "记录摘录历史需要加入脑图".into() });
    }
    let (excerpt, image) = prepare(db, &mut input)
        .map_err(|error| match error {
            CreateExcerptError::Io(_) | CreateExcerptError::Persistence(_) => {
                StudyHistoryError::Storage { message: error.to_string() }
            }
            _ => StudyHistoryError::InvalidEdit { message: error.to_string() },
        })?;
    let result = db.capture_excerpt_recorded(
        scope, expected_revision, history_group_id, excerpt, input.placement(),
    )?;
    if let Some(image) = image {
        image.retain();
    }
    Ok(result)
}

fn prepare(
    db: &AexusDatabase,
    input: &mut CreateExcerptInput,
) -> Result<(Excerpt, Option<image_asset::PendingImage>), CreateExcerptError> {
    let valid_color = usize::try_from(input.color_index)
        .is_ok_and(|index| index < crate::tokens::highlight_palette().len());
    if !valid_color || input.page_index < 0 {
        return Err(CreateExcerptError::InvalidLocationOrColor);
    }
    if let Some(range) = &input.media_range {
        if range.start_ms < 0 || range.end_ms <= range.start_ms {
            return Err(CreateExcerptError::InvalidMediaRange);
        }
    }

    let mut excerpt = Excerpt::new(
        &input.study_set_id,
        &input.document_id,
        input.page_index,
        &input.text,
        input.color_index,
    );
    excerpt.rects = std::mem::take(&mut input.rects);
    excerpt.text_geometry_anchor = input.text_geometry_anchor.take();
    if let Some(kind) = input.kind.take() {
        excerpt.kind = kind;
    }
    excerpt.media_range = input.media_range.take();

    let image = input
        .image_png_base64
        .take()
        .as_deref()
        .map(|encoded| image_asset::prepare(encoded, &db.media_dir()))
        .transpose()?;
    excerpt.image_path = image
        .as_ref()
        .map(|image| image.path().to_string_lossy().into_owned());

    Ok((excerpt, image))
}
