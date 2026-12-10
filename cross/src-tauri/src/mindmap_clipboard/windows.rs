//! Copy clipboard-owned memory while open; never retain an OS handle in an IPC reply.
use super::{
    keep_first_error, opaque_utf8, worker::Token, Budget, ClipboardWrite, ImageKind, Owner, RawImage, RawSnapshot,
    MAX_REPRESENTATION_BYTES, MAX_TEXT_BYTES, SELECTION_TYPE, SNAPSHOT_ATTEMPTS,
    TOPICS_TYPE, TOPIC_TYPE,
};
use anyhow::{bail, ensure, Context, Result};
use std::{ptr::NonNull, time::{Duration, Instant}};
use ::windows::core::PCWSTR;
use ::windows::Win32::{
    Foundation::{GetLastError, GlobalFree, SetLastError, ERROR_SUCCESS, HANDLE, HGLOBAL, HWND},
    System::{
        DataExchange::{
            CloseClipboard, EmptyClipboard, GetClipboardData, GetClipboardSequenceNumber,
            IsClipboardFormatAvailable, OpenClipboard, RegisterClipboardFormatW, SetClipboardData,
        },
        Memory::{GlobalAlloc, GlobalLock, GlobalSize, GlobalUnlock, GMEM_MOVEABLE, GMEM_ZEROINIT},
        Ole::{CF_DIB, CF_DIBV5, CF_TIFF, CF_UNICODETEXT},
    },
    UI::WindowsAndMessaging::{IsWindow, IsWindowVisible},
};

const OPEN_BUDGET: Duration = Duration::from_millis(400);
const OPEN_RETRY: Duration = Duration::from_millis(10);
// UTF-16 plus CRLF expansion can use four bytes per input UTF-8 byte.
const MAX_NATIVE_TEXT_BYTES: usize = MAX_TEXT_BYTES * 4 + 2;

struct Clipboard(bool);

impl Clipboard {
    fn open(owner: Owner, token: &Token) -> Result<Self> {
        let hwnd = HWND(owner.hwnd as *mut std::ffi::c_void);
        let deadline = Instant::now() + OPEN_BUDGET;
        loop {
            token.active()?;
            ensure!(
                unsafe { IsWindow(Some(hwnd)).as_bool() && IsWindowVisible(hwnd).as_bool() },
                "剪贴板所属窗口已关闭或不可见"
            );
            match unsafe { OpenClipboard(Some(hwnd)) } {
                Ok(()) => return Ok(Self(true)),
                Err(error) if Instant::now() >= deadline => {
                    return Err(error).context("无法打开系统剪贴板，可能正被其他程序占用");
                }
                Err(_) => std::thread::sleep(OPEN_RETRY),
            }
        }
    }

    fn close(mut self) -> Result<()> {
        unsafe { CloseClipboard() }.context("无法关闭系统剪贴板访问")?;
        self.0 = false;
        Ok(())
    }
}

impl Drop for Clipboard {
    fn drop(&mut self) {
        if self.0 {
            let _ = unsafe { CloseClipboard() };
        }
    }
}

struct Locked {
    handle: HGLOBAL,
    pointer: NonNull<u8>,
    active: bool,
}

impl Locked {
    fn new(handle: HGLOBAL) -> Result<Self> {
        let pointer = NonNull::new(unsafe { GlobalLock(handle) }.cast::<u8>())
            .context("无法锁定剪贴板数据内存")?;
        Ok(Self { handle, pointer, active: true })
    }

    fn release(mut self) -> Result<()> {
        // The final successful unlock returns FALSE with ERROR_SUCCESS.
        unsafe { SetLastError(ERROR_SUCCESS) };
        let result = unsafe { GlobalUnlock(self.handle) };
        let error = unsafe { GetLastError() };
        if result.is_err() && error != ERROR_SUCCESS {
            bail!("无法解锁剪贴板数据内存：{}", error.0);
        }
        self.active = false;
        Ok(())
    }
}

impl Drop for Locked {
    fn drop(&mut self) {
        if self.active {
            let _ = unsafe { GlobalUnlock(self.handle) };
        }
    }
}

struct OwnedMemory(Option<HGLOBAL>);

