use anyhow::{bail, ensure, Context, Result};
use std::collections::HashSet;
use unicode_normalization::UnicodeNormalization;

mod supplement;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ParsedSearchQuery {
    pub fts_expression: String,
    pub file_filters: Vec<String>,
    pub raw_terms: Vec<String>,
}

#[derive(Debug, Clone)]
pub(crate) struct Atom {
    pub text: String,
    pub exact: bool,
    pub literal: bool,
}
fn quoted_fts(text: &str, exact: bool) -> String {
    format!("\"{}\"{}", text.replace('"', "\"\""), if exact { "" } else { "*" })
}

pub(crate) fn folded_nfc(text: &str) -> String {
    text.to_lowercase().nfc().collect()
}

impl Atom {
    pub fn fts(&self) -> Option<String> {
        (!self.literal).then(|| quoted_fts(&self.text, self.exact))
    }
    pub fn has_symbol(&self) -> bool {
        self.text
            .nfc()
            .any(|c| !c.is_alphanumeric() && !c.is_whitespace())
    }
    pub fn needs_substring(&self) -> bool {
        self.literal || self.text.chars().any(cjk) || self.has_symbol()
    }
    pub fn has_non_ascii_cased(&self) -> bool {
        self.text
            .chars()
            .any(|c| !c.is_ascii() && (c.is_uppercase() || c.is_lowercase()))
    }
}
fn cjk(c: char) -> bool {
    matches!(c as u32,0x1100..=0x11ff|0x2e80..=0x31ff|0x3400..=0x9fff|0xac00..=0xd7af|0xf900..=0xfaff|0xff66..=0xff9f|0x20000..=0x3ffff)
}

/// Inserts a single ASCII space between adjacent CJK and non-CJK alphanumeric
/// runs so SQLite FTS5 `unicode61` tokenizes embedded Latin words (e.g. "高效PDF全文批注")
/// as standalone tokens without altering pure CJK or pure Latin strings.
pub(crate) fn space_cjk_latin_boundaries(text: &str) -> std::borrow::Cow<'_, str> {
    let is_latin_alnum = |c: char| c.is_alphanumeric() && !cjk(c);
    let mut prev: Option<char> = None;
    let mut needs_spacing = false;
    for ch in text.chars() {
        if let Some(p) = prev {
            if (cjk(p) && is_latin_alnum(ch)) || (is_latin_alnum(p) && cjk(ch)) {
                needs_spacing = true;
                break;
            }
        }
        prev = Some(ch);
    }
    if !needs_spacing {
        return std::borrow::Cow::Borrowed(text);
    }
    let mut out = String::with_capacity(text.len() + 8);
    let mut prev: Option<char> = None;
    for ch in text.chars() {
        if let Some(p) = prev {
            if (cjk(p) && is_latin_alnum(ch)) || (is_latin_alnum(p) && cjk(ch)) {
                out.push(' ');
            }
        }
        out.push(ch);
        prev = Some(ch);
    }
    std::borrow::Cow::Owned(out)
}

