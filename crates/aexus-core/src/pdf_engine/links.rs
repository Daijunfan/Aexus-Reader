//! PDF link annotation extraction in normalized upper-left display coordinates.

use super::{geometry_config, with_pdf_page_work, PdfExportWork};
use anyhow::{anyhow, Result};
use pdfium_render::prelude::{PdfAction, PdfPage};
use serde::{Deserialize, Serialize};
use std::path::Path;

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PdfPageLink {
    /// Normalized [0, 1] upper-left coordinates matching rendered bitmap and text spans.
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub uri: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub target_page: Option<i32>,
}

/// Validates external document hyperlinks, accepting only http(s) and mailto targets.
pub(crate) fn safe_external_url(raw: &str) -> Option<String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() || trimmed.bytes().any(|b| b.is_ascii_control()) {
        return None;
    }
    let lower = trimmed.to_ascii_lowercase();
    if let Some(rest) = lower
        .strip_prefix("https://")
        .or_else(|| lower.strip_prefix("http://"))
    {
        let authority = rest.split(['/', '?', '#']).next().unwrap_or("");
        if authority.is_empty() || authority.bytes().any(|b| b.is_ascii_whitespace()) {
            return None;
        }
        return Some(trimmed.to_owned());
    }
    if let Some(rest) = lower.strip_prefix("mailto:") {
        if rest.trim().is_empty() {
            return None;
        }
        return Some(trimmed.to_owned());
    }
    None
}

pub(super) fn page_links(page: &PdfPage<'_>) -> Result<Vec<PdfPageLink>> {
    let (width, height, config) = geometry_config(page);
    let mut out = Vec::new();
    for link in page.links().iter() {
        let Ok(bounds) = link.rect() else {
            continue;
        };
        let (uri, mut target_page) = match link.action() {
            Some(PdfAction::Uri(action)) => (
                action.uri().ok().and_then(|u| safe_external_url(&u)),
                None,
            ),
            Some(PdfAction::LocalDestination(action)) => (
                None,
                action
                    .destination()
                    .ok()
                    .and_then(|dest| dest.page_index().ok())
                    .map(i32::from),
            ),
            _ => (None, None),
        };
        if uri.is_none() && target_page.is_none() {
            target_page = link
                .destination()
                .and_then(|dest| dest.page_index().ok())
                .map(i32::from);
        }
        if uri.is_none() && target_page.is_none() {
            continue;
        }
        let mut xs = [0; 4];
        let mut ys = [0; 4];
        let mut ok = true;
        for (i, (x, y)) in [
            (bounds.left(), bounds.bottom()),
            (bounds.left(), bounds.top()),
            (bounds.right(), bounds.top()),
            (bounds.right(), bounds.bottom()),
        ]
        .into_iter()
        .enumerate()
        {
            match page.points_to_pixels(x, y, &config) {
                Ok((px, py)) => {
                    xs[i] = px.clamp(0, width);
                    ys[i] = py.clamp(0, height);
                }
                Err(_) => {
                    ok = false;
                    break;
                }
            }
        }
        if !ok {
            continue;
        }
        let (left, right) = xs
            .into_iter()
            .fold((i32::MAX, i32::MIN), |(mn, mx), v| (mn.min(v), mx.max(v)));
        let (top, bottom) = ys
            .into_iter()
            .fold((i32::MAX, i32::MIN), |(mn, mx), v| (mn.min(v), mx.max(v)));
        if right <= left || bottom <= top {
            continue;
        }
        out.push(PdfPageLink {
            x: f64::from(left) / f64::from(width),
            y: f64::from(top) / f64::from(height),
            width: f64::from(right - left) / f64::from(width),
            height: f64::from(bottom - top) / f64::from(height),
            uri,
            target_page,
        });
    }
    Ok(out)
}

