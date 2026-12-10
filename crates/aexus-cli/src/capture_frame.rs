use anyhow::{ensure, Context, Result};
use serde_json::{json, Value};
use std::{
    fs,
    io::Write,
    path::{Path, PathBuf},
};

pub(crate) struct PixelEvidence {
    pub(crate) ratio: f64,
    pub(crate) top_left: String,
    pub(crate) sidebar: String,
    pub(crate) stage: String,
}

pub(crate) fn pixel_evidence(pixels: &image::RgbaImage, width: f64, height: f64) -> PixelEvidence {
    let (pw, ph) = pixels.dimensions();
    let sample = |x: f64, y: f64| {
        let px = (x * f64::from(pw) / width).round() as u32;
        let py = (y * f64::from(ph) / height).round() as u32;
        let p = pixels.get_pixel(px.min(pw - 1), py.min(ph - 1));
        format!("#{:02X}{:02X}{:02X}", p[0], p[1], p[2])
    };
    let base = pixels.get_pixel(2.min(pw - 1), 2.min(ph - 1));
    let mut observed = 0_u32;
    let mut changed = 0_u32;
    for y in (0..ph).step_by((ph / 30).max(1) as usize) {
        for x in (0..pw).step_by((pw / 40).max(1) as usize) {
            let p = pixels.get_pixel(x, y);
            let delta: u16 = (0..3).map(|i| u16::from(p[i].abs_diff(base[i]))).sum();
            observed += 1;
            changed += u32::from(delta >= 6);
        }
    }
    PixelEvidence {
        ratio: ((f64::from(changed) / f64::from(observed)) * 1000.).round() / 1000.,
        top_left: sample(4., 4.),
        sidebar: sample(110., height * 0.55),
        stage: sample(width * 0.72, height * 0.85),
    }
}

#[derive(serde::Serialize, serde::Deserialize)]
struct PairState {
    next: [String; 2],
    previous: [Option<String>; 2],
}

fn existing(path: &Path) -> Result<Option<Vec<u8>>> {
    match fs::symlink_metadata(path) {
        Ok(metadata) => {
            ensure!(
                metadata.is_file(),
                "snapshot output is not a regular file: {}",
                path.display()
            );
            Ok(Some(fs::read(path)?))
        }
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(None),
        Err(e) => Err(e.into()),
    }
}

fn staged(path: &Path, bytes: &[u8]) -> Result<tempfile::NamedTempFile> {
    let mut file =
        tempfile::NamedTempFile::new_in(path.parent().context("missing output directory")?)?;
    file.write_all(bytes)?;
    file.as_file().sync_all()?;
    Ok(file)
}

fn backup_path(journal: &Path, index: usize) -> PathBuf {
    journal.join(if index == 0 {
        "previous.png"
    } else {
        "previous.json"
    })
}

fn remove_if_present(path: &Path) -> Result<()> {
    match fs::remove_file(path) {
        Ok(()) => Ok(()),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(()),
        Err(e) => Err(e.into()),
    }
}

fn clear_journal(path: &Path) -> Result<()> {
    // Only remove files created by this writer, never unknown directory entries.
    for item in fs::read_dir(path)? {
        let item = item?;
        ensure!(
            item.file_type()?.is_file()
                && ["previous.png", "previous.json", "pair.json"]
                    .iter()
                    .any(|name| item.file_name() == *name),
            "unexpected entry in snapshot journal {}",
            path.display()
        );
    }
    for name in ["previous.png", "previous.json", "pair.json"] {
        remove_if_present(&path.join(name))?;
    }
    fs::remove_dir(path)?;
    Ok(())
}

