//! Reader workflows shared by native hosts and other callers.
//!
//! These synchronous services perform file/database I/O and may invoke PDF or
//! platform OCR work. UI hosts must call them on their existing blocking worker.

mod content;
mod notebooks;
mod ocr_region;

#[cfg(test)]
mod tests;

pub use content::{get_markdown_content, save_markdown_content};
pub use notebooks::{create_blank_notebook, create_virtual_pdf};
pub use ocr_region::run_ocr_on_region;

#[derive(Debug, thiserror::Error)]
pub enum ReaderError {
    #[error("document not found")]
    DocumentNotFound,
    #[error("找不到文档")]
    OcrDocumentNotFound,
    #[error("页码超出范围")]
    PageOutOfRange,
    #[error("请选择有效的 OCR 区域")]
    InvalidOcrRegion,
    #[error("当前文档格式没有可框选的 OCR 页面")]
    UnsupportedOcrDocument,
    #[error("OCR 区域在页面之外")]
    OcrRegionOutsidePage,
    #[error("当前文档不支持源码编辑")]
    UnsupportedEditableDocument,
    #[error(transparent)]
    Backend(#[from] anyhow::Error),
    #[error(transparent)]
    Io(#[from] std::io::Error),
    #[error(transparent)]
    Image(#[from] image::ImageError),
    #[error(transparent)]
    Base64(#[from] base64::DecodeError),
}
