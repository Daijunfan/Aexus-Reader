//! Persisted domain models with stable public re-exports.
//!
//! Domain modules own their wire compatibility, defaults, and constructors;
//! callers continue to use the existing `models::*` API.

mod annotations;
mod documents;
mod excerpts;
mod geometry;
mod library;
mod mindmap;
mod native_compat;
mod notes;
mod study;
mod theme;

use chrono::Utc;

pub use annotations::{AnnotationKind, PageAnnotation};
pub use documents::{
    AexusDocument, DocumentFormat, InkLayerMeta, MediaDocumentInfo, PdfReadingFold,
    PdfReadingFoldBand, ReaderInkLayerState, TocItem, VirtualPdfLayout, VirtualPdfPage,
};
pub use excerpts::{ClozeSpan, Excerpt, ExcerptKind, MediaTimeRange};
pub use geometry::{
    CodablePoint, CodableRect, ReaderTextAnchorPoint, ReaderTextGeometryAnchor, ReaderTextGeometryV1,
};
pub use library::{CategoryFolder, LibraryStats, NotebookVersionInfo, SearchHit, SearchHitKind};
pub use mindmap::{CrossLink, CrossLinkStyle, MindMapFrame, MindMapNode};
pub use native_compat::native_reader_fields;
pub use notes::{
    CommentBlock, CommentBlockKind, ExtendedNoteDisplayMode, PdfExtendedNote, PdfNoteInput,
    PdfNoteStroke,
};
pub use study::{
    AttachedPdfNotebook, ExcerptInsertionMode, MindMapLayoutStyle, SplitOrientation, StudySet,
    StudyViewMode,
};
pub use theme::ThemePreset;

pub const APP_VERSION: &str = env!("CARGO_PKG_VERSION");

pub fn now_millis() -> f64 {
    Utc::now().timestamp_millis() as f64
}

// Serialization defaults shared by more than one persisted domain.
fn default_true() -> bool {
    true
}

fn default_one_i32() -> i32 {
    1
}
