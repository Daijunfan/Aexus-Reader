use crate::presentation::trusted_main;
use tauri::{Runtime, WebviewWindow};

#[tauri::command]
pub async fn detect_review_speech_language<R: Runtime>(
    window: WebviewWindow<R>,
    text: String,
) -> Result<Option<String>, String> {
    if !trusted_main(&window) {
        return Err("需要本地工作区".into());
    }
    let mut units = 0;
    let sample: String = text
        .trim()
        .chars()
        .take_while(|c| {
            units += c.len_utf16();
            units <= 8192
        })
        .collect();
    if sample.is_empty() {
        return Ok(None);
    }
    tauri::async_runtime::spawn_blocking(move || {
        dominant(&sample).filter(|tag| {
            !matches!(tag.as_str(), "und" | "zxx")
                && !tag.is_empty()
                && tag.len() <= 85
                && tag
                    .split('-')
                    .all(|p| !p.is_empty() && p.bytes().all(|b| b.is_ascii_alphanumeric()))
        })
    })
    .await
    .map_err(|e| e.to_string())
}

#[cfg(target_os = "macos")]
fn dominant(text: &str) -> Option<String> {
    use objc2::{msg_send, rc::Retained, runtime::AnyClass};
    use objc2_foundation::NSString;
    objc2::rc::autoreleasepool(|_| {
        let class = AnyClass::get(c"NSLinguisticTagger")?;
        let string = NSString::from_str(text);
        // The background worker has no AppKit event-loop autorelease pool.
        let result: Option<Retained<NSString>> =
            unsafe { msg_send![class, dominantLanguageForString: &*string] };
        result.map(|s| s.to_string())
    })
}

#[cfg(target_os = "windows")]
fn dominant(text: &str) -> Option<String> {
    use windows::Win32::Globalization::*;
    struct Services(*mut MAPPING_SERVICE_INFO);
    impl Drop for Services {
        fn drop(&mut self) {
            unsafe {
                let _ = MappingFreeServices(self.0);
            }
        }
    }
    struct Results(MAPPING_PROPERTY_BAG);
    impl Drop for Results {
        fn drop(&mut self) {
            unsafe {
                let _ = MappingFreePropertyBag(&self.0);
            }
        }
    }
    let mut guid = ELS_GUID_LANGUAGE_DETECTION;
    let filter = MAPPING_ENUM_OPTIONS {
        Size: std::mem::size_of::<MAPPING_ENUM_OPTIONS>(),
        pGuid: &mut guid,
        ..Default::default()
    };
    let mut ptr = std::ptr::null_mut();
    let mut count = 0;
    unsafe {
        MappingGetServices(Some(&filter), &mut ptr, &mut count).ok()?;
    }
    if ptr.is_null() {
        return None;
    }
    let services = Services(ptr);
    if count == 0 {
        return None;
    }
    let input: Vec<u16> = text.encode_utf16().collect();
    let mut bag = MAPPING_PROPERTY_BAG {
        Size: std::mem::size_of::<MAPPING_PROPERTY_BAG>(),
        ..Default::default()
    };
    unsafe {
        MappingRecognizeText(services.0, &input, 0, None, &mut bag).ok()?;
    }
    let results = Results(bag);
    if results.0.dwRangesCount == 0 {
        return None;
    }
    // The ELS language service returns ranked tags as bounded UTF-16 MULTI_SZ.
    let range = unsafe { results.0.prgResultRanges.as_ref()? };
    let size = usize::try_from(range.dwDataSize).ok()?;
    if range.pData.is_null() || !(2..=65536).contains(&size) || size % 2 != 0 {
        return None;
    }
    let bytes = unsafe { std::slice::from_raw_parts(range.pData.cast::<u8>(), size) };
    let first: Vec<_> = bytes
        .chunks_exact(2)
        .map(|b| u16::from_le_bytes([b[0], b[1]]))
        .take_while(|c| *c != 0)
        .collect();
    String::from_utf16(&first).ok()
}

#[cfg(not(any(target_os = "macos", target_os = "windows")))]
fn dominant(_: &str) -> Option<String> {
    None
}
