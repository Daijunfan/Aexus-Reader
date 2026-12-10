use super::{Bytes,WebState};
use anyhow::{anyhow,Context,Result};
use block2::RcBlock;
use objc2::rc::Retained;
use objc2::AnyThread;
use objc2_app_kit::{NSApplication,NSBitmapImageFileType,NSBitmapImageRep,NSEvent,NSImage};
use objc2_foundation::{NSAttributedString,NSData,NSDictionary,NSError,NSNumber,NSString};
use objc2_web_kit::{WKSnapshotConfiguration,WKWebView};
use serde_json::{json,Value};
use wry::{WebView,WebViewExtMacOS};

pub(super) fn stop(view:&WebView)->Result<()> {unsafe{view.webview().stopLoading()};Ok(())}
pub(super) fn status(view:&WebView,state:&mut WebState)->Result<()> {
    let wk=view.webview();
    unsafe {
        let native_loading=wk.isLoading();
        if state.loading && !native_loading && !state.loaded && state.error.is_none() && state.requested_at.is_some_and(|t|t.elapsed().as_millis()>500) {
            state.error=Some("WebKit 未能载入此网页，请检查地址后重试".into());
        }
        state.loading=native_loading || (state.loading && !state.loaded && state.error.is_none());
        if let Some(title)=wk.title(){state.title=title.to_string();}
    }
    Ok(())
}

fn native_error(err:*mut NSError)->anyhow::Error {
    unsafe{err.as_ref()}.map(|e|anyhow!("{}",e.localizedDescription())).unwrap_or_else(||anyhow!("WebKit 未返回内容"))
}

pub(super) fn pdf(view:&WebView,tx:Bytes)->Result<()> {
    let callback=RcBlock::new(move |data:*mut NSData,error:*mut NSError|{
        let output=unsafe{data.as_ref()}.map(|d|d.to_vec()).ok_or_else(||native_error(error));
        let _=tx.send(output);
    });
    unsafe {view.webview().createPDFWithConfiguration_completionHandler(None,&callback)};
    Ok(())
}

pub(super) fn capture(native:tauri::webview::PlatformWebview,width_points:Option<f64>,tx:Bytes)->Result<()> {
    // Tauri guarantees that the callback runs on the UI thread with a live WKWebView.
    let wk=unsafe{native.inner().cast::<WKWebView>().as_ref()}.context("缺少 WKWebView")?;
    let callback=RcBlock::new(move |image:*mut NSImage,error:*mut NSError|{
        let output=(|| -> Result<Vec<u8>> {
            let image=unsafe{image.as_ref()}.ok_or_else(||native_error(error))?;
            let tiff=image.TIFFRepresentation().context("无法读取窗口位图")?;
            let rep=NSBitmapImageRep::imageRepWithData(&tiff).context("无效的窗口位图")?;
            let png=unsafe{rep.representationUsingType_properties(NSBitmapImageFileType::PNG,&NSDictionary::new())}
                .context("PNG 编码失败")?;
            Ok(png.to_vec())
        })();
        let _=tx.send(output);
    });
    let config=if let Some(width)=width_points {
        let marker=objc2::MainThreadMarker::new().context("snapshot must run on the AppKit thread")?;
        let config=unsafe{WKSnapshotConfiguration::new(marker)};
        unsafe {
            config.setSnapshotWidth(Some(&NSNumber::numberWithDouble(width)));
            config.setAfterScreenUpdates(true);
        }
        Some(config)
    }else{None};
    unsafe{wk.takeSnapshotWithConfiguration_completionHandler(config.as_deref(),&callback)};
    Ok(())
}

pub(super) fn present_definition(native: tauri::webview::PlatformWebview, term: &str) -> Result<()> {
    let marker = objc2::MainThreadMarker::new().context("系统词典需要在 AppKit 主线程运行")?;
    // The live WKWebView is borrowed only for Tauri's main-thread callback.
    let webview = unsafe { native.inner().cast::<WKWebView>().as_ref() }.context("阅读视图已关闭")?;
    let window = webview.window().context("阅读窗口已关闭")?;
    let app = NSApplication::sharedApplication(marker);
    anyhow::ensure!(app.isActive() && window.isVisible() && window.isKeyWindow(), "系统词典需要前台阅读窗口");
    let content = window.contentView().context("阅读窗口没有内容视图")?;
    let mouse = window.convertPointFromScreen(NSEvent::mouseLocation());
    let anchor = content.convertPoint_fromView(mouse, None);
    let attributed = NSAttributedString::initWithString(NSAttributedString::alloc(), &NSString::from_str(term));
    content.showDefinitionForAttributedString_atPoint(Some(&attributed), anchor);
    Ok(())
}

#[repr(C)]
struct CFRange {location:isize,length:isize}
#[link(name="CoreServices",kind="framework")]
unsafe extern "C" {
    fn DCSCopyTextDefinition(dictionary:*const std::ffi::c_void,term:*const NSString,range:CFRange)->*mut NSString;
}
pub(super) fn dictionary(term: &str) -> Value {
    objc2::rc::autoreleasepool(|_| {
        let range = CFRange { location: 0, length: term.encode_utf16().count() as isize };
        let word = NSString::from_str(term);
        // The Copy rule transfers a retained, toll-free-bridged CFString to this worker.
        let result = unsafe {
            Retained::from_raw(DCSCopyTextDefinition(std::ptr::null(), &*word, range))
        };
        json!({"available":true,"definition":result.map(|s|s.to_string())})
    })
}
