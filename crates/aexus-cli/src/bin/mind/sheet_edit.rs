use super::workbook_commands::{parse_skeleton, select_sheet, Source};
use aexus_mind::{Sheet, Workbook, MIND_MAP_THEMES};
use anyhow::{anyhow, ensure, Result};
use clap::{Args, ValueEnum};
use serde_json::{json, Value};

#[derive(Clone, Copy, ValueEnum)]
enum Action {
    List,
    Add,
    Template,
    #[value(alias = "theme")]
    Update,
    Rename,
    #[value(alias = "delete")]
    Remove,
    #[value(alias = "reorder")]
    Move,
}

#[derive(Args)]
pub(super) struct SheetEdit {
    #[arg(value_enum)]
    action: Action,
    #[command(flatten)]
    pub(super) source: Source,
    #[arg(long, alias = "template")]
    id: Option<String>,
    #[arg(long, visible_alias = "name")]
    title: Option<String>,
    #[arg(long)]
    root: Option<String>,
    #[arg(long, visible_alias = "to")]
    index: Option<usize>,
    #[arg(long)]
    skeleton: Option<String>,
    #[arg(long)]
    theme: Option<String>,
    #[arg(long)]
    background: Option<String>,
    #[arg(long)]
    rainbow: Option<bool>,
    #[arg(long)]
    auto_balance: Option<bool>,
    #[arg(long)]
    free_position: Option<bool>,
    #[arg(long)]
    compact: Option<bool>,
    #[arg(long)]
    numbering: Option<bool>,
}

impl SheetEdit {
    pub(super) fn apply(&self, book: &mut Workbook) -> Result<(Value, bool)> {
        if matches!(self.action, Action::List) {
            return Ok((json!(book.sheets.iter().enumerate().map(|(i,s)|json!({"id":s.id,"number":i+1,"title":s.title,"root":s.root.title,"skeleton":s.skeleton,"theme":s.theme,"topicCount":s.topic_count()})).collect::<Vec<_>>()),false));
        }
        if matches!(self.action, Action::Template) {
            let id = self
                .id
                .as_deref()
                .ok_or_else(|| anyhow!("sheet template requires --id"))?;
            let (detail, seed) = super::catalog::template(id)?;
            let at = self.index.unwrap_or(book.sheets.len());
            ensure!(
                at <= book.sheets.len(),
                "sheet insertion index out of range"
            );
            for (key, value) in seed.resources {
                if let Some(old) = book.resources.get(&key) {
                    ensure!(old == &value, "template resource collision {key}");
                } else {
                    book.resources.insert(key, value);
                }
            }
            let ids: Vec<_> = seed.sheets.iter().map(|s| s.id.clone()).collect();
            book.sheets.splice(at..at, seed.sheets);
            return Ok((
                json!({"id":ids.first(),"templateID":detail["id"],"sheetIDs":ids,"addedSheets":ids.len()}),
                true,
            ));
        }
        let selected = select_sheet(book, self.id.as_deref().or(self.source.sheet.as_deref()))?;
        let sheet = match self.action {
            Action::Move => {
                let target = self
                    .index
                    .ok_or_else(|| anyhow!("sheet move requires --index"))?;
                ensure!(target < book.sheets.len(), "sheet destination out of range");
                let sheet = book.sheets.remove(selected);
                let id = sheet.id.clone();
                book.sheets.insert(target, sheet);
                return Ok((json!({"id":id,"index":target}), target != selected));
            }
            Action::Remove => {
                ensure!(book.sheets.len() > 1, "cannot remove the last sheet");
                let removed = book.sheets.remove(selected);
                let next = &book.sheets[selected.min(book.sheets.len() - 1)];
                for k in ["activeSheetId", "activeSheetID", "aexusActiveSheetID"] {
                    if book
                        .metadata
                        .get(k)
                        .and_then(Value::as_str)
                        .is_some_and(|v| v.eq_ignore_ascii_case(&removed.id))
                    {
                        book.metadata.insert(k.into(), json!(next.id));
                    }
                }
                return Ok((json!({"id":removed.id}), true));
            }
            Action::Add => {
                let at = self.index.unwrap_or(book.sheets.len());
                ensure!(
                    at <= book.sheets.len(),
                    "sheet insertion index out of range"
                );
                let title = self
                    .title
                    .clone()
                    .unwrap_or_else(|| format!("Sheet {}", book.sheets.len() + 1));
                let sheet =
                    Sheet::blank_mind_map(title, self.root.as_deref().unwrap_or("Central Topic"));
                book.sheets.insert(at, sheet);
                &mut book.sheets[at]
            }
            Action::Rename => {
                ensure!(self.title.is_some(), "sheet rename requires --title");
                &mut book.sheets[selected]
            }
            Action::Update => &mut book.sheets[selected],
            Action::List | Action::Template => unreachable!(),
        };
        if let Some(v) = &self.title {
            ensure!(!v.trim().is_empty(), "empty sheet title");
            sheet.title = v.clone();
        }
        if let Some(v) = &self.root {
            sheet.root.title = v.clone();
        }
        if let Some(v) = &self.skeleton {
            sheet.skeleton = parse_skeleton(v)?;
        }
        if let Some(v) = &self.theme {
            let theme = MIND_MAP_THEMES
                .iter()
                .find(|t| {
                    t.id.eq_ignore_ascii_case(v)
                        || t.name_zh == v
                        || t.name_en.eq_ignore_ascii_case(v)
                })
                .ok_or_else(|| anyhow!("unknown theme {v}"))?;
            sheet.apply_theme(theme);
        }
        if let Some(v) = &self.background {
            sheet.options.background = if v.eq_ignore_ascii_case("none") {
                None
            } else {
                let hex = v.strip_prefix('#').unwrap_or(v);
                ensure!(
                    matches!(hex.len(), 3 | 4 | 6 | 8) && hex.bytes().all(|c| c.is_ascii_hexdigit()),
                    "invalid background color {v}"
                );
                Some(format!("#{hex}"))
            };
        }
        if let Some(v) = self.rainbow {
            sheet.options.rainbow = v;
        }
        if let Some(v) = self.auto_balance {
            sheet.options.auto_balance = v;
        }
        if let Some(v) = self.free_position {
            sheet.options.free_position = v;
        }
        if let Some(v) = self.compact {
            sheet.options.compact = v;
        }
        if let Some(v) = self.numbering {
            sheet.options.numbering = v;
        }
        Ok((json!({"id":sheet.id,"title":sheet.title}), true))
    }
}
