use aexus_mind::{encode_resource, Point2D, TaskInfo, Topic, Workbook};
use anyhow::{bail, ensure, Context, Result};
use serde_json::{json, Value};
use std::{
    collections::HashMap,
    fs::File,
    io::{Cursor, Read},
    path::Path,
};

/// Attributes exposed by the offline topic commands and study-session edits.
#[derive(clap::Args, Clone, Debug, Default)]
pub(super) struct TopicFields {
    /// Markers as CSV or a JSON string array.
    #[arg(long, alias = "marker")]
    markers: Option<String>,
    /// Hyperlink or none.
    #[arg(long, alias = "href")]
    link: Option<String>,
    /// Image file to embed, or none.
    #[arg(long)]
    image: Option<String>,
    /// File to attach to this topic, or none.
    #[arg(long)]
    attachment: Option<String>,
    /// LaTeX expression or none.
    #[arg(long)]
    equation: Option<String>,
    /// Callout text or none.
    #[arg(long)]
    callout: Option<String>,
    /// Fold or expand this topic.
    #[arg(long)]
    collapsed: Option<String>,
    /// Canvas position as x,y or none.
    #[arg(long, allow_hyphen_values = true, conflicts_with_all = ["x", "y"])]
    position: Option<String>,
    #[arg(long, requires = "y", allow_hyphen_values = true)]
    x: Option<String>,
    #[arg(long, requires = "x", allow_hyphen_values = true)]
    y: Option<String>,
    /// Topic shape.
    #[arg(long)]
    shape: Option<String>,
    #[arg(long)]
    fill: Option<String>,
    #[arg(long)]
    border: Option<String>,
    #[arg(long)]
    text_color: Option<String>,
    /// Font size from 1 to 512, or none.
    #[arg(long)]
    font_size: Option<String>,
    #[arg(long)]
    font_name: Option<String>,
    /// Branch line width from 0 to 128.
    #[arg(long)]
    line_width: Option<String>,
    #[arg(long)]
    line_style: Option<String>,
    #[arg(long)]
    fill_opacity: Option<String>,
    #[arg(long)]
    border_width: Option<String>,
    #[arg(long)]
    border_dash: Option<String>,
    #[arg(long)]
    bold: Option<String>,
    #[arg(long)]
    italic: Option<String>,
    #[arg(long)]
    underline: Option<String>,
    #[arg(long)]
    strikethrough: Option<String>,
    #[arg(long)]
    text_alignment: Option<String>,
    #[arg(long)]
    tapered: Option<String>,
    #[arg(long)]
    hand_drawn: Option<String>,
    /// A task JSON object, true to track, or none to remove.
    #[arg(long)]
    task: Option<String>,
    /// Task completion percentage. Setting a parent updates tracked subtasks.
    #[arg(long)]
    progress: Option<String>,
    /// Task start date or none.
    #[arg(long)]
    start: Option<String>,
    /// Task due date or none.
    #[arg(long)]
    due: Option<String>,
    #[arg(long)]
    assignee: Option<String>,
}

fn inherited(raw: &str) -> bool {
    matches!(
        raw.trim().to_ascii_lowercase().as_str(),
        "none" | "null" | "inherit"
    )
}

fn optional(raw: &str) -> Option<String> {
    (!inherited(raw)).then(|| raw.to_owned())
}

fn boolean(raw: &str, name: &str) -> Result<bool> {
    match raw.trim().to_ascii_lowercase().as_str() {
        "true" | "yes" | "on" | "1" => Ok(true),
        "false" | "no" | "off" | "0" => Ok(false),
        _ => bail!("--{name} expects true or false"),
    }
}

fn number(raw: &str, name: &str, min: f64, max: f64) -> Result<f64> {
    let n = raw
        .trim()
        .parse::<f64>()
        .with_context(|| format!("--{name} expects a number"))?;
    ensure!(
        n.is_finite() && (min..=max).contains(&n),
        "--{name} must be from {min} to {max}"
    );
    Ok(n)
}

fn choice(raw: &str, name: &str, values: &[&str]) -> Result<Option<String>> {
    if inherited(raw) {
        return Ok(None);
    }
    let key = raw.to_ascii_lowercase();
    ensure!(
        values.contains(&key.as_str()),
        "--{name} expects {} or none",
        values.join(", ")
    );
    Ok(Some(key))
}

