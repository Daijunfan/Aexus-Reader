use anyhow::{ensure, Context, Result};
use serde::Deserialize;
use serde_json::{json, Value};
use std::{
    collections::BTreeSet,
    fs,
    path::{Path, PathBuf},
};

pub(crate) const SCENES: &[&str] = &[
    "library-docs",
    "library-docs-list",
    "library-folder",
    "library-studysets",
    "library-studysets-list",
    "library-review",
    "library-empty",
    "library-backup",
    "library-versions",
    "library-trash",
    "document-reader",
    "document-reader-epub",
    "document-reader-epub-paged",
    "document-reader-epub-two-page",
    "document-reader-epub-appearance",
    "document-reader-epub-immersive",
    "document-reader-epub-immersive-writing",
    "document-reader-epub-immersive-recall",
    "document-reader-progress-preview",
    "document-reader-epub-progress-preview",
    "document-reader-horizontal",
    "document-reader-two-page",
    "document-reader-annotations",
    "document-reader-immersive",
    "document-reader-immersive-writing",
    "document-reader-immersive-recall",
    "document-reader-research",
    "document-reader-library",
    "document-reader-tabs-hidden",
    "document-reader-dimmed",
    "document-reader-annotations-hidden",
    "document-reader-annotations-visible",
    "document-reader-progress-hidden",
    "review-filters",
    "study-navigator",
    "export-page-selection-thumbnails",
    "review-source-card",
    "document-reader-drawer",
    "document-reader-thumbnails",
    "document-reader-bookmarks",
    "document-reader-excerpts",
    "document-reader-appearance",
    "document-reader-attach-study-set",
    "document-reader-attach-new-study-set",
    "document-reader-open-document",
    "document-reader-virtual-pdf-editor",
    "document-reader-excerpt-bar",
    "study-split",
    "study-split-inspector",
    "study-split-livecode",
    "mindmap-livecode",
    "study-excerpt-bar",
    "study-pen-box",
    "mindmap-detail",
    "outline",
    "card-editor",
    "review-deck",
    "review-card",
    "review-front",
    "study-drawer",
    "omni-search",
    "review-stats",
    "library-review-list",
    "study-split-doc-left",
    "study-split-doc-top",
    "study-split-map-top",
    "study-comparison",
    "research-drawer",
    "shortcut-hud",
    "appearance-panel",
    "review-back",
    "study-thumbnails",
    "study-annotations",
    "study-bookmarks",
    "study-excerpts",
    "study-pen-box-left",
    "library-review-selected",
    "library-review-list-selected",
    "library-review-session",
    "library-review-returned",
    "library-notebook-creation",
    "library-create-folder",
    "library-create-category",
    "library-create-subcategory",
    "library-new-study-set",
    "library-document-info",
    "library-study-set-info",
    "library-filter",
    "library-rename-folder",
    "library-edit-tags",
    "library-attach-documents",
    "library-move-folder",
    "review-settings",
    "review-statistics-panel",
    "review-generate-deck",
    "review-new-card",
    "review-rename-deck",
    "review-edit-card",
    "export-configuration-panel",
    "reader-pen-expanded-panel",
    "reader-pen-collapsed-panel",
    "reader-pen-toolbar",
    "reader-pen-tools-panel",
    "reader-reading-options",
    "mindmap-node-editor",
    "mindmap-cross-link-editor",
    "mindmap-frame-editor",
    "appearance-expanded-panel",
    "workspace-split-layout-panel",
    "study-quick-manage-panel",
    "study-attach-documents-panel",
    "page-jump-panel",
    "study-excerpt-palette",
    "mindmap-filter-panel",
    "outline-filter-panel",
    "library-settings",
    "mindmap-style-panel",
    "outline-sort-panel",
    "review-deck-selector-panel",
    "export-deck-picker-panel",
    "library-rename-document",
    "library-rename-study-set",
    "library-edit-study-set-tags",
    "library-edit-document-tags-batch",
    "library-edit-study-set-tags-batch",
    "library-move-documents",
    "library-move-study-sets",
    "library-new-subfolder",
    "library-filter-study-sets",
    "document-list-panel",
    "library-create-actions-panel",
    "library-review-options-panel",
    "reader-pen-options-overview-panel",
    "reader-pen-options-brush-panel",
    "reader-pen-options-rules-panel",
    "reader-pen-options-dock-panel",
    "reader-dock-panel",
    "reader-more-tools-panel",
    "reader-pen-width-panel",
    "reader-highlighter-width-panel",
    "reader-excerpt-overflow-panel",
    "reader-page-jump-panel",
    "reader-secondary-page-jump-panel",
    "mindmap-options-panel",
    "mindmap-hierarchy-panel",
    "mindmap-hierarchy-row-options-panel",
    "outline-expand-level-panel",
    "outline-more-panel",
    "outline-batch-color-panel",
    "card-review-actions-panel",
    "card-color-panel",
    "card-comment-actions-panel",
    "card-image-panel",
    "card-formula-panel",
    "card-hierarchy-panel",
    "card-more-panel",
];
pub(crate) const THEMES: &[&str] = &[
    "lightWhite",
    "warmParchment",
    "eyeCareGreen",
    "softGray",
    "darkBlack",
];
pub(crate) const SIDE_BY_SIDE: &[&str] = &[
    "study-split",
    "study-split-inspector",
    "study-split-livecode",
    "study-split-doc-left",
    "study-excerpt-bar",
    "study-excerpt-palette",
    "study-pen-box",
    "study-pen-box-left",
    "outline",
    "card-editor",
    "study-drawer",
    "study-navigator",
    "study-thumbnails",
    "study-bookmarks",
    "study-excerpts",
    "study-annotations",
    "omni-search",
    "research-drawer",
    "shortcut-hud",
    "appearance-panel",
    "appearance-expanded-panel",
    "workspace-split-layout-panel",
    "study-quick-manage-panel",
    "study-attach-documents-panel",
    "page-jump-panel",
    "document-list-panel",
];
pub(crate) const NATIVE_SURFACES: &[&str] = &[
    "library-context-menu",
    "document-context-menu",
    "folder-context-menu",
    "study-set-context-menu",
    "library-review-deck-context-menu",
    "library-tag-context-menu",
    "library-trash-context-menu",
    "document-tab-context-menu",
    "omni-search-result-context-menu",
    "study-set-title-context-menu",
    "workspace-pen-toolbox-context-menu",
    "reader-toc-context-menu",
    "reader-bookmark-context-menu",
    "reader-excerpt-context-menu",
    "mindmap-favorite-action-context-menu",
    "mindmap-hierarchy-context-menu",
    "mindmap-hierarchy-row-context-menu",
    "outline-context-menu",
    "card-tag-context-menu",
    "card-excerpt-context-menu",
    "card-comment-context-menu",
    "review-browser-card-context-menu",
    "review-card-context-menu",
    "review-deck-context-menu",
    "mindmap-context-menu",
    "document-import-panel",
    "package-import-panel",
    "card-image-file-panel",
    "export-save-panel",
    "document-settings-menu",
    "floating-study-pill-menu",
    "omni-search-filter-menu",
    "workspace-reader-tool-menu",
    "workspace-auto-excerpt-menu",
    "workspace-more-menu",
    "library-more-menu",
    "library-document-action-submenus",
    "library-study-set-action-submenus",
    "library-sidebar-navigation-menu",
    "library-folder-section-menu",
    "library-folder-import-menu",
    "library-batch-action-menus",
    "reader-page-controls-menu",
    "reader-tool-capsule-menu",
    "outline-color-submenu",
    "review-generate-deck-menus",
    "review-card-edit-menu",
    "review-queue-menu",
    "library-sort-menu",
];

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Capture {
    scene: String,
    theme: String,
    image_path: PathBuf,
    capture_evidence_version: Option<u32>,
    #[serde(rename = "imageSHA256")]
    image_sha256: Option<String>,
    top_left_sample_hex: Option<String>,
    sidebar_sample_hex: Option<String>,
    stage_sample_hex: Option<String>,
    point_width: i64,
    point_height: i64,
    pixel_width: i64,
    pixel_height: i64,
    scale_factor: f64,
    non_uniform_pixel_ratio: f64,
    elements: Vec<Frame>,
    issues: Vec<String>,
    pane_arrangement: Option<String>,
    top_delta_pt: Option<f64>,
    left_delta_pt: Option<f64>,
    active_route: Option<Value>,
    #[serde(rename = "activeDocumentID")]
    active_document_id: Option<String>,
    #[serde(rename = "activeReviewDeckID")]
    active_review_deck_id: Option<String>,
    is_mind_map_visible: Option<bool>,
}