/// The sidecar is the commit marker. It is withdrawn before changing the PNG and
/// is the last file restored, including after an interrupted previous invocation.
fn recover(journal: &Path, targets: [&Path; 2]) -> Result<()> {
    ensure!(
        fs::symlink_metadata(journal)?.is_dir(),
        "invalid snapshot recovery directory"
    );
    if fs::read_dir(journal)?.next().is_none() {
        fs::remove_dir(journal)?;
        return Ok(());
    }
    let manifest = journal.join("pair.json");
    let state: PairState = serde_json::from_reader(fs::File::open(&manifest)?)?;
    let mut current = [None, None];
    for (i, path) in targets.iter().enumerate() {
        current[i] = existing(path)?.as_deref().map(aexus_core::sha256_hex);
    }
    if (0..2).all(|i| current[i].as_deref() == Some(state.next[i].as_str()))
        || current == state.previous
    {
        clear_journal(journal)?;
        return Ok(());
    }
    for (i, observed) in current.iter().enumerate() {
        ensure!(
            observed.is_none()
                || observed == &state.previous[i]
                || observed.as_deref() == Some(state.next[i].as_str()),
            "snapshot target changed independently; preserved recovery files at {}",
            journal.display()
        );
    }
    // Read and verify the two backups before disturbing either live target.
    let mut prior = [None, None];
    for (i, expected) in state.previous.iter().enumerate() {
        if let Some(hash) = expected {
            let bytes = fs::read(backup_path(journal, i))?;
            ensure!(
                aexus_core::sha256_hex(&bytes) == *hash,
                "damaged snapshot backup at {}",
                journal.display()
            );
            prior[i] = Some(staged(targets[i], &bytes)?);
        }
    }
    remove_if_present(targets[1])?;
    for (i, file) in prior.into_iter().enumerate() {
        if let Some(file) = file {
            file.persist(targets[i])?;
        } else {
            remove_if_present(targets[i])?;
        }
    }
    clear_journal(journal)?;
    Ok(())
}

fn publish_pair(
    png: &Path,
    bounds: &Path,
    pixels: &[u8],
    sidecar: &[u8],
    png_hash: &str,
) -> Result<()> {
    let targets = [png, bounds];
    let new_png = staged(png, pixels)?;
    let new_bounds = staged(bounds, sidecar)?;
    let lock_dir = dirs::cache_dir()
        .unwrap_or_else(std::env::temp_dir)
        .join("Aexus-Reader");
    fs::create_dir_all(&lock_dir)?;
    let guard = fs::OpenOptions::new()
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .open(lock_dir.join("snapshot-publish.lock"))?;
    guard
        .lock()
        .context("unable to acquire snapshot publication lock")?;
    // Derive one stable location from both canonical output paths. The platform
    // kernel releases the advisory lock even when a writer exits unexpectedly.
    let identity = serde_json::to_vec(&targets)?;
    let journal = png.parent().context("missing PNG parent")?.join(format!(
        ".aexus-frame-{}.pending",
        aexus_core::sha256_hex(&identity)
    ));
    if journal.try_exists()? {
        recover(&journal, targets)?;
    }
    let mut state = PairState {
        next: [png_hash.to_owned(), aexus_core::sha256_hex(sidecar)],
        previous: [None, None],
    };
    let preparation = tempfile::tempdir_in(png.parent().context("missing PNG parent")?)?;
    for (i, path) in targets.iter().enumerate() {
        if let Some(bytes) = existing(path)? {
            state.previous[i] = Some(aexus_core::sha256_hex(&bytes));
            let backup = backup_path(preparation.path(), i);
            staged(&backup, &bytes)?.persist(&backup)?;
        }
    }
    let record = preparation.path().join("pair.json");
    staged(&record, &serde_json::to_vec(&state)?)?.persist(&record)?;
    fs::rename(preparation.path(), &journal)?;
    let publication = (|| -> Result<()> {
        remove_if_present(bounds)?;
        new_png.persist(png)?;
        new_bounds.persist_noclobber(bounds)?;
        Ok(())
    })();
    if let Err(error) = publication {
        recover(&journal, targets).with_context(|| {
            format!(
                "publishing snapshot failed: {error:#}; recovery journal: {}",
                journal.display()
            )
        })?;
        return Err(error);
    }
    clear_journal(&journal).with_context(|| {
        format!(
            "capture published; cleanup pending at {}",
            journal.display()
        )
    })?;
    Ok(())
}

fn output_path(path: &Path) -> Result<PathBuf> {
    let name = path.file_name().context("capture output has no filename")?;
    let parent = path
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or(Path::new("."));
    fs::create_dir_all(parent)?;
    Ok(parent.canonicalize()?.join(name))
}

#[derive(Clone, Copy)]
struct Rect {
    left: f64,
    top: f64,
    right: f64,
    bottom: f64,
}

