//! One scheduling configuration for rating mutations and read-only previews.

use super::{read_card, AexusDatabase};
use crate::{models::now_millis, PreferenceCatalog};
use aexus_review::{FSRSv5Scheduler, ReviewAlgorithm, ReviewSchedulePreview};
use anyhow::{ensure, Context, Result};
use rusqlite::Connection;

const DEFAULT_DESIRED_RETENTION: f64 = 0.90;
const MIN_DESIRED_RETENTION: f64 = 0.70;
const MAX_DESIRED_RETENTION: f64 = 0.97;

pub(super) fn validate_retention(retention: Option<f64>) -> Result<()> {
    if let Some(value) = retention {
        ensure!(
            (MIN_DESIRED_RETENTION..=MAX_DESIRED_RETENTION).contains(&value),
            "retention must be in 0.70..=0.97"
        );
    }
    Ok(())
}

pub(super) fn configured_scheduler(
    conn: &Connection,
    algorithm: Option<ReviewAlgorithm>,
    retention: Option<f64>,
) -> Result<FSRSv5Scheduler> {
    let algorithm = match algorithm {
        Some(value) => value,
        None => PreferenceCatalog::get_in(conn, "review.algorithm")?
            .and_then(|value| ReviewAlgorithm::from_str_opt(&value))
            .unwrap_or(ReviewAlgorithm::Fsrs),
    };
    let retention = match retention {
        Some(value) => value,
        None => PreferenceCatalog::get_in(conn, "review.desired-retention")?
            .and_then(|value| value.parse::<f64>().ok())
            .unwrap_or(DEFAULT_DESIRED_RETENTION),
    };
    Ok(FSRSv5Scheduler::new(algorithm, retention))
}

impl AexusDatabase {
    pub fn preview_flashcard_ratings(&self, card_id: &str) -> Result<Vec<ReviewSchedulePreview>> {
        self.with_conn(|conn| {
            let snapshot = conn.transaction()?;
            let card = read_card(&snapshot, card_id)?.context("flashcard not found")?;
            let previews = configured_scheduler(&snapshot, None, None)?
                .preview_all_ratings(&card, None, now_millis());
            snapshot.commit()?;
            Ok(previews)
        })
    }
}
