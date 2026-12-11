use std::fmt;

/// Stable graph failures that callers may inspect through `anyhow::Error::downcast_ref`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ClipboardError {
    SheetNotFound { id: String },
    AmbiguousIdentity { kind: &'static str, id: String },
    DuplicateIdentity { kind: &'static str, id: String },
    InvalidIdentity { kind: &'static str },
    EmptySelection,
    UnresolvedReference { annotation: String, topic: String },
    InvalidInsertionPath,
}

impl fmt::Display for ClipboardError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::SheetNotFound { id } => write!(f, "clipboard sheet {id} was not found"),
            Self::AmbiguousIdentity { kind, id } => {
                write!(f, "ambiguous clipboard {kind} identity {id}")
            }
            Self::DuplicateIdentity { kind, id } => {
                write!(f, "duplicate clipboard {kind} identity {id}")
            }
            Self::InvalidIdentity { kind } => write!(f, "empty clipboard {kind} identity"),
            Self::EmptySelection => f.write_str("clipboard contains no topic roots"),
            Self::UnresolvedReference { annotation, topic } => {
                write!(f, "clipboard annotation {annotation} references missing topic {topic}")
            }
            Self::InvalidInsertionPath => f.write_str("clipboard insertion path is no longer valid"),
        }
    }
}

impl std::error::Error for ClipboardError {}
