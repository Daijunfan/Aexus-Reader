use aexus_mind::{decode_resource, Skeleton};
use anyhow::{ensure, Context, Result};
use serde_json::Value;
use std::collections::HashMap;
use uuid::Uuid;

#[derive(Clone, Copy)]
pub(super) enum Schema {
    Envelope,
    Topic,
    Style,
    Task,
    Relationship,
    Boundary,
    Summary,
}

#[derive(Clone, Copy)]
enum Kind {
    Text,
    Number,
    Integer,
    Boolean,
    Identifier,
    Strings,
    Identifiers,
    Data,
    Point,
    Dictionary,
    Resources,
    SkeletonKey,
    Version,
    Object(Schema),
    Array(Schema),
}

struct Field {
    name: &'static str,
    kind: Kind,
    required: bool,
    reserved: bool,
}

const fn required(name: &'static str, kind: Kind) -> Field {
    Field { name, kind, required: true, reserved: true }
}

const fn optional(name: &'static str, kind: Kind) -> Field {
    Field { name, kind, required: false, reserved: true }
}

/// These native fields live in Topic.native_fields until the model exposes them.
const fn extension(name: &'static str, kind: Kind) -> Field {
    Field { name, kind, required: false, reserved: false }
}

use Kind::{
    Array, Boolean, Data, Dictionary, Identifier, Identifiers, Integer, Number, Object,
    Point, Resources, SkeletonKey, Strings, Text, Version,
};

const ENVELOPE_FIELDS: &[Field] = &[
    required("version", Version),
    required("topics", Array(Schema::Topic)),
    required("relationships", Array(Schema::Relationship)),
    required("boundaries", Array(Schema::Boundary)),
    required("summaries", Array(Schema::Summary)),
    required("resources", Resources),
    required("nativeExtras", Dictionary),
    required("resourceManifest", Dictionary),
];

const TOPIC_FIELDS: &[Field] = &[
    required("id", Identifier),
    required("title", Text),
    required("children", Array(Schema::Topic)),
    optional("skeleton", SkeletonKey),
    required("style", Object(Schema::Style)),
    required("notes", Text),
    required("labels", Strings),
    required("markers", Strings),
    optional("link", Text),
    extension("image", Data),
    optional("equation", Text),
    optional("task", Object(Schema::Task)),
    optional("callout", Text),
    optional("sticker", Text),
    optional("calloutOffset", Point),
    optional("calloutStyle", Object(Schema::Style)),
    extension("imagePlacement", Text),
    extension("attachmentName", Text),
    extension("attachmentResource", Text),
    required("collapsed", Boolean),
    optional("position", Point),
    optional("foreignID", Text),
    required("extras", Dictionary),
];

const STYLE_FIELDS: &[Field] = &[
    required("shape", Text),
    optional("fill", Text),
    optional("border", Text),
    optional("textColor", Text),
    optional("fontSize", Number),
    optional("fontName", Text),
    required("lineWidth", Number),
    required("lineStyle", Text),
    required("tapered", Boolean),
    required("handDrawn", Boolean),
    optional("fillOpacity", Number),
    optional("borderWidth", Number),
    optional("borderDash", Text),
    optional("branchDash", Text),
    optional("bold", Boolean),
    optional("italic", Boolean),
    optional("underline", Boolean),
    optional("strikethrough", Boolean),
    optional("textAlignment", Text),
    optional("fixedWidth", Number),
    optional("branchColor", Text),
    optional("fontWeight", Text),
    optional("textCase", Text),
    optional("shadow", Boolean),
    optional("quickStyle", Text),
];

const TASK_FIELDS: &[Field] = &[
    optional("start", Text),
    optional("due", Text),
    required("progress", Integer),
    required("assignee", Text),
];

const RELATIONSHIP_FIELDS: &[Field] = &[
    required("id", Identifier),
    required("source", Identifier),
    required("target", Identifier),
    required("title", Text),
    optional("control1", Point),
    optional("control2", Point),
    optional("lineStyle", Text),
    optional("lineShape", Text),
    optional("lineWidth", Number),
    optional("lineColor", Text),
    optional("startArrow", Text),
    optional("endArrow", Text),
];

const BOUNDARY_FIELDS: &[Field] = &[
    required("id", Identifier),
    required("topics", Identifiers),
    required("title", Text),
    optional("lineStyle", Text),
    optional("shape", Text),
    optional("fillColor", Text),
    optional("borderColor", Text),
    optional("borderWidth", Number),
];

const SUMMARY_FIELDS: &[Field] = &[
    required("id", Identifier),
    required("topics", Identifiers),
    required("title", Text),
    optional("braceShape", Text),
    optional("lineColor", Text),
    optional("topicStyle", Object(Schema::Style)),
];

