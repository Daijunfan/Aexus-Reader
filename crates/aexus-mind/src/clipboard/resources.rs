//! Pure resource capture and collision-safe paste preparation.
//! Inputs stay borrowed; graph rewriting starts only after byte validation succeeds.

#[path = "resources/allocation.rs"]
mod allocation;
#[path = "resources/references.rs"]
mod references;

use crate::resource_path as paths;
use crate::{decode_resource, Sheet, Workbook};
use anyhow::{Context, Result};
use serde_json::Value;
use std::collections::{HashMap, HashSet};

pub(super) struct CapturedResources {
    pub(super) resources: HashMap<String, String>,
    pub(super) manifest: HashMap<String, Value>,
}

pub(super) struct ResourceTransfer {
    pub(super) capsule: Sheet,
    pub(super) resources: HashMap<String, String>,
    pub(super) manifest: HashMap<String, Value>,
}

pub(super) fn capture(capsule: &Sheet, source: &Workbook) -> Result<CapturedResources> {
    let mut selected = HashSet::new();
    references::visit(capsule, &mut |reference, kind| {
        if let Some(path) = paths::resolve(reference, kind, &source.resources) {
            selected.insert(path.to_owned());
        }
        None
    });
    let mut paths: Vec<_> = selected.into_iter().collect();
    paths.sort_unstable();
    let mut resources = HashMap::with_capacity(paths.len());
    for path in paths {
        let encoded = source.resources.get(&path)
            .with_context(|| format!("missing captured resource {path}"))?;
        let _ = decode_resource(encoded)
            .with_context(|| format!("invalid captured resource Base64: {path}"))?;
        resources.insert(path, encoded.clone());
    }
    let mut manifest = HashMap::new();
    if let Some(entries) = source.manifest.get("file-entries").and_then(Value::as_object) {
        let selected: serde_json::Map<_, _> = entries.iter()
            .filter(|(path, _)| resources.contains_key(path.as_str()))
            .map(|(path, descriptor)| (path.clone(), descriptor.clone()))
            .collect();
        if !selected.is_empty() {
            manifest.insert("file-entries".into(), Value::Object(selected));
        }
    }
    Ok(CapturedResources { resources, manifest })
}

pub(super) fn prepare(
    mut capsule: Sheet,
    incoming: &HashMap<String, String>,
    incoming_manifest: &HashMap<String, Value>,
    destination: &Workbook,
) -> Result<ResourceTransfer> {
    let allocation = allocation::allocate(incoming, incoming_manifest, destination)?;
    let manifest = allocation::merge_manifest(incoming_manifest, &destination.manifest, &allocation.remapped);
    if !allocation.remapped.is_empty() {
        references::rewrite(&mut capsule, &mut |reference, kind| {
            let source = paths::resolve(reference, kind, incoming)?;
            allocation.remapped.get(source).map(|path| paths::encoded_reference(path))
        });
    }
    Ok(ResourceTransfer { capsule, resources: allocation.additions, manifest })
}

#[cfg(test)]
#[path = "resources/tests.rs"]
mod tests;