#[derive(Deserialize)]
struct Frame {
    x: f64,
    y: f64,
    width: f64,
    height: f64,
}

fn expected(values: &[String], known: &[&str]) -> Result<Vec<String>> {
    if values.is_empty() || values == ["all"] {
        return Ok(known.iter().map(|s| (*s).to_owned()).collect());
    }
    for key in values {
        ensure!(
            known.contains(&key.as_str()),
            "unknown matrix selector {key}"
        );
    }
    Ok(values.to_vec())
}

fn sidecars(root: &Path) -> Result<Vec<PathBuf>> {
    ensure!(
        root.is_dir(),
        "snapshot directory does not exist: {}",
        root.display()
    );
    let mut stack = vec![root.to_owned()];
    let mut found = Vec::new();
    while let Some(directory) = stack.pop() {
        for entry in fs::read_dir(directory)? {
            let file = entry?;
            let filename = file.file_name();
            let name = filename.to_string_lossy();
            if name.starts_with('.') {
                continue;
            }
            let kind = file.file_type()?;
            if kind.is_dir() {
                stack.push(file.path());
            } else if kind.is_file() && name.ends_with(".bounds.json") {
                found.push(file.path());
            }
        }
    }
    found.sort();
    Ok(found)
}

fn route(c: &Capture) -> Result<()> {
    let scene = c.scene.as_str();
    let route = c.active_route.as_ref().unwrap_or(&Value::Null);
    let kind = route["kind"].as_str().unwrap_or_default();
    let library = scene.starts_with("library-") && scene != "library-review-session";
    let doc = scene == "document-reader" || scene.starts_with("document-reader-");
    let review = scene.starts_with("review-")
        || matches!(
            scene,
            "library-review-session" | "export-configuration-panel" | "export-deck-picker-panel"
        );
    if doc {
        let id = route
            .pointer("/documentReader/documentID")
            .and_then(Value::as_str)
            .or_else(|| {
                (kind == "document")
                    .then(|| route["documentId"].as_str())
                    .flatten()
            });
        ensure!(
            id.is_some_and(|s| !s.is_empty()) && id == c.active_document_id.as_deref(),
            "document route does not match mounted document"
        );
    } else if review {
        let id = route
            .pointer("/reviewDeck/deckID")
            .and_then(Value::as_str)
            .or_else(|| {
                (kind == "review")
                    .then(|| route["studySetId"].as_str())
                    .flatten()
            });
        ensure!(
            id.is_some_and(|s| !s.is_empty()) && id == c.active_review_deck_id.as_deref(),
            "review route does not match mounted deck"
        );
    } else if library {
        ensure!(
            route["library"].is_object() || kind == "library",
            "missing library route"
        );
    }
    if doc || library {
        ensure!(
            c.active_review_deck_id.is_none(),
            "unexpected review deck on this route"
        );
    }
    if doc || review || library {
        ensure!(
            c.is_mind_map_visible == Some(false),
            "non-study capture must record hidden mind map"
        );
    }
    Ok(())
}