#[derive(Debug, Clone)]
pub(crate) enum Expr {
    Atom(Atom),
    And(Vec<Expr>),
    Or(Vec<Expr>),
    Not(Box<Expr>, Box<Expr>),
    Near(Atom, Atom, u32),
    File(String),
}
impl Expr {
    pub fn fts(&self) -> Option<String> {
        match self {
            Self::Atom(a) => a.fts(),
            Self::Near(a, b, n) => Some(format!("NEAR({} {}, {})", a.fts()?, b.fts()?, n)),
            Self::Not(a, b) => Some(format!("({} NOT {})", a.fts()?, b.fts()?)),
            Self::And(xs) | Self::Or(xs) => {
                let exprs: Option<Vec<_>> = xs.iter().map(Self::fts).collect();
                Some(format!(
                    "({})",
                    exprs?.join(if matches!(self, Self::And(_)) {
                        " AND "
                    } else {
                        " OR "
                    })
                ))
            }
            Self::File(_) => None,
        }
    }
    fn extract_files(self, allow: bool, files: &mut Vec<String>) -> Result<Option<Self>> {
        match self {
            Self::File(f) => {
                ensure!(allow, "file: must be a top-level AND condition");
                ensure!(files.len() < 8, "too many file filters");
                files.push(f);
                Ok(None)
            }
            Self::And(xs) => {
                let mut rest = Vec::new();
                for x in xs {
                    if let Some(x) = x.extract_files(allow, files)? {
                        rest.push(x);
                    }
                }
                Ok(match rest.len() {
                    0 => None,
                    1 => rest.pop(),
                    _ => Some(Self::And(rest)),
                })
            }
            Self::Or(xs) => {
                let xs = xs
                    .into_iter()
                    .map(|x| x.extract_files(false, files)?.context("file: inside OR"))
                    .collect::<Result<_>>()?;
                Ok(Some(Self::Or(xs)))
            }
            Self::Not(a, b) => Ok(Some(Self::Not(
                Box::new(a.extract_files(false, files)?.context("file: inside NOT")?),
                Box::new(b.extract_files(false, files)?.context("file: inside NOT")?),
            ))),
            other => Ok(Some(other)),
        }
    }
    fn highlights(&self, out: &mut Vec<String>) {
        match self {
            Self::Atom(a) => out.push(a.text.clone()),
            Self::Near(a, b, _) => {
                out.push(a.text.clone());
                out.push(b.text.clone());
            }
            Self::Not(a, _) => a.highlights(out),
            Self::And(xs) | Self::Or(xs) => {
                for x in xs {
                    x.highlights(out);
                }
            }
            Self::File(_) => {}
        }
    }
    fn depth(&self) -> usize {
        match self {
            Self::And(xs) | Self::Or(xs) => 1 + xs.iter().map(Self::depth).max().unwrap_or(0),
            Self::Not(a, b) => 1 + a.depth().max(b.depth()),
            Self::Near(_, _, _) => 2,
            _ => 1,
        }
    }
    pub fn needs_fallback(&self) -> bool {
        match self {
            Self::Atom(a) => a.needs_substring(),
            Self::And(xs) | Self::Or(xs) => xs.iter().any(Self::needs_fallback),
            Self::Not(a, b) => a.needs_fallback() || b.needs_fallback(),
            Self::Near(a, b, _) => a.needs_substring() || b.needs_substring(),
            Self::File(_) => false,
        }
    }
    pub fn safe_for_fts_pass(&self) -> bool {
        match self {
            Self::Atom(a) => !a.literal && !a.has_symbol(),
            Self::And(xs) | Self::Or(xs) => xs.iter().all(Self::safe_for_fts_pass),
            Self::Not(a, b) => a.safe_for_fts_pass() && !b.needs_fallback(),
            Self::Near(a, b, _) => !a.literal && !b.literal && !a.has_symbol() && !b.has_symbol(),
            Self::File(_) => true,
        }
    }
    pub fn matches_text(&self, text: &str) -> bool {
        match self {
            Self::Atom(a) => {
                if a.needs_substring() {
                    let hay = folded_nfc(text);
                    let needle = folded_nfc(&a.text);
                    if hay.contains(&needle) {
                        return true;
                    }
                    let spaced_needle = space_cjk_latin_boundaries(&a.text);
                    if spaced_needle.as_ref() != a.text {
                        let spaced_hay = space_cjk_latin_boundaries(text);
                        return folded_nfc(spaced_hay.as_ref())
                            .contains(&folded_nfc(spaced_needle.as_ref()));
                    }
                    false
                } else {
                    !occurrences(&words(text), a).is_empty()
                }
            }
            Self::And(xs) => xs.iter().all(|x| x.matches_text(text)),
            Self::Or(xs) => xs.iter().any(|x| x.matches_text(text)),
            Self::Not(a, b) => a.matches_text(text) && !b.matches_text(text),
            Self::Near(a, b, n) => near_text(text, a, b, *n),
            Self::File(_) => false,
        }
    }
}

fn words(text: &str) -> Vec<String> {
    let mut out = Vec::new();
    let mut word = String::new();
    for c in text.chars() {
        if c.is_alphanumeric() && !cjk(c) {
            word.extend(c.to_lowercase());
        } else {
            if !word.is_empty() {
                out.push(std::mem::take(&mut word));
            }
            if cjk(c) {
                out.push(c.to_string());
            }
        }
    }
    if !word.is_empty() {
        out.push(word);
    }
    out
}
fn occurrences(hay: &[String], a: &Atom) -> Vec<(usize, usize)> {
    let needle = words(&a.text);
    if needle.is_empty() {
        return vec![];
    }
    hay.windows(needle.len())
        .enumerate()
        .filter_map(|(i, window)| {
            window
                .iter()
                .zip(&needle)
                .enumerate()
                .all(|(j, (v, n))| {
                    if a.exact || j + 1 < needle.len() {
                        v == n
                    } else {
                        v.starts_with(n)
                    }
                })
                .then_some((i, i + needle.len()))
        })
        .collect()
}
pub(crate) fn near_text(text: &str, a: &Atom, b: &Atom, n: u32) -> bool {
    let tokens = words(text);
    let aa = occurrences(&tokens, a);
    let bb = occurrences(&tokens, b);
    let mut i = 0;
    let mut j = 0;
    while i < aa.len() && j < bb.len() {
        let (al, ar) = aa[i];
        let (bl, br) = bb[j];
        if al == bl && ar == br {
            if i + 1 < aa.len() {
                i += 1;
            } else {
                j += 1;
            }
            continue;
        }
        if ar.saturating_add(n as usize) < bl {
            i += 1;
        } else if br.saturating_add(n as usize) < al {
            j += 1;
        } else {
            return true;
        }
    }
    false
}