pub(super) fn string_list(raw: &str) -> Result<Vec<String>> {
    if inherited(raw) || raw.trim().is_empty() {
        return Ok(Vec::new());
    }
    if raw.trim_start().starts_with('[') {
        return Ok(serde_json::from_str(raw)?);
    }
    Ok(raw
        .split(',')
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_owned)
        .collect())
}

fn read_media(path: &Path) -> Result<Vec<u8>> {
    const MAX: u64 = 128 * 1024 * 1024;
    let file = File::open(path).with_context(|| format!("open {}", path.display()))?;
    ensure!(file.metadata()?.len() <= MAX, "attachment exceeds 128 MiB");
    let mut bytes = Vec::new();
    file.take(MAX + 1).read_to_end(&mut bytes)?;
    ensure!(bytes.len() as u64 <= MAX, "attachment exceeds 128 MiB");
    Ok(bytes)
}

fn resource_name(extension: &str) -> String {
    let extension: String = extension
        .chars()
        .filter(char::is_ascii_alphanumeric)
        .take(12)
        .collect();
    let id = uuid::Uuid::new_v4();
    if extension.is_empty() {
        format!("resources/aexus-cli-{id}")
    } else {
        format!("resources/aexus-cli-{id}.{extension}")
    }
}

fn image_update(topic: &mut Topic, raw: &str) -> Result<()> {
    let mut image = topic
        .extras
        .get("image")
        .and_then(Value::as_object)
        .cloned()
        .unwrap_or_default();
    let mut app = topic
        .extras
        .get("aexus")
        .and_then(Value::as_object)
        .cloned()
        .unwrap_or_default();
    if inherited(raw) {
        topic.native_fields.remove("image");
        image.remove("src");
        app.remove("imageIntrinsicSize");
    } else {
        let bytes = read_media(Path::new(raw))?;
        let encoded = encode_resource(&bytes);
        if topic.native_fields.get("image").and_then(Value::as_str) == Some(encoded.as_str()) {
            return Ok(());
        }
        let reader = image::ImageReader::new(Cursor::new(&bytes)).with_guessed_format()?;
        let fmt = reader.format().context("unsupported image format")?;
        let (w, h) = reader.into_dimensions().context("invalid image header")?;
        let extension = fmt.extensions_str().first().copied().unwrap_or("img");
        image.insert(
            "src".into(),
            json!(format!("xap:{}", resource_name(extension))),
        );
        app.insert("imageIntrinsicSize".into(), json!({"width":w,"height":h}));
        topic
            .native_fields
            .insert("image".into(), Value::String(encoded));
    }
    image.remove("width");
    image.remove("height");
    for (key, obj) in [("image", image), ("aexus", app)] {
        if obj.is_empty() {
            topic.extras.remove(key);
        } else {
            topic.extras.insert(key.into(), Value::Object(obj));
        }
    }
    Ok(())
}

fn attachment_update(topic: &mut Topic, raw: &str) -> Result<()> {
    let prior = topic
        .native_fields
        .get("attachmentResource")
        .and_then(Value::as_str)
        .or_else(|| {
            topic
                .extras
                .get("aexus")?
                .get("attachmentResource")?
                .as_str()
        });
    if inherited(raw) {
        if prior.is_some_and(|key| {
            topic.link.as_deref() == Some(key)
                || topic.link.as_deref() == Some(format!("xap:{key}").as_str())
        }) {
            topic.link = None;
        }
        topic.native_fields.remove("attachmentResource");
        topic.native_fields.remove("attachmentName");
        topic.native_fields.remove("aexusPendingAttachmentBytes");
    } else {
        let path = Path::new(raw);
        let bytes = read_media(path)?;
        let name = path
            .file_name()
            .context("attachment needs a file name")?
            .to_string_lossy();
        let resource = resource_name(path.extension().and_then(|s| s.to_str()).unwrap_or(""));
        topic.link = Some(format!("xap:{resource}"));
        topic
            .native_fields
            .insert("attachmentResource".into(), json!(resource));
        topic
            .native_fields
            .insert("attachmentName".into(), json!(name));
        topic.native_fields.insert(
            "aexusPendingAttachmentBytes".into(),
            Value::String(encode_resource(&bytes)),
        );
    }
    let mut app = topic
        .extras
        .get("aexus")
        .and_then(Value::as_object)
        .cloned()
        .unwrap_or_default();
    for key in ["attachmentName", "attachmentResource"] {
        if let Some(v) = topic.native_fields.get(key) {
            app.insert(key.into(), v.clone());
        } else {
            app.remove(key);
        }
    }
    if app.is_empty() {
        topic.extras.remove("aexus");
    } else {
        topic.extras.insert("aexus".into(), Value::Object(app));
    }
    Ok(())
}

