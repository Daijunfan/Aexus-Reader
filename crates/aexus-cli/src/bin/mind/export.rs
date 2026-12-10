use super::output::OutputTarget;
use aexus_mind::{
    svg_export::{escape_xml as xml, export_workbook_sheet_layer_svg},
    layout::compute_sheet_layout_with_resources, serialize_live_code,
    write_xmind_bytes, LiveCodeFormat, Sheet, SvgExportOptions, Workbook,
};
use anyhow::{bail, ensure, Context, Result};
use std::borrow::Cow;
use std::path::Path;

#[path = "export_text.rs"]
mod export_text;

pub(super) struct Options<'a> {
    pub format: &'a str,
    pub dark: bool,
    pub transparent: bool,
    pub scale: f32,
    pub all_sheets: bool,
    pub render_code: bool,
    pub branch: Option<&'a str>,
}

fn scope<'a>(book: &'a Workbook, index: usize, options: &Options<'_>) -> Result<Cow<'a, Workbook>> {
    ensure!(index < book.sheets.len(), "no selected sheet");
    if options.all_sheets && options.branch.is_none() {
        return Ok(Cow::Borrowed(book));
    }
    let sheet = if let Some(key) = options.branch {
        let candidates = if options.all_sheets {
            &book.sheets[..]
        } else {
            &book.sheets[index..=index]
        };
        let mut hit = None;
        for source in candidates {
            match super::workbook_commands::resolve(source, key) {
                Ok(root) => {
                    ensure!(hit.is_none(), "ambiguous branch {key}; specify --sheet");
                    hit = Some((source, root));
                }
                Err(e) if e.to_string().starts_with("unknown topic ") => {}
                Err(e) => return Err(e),
            }
        }
        let (source, root) = hit.context("branch was not found in the selected sheets")?;
        let mut sheet = source.clone();
        sheet.root = root.clone();
        sheet.title = root.title.clone();
        sheet.root.position = None;
        sheet.floating.clear();
        let mut ids = std::collections::HashSet::new();
        sheet.root.collect_ids(&mut ids);
        sheet
            .relationships
            .retain(|r| ids.contains(&r.source) && ids.contains(&r.target));
        sheet.boundaries.retain_mut(|b| {
            b.topics.retain(|id| ids.contains(id));
            !b.topics.is_empty()
        });
        sheet.summaries.retain_mut(|s| {
            s.topics.retain(|id| ids.contains(id));
            !s.topics.is_empty()
        });
        sheet
    } else {
        book.sheets[index].clone()
    };
    let mut scoped = Workbook::single_sheet(sheet);
    scoped.metadata = book.metadata.clone();
    scoped.manifest = book.manifest.clone();
    scoped.resources = book.resources.clone();
    scoped.native_fields = book.native_fields.clone();
    for key in ["activeSheetId", "activeSheetID", "aexusActiveSheetID"] {
        if scoped.metadata.contains_key(key) {
            scoped
                .metadata
                .insert(key.into(), serde_json::json!(scoped.sheets[0].id));
        }
    }
    Ok(Cow::Owned(scoped))
}

/// Publish file exports through the shared destination policy. XMind can stream
/// the already-scoped workbook; byte-oriented formats retain their existing codec.
pub(super) fn write(
    book: &Workbook,
    index: usize,
    options: Options<'_>,
    target: OutputTarget,
    path: &Path,
) -> Result<()> {
    if options.format.trim().eq_ignore_ascii_case("xmind") {
        let book = scope(book, index, &options)?;
        target.write_xmind(path, book.as_ref())
    } else {
        target.write(path, &export(book, index, options)?)
    }
}