impl Rect {
    fn read(element: &Value) -> Result<Self> {
        let number = |key: &str| {
            element[key].as_f64().filter(|n| n.is_finite())
                .with_context(|| format!("missing finite element {key}"))
        };
        let left = number("x")?;
        let top = number("y")?;
        let width = number("width")?;
        let height = number("height")?;
        ensure!(width >= 0.0 && height >= 0.0, "negative element dimensions");
        Ok(Self { left, top, right: left + width, bottom: top + height })
    }

    fn overlaps(self, other: Self) -> bool {
        self.right.min(other.right) - self.left.max(other.left) > 0.25
            && self.bottom.min(other.bottom) - self.top.max(other.top) > 0.25
    }

    fn union(self, other: Self) -> Self {
        Self { left: self.left.min(other.left), top: self.top.min(other.top),
            right: self.right.max(other.right), bottom: self.bottom.max(other.bottom) }
    }

    fn agrees(self, other: Self) -> bool {
        [(self.left, other.left), (self.top, other.top), (self.right, other.right),
         (self.bottom, other.bottom)].iter().all(|(a, b)| (a - b).abs() <= 0.25)
    }
}

fn native_role(id: &str) -> Option<&'static str> {
    match id {
        "macos.close" | "macos.minimize" | "macos.zoom" => Some("nativeWindowButton"),
        "macos.trafficLights" => Some("trafficLights"),
        _ => None,
    }
}

fn control_role(role: &str) -> bool {
    matches!(role, "button" | "input" | "textarea" | "select" | "summary" | "tab" |
        "checkbox" | "combobox" | "link" | "menuitem" | "menuitemcheckbox" | "menuitemradio" |
        "radio" | "slider" | "spinbutton" | "switch" | "textbox")
}