#[derive(Debug, Clone, PartialEq)]
enum Token {
    Word(String),
    Phrase(String),
    File(String),
    And,
    Or,
    Not,
    Near(u32),
    Left,
    Right,
    End,
}
#[derive(Debug, Clone)]
struct Positioned {
    token: Token,
    position: usize,
}

struct Lexer {
    chars: Vec<char>,
    pos: usize,
    offset: usize,
}
impl Lexer {
    fn peek(&self) -> Option<char> {
        self.chars.get(self.pos).copied()
    }
    fn take(&mut self) -> Option<char> {
        let c = self.peek()?;
        self.pos += 1;
        self.offset += c.len_utf16();
        Some(c)
    }
    fn spaces(&mut self) {
        while self.peek().is_some_and(char::is_whitespace) {
            self.take();
        }
    }
    fn quoted(&mut self) -> Result<String> {
        let start = self.offset;
        self.take();
        let mut out = String::new();
        while let Some(c) = self.take() {
            if c == '"' {
                if self.peek() == Some('"') {
                    self.take();
                    out.push('"');
                } else {
                    ensure!(
                        self.peek()
                            .is_none_or(|v| v.is_whitespace() || matches!(v, '(' | ')')),
                        "expected space after quote at {}",
                        self.offset + 1
                    );
                    return Ok(out);
                }
            } else {
                ensure!(
                    !c.is_control() || c.is_whitespace(),
                    "invalid control character"
                );
                out.push(c);
            }
        }
        bail!("unclosed quote at {}", start + 1)
    }
    fn lex(raw: &str) -> Result<Vec<Positioned>> {
        ensure!(
            raw.len() <= 16_384 && !raw.contains('\0'),
            "invalid search length or NUL character"
        );
        let mut lex = Self {
            chars: raw.chars().collect(),
            pos: 0,
            offset: 0,
        };
        let mut out = Vec::new();
        loop {
            lex.spaces();
            let position = lex.offset;
            let Some(c) = lex.peek() else {
                out.push(Positioned {
                    token: Token::End,
                    position,
                });
                break;
            };
            ensure!(out.len() < 256, "search has more than 256 tokens");
            let token = match c {
                '(' => {
                    lex.take();
                    Token::Left
                }
                ')' => {
                    lex.take();
                    Token::Right
                }
                '"' => Token::Phrase(lex.quoted()?),
                _ => {
                    let mut s = String::new();
                    while let Some(c) = lex.peek() {
                        if c.is_whitespace() || matches!(c, '(' | ')' | '"') {
                            break;
                        }
                        ensure!(!c.is_control(), "invalid control character");
                        lex.take();
                        s.push(c);
                    }
                    if s.get(..5).is_some_and(|v| v.eq_ignore_ascii_case("file:")) {
                        let mut file = s[5..].to_string();
                        if file.is_empty() {
                            lex.spaces();
                            ensure!(
                                lex.peek() == Some('"'),
                                "file: requires a filename or quoted path"
                            );
                            file = lex.quoted()?;
                        } else {
                            ensure!(lex.peek() != Some('"'), "quote the entire file path");
                        }
                        ensure!(!file.trim().is_empty(), "empty file filter");
                        Token::File(file)
                    } else {
                        ensure!(lex.peek() != Some('"'), "expected space before quote");
                        match s.as_str() {
                            "AND" => Token::And,
                            "OR" => Token::Or,
                            "NOT" => Token::Not,
                            "NEAR" => Token::Near(10),
                            _ if s.starts_with("NEAR/") => {
                                let digits = &s[5..];
                                ensure!(
                                    !digits.is_empty()
                                        && digits.bytes().all(|b| b.is_ascii_digit()),
                                    "invalid NEAR distance"
                                );
                                let n: u32 = digits.parse()?;
                                ensure!(n <= 1_000_000, "NEAR distance exceeds 1000000");
                                Token::Near(n)
                            }
                            _ => Token::Word(s),
                        }
                    }
                }
            };
            out.push(Positioned { token, position });
        }
        Ok(out)
    }
}

