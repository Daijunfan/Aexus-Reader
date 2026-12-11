use super::CreateExcerptError;
use base64::Engine as _;
use std::path::{Path, PathBuf};

const PNG_DATA_URL_PREFIX: &str = "data:image/png;base64,";
const MAX_ENCODED_IMAGE_BYTES: usize = 24 * 1024 * 1024;
const MAX_IMAGE_EDGE_PIXELS: u32 = 8192;
const MAX_IMAGE_PIXELS: u64 = 16_777_216;

/// A validated image published before the database transaction. Unless the
/// transaction succeeds, dropping this guard removes the unpublished asset.
pub(super) struct PendingImage {
    path: PathBuf,
    retained: bool,
}

impl PendingImage {
    pub(super) fn path(&self) -> &Path {
        &self.path
    }

    pub(super) fn retain(mut self) {
        self.retained = true;
    }
}

impl Drop for PendingImage {
    fn drop(&mut self) {
        if !self.retained {
            let _ = std::fs::remove_file(&self.path);
        }
    }
}

pub(super) fn prepare(
    encoded: &str,
    media_dir: &Path,
) -> Result<PendingImage, CreateExcerptError> {
    let data = encoded.strip_prefix(PNG_DATA_URL_PREFIX).unwrap_or(encoded);
    if data.len() > MAX_ENCODED_IMAGE_BYTES {
        return Err(CreateExcerptError::ImageTooLarge);
    }
    let bytes = base64::engine::general_purpose::STANDARD.decode(data)?;
    if image::guess_format(&bytes)? != image::ImageFormat::Png {
        return Err(CreateExcerptError::InvalidImageFormat);
    }

    let reader = image::ImageReader::with_format(
        std::io::Cursor::new(&bytes),
        image::ImageFormat::Png,
    );
    let (width, height) = reader.into_dimensions()?;
    if width == 0
        || height == 0
        || width > MAX_IMAGE_EDGE_PIXELS
        || height > MAX_IMAGE_EDGE_PIXELS
        || u64::from(width) * u64::from(height) > MAX_IMAGE_PIXELS
    {
        return Err(CreateExcerptError::InvalidImageDimensions);
    }

    let decoded = image::load_from_memory_with_format(&bytes, image::ImageFormat::Png)?;
    let mut file = tempfile::Builder::new()
        .prefix("excerpt-")
        .suffix(".png")
        .tempfile_in(media_dir)?;
    decoded.write_to(file.as_file_mut(), image::ImageFormat::Png)?;
    file.as_file().sync_all()?;
    let path = file.into_temp_path().keep()?;

    Ok(PendingImage {
        path,
        retained: false,
    })
}