impl OwnedMemory {
    fn copy(bytes: &[u8], zero_suffix: usize) -> Result<Self> {
        let size = bytes.len().checked_add(zero_suffix).context("剪贴板内存大小溢出")?;
        let handle = unsafe { GlobalAlloc(GMEM_MOVEABLE | GMEM_ZEROINIT, size) }
            .context("无法分配剪贴板数据内存")?;
        let memory = Self(Some(handle));
        let locked = Locked::new(handle)?;
        // GlobalAlloc owns at least size bytes; the trailing terminator stays zero.
        unsafe { std::ptr::copy_nonoverlapping(bytes.as_ptr(), locked.pointer.as_ptr(), bytes.len()) };
        locked.release()?;
        Ok(memory)
    }

    fn publish(&mut self, format: u32) -> Result<()> {
        let handle = self.0.context("剪贴板内存已经交给系统")?;
        unsafe { SetClipboardData(format, Some(HANDLE(handle.0))) }
            .context("系统拒绝接收剪贴板表示")?;
        self.0 = None;
        Ok(())
    }
}

impl Drop for OwnedMemory {
    fn drop(&mut self) {
        if let Some(handle) = self.0 {
            let _ = unsafe { GlobalFree(Some(handle)) };
        }
    }
}

fn registered(name: &str) -> Result<u32> {
    let name: Vec<u16> = name.encode_utf16().chain(std::iter::once(0)).collect();
    let format = unsafe { RegisterClipboardFormatW(PCWSTR(name.as_ptr())) };
    ensure!(format != 0, "无法注册系统剪贴板格式");
    Ok(format)
}

enum Representation {
    Binary,
    Utf8,
    Utf16,
}

fn bytes(
    format: u32,
    representation: Representation,
    maximum: usize,
    budget: &mut Budget,
    unavailable: &mut bool,
) -> Result<Option<Vec<u8>>> {
    if unsafe { IsClipboardFormatAvailable(format) }.is_err() {
        return Ok(None);
    }
    let handle = match unsafe { GetClipboardData(format) } {
        Ok(handle) => HGLOBAL(handle.0),
        Err(_) => {
            *unavailable = true;
            return Ok(None);
        }
    };
    let length = unsafe { GlobalSize(handle) };
    if length == 0 {
        *unavailable = true;
        return Ok(None);
    }
    let prefix_length = match representation {
        Representation::Binary => {
            ensure!(length <= maximum, "剪贴板表示超出大小限制");
            length
        }
        // GlobalSize may include allocation padding; string limits include their NUL.
        Representation::Utf8 | Representation::Utf16 => length.min(maximum),
    };
    let locked = Locked::new(handle)?;
    // The clipboard remains open, and this bounded prefix never exceeds GlobalSize.
    let prefix = unsafe { std::slice::from_raw_parts(locked.pointer.as_ptr(), prefix_length) };
    let retained_length = match representation {
        Representation::Binary => Some(prefix.len()),
        Representation::Utf8 => prefix.iter().position(|byte| *byte == 0).map(|end| end + 1)
            // Registered rich formats also accept exact, unterminated UTF-8 byte payloads.
            // A larger allocation needs a terminator inside the bounded prefix.
            .or_else(|| (length < maximum).then_some(length)),
        Representation::Utf16 => prefix.chunks_exact(2)
            .position(|unit| unit == [0, 0]).map(|end| (end + 1) * 2),
    };
    let Some(retained_length) = retained_length else {
        // An oversized rich payload or unterminated text is unavailable; other formats may survive.
        *unavailable = true;
        locked.release()?;
        return Ok(None);
    };
    let mut retained_budget = Budget(budget.0);
    retained_budget.claim(retained_length, maximum, "表示")?;
    let data = prefix[..retained_length].to_vec();
    locked.release()?;
    *budget = retained_budget;
    Ok(Some(data))
}

fn decoded_text(bytes: &[u8], unavailable: &mut bool) -> Result<Option<String>> {
    if !bytes.len().is_multiple_of(2) {
        *unavailable = true;
        return Ok(None);
    }
    let units = bytes.chunks_exact(2).map(|pair| u16::from_le_bytes([pair[0], pair[1]]));
    let Some(end) = units.clone().position(|unit| unit == 0) else {
        *unavailable = true;
        return Ok(None);
    };
    let mut value = String::new();
    let mut previous_cr = false;
    for character in char::decode_utf16(units.take(end)) {
        let Ok(character) = character else {
            *unavailable = true;
            return Ok(None);
        };
        if previous_cr && character == '\n' {
            previous_cr = false;
            continue;
        }
        previous_cr = character == '\r';
        let character = if previous_cr { '\n' } else { character };
        ensure!(value.len() + character.len_utf8() <= MAX_TEXT_BYTES, "剪贴板文本超出大小限制");
        value.push(character);
    }
    Ok(Some(value))
}

