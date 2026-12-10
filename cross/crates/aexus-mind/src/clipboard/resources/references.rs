//! One recognized-field traversal serves collection and in-place rewriting.
//! Origin provenance belongs to native; arbitrary JSON strings remain opaque.

use super::paths::ReferenceKind;
use super::super::native::{rewrite_origin_children, visit_origin_children};
use crate::{decode_resource, Sheet};
use serde_json::Value;

type Visitor<'a> = dyn FnMut(&str, ReferenceKind) -> Option<String> + 'a;

enum Slot<'a> {
    Read(&'a Value),
    Write(&'a mut Value),
}

impl<'a> Slot<'a> {
    fn value(&self) -> &Value {
        match self {
            Self::Read(value) => value,
            Self::Write(value) => value,
        }
    }

    fn field(self, key: &str) -> Option<Self> {
        match self {
            Self::Read(value) => value.get(key).map(Self::Read),
            Self::Write(value) => value.get_mut(key).map(Self::Write),
        }
    }

    fn fields(self) -> impl Iterator<Item = (&'a str, Slot<'a>)> + 'a {
        let (read, write) = match self {
            Self::Read(value) => (value.as_object(), None),
            Self::Write(value) => (None, value.as_object_mut()),
        };
        read.into_iter().flat_map(|object| object.iter())
            .map(|(key, value)| (key.as_str(), Slot::Read(value)))
            .chain(write.into_iter().flat_map(|object| object.iter_mut())
                .map(|(key, value)| (key.as_str(), Slot::Write(value))))
    }

    fn elements(self) -> impl Iterator<Item = Slot<'a>> + 'a {
        let (read, write) = match self {
            Self::Read(value) => (value.as_array(), None),
            Self::Write(value) => (None, value.as_array_mut()),
        };
        read.into_iter().flat_map(|array| array.iter()).map(Slot::Read)
            .chain(write.into_iter().flat_map(|array| array.iter_mut()).map(Slot::Write))
    }

    fn reference(self, kind: ReferenceKind, visitor: &mut Visitor<'_>) {
        // Native clipboard image materialization treats data URIs as inline Data.
        let replacement = self.value().as_str()
            .filter(|source| !matches!(kind, ReferenceKind::Image) || !source.starts_with("data:"))
            .and_then(|source| visitor(source, kind));
        if let (Self::Write(value), Some(replacement)) = (self, replacement) {
            *value = Value::String(replacement);
        }
    }
}

fn children<'a>(value: Slot<'a>, pending: &mut Vec<Slot<'a>>) {
    for (group, values) in value.fields() {
        if matches!(group, "attached" | "detached" | "summary" | "callout") {
            pending.extend(values.elements());
        }
    }
}

fn fields<'a>(
    entries: impl Iterator<Item = (&'a str, Slot<'a>)>,
    include_href: bool,
    include_image: bool,
    pending: &mut Vec<Slot<'a>>,
    visitor: &mut Visitor<'_>,
) {
    for (key, value) in entries {
        match key {
            "href" if include_href => value.reference(ReferenceKind::Attachment, visitor),
            "image" if include_image => {
                if let Some(source) = value.field("src") {
                    source.reference(ReferenceKind::Image, visitor);
                }
            }
            "children" => children(value, pending),
            _ => {}
        }
    }
}

fn native_topics<'a>(
    entries: impl Iterator<Item = (&'a str, Slot<'a>)>,
    include_href: bool,
    include_image: bool,
    visitor: &mut Visitor<'_>,
) {
    let mut pending = Vec::new();
    fields(entries, include_href, include_image, &mut pending, visitor);
    while let Some(topic) = pending.pop() {
        fields(topic.fields(), true, true, &mut pending, visitor);
    }
}

/// Flattened cross image values may be native inline Data or an explicit locator.
/// Explicit descriptor src remains a reference even when its text is valid Base64.
fn model_image(image: Slot<'_>, visitor: &mut Visitor<'_>) {
    if image.value().is_object() {
        if let Some(source) = image.field("src") {
            source.reference(ReferenceKind::Image, visitor);
        }
        return;
    }
    let inline = image.value().as_str().is_some_and(|source| {
        source.starts_with("data:")
            || (!source.starts_with("xap:") && decode_resource(source).is_ok())
    });
    if !inline {
        image.reference(ReferenceKind::Image, visitor);
    }
}

pub(super) fn visit(sheet: &Sheet, visitor: &mut Visitor<'_>) {
    let mut pending: Vec<_> = std::iter::once(&sheet.root).chain(&sheet.floating).collect();
    while let Some(topic) = pending.pop() {
        if let Some(link) = &topic.link {
            let _ = visitor(link, ReferenceKind::Attachment);
        }
        let include_image = !matches!(topic.native_fields.get("image"), Some(Value::Null));
        if let Some(image) = topic.native_fields.get("image") {
            model_image(Slot::Read(image), visitor);
        }
        native_topics(
            topic.extras.iter().map(|(key, value)| (key.as_str(), Slot::Read(value))),
            false,
            include_image,
            visitor,
        );
        pending.extend(&topic.children);
    }
    // Sheet-level native children are meaningful; its own href/image are not.
    native_topics(
        sheet.extras.iter().map(|(key, value)| (key.as_str(), Slot::Read(value))),
        false,
        false,
        visitor,
    );
    visit_origin_children(sheet, |child| {
        native_topics(child.iter().map(|(key, value)| (key.as_str(), Slot::Read(value))), true, true, visitor);
    });
}

pub(super) fn rewrite(sheet: &mut Sheet, visitor: &mut Visitor<'_>) {
    let mut pending: Vec<_> = std::iter::once(&mut sheet.root).chain(&mut sheet.floating).collect();
    while let Some(topic) = pending.pop() {
        if let Some(link) = &mut topic.link {
            if let Some(replacement) = visitor(link, ReferenceKind::Attachment) {
                *link = replacement;
            }
        }
        let include_image = !matches!(topic.native_fields.get("image"), Some(Value::Null));
        if let Some(image) = topic.native_fields.get_mut("image") {
            model_image(Slot::Write(image), visitor);
        }
        native_topics(
            topic.extras.iter_mut().map(|(key, value)| (key.as_str(), Slot::Write(value))),
            false,
            include_image,
            visitor,
        );
        pending.extend(&mut topic.children);
    }
    drop(pending);
    native_topics(
        sheet.extras.iter_mut().map(|(key, value)| (key.as_str(), Slot::Write(value))),
        false,
        false,
        visitor,
    );
    rewrite_origin_children(sheet, |child| {
        native_topics(child.iter_mut().map(|(key, value)| (key.as_str(), Slot::Write(value))), true, true, visitor);
    });
}
