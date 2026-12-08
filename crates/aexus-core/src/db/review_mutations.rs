use super::{write_card,AexusDatabase};
use aexus_review::{Flashcard,FlashcardState};
use anyhow::{ensure,Result};
use rusqlite::params;

impl AexusDatabase {
    /// Reset the selected scheduling records together. Review history is retained as in Swift;
    /// snapshots taken before this reset may no longer be replayed by the review undo command.
    pub fn reset_review_progress(&self, study_id:Option<&str>, deck:Option<&str>, card_id:Option<&str>)->Result<usize> {
        let study_id=study_id.filter(|s|!s.is_empty());
        let card_id=card_id.filter(|s|!s.is_empty());
        let deck=deck.filter(|s|!s.is_empty());
        ensure!(study_id.is_some() || card_id.is_some(),"reset-deck requires a study set or card");
        self.with_transaction(|conn| {
            let mut stmt=conn.prepare("SELECT payload_json FROM flashcards WHERE
                (?1 IS NULL OR study_set_id=?1) AND (
                    (?2 IS NOT NULL AND id=?2) OR (?2 IS NULL AND (?3 IS NULL OR deck_name=?3)))")?;
            let records=stmt.query_map(params![study_id,card_id,deck],|row|row.get::<_,String>(0))?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            drop(stmt);
            ensure!(card_id.is_none() || !records.is_empty(),"flashcard does not exist in the specified study set");
            let now=crate::models::now_millis();
            for raw in &records {
                let mut card:Flashcard=serde_json::from_str(raw)?;
                card.state=FlashcardState::New;
                card.stability=0.;
                card.difficulty=5.;
                card.elapsed_days=0.;
                card.scheduled_days=0.;
                card.sm2_ease_factor=2.5;
                card.sm2_interval=0.;
                card.reps=0;
                card.lapses=0;
                card.due_at=now;
                card.last_reviewed_at=None;
                write_card(conn,&card)?;
                conn.execute("DELETE FROM review_undo WHERE card_id=?1",[&card.id])?;
            }
            Ok(records.len())
        })
    }
}
