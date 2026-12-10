//! Instantiate fresh canvas identities and caller-provided schedule dates.

use super::{catalog::find, SheetSeed, TopicSeed};
use crate::{Boundary, Relationship, Sheet, Skeleton, Summary, Topic, Workbook};
use anyhow::{Context, Result};
use serde_json::{json, Value};
use std::collections::HashMap;

impl TopicSeed {
    fn build(&self, date: &dyn Fn(i64)->Option<String>, ids: &mut HashMap<String, Option<String>>) -> Result<Topic> {
        let mut t = Topic::new(&self.title);
        ids.entry(self.title.clone())
            .and_modify(|id| *id = None)
            .or_insert_with(|| Some(t.id.clone()));
        t.notes.clone_from(&self.notes);
        t.labels.clone_from(&self.labels);
        t.markers.clone_from(&self.markers);
        t.skeleton = self.skeleton;
        t.callout.clone_from(&self.callout);
        t.task.clone_from(&self.task);
        if let (Some(task), Some([start, due])) = (&mut t.task, self.schedule) {
            task.start = date(start);
            task.due = date(due);
        }
        t.children = self
            .children
            .iter()
            .map(|c| c.build(date, ids))
            .collect::<Result<_>>()?;
        Ok(t)
    }
}

impl SheetSeed {
    fn sheet(&self, date: &dyn Fn(i64)->Option<String>) -> Result<Sheet> {
        let mut ids = HashMap::new();
        let mut root = self.root.build(date, &mut ids)?;
        root.style.font_size = Some(22.);
        root.style.shape = if matches!(
            self.skeleton,
            Skeleton::FishboneLeft | Skeleton::FishboneRight
        ) {
            "pill"
        } else {
            "rounded"
        }
        .into();
        let mut sheet = Sheet::new(&self.name, root);
        sheet.skeleton = self.skeleton;
        sheet.theme.clone_from(&self.theme);
        let lookup = |title: &str| ids.get(title).and_then(|x| x.as_deref());
        for [from, to, title] in &self.links {
            if let (Some(a), Some(b)) = (lookup(from), lookup(to)) {
                sheet.relationships.push(Relationship::new(a, b, title));
            }
        }
        for (is_summary, groups) in [(false, &self.boundaries), (true, &self.summaries)] {
            for group in groups {
                let Some((title, members)) = group.split_first() else {
                    continue;
                };
                if members.is_empty() {
                    continue;
                }
                if let Some(ids) = members
                    .iter()
                    .map(|s| lookup(s).map(str::to_owned))
                    .collect::<Option<Vec<_>>>()
                {
                    if is_summary {
                        sheet.summaries.push(Summary::new(ids, title));
                    } else {
                        sheet.boundaries.push(Boundary::new(ids, title));
                    }
                }
            }
        }
        Ok(sheet)
    }
}

pub fn make(id: &str, date: &dyn Fn(i64)->Option<String>) -> Result<(Value, Workbook)> {
    let t = find(id).with_context(|| format!("unknown template {id}"))?;
    let book = Workbook::new(
        t.sheets
            .iter()
            .map(|s| s.sheet(date))
            .collect::<Result<_>>()?,
    );
    let mut detail = t.metadata();
    detail["sheets"]=json!(t.sheets.iter().map(|s|json!({"title":s.name,"rootTitle":s.root.title,"skeleton":s.skeleton,"theme":s.theme,"topics":s.root.count()})).collect::<Vec<_>>());
    detail["topics"] = detail["topicCount"].clone();
    Ok((detail, book))
}