pub(super) fn export(book: &Workbook, index: usize, options: Options<'_>) -> Result<Vec<u8>> {
    let book = scope(book, index, &options)?;
    let first = &book.sheets[0];
    let format = options.format.trim().to_ascii_lowercase();
    Ok(match format.as_str() {
        "svg" | "png" | "jpeg" | "jpg" | "pdf" => visual(&book, &format, &options)?,
        "xmind" => write_xmind_bytes(&book)?,
        "json" | "workbook" => aexus_core::exporters::encode_workbook_json(book.as_ref())?,
        "layout-json" => serde_json::to_vec_pretty(&compute_sheet_layout_with_resources(
            if options.all_sheets && options.branch.is_none() {
                &book.sheets[index]
            } else {
                first
            },
            options.dark,
            &book.resources,
        ))?,
        "opml" => aexus_mind::outline_import::export_opml(&book)?.into_bytes(),
        "md" | "markdown" if options.render_code => book
            .sheets
            .iter()
            .map(|s| serialize_live_code(s, LiveCodeFormat::Markdown))
            .collect::<Vec<_>>()
            .join("\n---\n\n")
            .into_bytes(),
        "mmd" | "mermaid" => serialize_live_code(first, LiveCodeFormat::Mermaid).into_bytes(),
        "md" | "markdown" | "html" | "htm" | "mm" | "freemind" | "csv" | "text" | "txt" => {
            export_text::document(&book, &format).into_bytes()
        }
        other => bail!("unsupported output format: {other}"),
    })
}

struct Page {
    svg: String,
    width: f64,
    height: f64,
}
fn svg_page(
    book: &Workbook,
    sheet: &Sheet,
    index: usize,
    o: &Options<'_>,
    transparent: bool,
) -> Result<Page> {
    let mut svg = export_workbook_sheet_layer_svg(
        book,
        sheet,
        &SvgExportOptions {
            dark_mode: o.dark,
            transparent_background: transparent,
            padding: 40.,
        },
    );
    let attr = |name: &str| -> Result<f64> {
        let tag = svg.split_once('>').context("missing SVG canvas")?.0;
        let start = format!(" {name}=\"");
        let value = tag
            .split_once(&start)
            .and_then(|(_, v)| v.split_once('"'))
            .context("missing SVG dimension")?
            .0
            .parse::<f64>()?;
        ensure!(value.is_finite() && value > 0., "invalid SVG dimensions");
        Ok(value)
    };
    let width = attr("width")?;
    let height = attr("height")?;
    if book.sheets.len() == 1 {
        return Ok(Page { svg, width, height });
    }
    // Resources in different sheets can use the same local symbol ID.
    svg = svg
        .replace("id=\"image-", &format!("id=\"s{index}-image-"))
        .replace("href=\"#image-", &format!("href=\"#s{index}-image-"));
    let heading = 32.;
    let palette = aexus_mind::themes::export_palette(&sheet.theme, sheet.options.background.as_deref(), o.dark);
    let ink = xml(&palette.ink);
    let background = if transparent {
        String::new()
    } else {
        format!("<rect width=\"100%\" height=\"{heading}\" fill=\"{}\"/>", xml(&palette.paper))
    };
    let total = height + heading;
    let body=format!("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"{width}\" height=\"{total}\" viewBox=\"0 0 {width} {total}\">{background}<text x=\"40\" y=\"25\" font-family=\"sans-serif\" font-size=\"18\" fill=\"{ink}\">{}</text><g transform=\"translate(0 {heading})\">{svg}</g></svg>",xml(&sheet.title));
    Ok(Page {
        svg: body,
        width,
        height: total,
    })
}