fn validate(c: &Capture, file: &Path) -> Result<bool> {
    ensure!(
        c.issues.is_empty(),
        "capture reported {}",
        c.issues.join(", ")
    );
    route(c)?;
    ensure!(
        c.scale_factor.is_finite() && c.scale_factor >= 2.0,
        "scale is below 2x"
    );
    ensure!(
        [c.pixel_width, c.pixel_height, c.point_width, c.point_height]
            .into_iter()
            .all(|n| n > 0),
        "invalid image dimensions"
    );
    for (pt, px) in [
        (c.point_width, c.pixel_width),
        (c.point_height, c.pixel_height),
    ] {
        ensure!(
            (pt as f64 * c.scale_factor - px as f64).abs() <= 1.0,
            "point and pixel dimensions disagree"
        );
    }
    ensure!(
        c.non_uniform_pixel_ratio.is_finite() && c.non_uniform_pixel_ratio > 0.005,
        "recorded capture is blank or nearly uniform"
    );
    ensure!(
        c.elements.iter().all(|f| [f.x, f.y, f.width, f.height]
            .into_iter()
            .all(f64::is_finite)
            && f.width >= 0.
            && f.height >= 0.),
        "invalid element bounds"
    );
    let s = c.scene.as_str();
    let arrangement = if matches!(s, "study-split-doc-top" | "study-split-map-top") {
        Some(("stacked", c.left_delta_pt))
    } else if SIDE_BY_SIDE.contains(&s)
        || ["reader-", "outline-", "card-"]
            .iter()
            .any(|p| s.starts_with(p))
    {
        Some(("side-by-side", c.top_delta_pt))
    } else {
        None
    };
    if let Some((layout, delta)) = arrangement {
        ensure!(
            c.pane_arrangement.as_deref() == Some(layout),
            "incorrect pane arrangement"
        );
        ensure!(
            delta.is_some_and(|v| v.is_finite() && v.abs() <= 0.5),
            "split seam exceeds 0.5 pt or was not measured"
        );
    }
    let base = file.parent().context("snapshot parent missing")?;
    let original = &c.image_path;
    let raw = original.to_string_lossy();
    let basename = raw
        .rsplit(['/', '\\'])
        .next()
        .filter(|s| !s.is_empty())
        .context("missing PNG filename")?;
    let local = base.join(basename);
    let relative = base.join(original);
    let path = if local.is_file() {
        local
    } else if !original.is_absolute() && relative.is_file() {
        relative
    } else {
        original.clone()
    };
    let bytes = fs::read(&path).with_context(|| format!("read {}", path.display()))?;
    let digest_bound = c.capture_evidence_version.is_some() || c.image_sha256.is_some();
    if digest_bound {
        ensure!(
            c.capture_evidence_version == Some(1),
            "unsupported capture evidence version"
        );
        let hash = c
            .image_sha256
            .as_deref()
            .context("capture has no PNG SHA-256")?;
        ensure!(
            hash.len() == 64 && hash.eq_ignore_ascii_case(&aexus_core::sha256_hex(&bytes)),
            "PNG SHA-256 disagrees with the capture sidecar"
        );
    }
    let image = image::load_from_memory_with_format(&bytes, image::ImageFormat::Png)
        .with_context(|| format!("cannot decode {}", path.display()))?
        .into_rgba8();
    ensure!(
        i64::from(image.width()) == c.pixel_width && i64::from(image.height()) == c.pixel_height,
        "PNG and sidecar dimensions disagree"
    );
    let measurement = crate::scene_cli::capture_frame::pixel_evidence(
        &image,
        c.point_width as f64,
        c.point_height as f64,
    );
    ensure!(
        measurement.ratio > 0.005,
        "decoded PNG fails the native non-uniformity threshold"
    );
    if digest_bound {
        ensure!(
            !c.elements.is_empty(),
            "capture has no measured element bounds"
        );
        ensure!(
            (c.non_uniform_pixel_ratio - measurement.ratio).abs() < 0.0000001,
            "PNG sampling grid disagrees with the capture sidecar"
        );
        for (label, color, actual) in [
            (
                "top-left",
                c.top_left_sample_hex.as_deref(),
                measurement.top_left,
            ),
            (
                "sidebar",
                c.sidebar_sample_hex.as_deref(),
                measurement.sidebar,
            ),
            ("stage", c.stage_sample_hex.as_deref(), measurement.stage),
        ] {
            ensure!(
                color.is_some_and(|value| value.eq_ignore_ascii_case(&actual)),
                "PNG {label} sample disagrees with the capture sidecar"
            );
        }
    }
    Ok(digest_bound)
}