impl Schema {
    fn fields(self) -> &'static [Field] {
        match self {
            Self::Envelope => ENVELOPE_FIELDS,
            Self::Topic => TOPIC_FIELDS,
            Self::Style => STYLE_FIELDS,
            Self::Task => TASK_FIELDS,
            Self::Relationship => RELATIONSHIP_FIELDS,
            Self::Boundary => BOUNDARY_FIELDS,
            Self::Summary => SUMMARY_FIELDS,
        }
    }
}

pub(super) fn reserved_fields(
    fields: &HashMap<String, Value>,
    schema: Schema,
    path: &str,
) -> Result<()> {
    for field in schema.fields().iter().filter(|field| field.reserved) {
        ensure!(
            !fields.contains_key(field.name),
            "{path}.{} conflicts with a typed clipboard field",
            field.name
        );
    }
    Ok(())
}

pub(super) fn identifier(raw: &str, path: &str) -> Result<Uuid> {
    let bytes = raw.as_bytes();
    ensure!(
        bytes.len() == 36 && bytes.iter().enumerate().all(|(index, byte)| {
            if matches!(index, 8 | 13 | 18 | 23) {
                *byte == b'-'
            } else {
                byte.is_ascii_hexdigit()
            }
        }),
        "{path} must be a hyphenated UUID"
    );
    Uuid::parse_str(raw).with_context(|| format!("{path} is not a valid UUID"))
}

fn string<'a>(value: &'a Value, path: &str) -> Result<&'a str> {
    value.as_str().with_context(|| format!("{path} must be a string"))
}

fn data(value: &Value, path: &str) -> Result<()> {
    decode_resource(string(value, path)?)
        .with_context(|| format!("{path} must be standard Base64 data"))?;
    Ok(())
}

fn finite(value: &Value) -> bool {
    value.as_f64().is_some_and(f64::is_finite)
}

pub(super) fn validate(value: &Value) -> Result<()> {
    let mut pending = vec![(value, Schema::Envelope, String::from("clipboard"))];
    while let Some((value, schema, path)) = pending.pop() {
        let object = value.as_object().with_context(|| format!("{path} must be an object"))?;
        for field in schema.fields() {
            let Some(value) = object.get(field.name).filter(|value| !value.is_null()) else {
                ensure!(!field.required, "{path}.{} is required", field.name);
                continue;
            };
            let location = format!("{path}.{}", field.name);
            match field.kind {
                Kind::Text => { string(value, &location)?; }
                Kind::Number => ensure!(finite(value), "{location} must be a finite number"),
                Kind::Integer => ensure!(value.as_i64().is_some(), "{location} must be an integer"),
                Kind::Boolean => ensure!(value.is_boolean(), "{location} must be a boolean"),
                Kind::Identifier => { identifier(string(value, &location)?, &location)?; }
                Kind::Strings | Kind::Identifiers => {
                    let values = value.as_array().with_context(|| format!("{location} must be an array"))?;
                    for (index, value) in values.iter().enumerate() {
                        let location = format!("{location}[{index}]");
                        let text = string(value, &location)?;
                        if matches!(field.kind, Kind::Identifiers) {
                            identifier(text, &location)?;
                        }
                    }
                }
                Kind::Data => data(value, &location)?,
                Kind::Point => {
                    let point = value.as_array().with_context(|| format!("{location} must be [x,y]"))?;
                    ensure!(
                        point.len() == 2 && point.iter().all(finite),
                        "{location} must contain two finite coordinates"
                    );
                }
                Kind::Dictionary => ensure!(value.is_object(), "{location} must be an object"),
                Kind::Resources => {
                    let resources = value.as_object().with_context(|| format!("{location} must be an object"))?;
                    for (name, value) in resources {
                        data(value, &format!("{location}[{name:?}]"))?;
                    }
                }
                Kind::SkeletonKey => {
                    let raw = string(value, &location)?;
                    ensure!(
                        Skeleton::ALL.iter().any(|skeleton| skeleton.as_key() == raw),
                        "{location} is not a native skeleton"
                    );
                }
                Kind::Version => ensure!(value.as_i64() == Some(1), "unsupported clipboard version"),
                Kind::Object(schema) => pending.push((value, schema, location)),
                Kind::Array(child_schema) => {
                    let values = value.as_array().with_context(|| format!("{location} must be an array"))?;
                    if matches!(schema, Schema::Envelope) && field.name == "topics" {
                        ensure!(!values.is_empty(), "clipboard topics must not be empty");
                    }
                    pending.extend(values.iter().enumerate().map(|(index, value)| {
                        (value, child_schema, format!("{location}[{index}]"))
                    }));
                }
            }
        }
    }
    Ok(())
}