struct Parser {
    tokens: Vec<Positioned>,
    idx: usize,
    nodes: usize,
}
impl Parser {
    fn token(&self) -> &Token {
        &self.tokens[self.idx].token
    }
    fn more(&mut self, n: usize) -> Result<()> {
        self.nodes += n;
        ensure!(self.nodes <= 512, "search expression too complex");
        Ok(())
    }
    fn primary(&mut self, depth: usize) -> Result<Expr> {
        ensure!(depth <= 32, "too many nested search groups");
        let t = self.token().clone();
        let pos = self.tokens[self.idx].position + 1;
        match t {
            Token::Left => {
                self.idx += 1;
                let e = self.parse(0, depth + 1)?;
                ensure!(
                    self.token() == &Token::Right,
                    "missing closing parenthesis at {pos}"
                );
                self.idx += 1;
                Ok(e)
            }
            Token::Word(s) => {
                self.idx += 1;
                let has_symbol = s.nfc().any(|c| !c.is_alphanumeric());
                if has_symbol {
                    self.more(1)?;
                    return Ok(Expr::Atom(Atom {
                        text: s,
                        exact: false,
                        literal: true,
                    }));
                }
                let exact = s.to_uppercase() == s && s.to_lowercase() != s;
                self.more(1)?;
                Ok(Expr::Atom(Atom {
                    text: s,
                    exact,
                    literal: false,
                }))
            }
            Token::Phrase(s) => {
                self.idx += 1;
                self.more(1)?;
                ensure!(!s.trim().is_empty(), "quoted phrase needs text at {pos}");
                let has_alnum = s.chars().any(char::is_alphanumeric);
                Ok(Expr::Atom(Atom {
                    text: s,
                    exact: true,
                    literal: !has_alnum,
                }))
            }
            Token::File(f) => {
                self.idx += 1;
                self.more(1)?;
                Ok(Expr::File(f))
            }
            _ => bail!("expected term at {pos}"),
        }
    }
    // Swift precedence: NEAR, implicit conjunction, binary NOT, AND, OR.
    fn parse(&mut self, min: u8, depth: usize) -> Result<Expr> {
        let mut left = self.primary(depth)?;
        loop {
            let op = self.token().clone();
            let prec = match op {
                Token::Or => 1,
                Token::And => 2,
                Token::Not => 3,
                Token::Word(_) | Token::Phrase(_) | Token::File(_) | Token::Left => 4,
                Token::Near(_) => 5,
                _ => break,
            };
            if prec < min {
                break;
            }
            if prec != 4 {
                self.idx += 1;
            }
            let right = self.parse(prec + 1, depth)?;
            self.more(1)?;
            left = match op {
                Token::Near(n) => {
                    let (Expr::Atom(a), Expr::Atom(b)) = (left, right) else {
                        bail!("NEAR requires two single terms or phrases")
                    };
                    ensure!(!a.literal && !b.literal, "NEAR requires searchable text");
                    Expr::Near(a, b, n)
                }
                Token::Not => Expr::Not(Box::new(left), Box::new(right)),
                Token::Or => {
                    if let Expr::Or(mut xs) = left {
                        xs.push(right);
                        Expr::Or(xs)
                    } else {
                        Expr::Or(vec![left, right])
                    }
                }
                _ => {
                    if let Expr::And(mut xs) = left {
                        xs.push(right);
                        Expr::And(xs)
                    } else {
                        Expr::And(vec![left, right])
                    }
                }
            };
        }
        Ok(left)
    }
}

pub(crate) struct SearchPlan {
    pub parsed: ParsedSearchQuery,
    pub expression: Option<Expr>,
    pub(crate) allows_literal_supplement: bool,
    literal_supplement: supplement::LiteralSupplement,
}

fn plan_structured(raw: &str) -> Result<SearchPlan> {
    let tokens = Lexer::lex(raw)?;
    let allows_literal_supplement = tokens
        .iter()
        .all(|item| matches!(item.token, Token::Word(_) | Token::End));
    let literal_supplement = supplement::LiteralSupplement::new(&tokens)?;
    let mut parser = Parser {
        tokens,
        idx: 0,
        nodes: 0,
    };
    let root = parser.parse(0, 0)?;
    ensure!(
        root.depth() <= 32,
        "search boolean nesting exceeds 32 levels"
    );
    ensure!(
        parser.token() == &Token::End,
        "unexpected token at {}",
        parser.tokens[parser.idx].position + 1
    );
    let mut files = Vec::new();
    let expression = root.extract_files(true, &mut files)?;
    let mut terms = Vec::new();
    if let Some(e) = &expression {
        e.highlights(&mut terms);
    }
    let mut seen = HashSet::new();
    terms.retain(|s| seen.insert(s.to_lowercase()));
    let fts_expression = expression.as_ref().and_then(Expr::fts).unwrap_or_default();
    Ok(SearchPlan {
        parsed: ParsedSearchQuery {
            fts_expression,
            file_filters: files,
            raw_terms: terms,
        },
        expression,
        allows_literal_supplement,
        literal_supplement,
    })
}