/// Extracts clickable PDF link annotations (external URIs and internal destinations) for one page.
pub fn extract_pdf_page_links(path: &Path, page_index: i32) -> Result<Vec<PdfPageLink>> {
    super::render_cache::page_links(path, page_index, || {
        with_pdf_page_work(path, page_index, &PdfExportWork::default(), move |page, _, _| {
            page_links(page).map_err(|e| anyhow!("extract PDF links: {e}"))
        })
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::pdf_engine::pdfium_available;
    use std::io::Write;

    #[test]
    fn safe_external_url_filters_schemes() {
        assert_eq!(
            safe_external_url(" https://www.huntress.com/blog/edr "),
            Some("https://www.huntress.com/blog/edr".to_owned())
        );
        assert_eq!(
            safe_external_url("HTTP://Example.com/path?a=1#top"),
            Some("HTTP://Example.com/path?a=1#top".to_owned())
        );
        assert_eq!(
            safe_external_url("mailto:test@example.com"),
            Some("mailto:test@example.com".to_owned())
        );
        assert_eq!(safe_external_url("javascript:alert(1)"), None);
        assert_eq!(safe_external_url("data:text/html,hi"), None);
        assert_eq!(safe_external_url("file:///etc/passwd"), None);
        assert_eq!(safe_external_url("https://"), None);
        assert_eq!(safe_external_url("https://bad\nurl.com"), None);
    }

    fn build_two_page_link_pdf() -> Vec<u8> {
        let objects: Vec<&str> = vec![
            "1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n",
            "2 0 obj\n<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>\nendobj\n",
            "3 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 600 800] /Annots [5 0 R 6 0 R 7 0 R] >>\nendobj\n",
            "4 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 600 800] >>\nendobj\n",
            "5 0 obj\n<< /Type /Annot /Subtype /Link /Rect [60 680 360 720] /A << /S /URI /URI (https://www.huntress.com/blog/edr) >> >>\nendobj\n",
            "6 0 obj\n<< /Type /Annot /Subtype /Link /Rect [60 600 300 640] /A << /S /GoTo /D [4 0 R /Fit] >> >>\nendobj\n",
            "7 0 obj\n<< /Type /Annot /Subtype /Link /Rect [60 520 300 560] /A << /S /URI /URI (javascript:alert(1)) >> >>\nendobj\n",
        ];
        let mut pdf = b"%PDF-1.4\n".to_vec();
        let mut offsets = vec![0usize];
        for obj in &objects {
            offsets.push(pdf.len());
            pdf.extend_from_slice(obj.as_bytes());
        }
        let xref_offset = pdf.len();
        pdf.extend_from_slice(format!("xref\n0 {}\n0000000000 65535 f \n", offsets.len()).as_bytes());
        for off in offsets.iter().skip(1) {
            pdf.extend_from_slice(format!("{off:010} 00000 n \n").as_bytes());
        }
        pdf.extend_from_slice(
            format!(
                "trailer\n<< /Size {} /Root 1 0 R >>\nstartxref\n{xref_offset}\n%%EOF\n",
                offsets.len()
            )
            .as_bytes(),
        );
        pdf
    }

    #[test]
    fn extracts_uri_and_internal_links_and_drops_unsafe_schemes() -> Result<()> {
        if !pdfium_available() {
            return Ok(());
        }
        let path = std::env::temp_dir().join(format!(
            "aexus_pdf_links_test_{}.pdf",
            std::process::id()
        ));
        {
            let mut file = std::fs::File::create(&path)?;
            file.write_all(&build_two_page_link_pdf())?;
        }
        let links = extract_pdf_page_links(&path, 0);
        let _ = std::fs::remove_file(&path);
        let links = links?;
        assert_eq!(links.len(), 2, "unsafe javascript link must be omitted");
        let ext = links
            .iter()
            .find(|l| l.uri.as_deref() == Some("https://www.huntress.com/blog/edr"))
            .expect("external URI link extracted");
        assert!((ext.x - 0.1).abs() < 0.02);
        assert!((ext.y - 0.1).abs() < 0.02);
        assert!((ext.width - 0.5).abs() < 0.02);
        assert!((ext.height - 0.05).abs() < 0.02);
        let internal = links
            .iter()
            .find(|l| l.target_page == Some(1))
            .expect("internal GoTo page 2 link extracted");
        assert!((internal.y - 0.2).abs() < 0.02);
        Ok(())
    }
}
