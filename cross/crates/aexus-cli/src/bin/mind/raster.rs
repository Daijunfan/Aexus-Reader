use anyhow::{bail, ensure, Context, Result};
use image::codecs::jpeg::JpegEncoder;
use image::codecs::png::PngEncoder;
use image::{ExtendedColorType, ImageEncoder};
use lopdf::content::{Content, Operation};
use lopdf::{dictionary, Document, Object, Stream};
use resvg::{tiny_skia, usvg};

// Match the native exporter's artboard limits before allocating the pixel buffer.
const MAX_AXIS: f64 = 32_768.0;
const MAX_PIXELS: u64 = 100_000_000;

enum Format {
    Png,
    Jpeg,
}

/// Render the logical SVG canvas once. The native PDF writer measures its media
/// box in the same scaled scene units as the SVG, without rounding to raster pixels.
pub(super) fn render(svg: &str, format: &str, scale: f32) -> Result<Vec<u8>> {
    let format = match format.trim().to_ascii_lowercase().as_str() {
        "png" => Format::Png,
        "jpeg" | "jpg" => Format::Jpeg,
        "pdf" => return render_pdf(std::iter::once(svg), scale),
        other => bail!("Unsupported mind map image format: {other}"),
    };
    let (mut rgba, width, height, _, _) = pixels(svg, scale, matches!(format, Format::Jpeg))?;
    let mut out = Vec::new();
    match format {
        Format::Png => {
            for p in rgba.chunks_exact_mut(4) {
                let alpha = p[3];
                if alpha != 255 {
                    for channel in &mut p[..3] {
                        *channel = straight(*channel, alpha);
                    }
                }
            }
            PngEncoder::new(&mut out).write_image(
                &rgba,
                width,
                height,
                ExtendedColorType::Rgba8,
            )?;
        }
        Format::Jpeg => {
            pack_rgb(&mut rgba, None);
            JpegEncoder::new_with_quality(&mut out, 92).encode(
                &rgba,
                width,
                height,
                ExtendedColorType::Rgb8,
            )?;
        }
    }
    Ok(out)
}

fn pixels(svg: &str, scale: f32, opaque: bool) -> Result<(Vec<u8>, u32, u32, f32, f32)> {
    ensure!(
        scale.is_finite() && scale > 0.0,
        "Export scale must be finite and positive"
    );
    let mut options = usvg::Options {
        languages: vec!["zh-CN".into(), "zh".into(), "en".into()],
        ..Default::default()
    };
    // The workbook exporter embeds assets as data URLs. There is no base
    // directory for resolving filesystem links in this in-memory document.
    options.image_href_resolver.resolve_string = Box::new(|_, _| None);
    let db = options.fontdb_mut();
    db.load_system_fonts();
    let preferred = [
        "PingFang SC",
        "Microsoft YaHei UI",
        "Microsoft YaHei",
        "Noto Sans CJK SC",
        "Source Han Sans SC",
        "Heiti SC",
        "SimHei",
        "Segoe UI",
        "Helvetica",
        "Arial",
        "DejaVu Sans",
    ];
    let family = preferred
        .iter()
        .find(|candidate| {
            db.faces().any(|face| {
                face.families
                    .iter()
                    .any(|(name, _)| name.eq_ignore_ascii_case(candidate))
            })
        })
        .map(|name| (*name).to_owned());
    if let Some(name) = family {
        db.set_sans_serif_family(&name);
        db.set_serif_family(&name);
        options.font_family = name;
    }

    let tree = usvg::Tree::from_data(svg.as_bytes(), &options).context("Invalid mind map SVG")?;
    let page_width = f64::from(tree.size().width()) * f64::from(scale);
    let page_height = f64::from(tree.size().height()) * f64::from(scale);
    let valid = |side: f64| side > 0.0 && side.ceil() <= MAX_AXIS;
    ensure!(
        valid(page_width) && valid(page_height),
        "Scaled canvas exceeds the 32,768-pixel side limit"
    );
    let width = page_width.ceil() as u32;
    let height = page_height.ceil() as u32;
    ensure!(
        u64::from(width) * u64::from(height) <= MAX_PIXELS,
        "Scaled canvas exceeds 100,000,000 pixels"
    );
    let mut pixmap =
        tiny_skia::Pixmap::new(width, height).context("Unable to allocate the export canvas")?;
    if opaque {
        pixmap.fill(tiny_skia::Color::WHITE);
    }
    resvg::render(
        &tree,
        tiny_skia::Transform::from_scale(scale, scale),
        &mut pixmap.as_mut(),
    );
    drop(tree);
    drop(options);

    Ok((
        pixmap.take(),
        width,
        height,
        page_width as f32,
        page_height as f32,
    ))
}

