//! Archive reference lookup and allocation aliases deliberately have different rules.

use std::collections::HashMap;

#[derive(Clone, Copy)]
pub(crate) enum ReferenceKind {
    Attachment,
    Image,
}

/// Decode exactly one layer of %HH escapes as UTF-8, preserving literal '+'.
/// Invalid escapes or UTF-8 yield None; the caller chooses how to handle them.
pub fn decode_once(source: &str) -> Option<String> {
    let mut bytes = Vec::with_capacity(source.len());
    let mut remaining = source.bytes();
    while let Some(byte) = remaining.next() {
        if byte == b'%' {
            let high = char::from(remaining.next()?).to_digit(16)?;
            let low = char::from(remaining.next()?).to_digit(16)?;
            bytes.push(((high << 4) | low) as u8);
        } else {
            bytes.push(byte);
        }
    }
    String::from_utf8(bytes).ok()
}

pub(crate) fn resolve<'a>(
    reference: &str,
    kind: ReferenceKind,
    available: &'a HashMap<String, String>,
) -> Option<&'a str> {
    let has_scheme = reference.starts_with("xap:");
    if matches!(kind, ReferenceKind::Attachment) && !has_scheme {
        return None;
    }
    let path = reference.strip_prefix("xap:").unwrap_or(reference);
    for candidate in [path, path.trim_start_matches('/')] {
        if let Some((path, _)) = available.get_key_value(candidate) {
            return Some(path);
        }
        if let Some(decoded) = decode_once(candidate) {
            if let Some((path, _)) = available.get_key_value(&decoded) {
                return Some(path);
            }
        }
    }
    None
}

/// Conservative allocation-only equivalence, never a reference lookup shortcut.
pub(crate) fn alias_family(path: &str) -> String {
    let mut result = path.to_owned();
    loop {
        let relative = result.trim_start_matches('/');
        let decoded = decode_once(relative).unwrap_or_else(|| relative.to_owned());
        if decoded == result {
            return decoded;
        }
        result = decoded;
    }
}

pub(crate) fn import_path(path: &str, suffix: u64) -> String {
    let start = path.rfind('/').map_or(0, |slash| slash + 1);
    let filename = &path[start..];
    if let Some(dot) = filename.rfind('.').filter(|&dot| dot > 0 && dot + 1 < filename.len()) {
        let split = start + dot;
        return format!("{}-import-{suffix}{}", &path[..split], &path[split..]);
    }
    format!("{path}-import-{suffix}")
}

/// Foundation urlPathAllowed, excluding %, ? and #. Foundation also escapes ';'.
pub(crate) fn encoded_reference(path: &str) -> String {
    const HEX: &[u8; 16] = b"0123456789ABCDEF";
    let mut result = String::from("xap:");
    for byte in path.bytes() {
        if byte.is_ascii_alphanumeric()
            || matches!(byte, b'-' | b'.' | b'_' | b'~' | b'!' | b'$' | b'&' | b'\''
                | b'(' | b')' | b'*' | b'+' | b',' | b'=' | b':' | b'@' | b'/')
        {
            result.push(char::from(byte));
        } else {
            result.push('%');
            result.push(char::from(HEX[usize::from(byte >> 4)]));
            result.push(char::from(HEX[usize::from(byte & 0x0f)]));
        }
    }
    result
}
