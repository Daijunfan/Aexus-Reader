use super::{fields::preview,table_exists,uid,LinkedNote,Metadata};
use aexus_review::{Flashcard,FlashcardQuestionMode,FlashcardState,ReviewAlgorithm,ReviewLog,ReviewRating};
use anyhow::{ensure,Context,Result};
use rusqlite::Connection;
use std::collections::HashMap;

pub(super) fn read(conn:&Connection,metadata:&Metadata,notes:&HashMap<i64,LinkedNote>,study:&str,deck:&str,now:f64)
    ->Result<(Vec<Flashcard>,Vec<ReviewLog>)>{
    let mut stmt=conn.prepare("SELECT id,nid,did,ord,type,queue,due,ivl,factor,reps,lapses FROM cards ORDER BY id")?;
    let mut rows=stmt.query([])?;
    let mut cards=Vec::new();
    let mut indices=HashMap::new();
    while let Some(row)=rows.next()? {
        let cid:i64=row.get(0)?;
        let nid:i64=row.get(1)?;
        let linked=notes.get(&nid).with_context(||format!("Anki card {cid} refers to absent note {nid}"))?;
        let note=&linked.content;
        let did:i64=row.get(2)?;
        let ordinal:i64=row.get(3)?;
        let ty:i32=row.get(4)?;
        let queue:i32=row.get(5)?;
        let due:i64=row.get(6)?;
        let interval:i64=row.get(7)?;
        let factor:i64=row.get(8)?;
        let reps:i64=row.get(9)?;
        let lapses:i64=row.get(10)?;
        let actual_deck=metadata.decks.get(&did).map(String::as_str).filter(|s|*s!="Default").unwrap_or(deck);
        let mut c=Flashcard::new(study,actual_deck,&note.title,&note.prompt,&note.answer);
        c.source_node_id=Some(linked.node_id.clone());
        if note.cloze {
            c.question_mode=FlashcardQuestionMode::Cloze;
            c.cloze_markup=note.markup.clone();
            c.front_prompt=preview(&note.markup,usize::try_from(ordinal).ok().and_then(|n|n.checked_add(1)),false);
        }
        c.image_path=note.images.first().cloned(); c.tags=note.tags.clone(); c.color_index=note.color;
        c.state=FlashcardState::from_i32(ty);
        let days=if c.state==FlashcardState::Review {interval.max(1)}else{interval.max(0)} as f64;
        let ease=if factor>=1300 {factor as f64/1000.}else{2.5};
        c.stability=days;
        c.difficulty=if c.state==FlashcardState::New {5.} else {(11.-ease*4.).clamp(1.,10.)};
        c.scheduled_days=days; c.sm2_ease_factor=ease; c.sm2_interval=days;
        c.reps=reps.clamp(0,i64::from(i32::MAX)) as i32;
        c.lapses=lapses.clamp(0,i64::from(i32::MAX)) as i32;
        c.created_at=now;
        let day_due=||metadata.created as f64*1000. + due as f64*86_400_000.;
        c.due_at=match c.state {
            FlashcardState::New=>now,
            FlashcardState::Review=>day_due(),
            FlashcardState::Learning | FlashcardState::Relearning if queue==3=>day_due(),
            FlashcardState::Learning | FlashcardState::Relearning if due>100_000_000=>due as f64*1000.,
            _=>now,
        };
        c.last_reviewed_at=(c.reps>0).then_some(now);
        ensure!(indices.insert(cid,cards.len()).is_none(),"duplicate Anki card ID {cid}");
        cards.push(c);
    }
    drop(rows);drop(stmt);
    let mut logs=Vec::new();
    if table_exists(conn,"revlog")? {
        let mut stmt=conn.prepare("SELECT id,cid,ease,ivl,lastIvl,time,type FROM revlog ORDER BY id")?;
        let mut rows=stmt.query([])?;
        while let Some(row)=rows.next()? {
            let cid:i64=row.get(1)?;
            let Some(&i)=indices.get(&cid) else {continue;};
            let c=&mut cards[i];
            let reviewed_at=row.get::<_,i64>(0)? as f64;
            let ease=row.get::<_,i64>(2)?.clamp(1,4) as i32;
            let ivl=row.get::<_,i64>(3)? as f64;
            let last=row.get::<_,i64>(4)?;
            let duration=row.get::<_,i64>(5)?.clamp(100,i64::from(i32::MAX)) as i32;
            let ty=row.get::<_,i64>(6)?.clamp(0,3) as i32;
            let days=if ivl<0. {-ivl/86_400.}else{ivl};
            c.last_reviewed_at=Some(reviewed_at);
            logs.push(ReviewLog{id:uid(),card_id:c.id.clone(),study_set_id:study.to_owned(),
                rating:ReviewRating::from_i32(ease).context("invalid review rating")?,algorithm:ReviewAlgorithm::Fsrs,
                state_before:FlashcardState::from_i32(ty),stability_before:last.max(0) as f64,stability_after:days.max(0.1),
                difficulty_before:c.difficulty,difficulty_after:c.difficulty,scheduled_days:days,duration_ms:duration,reviewed_at});
        }
    }
    Ok((cards,logs))
}