/// Inspect exactly the receipt and measured bounds serialized alongside this frame.
/// Old hosts lack captureScope/windowChrome and provide no native-window evidence.
pub(crate) fn validate_capture_chrome(geometry: &Value) -> Result<()> {
    let scope = geometry.get("captureScope");
    if let Some(scope) = scope {
        ensure!(matches!(scope.as_str(), Some("window" | "content")), "unknown receipt captureScope");
        if let Some(requested) = geometry.get("requestedCaptureScope") {
            ensure!(requested == scope, "requested and actual capture scopes disagree");
        }
    }
    let Some(chrome) = geometry.get("windowChrome") else {
        ensure!(scope.and_then(Value::as_str) != Some("window"), "window receipt has no windowChrome");
        if scope.and_then(Value::as_str) == Some("content") {
            ensure!(!geometry["elements"].as_array().into_iter().flatten().any(|el|
                native_role(el["identifier"].as_str().unwrap_or_default()).is_some()
                || matches!(el["role"].as_str(), Some("nativeWindowButton" | "trafficLights"))),
                "content bounds contain native-window elements");
        }
        return Ok(());
    };
    ensure!(scope.and_then(Value::as_str) != Some("content")
        && geometry["requestedCaptureScope"] != "content", "content frame supplied window chrome");
    let platform = chrome["platform"].as_str().filter(|s| !s.is_empty()).context("missing windowChrome platform")?;
    let decorated = chrome["decorated"].as_bool().context("missing windowChrome decorated flag")?;
    ensure!(chrome["windowVisible"].is_boolean(), "missing windowChrome visibility");
    if platform == "macos" {
        ensure!(chrome["keyWindow"].is_boolean(), "missing AppKit keyWindow state");
    }
    let native = chrome["elements"].as_array().context("missing windowChrome elements")?;
    ensure!((platform == "macos" && decorated) || native.is_empty(),
        "unexpected native buttons for platform {platform} decorated={decorated}");
    let all = geometry["elements"].as_array().context("missing scene elements")?;
    ensure!(geometry["elementCount"].as_u64() == Some(all.len() as u64), "incorrect merged elementCount");
    let width = geometry["pointWidth"].as_f64().context("missing pointWidth")?;
    let height = geometry["pointHeight"].as_f64().context("missing pointHeight")?;
    let states = chrome.get("controlStates").map(|value| value.as_array().context("invalid native controlStates")).transpose()?;
    let mut buttons = Vec::new();
    let mut group = None;
    let mut ids = std::collections::BTreeSet::new();
    for item in native {
        let id = item["identifier"].as_str().context("missing native identifier")?;
        let role = native_role(id).with_context(|| format!("unknown native identifier {id}"))?;
        ensure!(ids.insert(id) && item["role"] == role && item["label"].is_string(), "invalid or duplicate native element {id}");
        ensure!(item.get("id").is_none_or(|alias| alias == id), "conflicting native id for {id}");
        let mut occurrences = all.iter().filter(|el| el["identifier"] == id || el["id"] == id);
        ensure!(occurrences.next() == Some(item) && occurrences.next().is_none(),
            "native element {id} missing, duplicated or inconsistent in merged bounds");
        let rect = Rect::read(item)?;
        ensure!(rect.right > rect.left && rect.bottom > rect.top && rect.right.is_finite() && rect.bottom.is_finite(),
            "invalid logical bounds for native element {id}");
        if role == "trafficLights" {
            group = Some((item, rect));
        } else {
            // AppKit content-view coordinates and WKWebView coordinates can differ.
            // Use the same projected rectangle that the host actually rasterized for DOM collisions.
            let pixel_rect = if let Some(states) = states {
                let mut matches = states.iter().filter(|s| s["identifier"] == id);
                let state = matches.next().with_context(|| format!("missing control state for {id}"))?;
                ensure!(matches.next().is_none() && state["status"] == "drawn"
                    && rect.agrees(Rect::read(&state["bounds"])?), "inconsistent measured state for {id}");
                Rect::read(&state["webViewBounds"])?
            } else { rect };
            ensure!(pixel_rect.right > pixel_rect.left && pixel_rect.bottom > pixel_rect.top &&
                pixel_rect.right.is_finite() && pixel_rect.bottom.is_finite() &&
                pixel_rect.right > 0.0 && pixel_rect.bottom > 0.0 &&
                pixel_rect.left < width && pixel_rect.top < height, "native element {id} has no pixels in this capture");
            buttons.push((id, rect, pixel_rect));
        }
    }
    if let Some(states) = states {
        for state in states.iter().filter(|s| s["status"] == "drawn") {
            let id = state["identifier"].as_str().context("drawn window control has no identifier")?;
            ensure!(native_role(id) == Some("nativeWindowButton") && ids.contains(id), "drawn control {id} absent from measured elements");
        }
    }
    for el in all {
        let id = el["identifier"].as_str().unwrap_or_default();
        let alias = el["id"].as_str().unwrap_or_default();
        if native_role(id).is_some() || native_role(alias).is_some()
            || matches!(el["role"].as_str(), Some("nativeWindowButton" | "trafficLights")) {
            ensure!(ids.contains(id), "element {id} is absent from the native receipt");
            continue;
        }
        if !buttons.is_empty() && control_role(el["role"].as_str().unwrap_or_default()) {
            let control = Rect::read(el)?;
            for (button, _, rect) in &buttons {
                ensure!(!rect.overlaps(control), "native window button {button} overlaps actionable control {id}");
            }
        }
    }
    for (i, (id, _, rect)) in buttons.iter().enumerate() {
        for (other_id, _, other) in &buttons[i + 1..] {
            ensure!(!rect.overlaps(*other), "native window buttons {id} and {other_id} overlap");
        }
    }
    let union = buttons.iter().map(|(_, rect, _)| *rect).reduce(Rect::union);
    match (group, union) {
        (Some((item, measured)), Some(union)) => {
            ensure!(measured.agrees(union), "trafficLights bounds disagree with the measured buttons");
            ensure!(geometry["keyRegions"]["trafficLights"] == *item, "trafficLights key region disagrees with receipt");
        }
        (None, None) => ensure!(geometry["keyRegions"].get("trafficLights").is_none(), "unmeasured trafficLights key region"),
        _ => anyhow::bail!("trafficLights group and measured native buttons disagree"),
    }
    Ok(())
}

