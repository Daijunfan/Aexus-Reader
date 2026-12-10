use super::super::invalid;
use aexus_mind::{Point2D, TopicStyle, Workbook};
use anyhow::Result;
use serde_json::Value;
use std::collections::HashMap;

fn fields(fields: &HashMap<String, Value>, reserved: &str) -> Result<()> {
    if fields.keys().any(|key| reserved.split_whitespace().any(|known| known == key)) {
        return Err(invalid("扩展字段不能遮蔽工作簿模型字段"));
    }
    Ok(())
}

fn point(point: Option<Point2D>) -> Result<()> {
    if point.is_some_and(|point| !point.x.is_finite() || !point.y.is_finite()) {
        return Err(invalid("工作簿坐标必须为有限数值"));
    }
    Ok(())
}

fn style(style: &TopicStyle) -> Result<()> {
    if [Some(style.line_width), style.font_size, style.fill_opacity,
        style.border_width, style.fixed_width].into_iter().flatten().any(|value| !value.is_finite())
    {
        return Err(invalid("工作簿样式必须为有限数值"));
    }
    fields(&style.native_fields,
        "shape fill border textColor fontSize fontName lineWidth lineStyle tapered handDrawn fillOpacity borderWidth borderDash branchDash bold italic underline strikethrough textAlignment fixedWidth branchColor fontWeight textCase shadow quickStyle")
}

/// Validate before serde turns a non-finite float into null or a flattened extension
/// overwrites a typed field. Native/vendor JSON values themselves remain opaque.
pub(super) fn typed(book: &Workbook) -> Result<()> {
    fields(&book.native_fields, "sheets metadata manifest resources")?;
    for sheet in &book.sheets {
        fields(&sheet.native_fields,
            "id title root floating skeleton theme options relationships boundaries summaries numberingStyle globalFont allowOverlap showLegend taperedDefault foreignID extras")?;
        fields(&sheet.options.native_fields,
            "background rainbow autoBalance freePosition compact numbering")?;
        for relationship in &sheet.relationships {
            fields(&relationship.native_fields,
                "id source target title control1 control2 lineStyle lineShape lineWidth lineColor startArrow endArrow")?;
            point(relationship.control1)?;
            point(relationship.control2)?;
            if relationship.line_width.is_some_and(|value| !value.is_finite()) {
                return Err(invalid("关系线宽必须为有限数值"));
            }
        }
        for boundary in &sheet.boundaries {
            fields(&boundary.native_fields,
                "id topics title lineStyle shape fillColor borderColor borderWidth")?;
            if boundary.border_width.is_some_and(|value| !value.is_finite()) {
                return Err(invalid("分组框线宽必须为有限数值"));
            }
        }
        for summary in &sheet.summaries {
            fields(&summary.native_fields, "id topics title braceShape lineColor topicStyle")?;
            if let Some(value) = &summary.topic_style { style(value)?; }
        }
    }
    for (_, topic) in book.topics() {
        fields(&topic.native_fields,
            "id title children skeleton style notes labels markers link equation task callout sticker calloutOffset calloutStyle collapsed position foreignID extras")?;
        style(&topic.style)?;
        point(topic.position)?;
        point(topic.callout_offset)?;
        if let Some(value) = &topic.callout_style { style(value)?; }
        if let Some(task) = &topic.task {
            fields(&task.native_fields, "start due progress assignee")?;
        }
    }
    Ok(())
}
