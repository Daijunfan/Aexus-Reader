use super::blocking;
use aexus_mind::{InspectorAutomaticColors, InspectorColorError, Sheet};
use serde::Serialize;

#[derive(Serialize)]
#[serde(tag = "code", rename_all = "camelCase", rename_all_fields = "camelCase")]
enum Failure {
    TopicNotFound { topic_id: String },
    AmbiguousTopic { topic_id: String },
    InvalidPaletteColor { theme_id: &'static str, field: &'static str },
    ExecutionFailed,
}

#[derive(Serialize)]
pub struct InspectorCommandError {
    #[serde(flatten)]
    detail: Failure,
    message: String,
}

impl From<InspectorColorError> for InspectorCommandError {
    fn from(error: InspectorColorError) -> Self {
        let message = error.to_string();
        let detail = match error {
            InspectorColorError::TopicNotFound { topic_id } => Failure::TopicNotFound { topic_id },
            InspectorColorError::AmbiguousTopic { topic_id } => Failure::AmbiguousTopic { topic_id },
            InspectorColorError::InvalidPaletteColor { theme_id, field } => {
                Failure::InvalidPaletteColor { theme_id, field }
            }
        };
        Self { detail, message }
    }
}

#[tauri::command]
pub async fn inspector_automatic_colors(
    sheet: Sheet,
    topic_id: String,
    dark_adaptation_requested: bool,
) -> Result<InspectorAutomaticColors, InspectorCommandError> {
    blocking(move || {
        Ok(aexus_mind::inspector_automatic_colors(
            &sheet,
            &topic_id,
            dark_adaptation_requested,
        ))
    })
    .await
    .map_err(|message| InspectorCommandError { detail: Failure::ExecutionFailed, message })?
    .map_err(InspectorCommandError::from)
}
