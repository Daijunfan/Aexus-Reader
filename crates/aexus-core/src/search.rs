use anyhow::{anyhow, Result};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ParsedSearchQuery {
    pub fts_expression: String,
    pub file_filters: Vec<String>,
    pub raw_terms: Vec<String>,
}

/// Parses structured boolean full-text queries:
/// Supports uppercase `AND`, `OR`, `NOT`, `NEAR[/N]`, parentheses, quoted phrases, and `file:<name>`.
pub fn parse_structured_query(raw: &str) -> Result<ParsedSearchQuery> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Err(anyhow!("search query cannot be empty"));
    }

    let mut file_filters = Vec::new();
    let mut fts_tokens = Vec::new();
    let mut raw_terms = Vec::new();

    let chars: Vec<char> = trimmed.chars().collect();
    let mut i = 0;
    while i < chars.len() {
        while i < chars.len() && chars[i].is_whitespace() {
            i += 1;
        }
        if i >= chars.len() {
            break;
        }
        if chars[i] == '(' || chars[i] == ')' {
            fts_tokens.push(chars[i].to_string());
            i += 1;
            continue;
        }
        if chars[i] == '"' {
            let start = i + 1;
            i += 1;
            while i < chars.len() && chars[i] != '"' {
                i += 1;
            }
            let phrase: String = chars[start..i].iter().collect();
            if i < chars.len() {
                i += 1;
            }
            if !phrase.trim().is_empty() {
                raw_terms.push(phrase.clone());
                let escaped = phrase.replace('"', "\"\"");
                fts_tokens.push(format!("\"{escaped}\""));
            }
            continue;
        }
        let start = i;
        while i < chars.len() && !chars[i].is_whitespace() && chars[i] != '(' && chars[i] != ')' {
            i += 1;
        }
        let tok: String = chars[start..i].iter().collect();
        if let Some(file_pat) = tok.strip_prefix("file:") {
            let clean = file_pat.trim_matches('"').trim();
            if !clean.is_empty() {
                file_filters.push(clean.to_ascii_lowercase());
            }
            continue;
        }
        if tok == "AND" || tok == "OR" || tok == "NOT" || tok.starts_with("NEAR") {
            fts_tokens.push(tok);
        } else {
            raw_terms.push(tok.clone());
            let escaped = tok.replace('"', "\"\"");
            fts_tokens.push(format!("\"{escaped}\"*"));
        }
    }

    let fts_expression = fts_tokens.join(" ");
    Ok(ParsedSearchQuery {
        fts_expression,
        file_filters,
        raw_terms,
    })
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
}
