use super::{cjk, Positioned, SearchPlan, Token};
use anyhow::{anyhow, Result};
use regex::Regex;
use std::sync::OnceLock;
use unicode_normalization::UnicodeNormalization;

struct BareTerm {
    text: String,
    pieces: Vec<String>,
    exact: bool,
    substring: bool,
}

pub(super) struct LiteralSupplement {
    terms: Vec<BareTerm>,
    parts: &'static Regex,
}

fn parts_pattern() -> Result<&'static Regex> {
    static PARTS: OnceLock<std::result::Result<Regex, regex::Error>> = OnceLock::new();
    PARTS.get_or_init(|| Regex::new(r"[\p{L}\p{M}\p{N}]+"))
        .as_ref().map_err(|error| anyhow!("invalid literal search word pattern: {error}"))
}

fn folded(text: &str) -> String {
    text.to_lowercase().nfc().collect()
}

impl LiteralSupplement {
    pub(super) fn new(tokens: &[Positioned]) -> Result<Self> {
        let parts = parts_pattern()?;
        let terms = tokens.iter().filter_map(|positioned| {
            let Token::Word(text) = &positioned.token else { return None };
            // Foundation alphanumerics includes all marks. A decomposed accent
            // alone must not change a prefix term into a substring condition.
            let native_substring = text.chars().any(cjk)
                || !parts.find(text).is_some_and(|part| part.start() == 0 && part.end() == text.len());
            Some(BareTerm {
                text: text.clone(),
                pieces: parts.find_iter(text).map(|part| folded(part.as_str())).collect(),
                exact: text.to_uppercase() == *text && text.to_lowercase() != *text,
                substring: native_substring,
            })
        }).collect();
        Ok(Self { terms, parts })
    }

    pub(super) fn from_literals(literals: &[String]) -> Result<Self> {
        let parts = parts_pattern()?;
        let terms = literals
            .iter()
            .map(|text| BareTerm {
                text: text.clone(),
                pieces: Vec::new(),
                exact: false,
                substring: true,
            })
            .collect();
        Ok(Self { terms, parts })
    }

    fn matches(&self, text: &str) -> bool {
        if self.terms.is_empty() {
            return false;
        }
        let tokens: Vec<_> = self.parts.find_iter(text).map(|part| folded(part.as_str())).collect();
        let text = self.terms.iter().any(|term| term.substring).then(|| folded(text));
        self.terms.iter().all(|term| {
            if term.substring {
                return text.as_ref().is_some_and(|text| text.contains(&folded(&term.text)));
            }
            !term.pieces.is_empty() && term.pieces.iter().all(|piece| {
                tokens.iter().any(|token| if term.exact { token == piece } else { token.starts_with(piece) })
            })
        })
    }
}

impl SearchPlan {
    pub(crate) fn matches_literal_supplement(&self, text: &str) -> bool {
        self.allows_literal_supplement && self.literal_supplement.matches(text)
    }
}

#[cfg(test)]
mod tests;
