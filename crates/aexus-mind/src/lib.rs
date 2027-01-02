pub mod clipboard;
mod color;
mod image_asset;
mod inspector;
mod resource_path;
mod task_progress;
pub mod layout;
pub mod live_code;
pub mod model;
pub mod outline_import;
pub mod svg_export;
pub mod structure_geometry;
pub mod showcase;
pub mod themes;
pub mod templates;
pub mod xmind_codec;

pub use color::RgbaColor;
pub use inspector::{inspector_automatic_colors, InspectorAutomaticColors, InspectorColorError};
pub use layout::{
    compute_sheet_layout, compute_sheet_layout_for_surface, LayoutBoundary, LayoutCallout,
    LayoutEdge, LayoutNode, LayoutRect, LayoutRelationship, LayoutSummary, SheetLayout,
    SummaryOrientation,
};
pub use live_code::{
    parse_live_code, parse_markdown_workbook, serialize_live_code, LiveCodeFormat, LiveCodeResult,
    LIVE_CODE_TEMPLATES,
};
pub use model::{
    Boundary, MapOptions, Point2D, QuickStylePreset, Relationship, RelationshipControlSpace, Sheet,
    Skeleton, Summary, TaskInfo, Topic, TopicStyle, Workbook,
};
pub use outline_import::import_outline;
pub use resource_path::decode_once as decode_percent_once;
pub use task_progress::{native_task_value, restore_native_task_progress, TaskProgressError};
pub use svg_export::{export_sheet_svg, export_workbook_sheet_svg, SvgExportOptions};
pub use themes::{mind_map_theme, MindMapColorTheme, MIND_MAP_THEMES};
pub use xmind_codec::{
    read_xmind_bytes, read_xmind_file, write_xmind_bytes, write_xmind_file, write_xmind_to,
};

/// Foundation encodes native Data values as standard padded Base64.
pub fn encode_resource(bytes: &[u8]) -> String {
    use base64::Engine;
    base64::engine::general_purpose::STANDARD.encode(bytes)
}

/// Decode the standard Base64 representation shared by native document resources.
pub fn decode_resource(encoded: &str) -> anyhow::Result<Vec<u8>> {
    use base64::Engine;
    Ok(base64::engine::general_purpose::STANDARD.decode(encoded)?)
}
