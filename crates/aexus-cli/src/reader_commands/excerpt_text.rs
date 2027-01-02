use super::*;
use std::ops::Range;

#[derive(clap::Args)]
pub(super) struct Cloze {
    pub(super) id: String,
    #[arg(long, aliases = ["word","answer"], conflicts_with_all=["range","markup"])]
    target: Option<String>,
    /// Swift-compatible UTF-16 location,length.
    #[arg(long, conflicts_with = "markup")]
    range: Option<String>,
    #[arg(long = "text", alias = "markup")]
    markup: Option<String>,
    #[arg(long, value_parser=clap::value_parser!(i32).range(1..=999))]
    index: Option<i32>,
    #[arg(long)]
    hint: Option<String>,
}

fn utf16_to_byte(text: &str, offset: usize) -> Result<usize> {
    let mut units = 0;
    for (byte, c) in text.char_indices() {
        if units == offset {
            return Ok(byte);
        }
        units += c.len_utf16();
        if units > offset {
            break;
        }
    }
    anyhow::ensure!(
        units == offset,
        "UTF-16 offset is outside the text or splits a surrogate pair"
    );
    Ok(text.len())
}

fn blocked_ranges(ex: &Excerpt) -> Result<Vec<Range<usize>>> {
    let mut occupied: Vec<_> = aexus_review::cloze::parse_cloze_tokens(&ex.text)
        .into_iter()
        .map(|token| token.start..token.end)
        .collect();
    for span in &ex.cloze_spans {
        let start = usize::try_from(span.location)?;
        let length = usize::try_from(span.length)?;
        let end = start
            .checked_add(length)
            .ok_or_else(|| anyhow!("invalid existing cloze range"))?;
        let bytes = utf16_to_byte(&ex.text, start)?..utf16_to_byte(&ex.text, end)?;
        if &ex.text[bytes.clone()] == span.answer_text.as_str() || span.answer_text.is_empty() {
            occupied.push(bytes);
        }
    }
    occupied.sort_by_key(|r| r.start);
    Ok(occupied)
}

fn free_range(text: &str, occupied: &[Range<usize>]) -> Option<Range<usize>> {
    let mut start = 0;
    for end in occupied.iter().map(Some).chain(std::iter::once(None)) {
        let limit = end.map(|r| r.start).unwrap_or(text.len());
        if start < limit {
            let part = &text[start..limit];
            let value = part.trim_matches(|c: char| {
                c.is_whitespace()
                    || c.is_ascii_punctuation()
                    || "，。；：！？、（）【】「」《》".contains(c)
            });
            if !value.is_empty() {
                let begin = start + part.find(value)?;
                return Some(begin..begin + value.len());
            }
        }
        if let Some(r) = end {
            start = start.max(r.end);
        }
    }
    None
}

pub(super) fn cloze(db: &AexusDatabase, output: &Output, args: Cloze) -> Result<()> {
    let old = excerpt(db, &args.id)?;
    ai_guard::check_page(&old.document_id, old.page_index)?;
    let mut ex = old.clone();
    let effective = ex.effective_cloze_markup();
    let tokens = aexus_review::cloze::parse_cloze_tokens(&effective);
    let next = args.index.unwrap_or_else(|| {
        tokens
            .iter()
            .map(|token| i32::try_from(token.index).unwrap_or(999))
            .max()
            .unwrap_or(0)
            + 1
    });
    anyhow::ensure!(
        (1..=999).contains(&next),
        "choose an existing cloze group with --index"
    );
    if aexus_review::cloze::has_cloze_markup(&ex.text) && !ex.cloze_spans.is_empty() {
        ex.text = effective;
        ex.cloze_spans.clear();
    }
    let inline = aexus_review::cloze::has_cloze_markup(&ex.text);
    let occupied = blocked_ranges(&ex)?;
    let available = |candidate: &Range<usize>| {
        !occupied
            .iter()
            .any(|r| candidate.start < r.end && r.start < candidate.end)
    };
    let hint = args.hint.filter(|s| !s.is_empty());
    if let Some(markup) = args
        .markup
        .as_ref()
        .filter(|s| aexus_review::cloze::has_cloze_markup(s))
    {
        ex.text = markup.clone();
        ex.cloze_spans.clear();
    } else {
        let range = if let Some(raw) = args.range {
            let (offset, len) = raw
                .split_once(',')
                .ok_or_else(|| anyhow!("range must use UTF-16 location,length"))?;
            let start = offset.trim().parse::<usize>()?;
            let len = len.trim().parse::<usize>()?;
            anyhow::ensure!(len > 0, "cloze length must be positive");
            let end = start
                .checked_add(len)
                .ok_or_else(|| anyhow!("range overflow"))?;
            utf16_to_byte(&ex.text, start)?..utf16_to_byte(&ex.text, end)?
        } else if let Some(target) = args.target.as_ref().or(args.markup.as_ref()) {
            nonempty(target, "answer")?;
            let matched = ex
                .text
                .match_indices(target.as_str())
                .map(|(i, s)| i..i + s.len())
                .find(&available);
            if let Some(matched) = matched {
                matched
            } else if args.markup.is_some() && !ex.text.contains(target.as_str()) {
                ex.text = target.clone();
                ex.cloze_spans.clear();
                let hint_part = hint.as_ref().map(|s| format!("::{s}")).unwrap_or_default();
                ex.text = format!("{{{{c{next}::{}{hint_part}}}}}", ex.text);
                return save(db, output, &old, ex);
            } else {
                anyhow::bail!("answer is missing or overlaps an existing cloze");
            }
        } else if let Some(range) = free_range(&ex.text, &occupied) {
            range
        } else if occupied.len() == 1 && ex.text[occupied[0].clone()].trim() == ex.text.trim() {
            return output.emit(&ex, || ex.effective_cloze_markup());
        } else {
            anyhow::bail!("no remaining text for a cloze");
        };
        anyhow::ensure!(available(&range), "range overlaps an existing cloze");
        let answer = ex.text[range.clone()].to_owned();
        if inline {
            let hint_part = hint.as_ref().map(|s| format!("::{s}")).unwrap_or_default();
            ex.text
                .replace_range(range, &format!("{{{{c{next}::{answer}{hint_part}}}}}"));
        } else {
            ex.cloze_spans.push(ClozeSpan {
                id: uuid::Uuid::new_v4().to_string().to_uppercase(),
                cloze_index: next,
                location: i32::try_from(ex.text[..range.start].encode_utf16().count())?,
                length: i32::try_from(answer.encode_utf16().count())?,
                answer_text: answer,
                hint,
            });
        }
    }
    save(db, output, &old, ex)
}

fn save(db: &AexusDatabase, output: &Output, old: &Excerpt, mut ex: Excerpt) -> Result<()> {
    ex.is_emphasis = true;
    ex.updated_at = now_millis();
    db.edit_excerpt_if_current(old, &ex)?;
    output.emit(&ex, || ex.effective_cloze_markup())
}
