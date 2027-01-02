use super::{excerpt_comments::shortened_title, read_study, review_sync::preview, write_card, write_study, AexusDatabase};
use crate::models::StudySet;
use aexus_review::cloze::{has_cloze_markup,normalize_cloze_markup};
use aexus_review::{Flashcard,FlashcardQuestionMode};
use anyhow::{ensure,Context,Result};
use rusqlite::{params,Connection,OptionalExtension};

/// An explicit study must exist. The native new-card popover falls back to its first
/// active study and creates a normal study when the library has none.
fn manual_study(conn:&Connection,id:&str,deck:&str)->Result<String>{
    if !id.is_empty(){
        let study=read_study(conn,id)?.filter(|s|!s.is_trashed).context("学习集已移除或在回收站中")?;
        return Ok(study.id);
    }
    let first:Option<String>=conn.query_row("SELECT id FROM study_sets WHERE is_trashed=0 ORDER BY updated_at DESC,id LIMIT 1",[],|r|r.get(0)).optional()?;
    if let Some(first)=first{return Ok(first);}
    let study=StudySet::new(if deck.is_empty(){"默认学习集"}else{deck},vec![]);
    write_study(conn,&study)?;
    Ok(study.id)
}

#[derive(serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ManualReviewCardInput {
    pub study_set_id: Option<String>,
    pub deck_name: String,
    pub question_mode: FlashcardQuestionMode,
    pub front_title: String,
    pub front_prompt: String,
    pub back_content: String,
    pub cloze_markup: String,
    pub color_index: i32,
    #[serde(default)]
    pub tags: Vec<String>,
}

impl AexusDatabase{
    pub fn create_manual_review_card(&self, input: &ManualReviewCardInput) -> Result<Flashcard> {
        let ManualReviewCardInput { study_set_id, deck_name, question_mode, front_title,
            front_prompt, back_content, cloze_markup, color_index, tags } = input;
        let deck=deck_name.trim();
        let markup=if *question_mode==FlashcardQuestionMode::Cloze{normalize_cloze_markup(cloze_markup)}else{String::new()};
        let has_cloze=has_cloze_markup(&markup);
        let plain=preview(&markup,false);
        let prompt=front_prompt.trim();
        let title=if front_title.trim().is_empty(){
            shortened_title(if has_cloze{&plain}else if prompt.is_empty(){back_content}else{prompt},32)
        }else{front_title.trim().to_owned()};
        let prompt=if has_cloze{preview(&markup,true)}else if prompt.is_empty(){title.clone()}else{prompt.to_owned()};
        let mut clean_tags = Vec::new();
        for tag in tags {
            let trimmed = tag.trim().trim_start_matches('#');
            if !trimmed.is_empty() && !clean_tags.iter().any(|existing| existing == trimmed) {
                clean_tags.push(trimmed.to_owned());
            }
        }
        self.with_transaction(|conn|{
            let study=manual_study(conn,study_set_id.as_deref().unwrap_or_default(),deck)?;
            let mut card=Flashcard::new(&study,if deck.is_empty(){"默认卡片组"}else{deck},
                if title.is_empty(){"新复习闪卡"}else{&title},&prompt,
                if back_content.trim().is_empty(){plain.as_str()}else{back_content.as_str()});
            card.question_mode = *question_mode;
            card.cloze_markup=if has_cloze{markup}else{String::new()};
            card.color_index = *color_index;
            card.tags = clean_tags;
            write_card(conn,&card)?;
            Ok(card)
        })
    }

    pub fn rename_review_deck(&self,study_set_id:&str,old_name:&str,new_name:&str)->Result<usize>{
        let new_name=new_name.trim();
        ensure!(!new_name.is_empty(),"牌组名称不能为空");
        self.with_transaction(|conn|{
            read_study(conn,study_set_id)?.filter(|s|!s.is_trashed).context("学习集已移除或在回收站中")?;
            let count:usize=conn.query_row("SELECT COUNT(*) FROM flashcards WHERE study_set_id=? AND deck_name=?",
                params![study_set_id,old_name],|r|r.get(0))?;
            ensure!(count>0,"原牌组不存在或没有卡片");
            if old_name==new_name{return Ok(0);}
            let duplicate:bool=conn.query_row("SELECT EXISTS(SELECT 1 FROM flashcards WHERE study_set_id=? AND deck_name=?)",
                params![study_set_id,new_name],|r|r.get(0))?;
            ensure!(!duplicate,"学习集中已有同名牌组「{new_name}」");
            // Update the two undo snapshots while the old deck is still available as a stable scope.
            conn.execute("UPDATE review_undo SET before_json=json_set(before_json,'$.deckName',?3),
                after_json=json_set(after_json,'$.deckName',?3) WHERE card_id IN
                (SELECT id FROM flashcards WHERE study_set_id=?1 AND deck_name=?2)",params![study_set_id,old_name,new_name])?;
            let changed=conn.execute("UPDATE flashcards SET deck_name=?3,payload_json=json_set(payload_json,'$.deckName',?3)
                WHERE study_set_id=?1 AND deck_name=?2",params![study_set_id,old_name,new_name])?;
            ensure!(changed==count,"牌组发生变化，重命名已取消");
            // FTS indexes question text, answer and tags. Deck filters address the indexed deck_name column.
            Ok(changed)
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn create_manual_review_card_persists_normalized_tags_atomically() -> Result<()> {
        let db = AexusDatabase::open_in_memory()?;
        let study = StudySet::new("ManualTags", vec![]);
        db.upsert_study_set(&study)?;

        let card = db.create_manual_review_card(&ManualReviewCardInput {
            study_set_id: Some(study.id.clone()),
            deck_name: "Deck".into(),
            question_mode: FlashcardQuestionMode::FrontBack,
            front_title: "Q".into(),
            front_prompt: "What?".into(),
            back_content: "Answer".into(),
            cloze_markup: String::new(),
            color_index: 3,
            tags: vec![" #fsrs ".into(), "memory".into(), "fsrs".into(), "".into()],
        })?;
        assert_eq!(card.tags, vec!["fsrs", "memory"]);
        let stored = db.get_flashcard(&card.id)?.expect("card persisted");
        assert_eq!(stored.tags, vec!["fsrs", "memory"]);
        Ok(())
    }
}
