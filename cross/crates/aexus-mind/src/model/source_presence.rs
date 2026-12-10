//! Read-only source-presence compatibility for layout and exported source markers.

use super::Topic;
use serde_json::{Map, Value};

impl Topic {
    pub(crate) fn has_source(&self) -> bool {
        if self.extras.is_empty() {
            return false;
        }
        // Preserve the existing scalar accessors, including their alias precedence.
        self.excerpt_id().is_some()
            || self.document_id().is_some()
            || [
                "aexus.margin.excerptIDs",
                "aexusMergedExcerptIDs",
                "mergedExcerptIDs",
            ]
            .into_iter()
            .any(|key| {
                self.extras.get(key).and_then(Value::as_array).is_some_and(|ids| {
                    ids.iter().any(|id| id.as_str().is_some_and(|id| !id.is_empty()))
                })
            })
            || self.extras.get("aexusSources").and_then(Value::as_array).is_some_and(|sources| {
                sources.iter().filter_map(Value::as_object).any(source_address)
            })
    }
}

fn source_address(source: &Map<String, Value>) -> bool {
    let text = |key| {
        source.get(key).and_then(Value::as_str).is_some_and(|value| !js_trim(value).is_empty())
    };
    text("excerptID")
        || text("aexusExcerptID")
        || ((text("documentID") || text("aexusDocumentID"))
            && ["pageIndex", "aexusPageIndex"]
                .into_iter()
                .any(|key| source.get(key).is_some_and(page_number)))
}

// Match String.prototype.trim used by SourceMerge; Rust also trims U+0085,
// while ECMAScript includes U+FEFF instead.
fn js_trim(value: &str) -> &str {
    value.trim_matches(|ch| {
        matches!(ch,
            '\u{0009}'..='\u{000D}' | '\u{0020}' | '\u{00A0}' | '\u{1680}'
            | '\u{2000}'..='\u{200A}' | '\u{2028}' | '\u{2029}' | '\u{202F}'
            | '\u{205F}' | '\u{3000}' | '\u{FEFF}')
    })
}

fn nonnegative_integer(value: f64) -> bool {
    value.is_finite() && value >= 0.0 && value.fract() == 0.0
}

fn page_number(value: &Value) -> bool {
    match value {
        Value::Number(number) => number.as_f64().is_some_and(nonnegative_integer),
        Value::String(value) => {
            let value = js_trim(value);
            if value.is_empty() {
                return false;
            }
            match value.as_bytes() {
                [b'0', b'x' | b'X', digits @ ..] => finite_radix_integer(digits, 4),
                [b'0', b'o' | b'O', digits @ ..] => finite_radix_integer(digits, 3),
                [b'0', b'b' | b'B', digits @ ..] => finite_radix_integer(digits, 1),
                _ => value.parse::<f64>().ok().is_some_and(nonnegative_integer),
            }
        }
        _ => false,
    }
}

fn radix_digit(byte: u8) -> Option<u8> {
    match byte {
        b'0'..=b'9' => Some(byte - b'0'),
        b'a'..=b'f' => Some(byte - b'a' + 10),
        b'A'..=b'F' => Some(byte - b'A' + 10),
        _ => None,
    }
}

// Only the fixed unsigned binary/octal/hexadecimal prefixes above reach here.
// The predicate needs finite Number conversion, not an allocated big integer.
fn finite_radix_integer(digits: &[u8], digit_bits: u32) -> bool {
    if digits.is_empty()
        || !digits.iter().all(|&byte| {
            radix_digit(byte).is_some_and(|value| value < (1_u8 << digit_bits))
        })
    {
        return false;
    }
    let Some(start) = digits.iter().position(|&byte| byte != b'0') else {
        return true;
    };
    let digits = &digits[start..];
    let Some(first) = radix_digit(digits[0]) else {
        return false;
    };
    let first_bits = u8::BITS - first.leading_zeros();
    let Some(bit_length) = (digits.len() - 1)
        .checked_mul(digit_bits as usize)
        .and_then(|length| length.checked_add(first_bits as usize))
    else {
        return false;
    };
    if bit_length != f64::MAX_EXP as usize {
        return bit_length < f64::MAX_EXP as usize;
    }

    // At the largest exponent, all leading significand + guard bits set means
    // the integer reaches the round-to-nearest overflow midpoint (inclusive).
    let mut leading_ones = 0;
    for (index, &byte) in digits.iter().enumerate() {
        let Some(value) = radix_digit(byte) else {
            return false;
        };
        let width = if index == 0 { first_bits } else { digit_bits };
        let ones = (value << (u8::BITS - width)).leading_ones();
        leading_ones += ones;
        if leading_ones > f64::MANTISSA_DIGITS {
            return false;
        }
        if ones < width {
            return true;
        }
    }
    true
}

#[cfg(test)]
#[path = "source_presence/tests.rs"]
mod tests;
