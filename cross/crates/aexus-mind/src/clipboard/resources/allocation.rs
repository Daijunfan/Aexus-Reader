//! Deterministic incoming-only resource allocation against an immutable destination.

use super::paths::{alias_family, import_path};
use crate::{decode_resource, Workbook};
use anyhow::{Context, Result};
use serde_json::Value;
use std::collections::{HashMap, HashSet};

type Resources = HashMap<String, String>;
type Manifest = HashMap<String, Value>;

pub(super) struct Allocation {
    pub(super) additions: Resources,
    pub(super) remapped: HashMap<String, String>,
}

enum ByteFamily {
    Uniform(Vec<u8>),
    Mixed,
}

struct Family<'a> {
    paths: Vec<&'a str>,
    bytes: Option<ByteFamily>,
}

impl Family<'_> {
    fn differs(&mut self, data: &[u8], existing: &Resources) -> Result<bool> {
        if self.bytes.is_none() {
            let first = self.paths.first().context("empty destination resource family")?;
            let sample = existing_bytes(existing, first)?;
            let mut mixed = false;
            for path in self.paths.iter().skip(1) {
                if existing_bytes(existing, path)? != sample {
                    mixed = true;
                    break;
                }
            }
            self.bytes = Some(if mixed { ByteFamily::Mixed } else { ByteFamily::Uniform(sample) });
        }
        Ok(match &self.bytes {
            Some(ByteFamily::Uniform(sample)) => sample != data,
            Some(ByteFamily::Mixed) => true,
            None => false,
        })
    }
}

fn existing_bytes(existing: &Resources, path: &str) -> Result<Vec<u8>> {
    let encoded = existing.get(path).with_context(|| format!("missing destination resource {path}"))?;
    decode_resource(encoded).with_context(|| format!("invalid destination resource Base64: {path}"))
}

fn family_differs(
    families: &mut HashMap<String, Family<'_>>,
    family: &str,
    data: &[u8],
    existing: &Resources,
) -> Result<bool> {
    match families.get_mut(family) {
        Some(family) => family.differs(data, existing),
        None => Ok(false),
    }
}

fn reserve(occupied: &mut HashMap<String, HashSet<String>>, path: &str) {
    occupied.entry(alias_family(path)).or_default().insert(path.to_owned());
}

fn file_entries(manifest: &Manifest) -> Option<&serde_json::Map<String, Value>> {
    manifest.get("file-entries")?.as_object()
}

pub(super) fn allocate(
    incoming: &Resources,
    incoming_manifest: &Manifest,
    destination: &Workbook,
) -> Result<Allocation> {
    let existing = &destination.resources;
    let originals: HashSet<_> = incoming.keys().map(String::as_str).collect();
    let reserved: HashSet<_> = file_entries(incoming_manifest).into_iter()
        .flat_map(|entries| entries.keys().map(String::as_str)).collect();
    let destination_reserved: HashSet<_> = file_entries(&destination.manifest).into_iter()
        .flat_map(|entries| entries.keys())
        .filter(|path| !existing.contains_key(path.as_str()))
        .map(String::as_str).collect();
    let mut occupied = HashMap::new();
    for path in originals.iter().chain(&reserved).chain(&destination_reserved) {
        reserve(&mut occupied, path);
    }
    let mut target_families: HashMap<String, Family<'_>> = HashMap::new();
    let mut additional_families: HashMap<String, Family<'_>> = HashMap::new();
    // Index only names here. Unrelated destination bytes are never decoded or cloned.
    for path in existing.keys() {
        reserve(&mut occupied, path);
        let family = alias_family(path);
        target_families.entry(family.clone())
            .or_insert_with(|| Family { paths: Vec::new(), bytes: None }).paths.push(path);
        if !originals.contains(path.as_str()) {
            additional_families.entry(family)
                .or_insert_with(|| Family { paths: Vec::new(), bytes: None }).paths.push(path);
        }
    }
    // Stable family samples also make malformed relevant-resource errors deterministic.
    for family in target_families.values_mut().chain(additional_families.values_mut()) {
        family.paths.sort_unstable();
    }
    let mut paths: Vec<_> = incoming.keys().collect();
    paths.sort_unstable();
    let mut assigned = HashSet::new();
    let mut additions = HashMap::new();
    let mut remapped = HashMap::new();
    for path in paths {
        let encoded = incoming.get(path).with_context(|| format!("missing incoming resource {path}"))?;
        let data = decode_resource(encoded).with_context(|| format!("invalid incoming resource Base64: {path}"))?;
        let family = alias_family(path);
        let different_entry = if existing.contains_key(path) {
            existing_bytes(existing, path)? != data
        } else {
            false
        };
        let shadowed_by_target = family_differs(&mut additional_families, &family, &data, existing)?;
        let shadows_target = !shadowed_by_target && !existing.contains_key(path)
            && family_differs(&mut target_families, &family, &data, existing)?;
        let mut target = path.to_owned();
        if different_entry || shadowed_by_target || shadows_target || destination_reserved.contains(path.as_str()) {
            let mut suffix = 2u64;
            loop {
                let candidate = import_path(path, suffix);
                let candidate_family = alias_family(&candidate);
                if !originals.contains(candidate.as_str())
                    && !reserved.contains(candidate.as_str())
                    && !destination_reserved.contains(candidate.as_str())
                {
                    let available = match occupied.get(&candidate_family) {
                        None => true,
                        Some(members) if members.len() == 1
                            && members.contains(&candidate) && !assigned.contains(&candidate)
                            && existing.contains_key(&candidate) => existing_bytes(existing, &candidate)? == data,
                        Some(_) => false,
                    };
                    if available {
                        target = candidate;
                        break;
                    }
                }
                suffix = suffix.checked_add(1).context("resource import suffix exhausted")?;
            }
            remapped.insert(path.to_owned(), target.clone());
        }
        reserve(&mut occupied, &target);
        assigned.insert(target.clone());
        if !existing.contains_key(&target) {
            additions.insert(target, encoded.clone());
        }
    }
    Ok(Allocation { additions, remapped })
}

pub(super) fn merge_manifest(
    incoming: &Manifest,
    destination: &Manifest,
    remapped: &HashMap<String, String>,
) -> Manifest {
    let mut result = destination.clone();
    let Some(entries) = file_entries(incoming).filter(|entries| !entries.is_empty()) else {
        return result;
    };
    // An opaque destination value is retained, not reinterpreted as an empty map.
    let mut merged = match destination.get("file-entries") {
        None => serde_json::Map::new(),
        Some(Value::Object(entries)) => entries.clone(),
        Some(_) => return result,
    };
    let mut rewritten = entries.clone();
    let mut sources: Vec<_> = remapped.keys().collect();
    sources.sort_unstable();
    for source in sources {
        let Some(target) = remapped.get(source) else { continue };
        if !entries.contains_key(target) {
            if let Some(descriptor) = entries.get(source) {
                rewritten.remove(source);
                rewritten.insert(target.clone(), descriptor.clone());
            }
        }
    }
    // Clipboard paste merges the complete supplied descriptor map, including
    // manifest-only entries. Existing descriptors always keep their ownership.
    for (path, descriptor) in rewritten {
        merged.entry(path).or_insert(descriptor);
    }
    result.insert("file-entries".into(), Value::Object(merged));
    result
}