pub(super) fn read(owner: Owner, token: &Token) -> Result<RawSnapshot> {
    let rich = [registered(SELECTION_TYPE)?, registered(TOPICS_TYPE)?, registered(TOPIC_TYPE)?];
    let png = registered("PNG")?;
    for _ in 0..SNAPSHOT_ATTEMPTS {
        let clipboard = Clipboard::open(owner, token)?;
        let version = unsafe { GetClipboardSequenceNumber() };
        let mut budget = Budget::default();
        let mut unavailable = false;
        let mut rich_bytes = [None, None, None];
        let mut images = Vec::new();
        let mut image_error = None;
        for (format, destination) in rich.into_iter().zip(&mut rich_bytes) {
            token.active()?;
            *destination = bytes(
                format, Representation::Utf8, MAX_REPRESENTATION_BYTES + 1,
                &mut budget, &mut unavailable,
            )?;
        }
        let text_bytes = bytes(
            u32::from(CF_UNICODETEXT.0), Representation::Utf16, MAX_NATIVE_TEXT_BYTES,
            &mut budget, &mut unavailable,
        )?;
        for (kind, format) in [
            (ImageKind::Png, png),
            (ImageKind::Tiff, u32::from(CF_TIFF.0)),
            (ImageKind::Dib, u32::from(CF_DIBV5.0)),
            (ImageKind::Dib, u32::from(CF_DIB.0)),
        ] {
            token.active()?;
            match bytes(
                format, Representation::Binary, MAX_REPRESENTATION_BYTES,
                &mut budget, &mut unavailable,
            ) {
                Ok(Some(data)) => images.push(RawImage { kind, bytes: data }),
                Ok(None) => {}
                Err(error) => keep_first_error(&mut image_error, error),
            }
        }
        let unchanged = unsafe { GetClipboardSequenceNumber() } == version;
        clipboard.close()?;
        if !unchanged {
            continue;
        }
        // String validation and conversion happen after the OS clipboard is released.
        let mut raw = RawSnapshot { images, image_error, unavailable, ..RawSnapshot::default() };
        for (data, destination) in rich_bytes.into_iter().zip([
            &mut raw.selection_json, &mut raw.legacy_topics_json, &mut raw.legacy_topic_json,
        ]) {
            if let Some(mut data) = data {
                if let Some(end) = data.iter().position(|byte| *byte == 0) {
                    data.truncate(end);
                }
                ensure!(data.len() <= MAX_REPRESENTATION_BYTES, "剪贴板富内容超出大小限制");
                *destination = opaque_utf8(data, &mut raw.unavailable);
            }
        }
        if let Some(data) = text_bytes {
            raw.plain_text = decoded_text(&data, &mut raw.unavailable)?;
        }
        return Ok(raw);
    }
    bail!("剪贴板在读取期间发生变化，请重新粘贴")
}

pub(super) fn write(owner: Owner, content: &ClipboardWrite, token: &Token) -> Result<()> {
    token.active()?;
    let text = content.plain_text.replace("\r\n", "\n").replace('\r', "\n").replace('\n', "\r\n");
    let text: Vec<u8> = text.encode_utf16().flat_map(u16::to_le_bytes).collect();
    let mut budget = Budget::default();
    let mut representations = Vec::new();
    for (name, value) in content.rich() {
        budget.claim(value.len() + 1, MAX_REPRESENTATION_BYTES + 1, "富内容")?;
        representations.push((registered(name)?, OwnedMemory::copy(value.as_bytes(), 1)?));
    }
    budget.claim(text.len() + 2, MAX_NATIVE_TEXT_BYTES, "文本")?;
    representations.push((u32::from(CF_UNICODETEXT.0), OwnedMemory::copy(&text, 2)?));
    // Every representation is allocated and validated before opening for publication.
    let clipboard = Clipboard::open(owner, token)?;
    token.begin_write()?;
    unsafe { EmptyClipboard() }.context("无法清空系统剪贴板")?;
    let result = representations.iter_mut().try_for_each(|(format, memory)| memory.publish(*format));
    if let Err(error) = result {
        // Already transferred handles belong to Windows, including during cleanup.
        let _ = unsafe { EmptyClipboard() };
        return Err(error).context("剪贴板未能完整写入；请保留源内容");
    }
    clipboard.close().context("剪贴板已提交但关闭访问失败；请勿自动重试或删除源内容")
}
