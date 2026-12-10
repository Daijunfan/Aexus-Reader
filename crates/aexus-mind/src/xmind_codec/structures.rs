use crate::model::Skeleton;

pub(super) fn skeleton_to_structure_class(s: Skeleton) -> &'static str {
    match s {
        Skeleton::Mindmap => "org.xmind.ui.map.unbalanced",
        Skeleton::Clockwise => "org.xmind.ui.map.clockwise",
        Skeleton::Counterclockwise => "org.xmind.ui.map.anticlockwise",
        Skeleton::Left => "org.xmind.ui.map.left",
        Skeleton::Right => "org.xmind.ui.map.right",
        Skeleton::Logic => "org.xmind.ui.logic.right",
        Skeleton::LogicLeft => "org.xmind.ui.logic.left",
        Skeleton::Bracket => "org.xmind.ui.brace.right",
        Skeleton::BracketLeft => "org.xmind.ui.brace.left",
        Skeleton::Organization => "org.xmind.ui.org-chart.down",
        Skeleton::OrganizationUp => "org.xmind.ui.org-chart.up",
        Skeleton::Tree => "org.xmind.ui.tree.right",
        Skeleton::TreeLeft => "org.xmind.ui.tree.left",
        Skeleton::TimelineHorizontal => "org.xmind.ui.timeline.horizontal",
        Skeleton::TimelineHorizontalUp => "org.xmind.ui.timeline.horizontal.up",
        Skeleton::TimelineHorizontalDown => "org.xmind.ui.timeline.horizontal.down",
        Skeleton::TimelineVertical => "org.xmind.ui.timeline.vertical",
        Skeleton::FishboneLeft => "org.xmind.ui.fishbone.leftHeaded",
        Skeleton::FishboneRight => "org.xmind.ui.fishbone.rightHeaded",
        Skeleton::Matrix => "org.xmind.ui.spreadsheet",
        Skeleton::MatrixColumn => "org.xmind.ui.spreadsheet.column",
        Skeleton::TreeTable => "org.xmind.ui.tree-table",
        Skeleton::TreeTableVertical => "org.xmind.ui.tree-table.vertical",
    }
}

pub(super) fn structure_class_to_skeleton(sc: &str) -> Skeleton {
    let low = sc.to_ascii_lowercase();
    if low == "org.xmind.ui.map.left" { Skeleton::Left }
    else if low == "org.xmind.ui.map.right" { Skeleton::Right }
    else if low.contains("tree-table") && (low.contains("down") || low.contains("vertical")) { Skeleton::TreeTableVertical }
    else if low.contains("tree-table") { Skeleton::TreeTable }
    else if low.contains("matrix") && low.contains("column") { Skeleton::MatrixColumn }
    else if low.contains("matrix") { Skeleton::Matrix }
    else if low.contains("fishbone") && low.contains("right") {
        Skeleton::FishboneRight
    } else if low.contains("fishbone") {
        Skeleton::FishboneLeft
    } else if low.contains("timeline") && low.contains("vertical") {
        Skeleton::TimelineVertical
    } else if low.contains("timeline") && low.contains("up") {
        Skeleton::TimelineHorizontalUp
    } else if low.contains("timeline") && low.contains("down") {
        Skeleton::TimelineHorizontalDown
    } else if low.contains("timeline") {
        Skeleton::TimelineHorizontal
    } else if low.contains("org-chart") && low.contains("up") {
        Skeleton::OrganizationUp
    } else if low.contains("org-chart") {
        Skeleton::Organization
    } else if low.contains("treetable") && (low.contains("top") || low.contains("vertical")) {
        Skeleton::TreeTableVertical
    } else if low.contains("treetable") {
        Skeleton::TreeTable
    } else if low.contains("tree") && low.contains("left") {
        Skeleton::TreeLeft
    } else if low.contains("tree") {
        Skeleton::Tree
    } else if low.contains("brace") && low.contains("left") {
        Skeleton::BracketLeft
    } else if low.contains("brace") {
        Skeleton::Bracket
    } else if low.contains("logic") && low.contains("left") {
        Skeleton::LogicLeft
    } else if low.contains("logic") {
        Skeleton::Logic
    } else if low.contains("spreadsheet") && low.contains("column") {
        Skeleton::MatrixColumn
    } else if low.contains("spreadsheet") {
        Skeleton::Matrix
    } else if low.contains("anticlockwise") || low.contains("counterclockwise") {
        Skeleton::Counterclockwise
    } else if low.contains("clockwise") {
        Skeleton::Clockwise
    } else {
        Skeleton::Mindmap
    }
}