fn merge_capture_receipt(geometry: &mut Value, ack: &Value, scope: &str) -> Result<()> {
    ensure!(geometry.get("captureScope").is_none() && geometry.get("windowChrome").is_none(),
        "prepared renderer geometry contains a native capture receipt");
    geometry["requestedCaptureScope"] = json!(scope);
    if let Some(actual) = ack.get("captureScope") {
        ensure!(actual == scope, "host returned captureScope {actual} for {}", scope);
        geometry["captureScope"] = actual.clone();
    }
    if let Some(chrome) = ack.get("windowChrome") {
        let native = chrome["elements"].as_array().context("missing captured native elements")?;
        geometry["elements"].as_array_mut().context("missing scene elements")?.extend(native.iter().cloned());
        if let Some(group) = native.iter().find(|el| el["role"] == "trafficLights") {
            ensure!(geometry["keyRegions"].get("trafficLights").is_none(), "trafficLights key-region collision");
            geometry["keyRegions"]["trafficLights"] = group.clone();
        }
        geometry["windowChrome"] = chrome.clone();
    }
    geometry["elementCount"] = json!(geometry["elements"].as_array().context("missing scene elements")?.len());
    validate_capture_chrome(geometry)
}

/// Publish native framebuffer pixels and the same settled scene's measured DOM geometry.
#[allow(clippy::too_many_arguments)]
pub fn capture(
    mut request: impl FnMut(&str, Value) -> Result<Value>,
    scope: &str,
    scene: &str,
    theme: &str,
    width: u32,
    height: u32,
    scale: f64,
    png: &Path,
    bounds: &Path,
    mut geometry: Value,
) -> Result<Value> {
    ensure!(matches!(scope, "content" | "window"), "invalid screenshot scope {scope}");
    let png = output_path(png)?;
    let bounds = output_path(bounds)?;
    ensure!(
        png != bounds
            && png
                .extension()
                .is_some_and(|s| s.eq_ignore_ascii_case("png")),
        "expected separate .png and bounds paths"
    );
    ensure!(
        geometry["scene"] == scene && geometry["theme"] == theme,
        "host returned another scene or theme"
    );
    for (key, value) in [("pointWidth", width), ("pointHeight", height)] {
        ensure!(
            geometry[key]
                .as_f64()
                .is_some_and(|v| (v - f64::from(value)).abs() < 1.0),
            "host reported unexpected {key}"
        );
    }
    let elements = geometry["elements"]
        .as_array()
        .context("missing measured elements")?;
    ensure!(!elements.is_empty(), "no measured elements in this scene");
    for el in elements {
        for key in ["x", "y", "width", "height"] {
            let n = el[key]
                .as_f64()
                .filter(|n| n.is_finite())
                .with_context(|| format!("missing element {key}"))?;
            ensure!(
                matches!(key, "x" | "y") || n >= 0.0,
                "negative element dimension"
            );
        }
    }
    ensure!(
        geometry["issues"].as_array().is_some_and(Vec::is_empty),
        "scene geometry reported issues: {}",
        geometry["issues"]
    );
    let stage = tempfile::tempdir_in(png.parent().unwrap())?;
    let captured = stage.path().join("native.png");
    let ack = request("app.screenshot", json!({"outputPath":captured,"captureScope":scope}))?;
    ensure!(
        ack["ok"] == true
            && ack["source"] == "renderer"
            && ack["outputPath"] == json!(&captured)
            && ack["byteCount"].as_u64() == Some(fs::metadata(&captured)?.len()),
        "renderer did not confirm the captured PNG file"
    );
    let bytes = fs::read(&captured)?;
    ensure!(
        ack["byteCount"].as_u64() == Some(bytes.len() as u64),
        "native screenshot file changed after capture"
    );
    let hash = aexus_core::sha256_hex(&bytes);
    let pixels = image::load_from_memory_with_format(&bytes, image::ImageFormat::Png)?.into_rgba8();
    let (pw, ph) = pixels.dimensions();
    ensure!(
        pw > 0
            && ph > 0
            && (f64::from(width) * scale - f64::from(pw)).abs() <= 1.0
            && (f64::from(height) * scale - f64::from(ph)).abs() <= 1.0,
        "native framebuffer size {pw}x{ph} disagrees with {width}x{height} at {scale}x"
    );
    ensure!(
        ack["width"].as_u64() == Some(u64::from(pw))
            && ack["height"].as_u64() == Some(u64::from(ph)),
        "native screenshot dimensions disagree with decoded pixels"
    );
    let evidence = pixel_evidence(&pixels, f64::from(width), f64::from(height));
    ensure!(
        evidence.ratio > 0.005,
        "native screenshot is blank or nearly uniform"
    );
    drop(pixels);
    merge_capture_receipt(&mut geometry, &ack, scope)?;
    for (key, value) in [
        ("pixelWidth", json!(pw)),
        ("pixelHeight", json!(ph)),
        ("scaleFactor", json!(scale)),
        ("imagePath", json!(png)),
        ("boundsJSONPath", json!(bounds)),
        ("captureEvidenceVersion", json!(1)),
        ("imageSHA256", json!(&hash)),
        ("nonUniformPixelRatio", json!(evidence.ratio)),
        ("topLeftSampleHex", json!(evidence.top_left)),
        ("sidebarSampleHex", json!(evidence.sidebar)),
        ("stageSampleHex", json!(evidence.stage)),
    ] {
        geometry[key] = value;
    }
    let mut side = serde_json::to_vec_pretty(&geometry)?;
    side.push(b'\n');
    publish_pair(&png, &bounds, &bytes, &side, &hash)?;
    Ok(geometry)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn chrome_uses_rasterized_button_coordinates_and_preserves_legacy_scope() -> Result<()> {
        let geometry = json!({"pointWidth": 300, "pointHeight": 200, "keyRegions": {},
            "elements": [{"identifier":"toolbar.action","role":"button","x":10,"y":30,"width":15,"height":10}]});
        let rect = json!({"x":10,"y":30,"width":10,"height":10});
        let mut button = rect.clone();
        button["identifier"] = json!("macos.close");
        button["role"] = json!("nativeWindowButton");
        button["label"] = json!("close");
        let mut group = button.clone();
        group["identifier"] = json!("macos.trafficLights");
        group["role"] = json!("trafficLights");
        let ack = json!({"captureScope":"window","windowChrome":{
            "platform":"macos","decorated":true,"windowVisible":false,"keyWindow":false,
            "elements":[group,button],"controlStates":[{"identifier":"macos.close","status":"drawn",
                "bounds":rect,"webViewBounds":{"x":10,"y":10,"width":10,"height":10}}]}});
        let mut frame = geometry.clone();
        merge_capture_receipt(&mut frame, &ack, "window")?;
        assert_eq!(frame["elementCount"], 3);
        assert_eq!(frame["windowChrome"], ack["windowChrome"]);
        frame["elements"][0]["y"] = json!(10);
        assert!(validate_capture_chrome(&frame).unwrap_err().to_string().contains("overlaps"));
        assert!(merge_capture_receipt(&mut geometry.clone(), &ack, "content").is_err());
        let mut legacy = geometry;
        merge_capture_receipt(&mut legacy, &json!({"source":"renderer"}), "window")?;
        assert!(legacy.get("captureScope").is_none() && legacy.get("windowChrome").is_none());
        Ok(())
    }

    #[test]
    fn interrupted_second_publish_restores_previous_pair_across_directories() -> Result<()> {
        let root = tempfile::tempdir()?;
        let metadata = root.path().join("metadata");
        fs::create_dir(&metadata)?;
        let png = root.path().join("output.png");
        let bounds = metadata.join("output.bounds.json");
        let journal = root.path().join(".pending");
        fs::create_dir(&journal)?;

        let before: [&[u8]; 2] = [b"old pixels", b"old bounds"];
        let after: [&[u8]; 2] = [b"new pixels", b"new bounds"];
        let state = PairState {
            next: after.map(aexus_core::sha256_hex),
            previous: before.map(|bytes| Some(aexus_core::sha256_hex(bytes))),
        };
        for (index, bytes) in before.iter().enumerate() {
            fs::write(backup_path(&journal, index), bytes)?;
        }
        fs::write(journal.join("pair.json"), serde_json::to_vec(&state)?)?;
        // A stopped writer has placed the next PNG and withdrawn the old sidecar.
        fs::write(&png, after[0])?;
        recover(&journal, [&png, &bounds])?;
        assert_eq!(fs::read(png)?.as_slice(), before[0]);
        assert_eq!(fs::read(bounds)?.as_slice(), before[1]);
        assert!(!journal.exists());
        Ok(())
    }
}