pub(super) fn audit(directory: &Path, scenes: &[String], themes: &[String]) -> Result<Value> {
    let scenes = expected(scenes, SCENES)?;
    let themes = expected(themes, THEMES)?;
    let mut expected = BTreeSet::new();
    for scene in &scenes {
        for theme in &themes {
            expected.insert(format!("{scene}__{theme}"));
        }
    }
    let mut seen = BTreeSet::new();
    let mut duplicates = BTreeSet::new();
    let mut issues = Vec::new();
    let mut validated = 0;
    let mut legacy = Vec::new();
    let mut unreported_scope = Vec::new();
    let mut native_receipts = 0;
    for file in sidecars(directory)? {
        let parsed: Result<(Value, Capture)> = (|| {
            let raw: Value = serde_json::from_reader(fs::File::open(&file)?)?;
            let capture = Capture::deserialize(&raw)?;
            Ok((raw, capture))
        })();
        let (raw, c) = match parsed {
            Ok(pair) => pair,
            Err(e) => {
                issues.push(format!("{}: {e}", file.display()));
                continue;
            }
        };
        let key = format!("{}__{}", c.scene, c.theme);
        if !expected.contains(&key) {
            continue;
        }
        if !seen.insert(key.clone()) {
            duplicates.insert(key);
            continue;
        }
        let result = crate::scene_cli::capture_frame::validate_capture_chrome(&raw)
            .and_then(|()| {
                let bound = validate(&c, &file)?;
                ensure!(bound || (raw.get("windowChrome").is_none() && raw.get("captureScope").is_none()),
                    "native capture receipt is missing its PNG digest");
                Ok(bound)
            });
        match result {
            Ok(digest_bound) => {
                validated += 1;
                if raw.get("windowChrome").is_some() { native_receipts += 1; }
                if raw.get("captureScope").is_none() { unreported_scope.push(key.clone()); }
                if !digest_bound {
                    legacy.push(key);
                }
            }
            Err(error) => issues.push(format!("{key}: {error:#}")),
        }
    }
    let missing: Vec<_> = expected.difference(&seen).collect();
    Ok(
        json!({"passed":!expected.is_empty()&&missing.is_empty()&&duplicates.is_empty()&&issues.is_empty(),"directory":directory,"expectedCaptureCount":expected.len(),"validatedCaptureCount":validated,"digestVerifiedCaptureCount":validated-legacy.len(),"legacyCapturesWithoutDigest":legacy,
        "windowChromeReceiptCount":native_receipts,"capturesWithoutReportedScope":unreported_scope,
        "missingCaptures":missing,"duplicateCaptures":duplicates,"issues":issues,"uncapturedNativeSurfaces":NATIVE_SURFACES,"scope":"Scene/theme coverage, decoded PNG grid, dimensions, source observations, bounds and split seams. Native-window receipts are checked against merged roles, identifiers, logical bounds and actionable controls. Versioned captures also verify the entire PNG SHA-256 and three spatial samples. Historical sidecars without a digest are listed separately."}),
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::scene_cli::capture_frame::pixel_evidence;
    use image::{DynamicImage, ImageFormat, Rgba, RgbaImage};
    use std::io::Cursor;

    #[test]
    fn same_size_image_swap_fails_even_when_all_sampled_pixels_are_equal() -> Result<()> {
        let root = tempfile::tempdir()?;
        let path = root.path().join("frame.png");
        let side = root.path().join("frame.bounds.json");
        let mut image = RgbaImage::from_fn(80, 60, |x, _| {
            if x < 40 {
                Rgba([0, 0, 0, 255])
            } else {
                Rgba([255, 255, 255, 255])
            }
        });
        let encode = |image: &RgbaImage| -> Result<Vec<u8>> {
            let mut bytes = Cursor::new(Vec::new());
            DynamicImage::ImageRgba8(image.clone()).write_to(&mut bytes, ImageFormat::Png)?;
            Ok(bytes.into_inner())
        };
        let bytes = encode(&image)?;
        let evidence = pixel_evidence(&image, 40., 30.);
        let capture: Capture = serde_json::from_value(json!({
            "scene":"matrix-unit", "theme":"lightWhite","imagePath":path,
            "pointWidth":40,"pointHeight":30,"pixelWidth":80,"pixelHeight":60,"scaleFactor":2,
            "elements":[{"x":0,"y":0,"width":40,"height":30}],"issues":[],
            "captureEvidenceVersion":1,"imageSHA256":aexus_core::sha256_hex(&bytes),
            "nonUniformPixelRatio":evidence.ratio,"topLeftSampleHex":evidence.top_left,
            "sidebarSampleHex":evidence.sidebar,"stageSampleHex":evidence.stage
        }))?;
        fs::write(&path, &bytes)?;
        assert!(validate(&capture, &side)?);
        image.put_pixel(1, 1, Rgba([100, 101, 102, 255]));
        fs::write(&path, encode(&image)?)?;
        assert!(validate(&capture, &side)
            .unwrap_err()
            .to_string()
            .contains("SHA-256"));
        Ok(())
    }
}