impl TopicFields {
    pub(super) fn apply(&self, topic: &mut Topic) -> Result<()> {
        // Stage the edited record alone. Validation or file I/O cannot leave half an edit.
        let children = std::mem::take(&mut topic.children);
        let mut updated = topic.clone();
        topic.children = children;
        self.configure(&mut updated)?;
        let progress = self.configure_task(&mut updated)?;
        updated.children = std::mem::take(&mut topic.children);
        if let Some(progress) = progress {
            if !cascade(&mut updated, progress) {
                updated.task.get_or_insert_with(TaskInfo::default).progress = progress;
            }
        }
        *topic = updated;
        Ok(())
    }

    fn configure(&self, topic: &mut Topic) -> Result<()> {
        if let Some(v) = &self.markers {
            topic.markers = string_list(v)?;
        }
        if let Some(v) = &self.link {
            topic.link = optional(v);
        }
        if let Some(v) = &self.image {
            image_update(topic, v)?;
        }
        if let Some(v) = &self.attachment {
            attachment_update(topic, v)?;
        }
        if let Some(v) = &self.equation {
            topic.equation = optional(v);
        }
        if let Some(v) = &self.callout {
            topic.callout = optional(v);
        }
        if let Some(v) = &self.collapsed {
            topic.collapsed = boolean(v, "collapsed")?;
        }
        if let Some(v) = &self.position {
            topic.position = if inherited(v) {
                None
            } else {
                let (x, y) = v
                    .split_once(',')
                    .context("--position expects x,y or none")?;
                Some(Point2D::new(
                    number(x, "position", -1e9, 1e9)?,
                    number(y, "position", -1e9, 1e9)?,
                ))
            };
        } else if let (Some(x), Some(y)) = (&self.x, &self.y) {
            topic.position = Some(Point2D::new(
                number(x, "x", -1e9, 1e9)?,
                number(y, "y", -1e9, 1e9)?,
            ));
        }
        let s = &mut topic.style;
        if let Some(v) = &self.shape {
            s.shape = v.clone();
        }
        if let Some(v) = &self.line_style {
            s.line_style = v.clone();
        }
        if let Some(v) = &self.line_width {
            s.line_width = number(v, "line-width", 0., 128.)?;
        }
        if let Some(v) = &self.tapered {
            s.tapered = boolean(v, "tapered")?;
        }
        if let Some(v) = &self.hand_drawn {
            s.hand_drawn = boolean(v, "hand-drawn")?;
        }
        for (value, target) in [
            (&self.fill, &mut s.fill),
            (&self.border, &mut s.border),
            (&self.text_color, &mut s.text_color),
            (&self.font_name, &mut s.font_name),
        ] {
            if let Some(v) = value {
                *target = optional(v);
            }
        }
        for (value, target, name, min, max) in [
            (&self.font_size, &mut s.font_size, "font-size", 1., 512.),
            (
                &self.fill_opacity,
                &mut s.fill_opacity,
                "fill-opacity",
                0.,
                1.,
            ),
            (
                &self.border_width,
                &mut s.border_width,
                "border-width",
                0.,
                12.,
            ),
        ] {
            if let Some(v) = value {
                *target = if inherited(v) {
                    None
                } else {
                    Some(number(v, name, min, max)?)
                };
            }
        }
        for (value, target, name) in [
            (&self.bold, &mut s.bold, "bold"),
            (&self.italic, &mut s.italic, "italic"),
            (&self.underline, &mut s.underline, "underline"),
            (&self.strikethrough, &mut s.strikethrough, "strikethrough"),
        ] {
            if let Some(v) = value {
                *target = if inherited(v) {
                    None
                } else {
                    Some(boolean(v, name)?)
                };
            }
        }
        if let Some(v) = &self.border_dash {
            s.border_dash = choice(v, "border-dash", &["solid", "dashed", "dotted"])?;
        }
        if let Some(v) = &self.text_alignment {
            s.text_alignment = choice(v, "text-alignment", &["left", "center", "right"])?;
        }
        Ok(())
    }

