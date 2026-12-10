//! Authored product data in catalog order; IDs and dates are materialized later.

use super::{CatalogEntry, SheetSeed, Template, TopicSeed};
use crate::{Skeleton, TaskInfo};

mod ideation;
mod learning;
mod operations;
mod personal;
mod product;
mod projects;
mod strategy;
mod structures;
mod teams;

impl TopicSeed {
    fn labelled(mut self, labels: &[&str]) -> Self {
        self.labels = strings(labels);
        self
    }
    fn structured(mut self, skeleton: Skeleton) -> Self {
        self.skeleton = Some(skeleton);
        self
    }
    fn scheduled(mut self, start: i64, due: i64) -> Self {
        self.schedule = Some([start, due]);
        self
    }
}

// Stable IDs and authored content from the v3.12.1 template library. IDs for canvas
// entities and calendar dates are instantiated on demand; the seeds contain neither.
fn strings(values: &[&str]) -> Vec<String> {
    values.iter().map(|value| (*value).to_owned()).collect()
}

fn node(title: &str) -> TopicSeed {
    TopicSeed { title: title.into(), ..Default::default() }
}

fn tree(title: &str, children: Vec<TopicSeed>) -> TopicSeed {
    TopicSeed { children, ..node(title) }
}

fn branch(title: &str, titles: &[&str]) -> TopicSeed {
    tree(title, titles.iter().map(|title| node(title)).collect())
}

fn task(title: &str, assignee: &str, progress: i64) -> TopicSeed {
    TopicSeed {
        task: Some(TaskInfo {
            assignee: assignee.into(),
            progress,
            ..Default::default()
        }),
        ..node(title)
    }
}

fn sheet(
    name: &str, root: &str, skeleton: Skeleton, theme: &str,
    guide: &str, children: Vec<TopicSeed>,
) -> SheetSeed {
    SheetSeed {
        name: name.into(),
        skeleton,
        theme: theme.into(),
        root: TopicSeed { notes: guide.into(), ..tree(root, children) },
        links: Vec::new(),
        boundaries: Vec::new(),
        summaries: Vec::new(),
    }
}

fn authored(
    id: &str, name: &str, category: &str, subtitle: &str, sheets: Vec<SheetSeed>,
) -> CatalogEntry {
    CatalogEntry::Authored(Template {
        id: id.into(),
        name: name.into(),
        category: category.into(),
        subtitle: subtitle.into(),
        sheets,
    })
}

fn structure(
    skeleton: Skeleton, theme: &str, root: &str, guide: &str, children: Vec<TopicSeed>,
) -> CatalogEntry {
    let name = skeleton.catalog_label().0;
    authored(&format!("structure-{}", skeleton.as_key()), name, "Structures", guide,
        vec![sheet(name, root, skeleton, theme, guide, children)])
}

pub(super) fn seeds() -> Vec<CatalogEntry> {
    let mut catalog = Vec::new();
    projects::featured(&mut catalog);
    structures::append(&mut catalog);
    ideation::append(&mut catalog);
    product::append(&mut catalog);
    strategy::append(&mut catalog);
    projects::append(&mut catalog);
    learning::append(&mut catalog);
    personal::append(&mut catalog);
    operations::append(&mut catalog);
    teams::append(&mut catalog);
    catalog
}
