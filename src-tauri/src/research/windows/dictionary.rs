use flate2::read::GzDecoder;
use std::{io::Read, ops::Range, sync::OnceLock};

struct Dictionary {
    text: String,
    rows: Vec<Range<usize>>,
}

impl Dictionary {
    fn load() -> Option<Self> {
        let mut text = String::new();
        GzDecoder::new(&include_bytes!("dictionary/terms.tsv.gz")[..])
            .read_to_string(&mut text)
            .ok()?;
        let rows = text
            .lines()
            .scan(0, |offset, line| {
                let start = *offset;
                *offset += line.len() + 1;
                Some(start..start + line.len())
            })
            .collect();
        Some(Self { text, rows })
    }

    fn row(&self, range: &Range<usize>) -> (&str, &str) {
        self.text[range.clone()]
            .split_once('\t')
            .expect("bundled dictionary records have a tab delimiter")
    }

    fn definition(&self, term: &str) -> Option<String> {
        let index = self
            .rows
            .binary_search_by(|range| self.row(range).0.cmp(term))
            .ok()?;
        let (_, record) = self.row(&self.rows[index]);
        let (source, value) = record.split_at(1);
        let definition = serde_json::from_str::<String>(value).ok()?;
        let credits = if source == "w" {
            "WikDict (Karl Bartel) / DBnary / Wiktionary · CC BY-SA 4.0"
        } else {
            "CC-CEDICT (MDBG) · CC BY-SA 4.0"
        };
        Some(format!("{definition}\n\n{credits}"))
    }
}

pub(super) fn lookup(term: &str) -> (bool, Option<String>) {
    static LOCAL: OnceLock<Option<Dictionary>> = OnceLock::new();
    let Some(dictionary) = LOCAL.get_or_init(Dictionary::load) else {
        return (false, None);
    };
    let term = term
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
        .to_lowercase();
    let definition = dictionary.definition(&term).or_else(|| {
        let word = term.trim_matches(
            &[
                '.', ',', ';', ':', '!', '?', '。', '，', '；', '：', '！', '？', '“', '”', '"',
            ][..],
        );
        (word != term)
            .then(|| dictionary.definition(word))
            .flatten()
    });
    (true, definition)
}

#[cfg(test)]
mod tests {
    use super::lookup;

    #[test]
    fn bundled_dictionary_indexes_english_and_both_chinese_scripts() {
        let (available, english) = lookup(" Cognition ");
        let english = english.unwrap();
        assert!(available && english.contains("认识") && english.contains("ˈnɪʃ"));
        let (_, simplified) = lookup("认知");
        let (_, traditional) = lookup("認知。");
        assert_eq!(simplified, traditional);
        assert!(simplified.unwrap().contains("cognition"));
        assert_eq!(lookup("this-word-is-absent-139f"), (true, None));
    }
}
