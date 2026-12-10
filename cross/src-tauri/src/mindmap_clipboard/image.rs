//! Decode only after the native snapshot has released every clipboard lock and object.
use super::{keep_first_error, ClipboardImage, ImageKind, MindmapClipboardSnapshot, RawImage, RawSnapshot, MAX_REPRESENTATION_BYTES};
use ::image::{
    codecs::{png::{PngDecoder, PngEncoder}, tiff::TiffDecoder},
    error::{LimitError, LimitErrorKind},
    DynamicImage, ExtendedColorType, ImageDecoder, ImageEncoder, ImageError, ImageResult, Limits,
};
#[cfg(target_os = "windows")]
use ::image::codecs::bmp::BmpDecoder;
use anyhow::{bail, ensure, Context, Result};
use base64::{engine::general_purpose::STANDARD, Engine};
use std::io::{self, Cursor, Write};

const MAX_IMAGE_EDGE: u32 = 16_384;
const MAX_IMAGE_PIXELS: u64 = 16 * 1024 * 1024;
const MAX_DECODE_BYTES: u64 = 64 * 1024 * 1024;

fn limits() -> Limits {
    let mut limits = Limits::default();
    limits.max_image_width = Some(MAX_IMAGE_EDGE);
    limits.max_image_height = Some(MAX_IMAGE_EDGE);
    // Codec scratch allocations are best-effort; output size is also checked explicitly.
    limits.max_alloc = Some(MAX_DECODE_BYTES);
    limits
}

fn decode_with_limits(mut decoder: impl ImageDecoder) -> ImageResult<DynamicImage> {
    let (width, height) = decoder.dimensions();
    if u64::from(width) * u64::from(height) > MAX_IMAGE_PIXELS
        || decoder.total_bytes() > MAX_DECODE_BYTES
    {
        return Err(ImageError::Limits(LimitError::from_kind(LimitErrorKind::InsufficientMemory)));
    }
    decoder.set_limits(limits())?;
    DynamicImage::from_decoder(decoder)
}

fn decode(raw: &RawImage) -> ImageResult<(DynamicImage, bool)> {
    let input = Cursor::new(raw.bytes.as_slice());
    match raw.kind {
        ImageKind::Png => {
            let decoder = PngDecoder::with_limits(input, limits())?;
            let preserve_png = !decoder.is_apng()?;
            Ok((decode_with_limits(decoder)?, preserve_png))
        }
        // image 0.25 constructs TIFF metadata before accepting Limits. The underlying
        // TIFF decoder's finite defaults still apply there; 64 MiB is not an RSS cap.
        ImageKind::Tiff => decode_with_limits(TiffDecoder::new(input)?).map(|image| (image, false)),
        #[cfg(target_os = "windows")]
        ImageKind::Dib => decode_with_limits(BmpDecoder::new_without_file_header(input)?)
            .map(|image| (image, false)),
    }
}

#[derive(Default)]
struct PngOutput(Vec<u8>);

impl Write for PngOutput {
    fn write(&mut self, bytes: &[u8]) -> io::Result<usize> {
        let required = self.0.len().checked_add(bytes.len())
            .filter(|length| *length <= MAX_REPRESENTATION_BYTES)
            .ok_or_else(|| io::Error::other("剪贴板 PNG 超出 32 MiB 限制"))?;
        if required > self.0.capacity() {
            let capacity = required.max(self.0.capacity().saturating_mul(2))
                .min(MAX_REPRESENTATION_BYTES);
            self.0.try_reserve_exact(capacity - self.0.len())
                .map_err(|_| io::Error::other("无法分配剪贴板 PNG 内存"))?;
        }
        self.0.extend_from_slice(bytes);
        Ok(bytes.len())
    }

    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}

fn png(bytes: Vec<u8>, decoded: DynamicImage, preserve_png: bool) -> Result<Vec<u8>> {
    if preserve_png {
        // Preserve color metadata for a static PNG. APNG is flattened to the decoded
        // default frame so unvalidated later frames cannot escape the pixel limit.
        return Ok(bytes);
    }
    let pixels = decoded.into_rgba8();
    let mut output = PngOutput::default();
    PngEncoder::new(&mut output).write_image(
        pixels.as_raw(), pixels.width(), pixels.height(), ExtendedColorType::Rgba8,
    ).context("无法转换剪贴板图片为 PNG")?;
    Ok(output.0)
}

fn convert(candidate: RawImage) -> Result<ClipboardImage> {
    let (decoded, preserve_png) = decode(&candidate).map_err(|error| {
        let context = if matches!(&error, ImageError::Limits(_)) {
            "图片超出解码限制（16 Mi 像素、单边 16384、64 MiB 输出缓冲）"
        } else {
            "图片表示解码失败"
        };
        anyhow::Error::new(error).context(context)
    })?;
    let (width, height) = (decoded.width(), decoded.height());
    ensure!(width != 0 && height != 0, "图片尺寸为空");
    Ok(ClipboardImage {
        png_base64: STANDARD.encode(png(candidate.bytes, decoded, preserve_png)?),
        width,
        height,
    })
}

pub(super) fn complete(raw: RawSnapshot) -> Result<MindmapClipboardSnapshot> {
    let has_text = raw.has_text();
    let had_images = !raw.images.is_empty();
    let mut image_error = raw.image_error;
    let mut image = None;
    for candidate in raw.images {
        match convert(candidate) {
            Ok(converted) => {
                image = Some(converted);
                break;
            }
            Err(error) => keep_first_error(&mut image_error, error),
        }
    }
    if !has_text && image.is_none() {
        if let Some(error) = image_error {
            return Err(error).context("无法读取剪贴板图片");
        }
        if raw.unavailable || had_images {
            bail!("系统剪贴板声明的内容无法读取或格式无效，请重新复制");
        }
    }
    Ok(MindmapClipboardSnapshot {
        selection_json: raw.selection_json,
        legacy_topics_json: raw.legacy_topics_json,
        legacy_topic_json: raw.legacy_topic_json,
        plain_text: raw.plain_text,
        image,
    })
}
