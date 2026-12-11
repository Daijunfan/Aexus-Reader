use anyhow::{ensure, Context, Result};
use block2::StackBlock;
use image::codecs::png::{PngDecoder, PngEncoder};
use image::{DynamicImage, ExtendedColorType, ImageDecoder, ImageEncoder};
use objc2::rc::Retained;
use objc2::{class, msg_send, sel, AnyThread, MainThreadMarker};
use objc2_app_kit::{
    NSBitmapImageFileType, NSBitmapImageRep, NSButton, NSDeviceRGBColorSpace, NSGraphicsContext,
    NSView, NSWindowButton, NSWindowStyleMask,
};
use objc2_foundation::{NSDictionary, NSObject, NSObjectProtocol, NSRect};
use objc2_web_kit::WKWebView;
use serde_json::{json, Value};
use std::{io::Cursor, ptr, sync::mpsc, time::Duration};
use tauri::{Runtime, WebviewWindow};

#[derive(Clone, Copy)]
struct Rect {
    x: f64,
    y: f64,
    w: f64,
    h: f64,
}

impl Rect {
    /// AppKit converts across the titlebar and content view hierarchies. Store points
    /// relative to the upper left of the requested view, including its bounds origin.
    fn in_view(button: &NSButton, view: &NSView) -> Self {
        let frame = button.convertRect_toView(button.bounds(), Some(view));
        let bounds = view.bounds();
        let x = frame.origin.x - bounds.origin.x;
        let y = frame.origin.y - bounds.origin.y;
        Self {
            x,
            y: if view.isFlipped() {
                y
            } else {
                bounds.size.height - y - frame.size.height
            },
            w: frame.size.width,
            h: frame.size.height,
        }
    }

    fn valid(self) -> bool {
        [self.x, self.y, self.w, self.h]
            .into_iter()
            .all(f64::is_finite)
            && self.w > 0.0
            && self.h > 0.0
    }

    fn union(self, other: Self) -> Self {
        let x = self.x.min(other.x);
        let y = self.y.min(other.y);
        Self {
            x,
            y,
            w: (self.x + self.w).max(other.x + other.w) - x,
            h: (self.y + self.h).max(other.y + other.h) - y,
        }
    }

    fn bounds(self) -> Value {
        json!({"x":self.x,"y":self.y,"width":self.w,"height":self.h})
    }

    fn element(self, role: &str, id: &str, label: &str) -> Value {
        json!({"role":role, "identifier":id, "label":label,
               "x":self.x, "y":self.y, "width":self.w, "height":self.h})
    }
}

struct Layer {
    name: &'static str,
    frame: Rect,
    x: i64,
    y: i64,
    png: Vec<u8>,
    state_index: usize,
    alpha: f64,
}