fn visual(book: &Workbook, format: &str, o: &Options<'_>) -> Result<Vec<u8>> {
    ensure!(
        o.scale.is_finite() && o.scale > 0.,
        "export scale must be positive and finite"
    );
    let transparent = o.transparent && !matches!(format, "jpeg" | "jpg");
    let pages: Vec<_> = book
        .sheets
        .iter()
        .enumerate()
        .map(|(i, s)| svg_page(book, s, i, o, transparent))
        .collect::<Result<_>>()?;
    if format == "pdf" {
        return super::raster::render_pdf(pages.iter().map(|p| p.svg.as_str()), o.scale);
    }
    let width = pages.iter().map(|p| p.width).fold(0., f64::max);
    let height =
        pages.iter().map(|p| p.height).sum::<f64>() + 24. * pages.len().saturating_sub(1) as f64;
    let factor = if format == "svg" {
        f64::from(o.scale)
    } else {
        1.
    };
    let mut svg=format!("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"{}\" height=\"{}\" viewBox=\"0 0 {width} {height}\">",width*factor,height*factor);
    if !transparent {
        // The combined artboard is white between authored sheets, as in MindMapCodec.Export.
        svg.push_str("<rect width=\"100%\" height=\"100%\" fill=\"#FFFFFF\"/>");
    }
    let mut y = 0.;
    for page in pages {
        svg.push_str(&format!("<g transform=\"translate(0 {y})\">"));
        svg.push_str(&page.svg);
        svg.push_str("</g>");
        y += page.height + 24.;
    }
    svg.push_str("</svg>");
    if format == "svg" {
        Ok(svg.into_bytes())
    } else {
        super::raster::render(&svg, format, o.scale)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use aexus_mind::Topic;
    fn options(format: &str, all_sheets: bool) -> Options<'_> {
        Options {
            format,
            dark: false,
            transparent: false,
            scale: 1.,
            all_sheets,
            render_code: false,
            branch: None,
        }
    }
    #[test]
    fn export_json_preserves_selected_sheet_resources_manifest_and_root_fields() {
        let mut book = Workbook::new(vec![
            Sheet::new("One", Topic::new("A")),
            Sheet::new("Two", Topic::new("B")),
        ]);
        book.resources
            .insert("resources/image.png".into(), "AQID".into());
        book.manifest
            .insert("foreign-manifest".into(), serde_json::json!({"a":42}));
        book.native_fields
            .insert("foreign".into(), serde_json::json!([1, 2]));
        let first = book.sheets[0].id.clone();
        book.metadata
            .insert("activeSheetId".into(), serde_json::json!(first));
        let all: Workbook =
            serde_json::from_slice(&export(&book, 1, options("json", true)).unwrap()).unwrap();
        assert_eq!(all, book);
        let one: Workbook =
            serde_json::from_slice(&export(&book, 1, options("json", false)).unwrap()).unwrap();
        assert_eq!(one.sheets.as_slice(), &book.sheets[1..]);
        assert_eq!(one.manifest, book.manifest);
        assert_eq!(one.native_fields, book.native_fields);
        assert_eq!(one.resources, book.resources);
        assert_eq!(one.metadata["activeSheetId"], book.sheets[1].id);
        assert_eq!(book.metadata["activeSheetId"], first);
    }
    #[test]
    fn streamed_xmind_file_preserves_the_selected_branch_scope() -> Result<()> {
        let selected = Sheet::blank_mind_map("Selected", "Selected root");
        let branch_id = selected.root.children[0].id.clone();
        let mut book = Workbook::new(vec![Sheet::new("Other", Topic::new("Other root")), selected]);
        book.resources.insert("resources/image.png".into(), "AQID".into());
        book.metadata.insert("activeSheetId".into(), serde_json::json!(book.sheets[0].id));
        let scoped_options = || Options {
            format: "xmind",
            dark: false,
            transparent: false,
            scale: 1.,
            all_sheets: false,
            render_code: false,
            branch: Some(branch_id.as_str()),
        };
        let expected = aexus_mind::read_xmind_bytes(&export(&book, 1, scoped_options())?)?;
        let directory = tempfile::tempdir()?;
        let path = directory.path().join("branch.xmind");

        write(&book, 1, scoped_options(), OutputTarget::New, &path)?;

        let actual = aexus_mind::read_xmind_file(&path)?;
        assert_eq!(actual, expected);
        assert_eq!(actual.sheets.len(), 1);
        assert_eq!(actual.sheets[0].root.id, branch_id);
        assert_eq!(actual.resources, book.resources);
        Ok(())
    }

    #[test]
    fn pdf_has_one_page_per_sheet_in_authored_order() {
        let book = Workbook::new(vec![
            Sheet::new("A", Topic::new("Alpha")),
            Sheet::new("B", Topic::new("Beta")),
        ]);
        let bytes = export(&book, 0, options("pdf", true)).unwrap();
        assert_eq!(
            lopdf::Document::load_mem(&bytes).unwrap().get_pages().len(),
            2
        );
        assert_eq!(
            lopdf::Document::load_mem(&export(&book, 1, options("pdf", false)).unwrap())
                .unwrap()
                .get_pages()
                .len(),
            1
        );
    }
}
