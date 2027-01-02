#[path = "model/source_presence.rs"]
mod source_presence;

use serde::{Deserialize, Serialize};
use serde_json::Value as JsonValue;
use std::collections::{HashMap, HashSet};
use uuid::Uuid;

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct Point2D {
    pub x: f64,
    pub y: f64,
}

impl Point2D {
    pub fn new(x: f64, y: f64) -> Self {
        Self { x, y }
    }
}

// Keep the serialized key, picker order, and labels together. A new skeleton
// cannot be selectable in one surface while absent from another.
macro_rules! skeletons {
    ($( $(#[$attr:meta])* $variant:ident => ($key:literal, $zh:literal, $en:literal, $group:literal)),+ $(,)?) => {
        #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Default, Serialize, Deserialize)]
        pub enum Skeleton {
            $( $(#[$attr])* #[serde(rename = $key)] $variant, )+
        }

        impl Skeleton {
            pub const ALL: [Self; 23] = [$(Self::$variant),+];
            pub fn as_key(self) -> &'static str {
                match self { $(Self::$variant => $key),+ }
            }
            pub fn title_zh(self) -> &'static str {
                match self { $(Self::$variant => $zh),+ }
            }
            pub fn title_en(self) -> &'static str {
                match self { $(Self::$variant => $en),+ }
            }
            pub(crate) fn catalog_label(self) -> (&'static str, &'static str) {
                match self { $(Self::$variant => ($en, $group)),+ }
            }
        }
    };
}

skeletons! {
    #[default]
    Mindmap => ("mindmap", "思维导图", "Mind Map", "Mind Maps"),
    Clockwise => ("clockwise", "思维导图 · 顺时针", "Mind Map · Clockwise", "Mind Maps"),
    Counterclockwise => ("counterclockwise", "思维导图 · 逆时针", "Mind Map · Counterclockwise", "Mind Maps"),
    Left => ("left", "思维导图 · 向左", "Mind Map · Left", "Mind Maps"),
    Right => ("right", "思维导图 · 向右", "Mind Map · Right", "Mind Maps"),
    Logic => ("logic", "逻辑图 · 向右", "Logic Chart · Right", "Hierarchy"),
    LogicLeft => ("logicLeft", "逻辑图 · 向左", "Logic Chart · Left", "Hierarchy"),
    Bracket => ("bracket", "括号图 · 向右", "Brace Map · Right", "Hierarchy"),
    BracketLeft => ("bracketLeft", "括号图 · 向左", "Brace Map · Left", "Hierarchy"),
    Organization => ("organization", "组织架构图 · 向下", "Org Chart · Down", "Hierarchy"),
    OrganizationUp => ("organizationUp", "组织架构图 · 向上", "Org Chart · Up", "Hierarchy"),
    Tree => ("tree", "树状图 · 向右", "Tree Chart · Right", "Hierarchy"),
    TreeLeft => ("treeLeft", "树状图 · 向左", "Tree Chart · Left", "Hierarchy"),
    TimelineHorizontal => ("timelineHorizontal", "时间轴 · 水平", "Timeline · Horizontal", "Timelines"),
    TimelineHorizontalUp => ("timelineHorizontalUp", "时间轴 · 向上", "Timeline · Up", "Timelines"),
    TimelineHorizontalDown => ("timelineHorizontalDown", "时间轴 · 向下", "Timeline · Down", "Timelines"),
    TimelineVertical => ("timelineVertical", "时间轴 · 垂直", "Timeline · Vertical", "Timelines"),
    FishboneLeft => ("fishboneLeft", "鱼骨图 · 向左", "Fishbone · Left", "Cause & Effect"),
    FishboneRight => ("fishboneRight", "鱼骨图 · 向右", "Fishbone · Right", "Cause & Effect"),
    Matrix => ("matrix", "矩阵图 · 行", "Matrix · Rows", "Tables"),
    MatrixColumn => ("matrixColumn", "矩阵图 · 列", "Matrix · Columns", "Tables"),
    TreeTable => ("treeTable", "树型表格 · 水平", "Tree Table · Horizontal", "Tables"),
    TreeTableVertical => ("treeTableVertical", "树型表格 · 垂直", "Tree Table · Vertical", "Tables"),
}

impl Skeleton {

    pub fn from_str_loose(s: &str) -> Option<Self> {
        let norm = s.trim().to_ascii_lowercase().replace(['-', '_', ' '], "");
        match norm.as_str() {
            "mindmap" | "balanced" | "map" => Some(Self::Mindmap),
            "clockwise" | "mindmapclockwise" => Some(Self::Clockwise),
            "counterclockwise" | "mindmapcounterclockwise" => Some(Self::Counterclockwise),
            "left" | "mindmapleft" => Some(Self::Left),
            "right" | "mindmapright" => Some(Self::Right),
            "logic" | "logicright" | "logicchart" => Some(Self::Logic),
            "logicleft" => Some(Self::LogicLeft),
            "bracket" | "braceright" | "brace" => Some(Self::Bracket),
            "bracketleft" | "braceleft" => Some(Self::BracketLeft),
            "organization" | "org" | "orgdown" | "orgchart" => Some(Self::Organization),
            "organizationup" | "orgup" => Some(Self::OrganizationUp),
            "tree" | "treeright" => Some(Self::Tree),
            "treeleft" => Some(Self::TreeLeft),
            "timelinehorizontal" | "timeline" => Some(Self::TimelineHorizontal),
            "timelinehorizontalup" | "timelineup" => Some(Self::TimelineHorizontalUp),
            "timelinehorizontaldown" | "timelinedown" => Some(Self::TimelineHorizontalDown),
            "timelinevertical" => Some(Self::TimelineVertical),
            "fishboneleft" | "fishbone" => Some(Self::FishboneLeft),
            "fishboneright" => Some(Self::FishboneRight),
            "matrix" | "matrixrow" | "matrixrows" => Some(Self::Matrix),
            "matrixcolumn" | "matrixcolumns" | "matrixcol" => Some(Self::MatrixColumn),
            "treetable" | "treetablehorizontal" => Some(Self::TreeTable),
            "treetablevertical" => Some(Self::TreeTableVertical),
            _ => None,
        }
    }


    pub fn supports_tapered_branches(self) -> bool {
        matches!(
            self,
            Self::Mindmap
                | Self::Clockwise
                | Self::Counterclockwise
                | Self::Left
                | Self::Right
                | Self::Logic
                | Self::LogicLeft
                | Self::FishboneLeft
                | Self::FishboneRight
        )
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum QuickStylePreset {
    VeryImportant,
    Important,
    CrossOut,
    Default,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TopicStyle {
    #[serde(default = "default_shape")]
    pub shape: String,
    #[serde(default)]
    pub fill: Option<String>,
    #[serde(default)]
    pub border: Option<String>,
    #[serde(default)]
    pub text_color: Option<String>,
    #[serde(default)]
    pub font_size: Option<f64>,
    #[serde(default)]
    pub font_name: Option<String>,
    #[serde(default = "default_line_width")]
    pub line_width: f64,
    #[serde(default = "default_line_style")]
    pub line_style: String,
    #[serde(default)]
    pub tapered: bool,
    #[serde(default)]
    pub hand_drawn: bool,
    #[serde(default)]
    pub fill_opacity: Option<f64>,
    #[serde(default)]
    pub border_width: Option<f64>,
    #[serde(default)]
    pub border_dash: Option<String>,
    #[serde(default)]
    pub branch_dash: Option<String>,
    #[serde(default)]
    pub bold: Option<bool>,
    #[serde(default)]
    pub italic: Option<bool>,
    #[serde(default)]
    pub underline: Option<bool>,
    #[serde(default)]
    pub strikethrough: Option<bool>,
    #[serde(default)]
    pub text_alignment: Option<String>,
    #[serde(default)]
    pub fixed_width: Option<f64>,
    #[serde(default)]
    pub branch_color: Option<String>,
    #[serde(default)]
    pub font_weight: Option<String>,
    #[serde(default)]
    pub text_case: Option<String>,
    #[serde(default)]
    pub shadow: Option<bool>,
    #[serde(default)]
    pub quick_style: Option<String>,
    #[serde(default, flatten)]
    pub native_fields: HashMap<String, JsonValue>,
}

fn default_shape() -> String {
    "rounded".to_string()
}

fn default_line_width() -> f64 {
    2.0
}

fn default_line_style() -> String {
    "curve".to_string()
}

impl Default for TopicStyle {
    fn default() -> Self {
        Self {
            native_fields: HashMap::new(),
            shape: default_shape(),
            fill: None,
            border: None,
            text_color: None,
            font_size: None,
            font_name: None,
            line_width: default_line_width(),
            line_style: default_line_style(),
            tapered: false,
            hand_drawn: false,
            fill_opacity: None,
            border_width: None,
            border_dash: None,
            branch_dash: None,
            bold: None,
            italic: None,
            underline: None,
            strikethrough: None,
            text_alignment: None,
            fixed_width: None,
            branch_color: None,
            font_weight: None,
            text_case: None,
            shadow: None,
            quick_style: None,
        }
    }
}

impl TopicStyle {
    pub fn apply_quick_style(&mut self, preset: QuickStylePreset) {
        match preset {
            QuickStylePreset::VeryImportant => {
                self.fill = Some("#E64733".to_string());
                self.border = Some("#C93524".to_string());
                self.text_color = Some("#FFFFFF".to_string());
                self.bold = Some(true);
                self.strikethrough = Some(false);
                self.quick_style = Some("veryImportant".to_string());
            }
            QuickStylePreset::Important => {
                self.fill = Some("#F59E0A".to_string());
                self.border = Some("#D98600".to_string());
                self.text_color = Some("#17171C".to_string());
                self.bold = Some(true);
                self.strikethrough = Some(false);
                self.quick_style = Some("important".to_string());
            }
            QuickStylePreset::CrossOut => {
                self.fill = Some("#E5E7EB".to_string());
                self.border = Some("#9CA3AF".to_string());
                self.text_color = Some("#6B7280".to_string());
                self.strikethrough = Some(true);
                self.quick_style = Some("crossOut".to_string());
            }
            QuickStylePreset::Default => {
                *self = TopicStyle::default();
            }
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct TaskInfo {
    #[serde(default, flatten)]
    pub native_fields: HashMap<String, JsonValue>,
    #[serde(default)]
    pub start: Option<String>,
    #[serde(default)]
    pub due: Option<String>,
    #[serde(default, with = "crate::task_progress")]
    pub progress: i64,
    #[serde(default)]
    pub assignee: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Topic {
    pub id: String,
    #[serde(default)]
    pub title: String,
    #[serde(default)]
    pub children: Vec<Topic>,
    #[serde(default)]
    pub skeleton: Option<Skeleton>,
    #[serde(default)]
    pub style: TopicStyle,
    #[serde(default)]
    pub notes: String,
    #[serde(default)]
    pub labels: Vec<String>,
    #[serde(default)]
    pub markers: Vec<String>,
    #[serde(default)]
    pub link: Option<String>,
    #[serde(default)]
    pub equation: Option<String>,
    #[serde(default)]
    pub task: Option<TaskInfo>,
    #[serde(default)]
    pub callout: Option<String>,
    #[serde(default)]
    pub sticker: Option<String>,
    #[serde(default)]
    pub callout_offset: Option<Point2D>,
    // Keep absent callout paint from inflating every topic by a second full style.
    #[serde(default)]
    pub callout_style: Option<Box<TopicStyle>>,
    #[serde(default)]
    pub collapsed: bool,
    #[serde(default)]
    pub position: Option<Point2D>,
    #[serde(rename = "foreignID", default)]
    pub foreign_id: Option<String>,
    #[serde(default)]
    pub extras: HashMap<String, JsonValue>,
    #[serde(default, flatten)]
    pub native_fields: HashMap<String, JsonValue>,
}

impl Topic {
    pub fn new(title: impl Into<String>) -> Self {
        Self {
            native_fields: HashMap::new(),
            id: Uuid::new_v4().to_string().to_uppercase(),
            title: title.into(),
            children: Vec::new(),
            skeleton: None,
            style: TopicStyle::default(),
            notes: String::new(),
            labels: Vec::new(),
            markers: Vec::new(),
            link: None,
            equation: None,
            task: None,
            callout: None,
            sticker: None,
            callout_offset: None,
            callout_style: None,
            collapsed: false,
            position: None,
            foreign_id: None,
            extras: HashMap::new(),
        }
    }

    pub fn with_children(title: impl Into<String>, children: Vec<Topic>) -> Self {
        let mut t = Self::new(title);
        t.children = children;
        t
    }

    pub fn excerpt_id(&self) -> Option<&str> {
        self.extras
            .get("aexusExcerptID")
            .or_else(|| self.extras.get("excerptID"))
            .and_then(|v| v.as_str())
    }

    pub fn document_id(&self) -> Option<&str> {
        self.extras
            .get("aexusDocumentID")
            .or_else(|| self.extras.get("documentID"))
            .and_then(|v| v.as_str())
    }

    pub fn page_index(&self) -> Option<i32> {
        self.extras
            .get("aexusPageIndex")
            .or_else(|| self.extras.get("pageIndex"))
            .and_then(|v| v.as_i64())
            .map(|n| n as i32)
    }

    pub fn color_index(&self) -> Option<i32> {
        self.extras
            .get("aexusColorIndex")
            .or_else(|| self.extras.get("colorIndex"))
            .and_then(|v| v.as_i64())
            .map(|n| n as i32)
    }

    pub fn set_source_metadata(
        &mut self,
        excerpt_id: Option<&str>,
        document_id: Option<&str>,
        page_index: Option<i32>,
        color_index: Option<i32>,
    ) {
        if let Some(eid) = excerpt_id {
            self.extras.insert(
                "aexusExcerptID".to_string(),
                JsonValue::String(eid.to_string()),
            );
        }
        if let Some(did) = document_id {
            self.extras.insert(
                "aexusDocumentID".to_string(),
                JsonValue::String(did.to_string()),
            );
        }
        if let Some(p) = page_index {
            self.extras
                .insert("aexusPageIndex".to_string(), JsonValue::from(p));
        }
        if let Some(c) = color_index {
            self.extras
                .insert("aexusColorIndex".to_string(), JsonValue::from(c));
        }
    }

    fn matches_id(&self, id: &str) -> bool {
        self.id.eq_ignore_ascii_case(id)
            || self
                .foreign_id
                .as_deref()
                .is_some_and(|f| f.eq_ignore_ascii_case(id))
    }

    pub fn find(&self, id: &str) -> Option<&Topic> {
        if self.matches_id(id) {
            return Some(self);
        }
        for child in &self.children {
            if let Some(found) = child.find(id) {
                return Some(found);
            }
        }
        None
    }

    pub fn find_mut(&mut self, id: &str) -> Option<&mut Topic> {
        if self.matches_id(id) {
            return Some(self);
        }
        for child in &mut self.children {
            if let Some(found) = child.find_mut(id) {
                return Some(found);
            }
        }
        None
    }

    pub fn parent_of(&self, id: &str) -> Option<String> {
        for child in &self.children {
            if child.id.eq_ignore_ascii_case(id) {
                return Some(self.id.clone());
            }
            if let Some(p) = child.parent_of(id) {
                return Some(p);
            }
        }
        None
    }

    pub fn remove_child(&mut self, id: &str) -> Option<Topic> {
        if let Some(pos) = self
            .children
            .iter()
            .position(|c| c.id.eq_ignore_ascii_case(id))
        {
            return Some(self.children.remove(pos));
        }
        for child in &mut self.children {
            if let Some(removed) = child.remove_child(id) {
                return Some(removed);
            }
        }
        None
    }

    pub fn count(&self) -> usize {
        1 + self.children.iter().map(|c| c.count()).sum::<usize>()
    }

    pub fn word_count(&self) -> usize {
        let own = self.title.split_whitespace().count() + self.notes.split_whitespace().count();
        own + self.children.iter().map(|c| c.word_count()).sum::<usize>()
    }

    pub fn collect_ids(&self, out: &mut HashSet<String>) {
        out.insert(self.id.clone());
        for c in &self.children {
            c.collect_ids(out);
        }
    }

    pub(crate) fn collect_normalized_ids(&self, out: &mut HashSet<String>) {
        out.insert(self.id.to_ascii_lowercase());
        if let Some(foreign) = self.foreign_id.as_deref().filter(|s| !s.is_empty()) {
            out.insert(foreign.to_ascii_lowercase());
        }
        if let Some(legacy) = self
            .extras
            .get("aexus.margin.legacyNodeID")
            .and_then(JsonValue::as_str)
            .filter(|s| !s.is_empty())
        {
            out.insert(legacy.to_ascii_lowercase());
        }
        for c in &self.children {
            c.collect_normalized_ids(out);
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum RelationshipControlSpace {
    Relative,
    Absolute,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Relationship {
    pub id: String,
    pub source: String,
    pub target: String,
    #[serde(default)]
    pub title: String,
    #[serde(default)]
    pub control1: Option<Point2D>,
    #[serde(default)]
    pub control2: Option<Point2D>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub control_space: Option<RelationshipControlSpace>,
    #[serde(default)]
    pub line_style: Option<String>,
    #[serde(default)]
    pub line_shape: Option<String>,
    #[serde(default)]
    pub line_width: Option<f64>,
    #[serde(default)]
    pub line_color: Option<String>,
    #[serde(default)]
    pub start_arrow: Option<String>,
    #[serde(default)]
    pub end_arrow: Option<String>,
    #[serde(default, flatten)]
    pub native_fields: HashMap<String, JsonValue>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct RelationshipControlPointWire {
    x: f64,
    y: f64,
    #[serde(default)]
    control_space: Option<RelationshipControlSpace>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct RelationshipWire {
    id: String,
    source: String,
    target: String,
    #[serde(default)]
    title: String,
    #[serde(default)]
    control1: Option<RelationshipControlPointWire>,
    #[serde(default)]
    control2: Option<RelationshipControlPointWire>,
    #[serde(default)]
    control_space: Option<RelationshipControlSpace>,
    #[serde(default)]
    line_style: Option<String>,
    #[serde(default)]
    line_shape: Option<String>,
    #[serde(default)]
    line_width: Option<f64>,
    #[serde(default)]
    line_color: Option<String>,
    #[serde(default)]
    start_arrow: Option<String>,
    #[serde(default)]
    end_arrow: Option<String>,
    #[serde(default, flatten)]
    native_fields: HashMap<String, JsonValue>,
}

impl<'de> Deserialize<'de> for Relationship {
    fn deserialize<D>(deserializer: D) -> Result<Self, D::Error>
    where
        D: serde::Deserializer<'de>,
    {
        let wire = RelationshipWire::deserialize(deserializer)?;
        let point_space = wire
            .control1
            .as_ref()
            .and_then(|p| p.control_space)
            .or_else(|| wire.control2.as_ref().and_then(|p| p.control_space));
        let control1 = wire.control1.map(|p| Point2D::new(p.x, p.y));
        let control2 = wire.control2.map(|p| Point2D::new(p.x, p.y));
        let control_space = if control1.is_none() && control2.is_none() {
            None
        } else {
            point_space.or(wire.control_space)
        };
        Ok(Self {
            id: wire.id,
            source: wire.source,
            target: wire.target,
            title: wire.title,
            control1,
            control2,
            control_space,
            line_style: wire.line_style,
            line_shape: wire.line_shape,
            line_width: wire.line_width,
            line_color: wire.line_color,
            start_arrow: wire.start_arrow,
            end_arrow: wire.end_arrow,
            native_fields: wire.native_fields,
        })
    }
}

impl Relationship {
    pub fn new(
        source: impl Into<String>,
        target: impl Into<String>,
        title: impl Into<String>,
    ) -> Self {
        Self {
            native_fields: HashMap::new(),
            id: Uuid::new_v4().to_string().to_uppercase(),
            source: source.into(),
            target: target.into(),
            title: title.into(),
            control1: None,
            control2: None,
            control_space: None,
            line_style: None,
            line_shape: None,
            line_width: None,
            line_color: None,
            start_arrow: None,
            end_arrow: None,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Boundary {
    pub id: String,
    #[serde(default)]
    pub topics: Vec<String>,
    #[serde(default)]
    pub title: String,
    #[serde(default)]
    pub line_style: Option<String>,
    #[serde(default)]
    pub shape: Option<String>,
    #[serde(default)]
    pub fill_color: Option<String>,
    #[serde(default)]
    pub border_color: Option<String>,
    #[serde(default)]
    pub border_width: Option<f64>,
    #[serde(default, flatten)]
    pub native_fields: HashMap<String, JsonValue>,
}

impl Boundary {
    /// Explicit logical canvas bounds for a native free-standing Reader frame.
    pub fn fixed_rect(&self) -> Option<[f64; 4]> {
        let v = self.native_fields.get("aexus.margin.frameRect")?;
        let [x,y,w,h] = [v["x"].as_f64()?,v["y"].as_f64()?,v["width"].as_f64()?,v["height"].as_f64()?];
        (x.is_finite() && y.is_finite() && w.is_finite() && h.is_finite()
            && w > 0.0 && h > 0.0 && (x+w).is_finite() && (y+h).is_finite()).then_some([x,y,w,h])
    }

    pub fn new(topics: Vec<String>, title: impl Into<String>) -> Self {
        Self {
            native_fields: HashMap::new(),
            id: Uuid::new_v4().to_string().to_uppercase(),
            topics,
            title: title.into(),
            line_style: None,
            shape: None,
            fill_color: None,
            border_color: None,
            border_width: None,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Summary {
    pub id: String,
    #[serde(default)]
    pub topics: Vec<String>,
    #[serde(default)]
    pub title: String,
    #[serde(default)]
    pub brace_shape: Option<String>,
    #[serde(default)]
    pub line_color: Option<String>,
    #[serde(default)]
    pub topic_style: Option<TopicStyle>,
    #[serde(default, flatten)]
    pub native_fields: HashMap<String, JsonValue>,
}

impl Summary {
    pub fn new(topics: Vec<String>, title: impl Into<String>) -> Self {
        Self {
            native_fields: HashMap::new(),
            id: Uuid::new_v4().to_string().to_uppercase(),
            topics,
            title: title.into(),
            brace_shape: None,
            line_color: None,
            topic_style: None,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MapOptions {
    #[serde(default)]
    pub background: Option<String>,
    #[serde(default = "default_true")]
    pub rainbow: bool,
    #[serde(default = "default_true")]
    pub auto_balance: bool,
    #[serde(default)]
    pub free_position: bool,
    #[serde(default)]
    pub compact: bool,
    #[serde(default)]
    pub numbering: bool,
    #[serde(default, flatten)]
    pub native_fields: HashMap<String, JsonValue>,
}

fn default_true() -> bool {
    true
}

impl Default for MapOptions {
    fn default() -> Self {
        Self {
            native_fields: HashMap::new(),
            background: None,
            rainbow: true,
            auto_balance: true,
            free_position: false,
            compact: false,
            numbering: false,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Sheet {
    pub id: String,
    #[serde(default = "default_sheet_title")]
    pub title: String,
    pub root: Topic,
    #[serde(default)]
    pub floating: Vec<Topic>,
    #[serde(default)]
    pub skeleton: Skeleton,
    #[serde(default = "default_theme")]
    pub theme: String,
    #[serde(default)]
    pub options: MapOptions,
    #[serde(default)]
    pub relationships: Vec<Relationship>,
    #[serde(default)]
    pub boundaries: Vec<Boundary>,
    #[serde(default)]
    pub summaries: Vec<Summary>,
    #[serde(default)]
    pub numbering_style: Option<String>,
    #[serde(default)]
    pub global_font: Option<String>,
    #[serde(default)]
    pub allow_overlap: bool,
    #[serde(default)]
    pub show_legend: bool,
    #[serde(default = "default_true")]
    pub tapered_default: bool,
    #[serde(rename = "foreignID", default)]
    pub foreign_id: Option<String>,
    #[serde(default)]
    pub extras: HashMap<String, JsonValue>,
    #[serde(default, flatten)]
    pub native_fields: HashMap<String, JsonValue>,
}

fn default_sheet_title() -> String {
    "画布 1".to_string()
}

fn default_theme() -> String {
    "aurora".to_string()
}

impl Sheet {
    pub fn new(title: impl Into<String>, root: Topic) -> Self {
        Self {
            native_fields: HashMap::new(),
            id: Uuid::new_v4().to_string().to_uppercase(),
            title: title.into(),
            root,
            floating: Vec::new(),
            skeleton: Skeleton::Mindmap,
            theme: default_theme(),
            options: MapOptions::default(),
            relationships: Vec::new(),
            boundaries: Vec::new(),
            summaries: Vec::new(),
            numbering_style: None,
            global_font: None,
            allow_overlap: false,
            show_legend: false,
            tapered_default: true,
            foreign_id: None,
            extras: HashMap::new(),
        }
    }

    pub fn blank_mind_map(title: impl Into<String>, central_title: impl Into<String>) -> Self {
        let mut root = Topic::with_children(
            central_title,
            (1..=4)
                .map(|i| {
                    let mut t = Topic::new(format!("分支主题 {i}"));
                    t.style.font_size = Some(18.0);
                    t
                })
                .collect(),
        );
        root.style.font_size = Some(28.0);
        let mut sheet = Self::new(title, root);
        sheet.skeleton = Skeleton::Mindmap;
        sheet.theme = "classic".to_string();
        sheet
    }

    pub fn find(&self, id: &str) -> Option<&Topic> {
        if let Some(t) = self.root.find(id) {
            return Some(t);
        }
        self.floating.iter().find_map(|f| f.find(id))
    }

    pub fn find_mut(&mut self, id: &str) -> Option<&mut Topic> {
        if let Some(t) = self.root.find_mut(id) {
            return Some(t);
        }
        self.floating.iter_mut().find_map(|f| f.find_mut(id))
    }

    pub fn parent_of(&self, id: &str) -> Option<String> {
        if let Some(p) = self.root.parent_of(id) {
            return Some(p);
        }
        self.floating.iter().find_map(|f| f.parent_of(id))
    }

    // Expand only ancestors of a successful match. A sibling leaves the target folded.
    fn uncollapse_path(&mut self, id: &str) -> Option<&mut Topic> {
        fn visit<'a>(node: &'a mut Topic, id: &str) -> Option<&'a mut Topic> {
            if node.matches_id(id) {
                return Some(node);
            }
            let target = node.children.iter_mut().find_map(|child| visit(child, id))?;
            node.collapsed = false;
            Some(target)
        }
        visit(&mut self.root, id)
            .or_else(|| self.floating.iter_mut().find_map(|node| visit(node, id)))
    }

    pub fn add_child(&mut self, parent_id: &str, child: Topic) -> bool {
        if let Some(parent) = self.uncollapse_path(parent_id) {
            parent.collapsed = false;
            parent.children.push(child);
            return true;
        }
        false
    }

    pub fn add_sibling(&mut self, target_id: &str, sibling: Topic) -> bool {
        let Some(target) = self.uncollapse_path(target_id) else {
            return false;
        };
        let target_id = target.id.clone();
        if let Some(index) = self.floating.iter().position(|t| t.id == target_id) {
            self.floating.insert(index + 1, sibling);
            return true;
        }
        if self.root.id.eq_ignore_ascii_case(&target_id) {
            self.root.collapsed = false;
            self.root.children.push(sibling);
            return true;
        }
        if let Some(parent_id) = self.parent_of(&target_id) {
            if let Some(parent) = self.find_mut(&parent_id) {
                let idx = parent
                    .children
                    .iter()
                    .position(|c| c.id.eq_ignore_ascii_case(&target_id))
                    .map(|i| i + 1)
                    .unwrap_or(parent.children.len());
                parent.children.insert(idx, sibling);
                return true;
            }
        }
        false
    }

    pub fn remove_topic(&mut self, id: &str) -> Option<Topic> {
        let canonical = self.find(id)?.id.clone();
        let id = canonical.as_str();
        if self.root.id.eq_ignore_ascii_case(id) {
            return None;
        }
        let removed = self.root.remove_child(id).or_else(|| {
            if let Some(pos) = self
                .floating
                .iter()
                .position(|f| f.id.eq_ignore_ascii_case(id))
            {
                Some(self.floating.remove(pos))
            } else {
                self.floating.iter_mut().find_map(|f| f.remove_child(id))
            }
        });
        if let Some(ref topic) = removed {
            let mut gone = HashSet::new();
            topic.collect_normalized_ids(&mut gone);
            let is_gone = |tid: &str| gone.contains(&tid.to_ascii_lowercase());
            self.relationships
                .retain(|r| !is_gone(&r.source) && !is_gone(&r.target));
            self.boundaries.retain_mut(|b| {
                b.topics.retain(|tid| !is_gone(tid));
                !b.topics.is_empty() || b.fixed_rect().is_some()
            });
            self.summaries.retain_mut(|s| {
                s.topics.retain(|tid| !is_gone(tid));
                !s.topics.is_empty()
            });
        }
        removed
    }

    pub fn move_topic(
        &mut self,
        topic_id: &str,
        new_parent_id: &str,
        index: Option<usize>,
    ) -> bool {
        let Some(source) = self.find(topic_id) else {
            return false;
        };
        let source_id = source.id.clone();
        let topic_id = source_id.as_str();
        if topic_id.eq_ignore_ascii_case(&self.root.id)
            || topic_id.eq_ignore_ascii_case(new_parent_id)
        {
            return false;
        }
        // Prevent moving into own descendant
        if let Some(t) = self.find(topic_id) {
            if t.find(new_parent_id).is_some() {
                return false;
            }
        } else {
            return false;
        }
        if self.find(new_parent_id).is_none() {
            return false;
        }
        let Some(mut detached) = self.root.remove_child(topic_id).or_else(|| {
            if let Some(pos) = self
                .floating
                .iter()
                .position(|f| f.id.eq_ignore_ascii_case(topic_id))
            {
                Some(self.floating.remove(pos))
            } else {
                self.floating
                    .iter_mut()
                    .find_map(|f| f.remove_child(topic_id))
            }
        }) else {
            return false;
        };
        detached.position = None;
        if let Some(parent) = self.find_mut(new_parent_id) {
            let dst = index
                .unwrap_or(parent.children.len())
                .min(parent.children.len());
            parent.children.insert(dst, detached);
            parent.collapsed = false;
            return true;
        }
        false
    }

    pub fn topic_count(&self) -> usize {
        self.root.count() + self.floating.iter().map(|f| f.count()).sum::<usize>()
    }

    pub fn word_count(&self) -> usize {
        self.root.word_count() + self.floating.iter().map(|f| f.word_count()).sum::<usize>()
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Workbook {
    pub sheets: Vec<Sheet>,
    #[serde(default)]
    pub metadata: HashMap<String, JsonValue>,
    #[serde(default)]
    pub manifest: HashMap<String, JsonValue>,
    #[serde(default, flatten)]
    pub native_fields: HashMap<String, JsonValue>,
    #[serde(default, skip_serializing_if = "HashMap::is_empty")]
    pub resources: HashMap<String, String>,
}

impl Workbook {
    /// Visible and collapsed topics in sheet, floating-root, and child order.
    pub fn topics(&self) -> impl Iterator<Item = (usize, &Topic)> {
        self.sheets.iter().enumerate().flat_map(|(i, sheet)| {
            let mut pending: Vec<_> = sheet.floating.iter().rev().collect();
            pending.push(&sheet.root);
            std::iter::from_fn(move || {
                let topic = pending.pop()?;
                pending.extend(topic.children.iter().rev());
                Some((i, topic))
            })
        })
    }

    pub fn new(sheets: Vec<Sheet>) -> Self {
        let sheets = if sheets.is_empty() {
            vec![Sheet::blank_mind_map("画布 1", "中心主题")]
        } else {
            sheets
        };
        Self {
            native_fields: HashMap::new(),
            resources: HashMap::new(),
            sheets,
            metadata: HashMap::new(),
            manifest: HashMap::new(),
        }
    }

    pub fn single_sheet(sheet: Sheet) -> Self {
        Self::new(vec![sheet])
    }
}

#[cfg(test)]
#[path = "callout_style_tests.rs"]
mod callout_style_tests;

#[cfg(test)]
mod insertion_tests {
    use super::{Sheet, Topic};

    #[test]
    fn insertions_expand_only_the_required_path_in_each_tree() {
        let mut anchor = Topic::new("anchor");
        anchor.foreign_id = Some("legacy".into());
        anchor.collapsed = true;
        let mut branch = Topic::with_children("branch", vec![anchor]);
        branch.collapsed = true;
        let mut root = Topic::with_children("root", vec![branch]);
        root.collapsed = true;
        for floating in [false, true] {
            let mut sheet = Sheet::new("sheet", root.clone());
            if floating {
                sheet.root = Topic::new("other");
                sheet.root.collapsed = true;
                sheet.floating.push(root.clone());
            }
            let before = sheet.clone();
            assert!(!sheet.add_child("missing", Topic::new("missing")));
            assert!(!sheet.add_sibling("missing", Topic::new("missing")));
            assert_eq!(sheet, before);
            assert!(sheet.add_sibling("LEGACY", Topic::new("peer")));
            let tree = sheet.find(&root.id).unwrap();
            assert!(!tree.collapsed && !tree.children[0].collapsed);
            assert!(tree.children[0].children[0].collapsed);
            assert_eq!(tree.children[0].children[1].title, "peer");

            let mut sheet = before;
            assert!(sheet.add_child("legacy", Topic::new("child")));
            let tree = sheet.find(&root.id).unwrap();
            assert!(!tree.collapsed && !tree.children[0].collapsed);
            let anchor = &tree.children[0].children[0];
            assert!(!anchor.collapsed);
            assert_eq!(anchor.children[0].title, "child");
            assert_eq!(sheet.root.collapsed, floating);
        }
    }
}
