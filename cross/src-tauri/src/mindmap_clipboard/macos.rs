//! All AppKit objects are confined to the clipboard owner and its per-job pool.
use super::{
    keep_first_error, opaque_utf8, worker::Token, Budget, ClipboardWrite, ImageKind, Owner, RawImage, RawSnapshot,
    MAX_REPRESENTATION_BYTES, MAX_TEXT_BYTES, SELECTION_TYPE, SNAPSHOT_ATTEMPTS,
    TOPICS_TYPE, TOPIC_TYPE,
};
use anyhow::{bail, ensure, Result};
use objc2::runtime::ProtocolObject;
use objc2_app_kit::{
    NSPasteboard, NSPasteboardItem, NSPasteboardTypePNG, NSPasteboardTypeString,
    NSPasteboardTypeTIFF, NSPasteboardWriting,
};
use objc2_foundation::{NSArray, NSData, NSString, NSUTF8StringEncoding};

fn available(pasteboard: &NSPasteboard, kind: &NSString) -> bool {
    pasteboard.availableTypeFromArray(&NSArray::from_slice(&[kind])).is_some()
}

fn bytes(
    pasteboard: &NSPasteboard,
    kind: &NSString,
    budget: &mut Budget,
    unavailable: &mut bool,
) -> Result<Option<Vec<u8>>> {
    if !available(pasteboard, kind) {
        return Ok(None);
    }
    let Some(data) = pasteboard.dataForType(kind) else {
        *unavailable = true;
        return Ok(None);
    };
    budget.claim(data.len(), MAX_REPRESENTATION_BYTES, "表示")?;
    Ok(Some(data.to_vec()))
}

pub(super) fn read(owner: Owner, token: &Token) -> Result<RawSnapshot> {
    for _ in 0..SNAPSHOT_ATTEMPTS {
        token.active()?;
        owner.verify()?;
        let pasteboard = NSPasteboard::generalPasteboard();
        let version = pasteboard.changeCount();
        let mut raw = RawSnapshot::default();
        let mut budget = Budget::default();
        for (name, destination) in [
            (SELECTION_TYPE, &mut raw.selection_json),
            (TOPICS_TYPE, &mut raw.legacy_topics_json),
            (TOPIC_TYPE, &mut raw.legacy_topic_json),
        ] {
            token.active()?;
            owner.verify()?;
            if let Some(data) = bytes(&pasteboard, &NSString::from_str(name), &mut budget, &mut raw.unavailable)? {
                *destination = opaque_utf8(data, &mut raw.unavailable);
            }
        }
        token.active()?;
        owner.verify()?;
        let string_type = unsafe { NSPasteboardTypeString };
        if available(&pasteboard, string_type) {
            if let Some(text) = pasteboard.stringForType(string_type) {
                budget.claim(text.lengthOfBytesUsingEncoding(NSUTF8StringEncoding), MAX_TEXT_BYTES, "文本")?;
                raw.plain_text = Some(text.to_string());
            } else {
                raw.unavailable = true;
            }
        }
        for (kind, format) in [
            (ImageKind::Png, unsafe { NSPasteboardTypePNG }),
            (ImageKind::Tiff, unsafe { NSPasteboardTypeTIFF }),
        ] {
            token.active()?;
            owner.verify()?;
            match bytes(&pasteboard, format, &mut budget, &mut raw.unavailable) {
                Ok(Some(data)) => raw.images.push(RawImage { kind, bytes: data }),
                Ok(None) => {}
                Err(error) => keep_first_error(&mut raw.image_error, error),
            }
        }
        token.active()?;
        owner.verify()?;
        if pasteboard.changeCount() == version {
            return Ok(raw);
        }
    }
    bail!("剪贴板在读取期间发生变化，请重新粘贴")
}

pub(super) fn write(owner: Owner, content: &ClipboardWrite, token: &Token) -> Result<()> {
    token.active()?;
    owner.verify()?;
    // Construct every representation before clearing the previous clipboard.
    let item = NSPasteboardItem::new();
    for (name, value) in content.rich() {
        let kind = NSString::from_str(name);
        let data = NSData::with_bytes(value.as_bytes());
        ensure!(item.setData_forType(&data, &kind), "无法准备剪贴板富内容");
    }
    ensure!(
        item.setString_forType(&NSString::from_str(&content.plain_text), unsafe { NSPasteboardTypeString }),
        "无法准备剪贴板文本"
    );
    let object = ProtocolObject::<dyn NSPasteboardWriting>::from_ref(&*item);
    let items = NSArray::from_slice(&[object]);
    let pasteboard = NSPasteboard::generalPasteboard();
    // Recheck the original host after potentially large representation preparation.
    // From begin_write onward the OS publication has the existing irreversible semantics.
    owner.verify()?;
    token.begin_write()?;
    pasteboard.clearContents();
    ensure!(pasteboard.writeObjects(&items), "系统拒绝写入剪贴板；源内容未删除");
    Ok(())
}