// NSControl.cell returns the actual NSCell subclass configured for this NSWindow.
// The two selectors below do not require exposing NSCell in the Rust dependency.
fn cell_bitmap(
    button: &NSButton,
    cell: &NSObject,
    bounds: NSRect,
    rect: Rect,
    sx: f64,
    sy: f64,
    size: (u32, u32),
) -> Result<(Vec<u8>, i64, i64)> {
    // Clip to actual captured pixels first. Preserve subpixel placement when a point
    // or the origin is fractional at this requested output resolution.
    let left = (rect.x * sx).floor().max(0.0);
    let top = (rect.y * sy).floor().max(0.0);
    let right = ((rect.x + rect.w) * sx).ceil().min(f64::from(size.0));
    let bottom = ((rect.y + rect.h) * sy).ceil().min(f64::from(size.1));
    let w = (right - left) as isize;
    let h = (bottom - top) as isize;
    ensure!(w > 0 && h > 0, "native control has no drawable pixels");

    let rep = unsafe {
        NSBitmapImageRep::initWithBitmapDataPlanes_pixelsWide_pixelsHigh_bitsPerSample_samplesPerPixel_hasAlpha_isPlanar_colorSpaceName_bytesPerRow_bitsPerPixel(
            NSBitmapImageRep::alloc(), ptr::null_mut(), w, h, 8, 4, true, false,
            NSDeviceRGBColorSpace, 0, 0,
        )
    }.context("cannot allocate AppKit control bitmap")?;
    let data = rep.bitmapData();
    ensure!(
        !data.is_null(),
        "AppKit control bitmap has no writable pixels"
    );
    let count = usize::try_from(rep.bytesPerRow())?
        .checked_mul(h as usize)
        .context("control scanline size overflow")?;
    // AppKit owns one interleaved plane for the lifetime of rep.
    unsafe {
        ptr::write_bytes(data, 0, count);
    }

    let context = NSGraphicsContext::graphicsContextWithBitmapImageRep(&rep)
        .context("cannot open AppKit control drawing context")?;
    let scale_x = rect.w * sx / bounds.size.width;
    let scale_y = rect.h * sy / bounds.size.height;
    let dx = rect.x * sx - left - bounds.origin.x * scale_x;
    let dy = bottom - (rect.y + rect.h) * sy - bounds.origin.y * scale_y;
    // An unscaled bitmap rep has one point per pixel. Only its private context is
    // transformed. The live window, its focus and its layout never change.
    let draw = || unsafe {
        let transform: Retained<NSObject> = msg_send![class!(NSAffineTransform), transform];
        let _: () = msg_send![&*transform, translateXBy: dx, yBy: dy];
        let _: () = msg_send![&*transform, scaleXBy: scale_x, yBy: scale_y];
        let _: () = msg_send![&*transform, concat];
        let _: () = msg_send![cell, drawWithFrame: bounds, inView: button];
    };
    NSGraphicsContext::saveGraphicsState_class();
    NSGraphicsContext::setCurrentContext(Some(&context));
    // The drawing appearance belongs to this button, even in an ordered-out window.
    let appearance: Retained<NSObject> = unsafe { msg_send![button, effectiveAppearance] };
    if appearance.respondsToSelector(sel!(performAsCurrentDrawingAppearance:)) {
        let block = StackBlock::new(draw);
        unsafe {
            let _: () = msg_send![&*appearance, performAsCurrentDrawingAppearance: &*block];
        }
    } else {
        draw();
    }
    NSGraphicsContext::restoreGraphicsState_class();
    let png = unsafe {
        rep.representationUsingType_properties(NSBitmapImageFileType::PNG, &NSDictionary::new())
    }
    .context("cannot encode native control pixels")?;
    Ok((png.to_vec(), left as i64, top as i64))
}

fn measure(
    native: tauri::webview::PlatformWebview,
    size: (u32, u32),
) -> Result<(Vec<Layer>, Value)> {
    let _main = MainThreadMarker::new().context("native controls require the AppKit thread")?;
    // Tauri owns this WKWebView throughout this main-thread callback.
    let wk = unsafe { native.inner().cast::<WKWebView>().as_ref() }.context("missing WKWebView")?;
    let window = wk.window().context("WKWebView has no NSWindow")?;
    let style = window.styleMask();
    let decorated = style.contains(NSWindowStyleMask::Titled);
    let full_screen = style.contains(NSWindowStyleMask::FullScreen);
    let mut report = json!({"platform":"macos","decorated":decorated,"fullScreen":full_screen,
        "windowVisible":window.isVisible(),"keyWindow":window.isKeyWindow(),
        "mainWindow":window.isMainWindow(),"elements":[],"controlStates":[]});
    let mut layers = Vec::new();
    if full_screen || !decorated {
        return Ok((layers, report));
    }

    let root = window
        .contentView()
        .context("NSWindow has no content view")?;
    let wk_bounds = wk.bounds();
    let viewport = wk_bounds.size;
    ensure!(
        viewport.width.is_finite()
            && viewport.height.is_finite()
            && viewport.width > 0.0
            && viewport.height > 0.0,
        "empty WKWebView bounds"
    );
    let sx = f64::from(size.0) / viewport.width;
    let sy = f64::from(size.1) / viewport.height;
    let mut states = Vec::new();
    for (kind, name) in [
        (NSWindowButton::CloseButton, "close"),
        (NSWindowButton::MiniaturizeButton, "minimize"),
        (NSWindowButton::ZoomButton, "zoom"),
    ] {
        let Some(button) = window.standardWindowButton(kind) else {
            states.push(json!({"identifier":format!("macos.{name}"),"status":"absent"}));
            continue;
        };
        let frame = Rect::in_view(&button, &root);
        let view_frame = Rect::in_view(&button, wk);
        let bounds = button.bounds();
        let hidden = button.isHiddenOrHasHiddenAncestor();
        let alpha = button.alphaValue();
        let mut state = json!({"identifier":format!("macos.{name}"),"bounds":frame.bounds(),
            "webViewBounds":view_frame.bounds(),"enabled":button.isEnabled(),"hidden":hidden,"alpha":alpha});
        let cell: Option<Retained<NSObject>> = unsafe { msg_send![&*button, cell] };
        let status = if hidden || alpha <= 0.0 {
            "hidden"
        } else if !frame.valid()
            || !view_frame.valid()
            || bounds.size.width <= 0.0
            || bounds.size.height <= 0.0
        {
            "emptyBounds"
        } else if view_frame.x >= viewport.width
            || view_frame.y >= viewport.height
            || view_frame.x + view_frame.w <= 0.0
            || view_frame.y + view_frame.h <= 0.0
        {
            "outsideWebView"
        } else if let Some(cell) = cell {
            let (png, x, y) = cell_bitmap(&button, &cell, bounds, view_frame, sx, sy, size)?;
            layers.push(Layer {
                name,
                frame,
                x,
                y,
                png,
                state_index: states.len(),
                alpha,
            });
            "drawn"
        } else {
            "missingCell"
        };
        state["status"] = json!(status);
        states.push(state);
    }
    report["controlStates"] = Value::Array(states);
    Ok((layers, report))
}

