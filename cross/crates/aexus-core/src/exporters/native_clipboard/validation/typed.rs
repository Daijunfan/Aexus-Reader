use super::schema::{reserved_fields, Schema};
use super::super::NativeClipboardSelection;
use aexus_mind::{Point2D, TopicStyle};
use anyhow::{ensure, Result};

fn point(value: Option<Point2D>, path: &str) -> Result<()> {
    if let Some(value) = value {
        ensure!(value.x.is_finite() && value.y.is_finite(), "{path} must contain finite coordinates");
    }
    Ok(())
}

fn number(value: Option<f64>, path: &str) -> Result<()> {
    if let Some(value) = value {
        ensure!(value.is_finite(), "{path} must be finite");
    }
    Ok(())
}

fn style(value: &TopicStyle, path: &str) -> Result<()> {
    reserved_fields(&value.native_fields, Schema::Style, path)?;
    for (name, value) in [
        ("lineWidth", Some(value.line_width)),
        ("fontSize", value.font_size),
        ("fillOpacity", value.fill_opacity),
        ("borderWidth", value.border_width),
        ("fixedWidth", value.fixed_width),
    ] {
        number(value, &format!("{path}.{name}"))?;
    }
    Ok(())
}

pub(super) fn validate(selection: &NativeClipboardSelection) -> Result<()> {
    reserved_fields(&selection.native_fields, Schema::Envelope, "clipboard")?;
    let mut topics: Vec<_> = selection.topics.iter().collect();
    while let Some(topic) = topics.pop() {
        reserved_fields(&topic.native_fields, Schema::Topic, "topic")?;
        style(&topic.style, "topic.style")?;
        if let Some(value) = &topic.callout_style {
            style(value, "topic.calloutStyle")?;
        }
        if let Some(value) = &topic.task {
            reserved_fields(&value.native_fields, Schema::Task, "topic.task")?;
        }
        point(topic.position, "topic.position")?;
        point(topic.callout_offset, "topic.calloutOffset")?;
        topics.extend(&topic.children);
    }
    for relationship in &selection.relationships {
        reserved_fields(&relationship.native_fields, Schema::Relationship, "relationship")?;
        point(relationship.control1, "relationship.control1")?;
        point(relationship.control2, "relationship.control2")?;
        number(relationship.line_width, "relationship.lineWidth")?;
    }
    for boundary in &selection.boundaries {
        reserved_fields(&boundary.native_fields, Schema::Boundary, "boundary")?;
        number(boundary.border_width, "boundary.borderWidth")?;
    }
    for summary in &selection.summaries {
        reserved_fields(&summary.native_fields, Schema::Summary, "summary")?;
        if let Some(value) = &summary.topic_style {
            style(value, "summary.topicStyle")?;
        }
    }
    Ok(())
}