fn clean_degraded_token(piece: &str) -> String {
    let mut s = piece.trim_matches('"');
    if !s.contains("://") {
        let opens = s.chars().filter(|&c| c == '(').count();
        let closes = s.chars().filter(|&c| c == ')').count();
        if opens > closes {
            s = s.trim_start_matches('(');
        } else if closes > opens {
            s = s.trim_end_matches(')');
        }
    }
    let trimmed = s.trim();
    if trimmed.is_empty() {
        piece.to_owned()
    } else {
        trimmed.to_owned()
    }
}

fn plan_degraded_literal(raw: &str) -> Result<SearchPlan> {
    let pieces: Vec<String> = raw
        .split_whitespace()
        .take(64)
        .map(clean_degraded_token)
        .filter(|s| !s.is_empty())
        .collect();
    ensure!(!pieces.is_empty(), "empty search query");
    let mut atoms: Vec<Expr> = pieces
        .iter()
        .map(|text| {
            Expr::Atom(Atom {
                text: text.clone(),
                exact: false,
                literal: true,
            })
        })
        .collect();
    let expression = if atoms.len() == 1 {
        atoms.pop()
    } else {
        Some(Expr::And(atoms))
    };
    let mut raw_terms = pieces.clone();
    let mut seen = HashSet::new();
    raw_terms.retain(|s| seen.insert(s.to_lowercase()));
    let literal_supplement = supplement::LiteralSupplement::from_literals(&pieces)?;
    Ok(SearchPlan {
        parsed: ParsedSearchQuery {
            fts_expression: String::new(),
            file_filters: Vec::new(),
            raw_terms,
        },
        expression,
        allows_literal_supplement: true,
        literal_supplement,
    })
}

pub(crate) fn plan(raw: &str) -> Result<SearchPlan> {
    ensure!(
        raw.len() <= 16_384
            && !raw.contains('\0')
            && !raw.chars().any(|c| c.is_control() && !c.is_whitespace()),
        "invalid search length or control character"
    );
    match plan_structured(raw) {
        Ok(plan) => Ok(plan),
        Err(_) => plan_degraded_literal(raw),
    }
}

pub fn parse_structured_query(raw: &str) -> Result<ParsedSearchQuery> {
    Ok(plan(raw)?.parsed)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_boolean_and_file_filter() {
        let q = parse_structured_query("FSRS AND (记忆 OR 遗忘) file:guide").unwrap();
        assert_eq!(q.file_filters, vec!["guide"]);
        assert!(q.fts_expression.contains("AND"));
        assert!(q.fts_expression.contains("OR"));
    }

    #[test]
    fn degrades_malformed_queries_and_urls_to_literal_search() {
        for raw in [
            "\"unclosed quote",
            "(unclosed group",
            "trailing)",
            "https://example.com/wiki/Item_(draft",
            "file:",
            "AND OR",
            "\"\"",
        ] {
            let planned = plan(raw).unwrap_or_else(|e| panic!("query `{raw}` failed: {e}"));
            assert!(planned.expression.is_some(), "{raw}");
            assert!(!planned.parsed.raw_terms.is_empty(), "{raw}");
        }
        let unclosed = plan("\"hello world").unwrap();
        assert!(unclosed.expression.as_ref().unwrap().matches_text("Say hello world!"));
        let url = plan("https://example.com/a?x=(1").unwrap();
        assert!(url.expression.as_ref().unwrap().matches_text("See https://example.com/a?x=(1 today"));
    }

    #[test]
    fn preserves_symbols_and_per_atom_cjk_matching() {
        let cpp = plan("C++").unwrap();
        let expr = cpp.expression.as_ref().unwrap();
        assert!(expr.matches_text("Modern C++ memory model"));
        assert!(!expr.matches_text("Option C only"));

        let mixed = plan("PDF 批注").unwrap();
        let expr = mixed.expression.as_ref().unwrap();
        assert!(expr.matches_text("导出PDF全文批注"));
        assert!(expr.matches_text("PDF 持续批注验证"));
        assert!(!expr.matches_text("PDFs 批注"));
    }
}