pub(super) fn composite<R: Runtime>(
    window: &WebviewWindow<R>,
    bytes: Vec<u8>,
    size: (u32, u32),
) -> Result<(Vec<u8>, Value)> {
    ensure!(size.0 > 0 && size.1 > 0, "empty window PNG");
    ensure!(
        MainThreadMarker::new().is_none(),
        "window compositing must be requested from the capture worker"
    );
    let (send, receive) = mpsc::sync_channel(1);
    window.with_webview(move |native| {
        let _ = send.send(measure(native, size));
    })?;
    let (layers, mut report) = receive
        .recv_timeout(Duration::from_secs(15))
        .context("timed out reading this window's native controls")??;
    if layers.is_empty() {
        return Ok((bytes, report));
    }

    let mut decoder = PngDecoder::new(Cursor::new(&bytes))?;
    ensure!(
        decoder.dimensions() == size,
        "WKWebView PNG dimensions changed during capture"
    );
    let profile = decoder.icc_profile()?;
    let mut canvas = DynamicImage::from_decoder(decoder)?.into_rgba8();
    let mut elements = Vec::new();
    let mut union: Option<Rect> = None;
    for layer in layers {
        let mut pixels =
            image::load_from_memory_with_format(&layer.png, image::ImageFormat::Png)?.into_rgba8();
        if layer.alpha < 1.0 {
            for pixel in pixels.pixels_mut() {
                pixel[3] = (f64::from(pixel[3]) * layer.alpha).round() as u8;
            }
        }
        if !pixels.pixels().any(|pixel| pixel[3] != 0) {
            report["controlStates"][layer.state_index]["status"] = json!("transparentCell");
            continue;
        }
        image::imageops::overlay(&mut canvas, &pixels, layer.x, layer.y);
        elements.push(layer.frame.element(
            "nativeWindowButton",
            &format!("macos.{}", layer.name),
            layer.name,
        ));
        union = Some(union.map_or(layer.frame, |old| old.union(layer.frame)));
    }
    let Some(union) = union else {
        return Ok((bytes, report));
    };
    elements.insert(
        0,
        union.element(
            "trafficLights",
            "macos.trafficLights",
            "Native AppKit window controls",
        ),
    );
    report["elements"] = Value::Array(elements);
    let mut out = Vec::new();
    let mut encoder = PngEncoder::new(&mut out);
    if let Some(profile) = profile {
        encoder.set_icc_profile(profile)?;
    }
    encoder.write_image(canvas.as_raw(), size.0, size.1, ExtendedColorType::Rgba8)?;
    Ok((out, report))
}
