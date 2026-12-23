// Exercise the production solver without starting Tauri or opening a database.
use aexus_mind::{compute_sheet_layout, Point2D, Sheet, Skeleton, Topic};

fn branch(name: &str, count: usize) -> Topic {
    let mut t = Topic::new(name);
    t.id = name.into();
    t.children = (0..count).map(|i| branch(&format!("{name}-{i}"), 0)).collect();
    t
}

fn emit(sheet: Sheet) {
    let layout = compute_sheet_layout(&sheet, false);
    println!("{}", serde_json::to_string(&(sheet, layout)).unwrap());
}

fn main() {
    for skeleton in Skeleton::ALL {
        let mut sheet = Sheet::blank_mind_map(skeleton.as_key(), "Root");
        sheet.skeleton = skeleton;
        sheet.root = branch("root", 9);
        sheet.root.children[1] = branch("root-1", 3);
        sheet.root.children[3] = branch("root-3", 2);
        sheet.root.children[3].collapsed = true;
        sheet.root.children[6] = branch("root-6", 4);
        emit(sheet);
    }

    let mut sheet = Sheet::blank_mind_map("Mixed", "Root");
    sheet.root = branch("root", 4);
    let mut parent = &mut sheet.root;
    for (name, skeleton, count) in [
        ("org", Skeleton::Organization, 3),
        ("tree", Skeleton::Tree, 3),
        ("grid", Skeleton::Matrix, 8),
        ("ribs", Skeleton::FishboneRight, 6),
    ] {
        parent.children[0] = branch(name, count);
        parent = &mut parent.children[0];
        parent.skeleton = Some(skeleton);
    }
    for (name, x, y) in [("north", -4000., -3000.), ("south", 4000., 3000.)] {
        let mut island = branch(name, 4);
        island.position = Some(Point2D::new(x, y));
        island.skeleton = Some(Skeleton::TimelineVertical);
        sheet.floating.push(island);
    }
    emit(sheet);
}
