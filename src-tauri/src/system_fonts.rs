use std::collections::BTreeSet;

#[tauri::command]
pub async fn list_system_fonts() -> Vec<String> {
    tauri::async_runtime::spawn_blocking(enumerate_system_fonts)
        .await
        .unwrap_or_default()
}

#[cfg(target_os = "windows")]
fn enumerate_system_fonts() -> Vec<String> {
    use windows::core::w;
    use windows::Win32::Graphics::DirectWrite::{
        DWriteCreateFactory, IDWriteFactory, IDWriteFontCollection, IDWriteLocalizedStrings,
        DWRITE_FACTORY_TYPE_SHARED,
    };

    fn read_string(strings: &IDWriteLocalizedStrings, index: u32) -> Option<String> {
        let len = unsafe { strings.GetStringLength(index) }.ok()? as usize;
        if len == 0 {
            return None;
        }
        let mut buf = vec![0u16; len + 1];
        unsafe { strings.GetString(index, &mut buf) }.ok()?;
        let s = String::from_utf16_lossy(&buf[..len]).trim().to_owned();
        (!s.is_empty()).then_some(s)
    }

    let mut names = BTreeSet::new();
    let Ok(factory) = (unsafe { DWriteCreateFactory::<IDWriteFactory>(DWRITE_FACTORY_TYPE_SHARED) })
    else {
        return Vec::new();
    };
    let mut collection: Option<IDWriteFontCollection> = None;
    if unsafe { factory.GetSystemFontCollection(&mut collection, false) }.is_err() {
        return Vec::new();
    }
    let Some(collection) = collection else {
        return Vec::new();
    };
    let count = unsafe { collection.GetFontFamilyCount() };
    for i in 0..count {
        let Ok(family) = (unsafe { collection.GetFontFamily(i) }) else {
            continue;
        };
        let Ok(localized) = (unsafe { family.GetFamilyNames() }) else {
            continue;
        };
        let mut index = 0u32;
        let mut exists = false.into();
        let chosen = if unsafe { localized.FindLocaleName(w!("en-us"), &mut index, &mut exists) }
            .is_ok()
            && exists.as_bool()
        {
            read_string(&localized, index)
        } else {
            read_string(&localized, 0)
        };
        if let Some(name) = chosen {
            names.insert(name);
        }
    }
    names.into_iter().collect()
}

#[cfg(target_os = "macos")]
fn enumerate_system_fonts() -> Vec<String> {
    use objc2::rc::Retained;
    use objc2::runtime::AnyObject;
    use objc2::{class, msg_send};
    use objc2_foundation::NSString;

    let mut names = BTreeSet::new();
    unsafe {
        let manager: *mut AnyObject = msg_send![class!(NSFontManager), sharedFontManager];
        if manager.is_null() {
            return Vec::new();
        }
        let families: Option<Retained<AnyObject>> = msg_send![manager, availableFontFamilies];
        let Some(families) = families else {
            return Vec::new();
        };
        let count: usize = msg_send![&*families, count];
        for i in 0..count {
            let item: Option<Retained<NSString>> = msg_send![&*families, objectAtIndex: i];
            if let Some(name) = item {
                let s = name.to_string().trim().to_owned();
                if !s.is_empty() {
                    names.insert(s);
                }
            }
        }
    }
    names.into_iter().collect()
}

#[cfg(not(any(target_os = "windows", target_os = "macos")))]
fn enumerate_system_fonts() -> Vec<String> {
    Vec::new()
}