fn straight(channel: u8, alpha: u8) -> u8 {
    if alpha == 0 {
        return 0;
    }
    ((u16::from(channel) * 255 + u16::from(alpha) / 2) / u16::from(alpha)).min(255) as u8
}

// The RGB destination is always behind the unread RGBA source. Keeping this
// conversion in-place avoids a second full-size RGB bitmap during PDF export.
fn pack_rgb(bytes: &mut Vec<u8>, mut mask: Option<&mut Vec<u8>>) {
    let count = bytes.len() / 4;
    for i in 0..count {
        let alpha = bytes[i * 4 + 3];
        if let Some(samples) = mask.as_mut() {
            samples.push(alpha);
        }
        for k in 0..3 {
            let channel = bytes[i * 4 + k];
            bytes[i * 3 + k] = if alpha == 255 {
                channel
            } else {
                straight(channel, alpha)
            };
        }
    }
    bytes.truncate(count * 3);
}

fn append_pdf_page(
    doc: &mut Document,
    pages: lopdf::ObjectId,
    rgb: Vec<u8>,
    alpha: Option<Vec<u8>>,
    (width, height): (u32, u32),
    (page_width, page_height): (f32, f32),
) -> Result<lopdf::ObjectId> {
    // A page's default coordinate system is limited to 14,400 × 14,400.
    // PDF 1.6 UserUnit preserves the full physical size for larger maps.
    let user_unit = (page_width.max(page_height) / 14_400.0).ceil().max(1.0);
    let w = page_width / user_unit;
    let h = page_height / user_unit;
    let mut image = dictionary! {
        "Type" => "XObject", "Subtype" => "Image", "Width" => i64::from(width),
        "Height" => i64::from(height), "BitsPerComponent" => 8, "ColorSpace" => "DeviceRGB"
    };
    if let Some(mask) = alpha {
        let dict = dictionary! {
            "Type" => "XObject", "Subtype" => "Image", "Width" => i64::from(width),
            "Height" => i64::from(height), "BitsPerComponent" => 8, "ColorSpace" => "DeviceGray"
        };
        let mut stream = Stream::new(dict, mask);
        stream.compress()?;
        image.set("SMask", doc.add_object(stream));
    }
    let mut stream = Stream::new(image, rgb);
    stream.compress()?;
    let object = doc.add_object(stream);
    let content = Content {
        operations: vec![
            Operation::new("q", vec![]),
            Operation::new(
                "cm",
                vec![w.into(), 0.into(), 0.into(), h.into(), 0.into(), 0.into()],
            ),
            Operation::new("Do", vec![Object::Name(b"Map".to_vec())]),
            Operation::new("Q", vec![]),
        ],
    };
    let contents = doc.add_object(Stream::new(dictionary! {}, content.encode()?));
    let resources = dictionary! { "XObject" => dictionary! { "Map" => object } };
    let page = doc.add_object(dictionary! {
        "Type" => "Page", "Parent" => pages, "Contents" => contents, "Resources" => resources,
        "UserUnit" => user_unit, "MediaBox" => vec![0.into(),0.into(),w.into(),h.into()]
    });
    Ok(page)
}

pub(super) fn render_pdf<'a>(
    sheets: impl IntoIterator<Item = &'a str>,
    scale: f32,
) -> Result<Vec<u8>> {
    let mut doc = Document::with_version("1.6");
    let pages = doc.new_object_id();
    let mut kids: Vec<Object> = Vec::new();
    for svg in sheets {
        let (mut rgba, width, height, w, h) = pixels(svg, scale, false)?;
        let mut alpha = rgba
            .chunks_exact(4)
            .any(|p| p[3] != 255)
            .then(|| Vec::with_capacity(rgba.len() / 4));
        pack_rgb(&mut rgba, alpha.as_mut());
        let id = append_pdf_page(&mut doc, pages, rgba, alpha, (width, height), (w, h))?;
        kids.push(id.into());
    }
    ensure!(!kids.is_empty(), "empty PDF workbook");
    let count = kids.len() as i64;
    doc.objects.insert(
        pages,
        Object::Dictionary(dictionary! {
            "Type" => "Pages", "Kids" => kids, "Count" => count
        }),
    );
    let catalog = doc.add_object(dictionary! { "Type" => "Catalog", "Pages" => pages });
    doc.trailer.set("Root", catalog);
    let mut bytes = Vec::new();
    doc.save_to(&mut bytes)?;
    Ok(bytes)
}