    fn configure_task(&self, topic: &mut Topic) -> Result<Option<i32>> {
        let mut progress = self
            .progress
            .as_ref()
            .map(|v| v.parse::<i32>())
            .transpose()
            .context("--progress expects an integer")?;
        ensure!(
            progress.map_or(true, |n| (0..=100).contains(&n)),
            "--progress must be from 0 to 100"
        );
        if let Some(v) = &self.task {
            if v.trim_start().starts_with('{') {
                let task: TaskInfo = serde_json::from_str(v).context("invalid task JSON")?;
                ensure!(
                    (0..=100).contains(&task.progress),
                    "task progress must be from 0 to 100"
                );
                progress = progress.or(Some(task.progress));
                topic.task = Some(task);
            } else if inherited(v) || !boolean(v, "task")? {
                topic.task = None;
                return Ok(None);
            } else {
                topic.task.get_or_insert_with(TaskInfo::default);
            }
        }
        if self.start.is_some() || self.due.is_some() || self.assignee.is_some() {
            let task = topic.task.get_or_insert_with(TaskInfo::default);
            if let Some(v) = &self.start {
                task.start = optional(v);
            }
            if let Some(v) = &self.due {
                task.due = optional(v);
            }
            if let Some(v) = &self.assignee {
                task.assignee = v.clone();
            }
        }
        Ok(progress)
    }
}

fn cascade(topic: &mut Topic, progress: i32) -> bool {
    let mut tracked = false;
    for child in &mut topic.children {
        tracked |= cascade(child, progress);
    }
    if let Some(task) = &mut topic.task {
        task.progress = progress;
        tracked = true;
    }
    tracked
}

fn finalize_topic(
    topic: &mut Topic,
    resources: &mut HashMap<String, String>,
) -> Result<(i64, i64)> {
    if let Some(encoded) = topic.native_fields.get("image").and_then(Value::as_str) {
        let image = topic
            .extras
            .get("image")
            .and_then(|v| v["src"].as_str())
            .and_then(|s| s.strip_prefix("xap:resources/aexus-cli-"));
        if let Some(suffix) = image {
            let key = format!("resources/aexus-cli-{suffix}");
            if let Some(existing) = resources.get(&key) {
                ensure!(existing == encoded, "image resource collision");
            } else {
                resources.insert(key, encoded.to_owned());
            }
        }
    }
    if let Some(encoded) = topic
        .native_fields
        .get("aexusPendingAttachmentBytes")
        .and_then(Value::as_str)
    {
        let key = topic
            .native_fields
            .get("attachmentResource")
            .and_then(Value::as_str)
            .context("attachment lacks resource key")?;
        ensure!(
            key.starts_with("resources/aexus-cli-"),
            "invalid managed attachment key"
        );
        if let Some(existing) = resources.get(key) {
            ensure!(existing == encoded, "attachment resource collision");
        } else {
            resources.insert(key.to_owned(), encoded.to_owned());
        }
        topic.native_fields.remove("aexusPendingAttachmentBytes");
    }
    let (mut sum, mut count) = (0i64, 0i64);
    for child in &mut topic.children {
        let (total, number) = finalize_topic(child, resources)?;
        sum += total;
        count += number;
    }
    if let Some(task) = &mut topic.task {
        if count == 0 {
            return Ok((i64::from(task.progress.clamp(0, 100)), 1));
        }
        task.progress = (sum / count) as i32;
    }
    Ok((sum, count))
}

/// Flush imported bytes before persistence and derive each parent from terminal tracked tasks.
pub(super) fn sync_topic_resources(workbook: &mut Workbook) -> Result<()> {
    for sheet in &mut workbook.sheets {
        finalize_topic(&mut sheet.root, &mut workbook.resources)?;
        for topic in &mut sheet.floating {
            finalize_topic(topic, &mut workbook.resources)?;
        }
    }
    Ok(())
}
