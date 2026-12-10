//! Built-in template catalog, materialization, and native marker vocabulary.

mod catalog;
mod markers;
mod materialize;
mod seeds;

use crate::{Skeleton, TaskInfo};
use serde_json::{json, Value};

pub use self::catalog::{canonical_id, list};
pub use self::markers::{edit_markers, markers};
pub use self::materialize::make;

#[derive(Clone)]
struct Template {
    id: String,
    name: String,
    category: String,
    subtitle: String,
    sheets: Vec<SheetSeed>,
}
#[derive(Clone)]
struct SheetSeed {
    name: String,
    skeleton: Skeleton,
    theme: String,
    root: TopicSeed,
    links: Vec<[String; 3]>,
    boundaries: Vec<Vec<String>>,
    summaries: Vec<Vec<String>>,
}
#[derive(Clone, Default)]
struct TopicSeed {
    title: String,
    children: Vec<Self>,
    notes: String,
    labels: Vec<String>,
    markers: Vec<String>,
    callout: Option<String>,
    skeleton: Option<Skeleton>,
    task: Option<TaskInfo>,
    schedule: Option<[i64; 2]>,
}

impl TopicSeed {
    fn count(&self) -> usize {
        1 + self.children.iter().map(Self::count).sum::<usize>()
    }
}

// Orientation variants use the same authored example as their family. Keep them
// in catalog order and instantiate their own sheet/title/ID when expanding it.
enum CatalogEntry {
    Variant { variant: Skeleton, sample: Skeleton },
    Authored(Template),
}

pub fn styles() -> Value {
    json!({"shapes":["rounded","rectangle","ellipse","diamond","pill","underline","none","parallelogram","hexagon","cloud","bracket","callout"],
        "lineStyles":["curve","straight","elbow","dashed"],"borderDashes":["solid","dashed","dotted"],
        "textAlignments":["left","center","right"],"fillOpacityRange":[0,1],"borderWidthRange":[0,12],
        "textToggles":["bold","italic","underline","strikethrough"]})
}

#[cfg(test)]
mod tests;
