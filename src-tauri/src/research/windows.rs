mod dictionary;

use super::{Bytes,WebState};
use anyhow::{ensure,Context,Result};
use serde_json::{json,Value};
use webview2_com::{CapturePreviewCompletedHandler, PrintToPdfCompletedHandler};
use webview2_com::Microsoft::Web::WebView2::Win32::{
    COREWEBVIEW2_CAPTURE_PREVIEW_IMAGE_FORMAT_PNG, ICoreWebView2PrintSettings, ICoreWebView2_7,
};
use ::windows::core::{HSTRING,Interface};
use ::windows::Win32::System::Com::{IStream,STREAM_SEEK_SET,STREAM_SEEK_END};
use ::windows::Win32::System::Com::StructuredStorage::CreateStreamOnHGlobal;
use wry::{WebView,WebViewExtWindows};

pub(super) fn stop(view:&WebView)->Result<()> {unsafe{view.webview().Stop()?};Ok(())}
pub(super) fn status(_view:&WebView,_state:&mut WebState)->Result<()> {Ok(())}

pub(super) fn watch_failures(view:&WebView,state:std::rc::Rc<std::cell::RefCell<WebState>>)->Result<()> {
    use webview2_com::NavigationCompletedEventHandler;
    let handler=NavigationCompletedEventHandler::create(Box::new(move |_,args|{
        if let Some(args)=args {
            let mut success=Default::default();
            unsafe{args.IsSuccess(&mut success)?;}
            if !success.as_bool() {
                let mut code=Default::default();
                unsafe{args.WebErrorStatus(&mut code)?;}
                let mut s=state.borrow_mut();
                s.loading=false;s.loaded=false;s.error=Some(format!("WebView2 导航失败（错误码 {}）",code.0));
            }
        }
        Ok(())
    }));
    let mut token=0;
    unsafe{view.webview().add_NavigationCompleted(&handler,&mut token)?;}
    Ok(())
}

pub(super) struct PdfStage {
    path: std::path::PathBuf,
    // The last owner only closes the channel, even when WebView2 drops its callback on the UI thread.
    _release: std::sync::mpsc::Sender<()>,
}

impl PdfStage {
    // Called on a blocking worker before entering the WebView2 apartment.
    pub(super) fn new() -> Result<Self> {
        let directory = tempfile::tempdir()?;
        let path = directory.path().join("research.pdf");
        let (release, released) = std::sync::mpsc::channel::<()>();
        // Own cleanup from creation onward. Drop never has to schedule work on a
        // possibly stopped async runtime, and a late/discarded native callback is safe.
        drop(std::thread::Builder::new()
            .name("aexus-web-pdf-cleanup".into())
            .spawn(move || {
                let _ = released.recv();
                drop(directory);
            })?);
        Ok(Self { path, _release: release })
    }
}

pub(super) fn pdf(
    view: &WebView,
    tx: Bytes,
    temporary: std::sync::Arc<PdfStage>,
) -> Result<()> {
    let core: ICoreWebView2_7 = view.webview().cast().context("WebView2 运行时不支持输出 PDF")?;
    let pdf = temporary.path.clone();
    let filename = HSTRING::from(pdf.as_os_str());
    let callback = PrintToPdfCompletedHandler::create(Box::new(move |result, completed| {
        // WebView2 completes on its UI apartment. File reads and directory cleanup
        // belong to a worker; the owned stage also survives a late native callback.
        drop(tauri::async_runtime::spawn_blocking(move || {
            let output = (|| -> Result<Vec<u8>> {
                result?;
                ensure!(completed, "WebView2 打印失败");
                Ok(std::fs::read(&pdf)?)
            })();
            drop(temporary);
            let _ = tx.send(output);
        }));
        Ok(())
    }));
    unsafe { core.PrintToPdf(&filename, None::<&ICoreWebView2PrintSettings>, &callback)? };
    Ok(())
}

fn stream_bytes(stream:&IStream)->Result<Vec<u8>> {
    let mut size=0;
    unsafe{stream.Seek(0,STREAM_SEEK_END,Some(&mut size))?;stream.Seek(0,STREAM_SEEK_SET,None)?;}
    ensure!(size>0 && size<=u32::MAX as u64,"窗口位图大小无效");
    let mut bytes=vec![0u8;size as usize];
    let mut n=0;
    unsafe{stream.Read(bytes.as_mut_ptr().cast(),size as u32,Some(&mut n)).ok()?;}
    ensure!(u64::from(n)==size,"窗口位图读取不完整");
    Ok(bytes)
}

pub(super) fn configure_snapshot(native:tauri::webview::PlatformWebview,spec:aexus_core::presentation::SnapshotSize)->Result<()> {
    use webview2_com::Microsoft::Web::WebView2::Win32::{ICoreWebView2Controller3,COREWEBVIEW2_BOUNDS_MODE_USE_RAW_PIXELS};
    let controller=native.controller();
    let extended:ICoreWebView2Controller3=controller.cast()?;
    let (width,height)=spec.pixels();
    let bounds=::windows::Win32::Foundation::RECT{left:0,top:0,right:width as i32,bottom:height as i32};
    unsafe {
        extended.SetShouldDetectMonitorScaleChanges(false)?;
        extended.SetBoundsMode(COREWEBVIEW2_BOUNDS_MODE_USE_RAW_PIXELS)?;
        extended.SetRasterizationScale(spec.scale)?;
        controller.SetBounds(bounds)?;
    }
    Ok(())
}

pub(super) fn capture(native:tauri::webview::PlatformWebview,_width_points:Option<f64>,tx:Bytes)->Result<()> {
    let core=unsafe{native.controller().CoreWebView2()?};
    let stream=unsafe{CreateStreamOnHGlobal(Default::default(),true)?};
    let copy=stream.clone();
    let callback=CapturePreviewCompletedHandler::create(Box::new(move |result|{
        let output=(|| -> Result<Vec<u8>> { result?;stream_bytes(&copy) })();
        let _=tx.send(output);Ok(())
    }));
    unsafe{core.CapturePreview(COREWEBVIEW2_CAPTURE_PREVIEW_IMAGE_FORMAT_PNG,&stream,&callback)?};
    Ok(())
}
pub(super) fn dictionary(term: &str) -> Value {
    let (available, definition) = dictionary::lookup(term);
    json!({ "available": available, "definition": definition })
}
