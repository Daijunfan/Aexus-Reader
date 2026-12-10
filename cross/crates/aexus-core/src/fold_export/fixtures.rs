use super::FoldExportRequest;
use lopdf::{dictionary, Document, Object};
use std::path::PathBuf;

pub(super) fn pdf(width: i32, height: i32, count: usize) -> Document {
    let mut document = Document::new();
    let tree = document.new_object_id();
    let mut pages = Vec::new();
    for _ in 0..count {
        let id = document.add_object(dictionary! {
            "Type"=>"Page", "Parent"=>tree,
            "MediaBox"=>vec![0.into(), 0.into(), width.into(), height.into()],
            "Resources"=>dictionary! {},
        });
        pages.push(Object::Reference(id));
    }
    document.objects.insert(tree, dictionary! {
        "Type"=>"Pages", "Count"=>count as i64, "Kids"=>pages,
    }.into());
    let root = document.add_object(dictionary! {"Type"=>"Catalog", "Pages"=>tree});
    document.trailer.set("Root", root);
    document
}

pub(super) fn request(document: &str, output: impl Into<PathBuf>) -> FoldExportRequest {
    FoldExportRequest {
        document_id: document.into(), study_set_id: None, fold_id: None,
        output_path: output.into(), scale: 2.0,
    }
}
