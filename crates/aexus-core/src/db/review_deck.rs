use super::AexusDatabase;
use crate::models::{Excerpt, MindMapNode};
use aexus_mind::Workbook;
use aexus_review::cloze::{has_cloze_markup, normalize_cloze_markup, parse_cloze_tokens};
use aexus_review::{Flashcard, FlashcardQuestionMode as Mode, FlashcardState};
use anyhow::{anyhow, ensure, Context, Result};
use rusqlite::{params, Connection, OptionalExtension};
use serde_json::{json, Value};
use std::collections::{BTreeSet, HashMap, HashSet};

mod cards;
mod questions;
mod sources;
use cards::{save_generated, split_assignments, split_ordinal, update_existing};
use questions::*;
use sources::Sources;

#[derive(Debug, Clone, Default, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct ReviewDeckGenerationOptions {
    pub deck_name: Option<String>,
    pub branch_node_id: Option<String>,
    pub preferred_mode: Option<String>,
    pub only_marked: bool,
    pub split_cloze: bool,
    pub color: Option<i32>,
    pub tags: Vec<String>,
}

fn generation_mode(value: Option<&str>) -> Result<Mode> {
    match value
        .unwrap_or("titleToContent")
        .to_ascii_lowercase()
        .replace(['-', '_'], "")
        .as_str()
    {
        "cloze" => Ok(Mode::Cloze),
        "titletocontent" | "title" => Ok(Mode::TitleToContent),
        "excerpttocomment" | "comment" => Ok(Mode::ExcerptToComment),
        "frontback" | "basic" => Ok(Mode::FrontBack),
        x => Err(anyhow!("Unknown question mode {x}")),
    }
}
impl AexusDatabase {
    pub fn generate_review_deck(
        &self,
        study_set_id: &str,
        options: &ReviewDeckGenerationOptions,
    ) -> Result<Vec<Flashcard>> {
        let selected = study_set_id.trim();
        ensure!(!selected.is_empty(), "missing study set");
        let preferred = generation_mode(options.preferred_mode.as_deref())?;
        let emphasis = options.only_marked || preferred == Mode::Cloze;
        let color = options.color.map(|i| i.clamp(0, 15));
        let tags = options
            .tags
            .iter()
            .map(|s| s.trim())
            .filter(|s| !s.is_empty())
            .collect::<HashSet<_>>();
        let matches = |c: i32, t: &[String]| {
            color.is_none_or(|v| v == c)
                && (tags.is_empty() || t.iter().any(|s| tags.contains(s.as_str())))
        };
        self.with_transaction(|tx| {
        let title:String=tx.query_row("SELECT title FROM study_sets WHERE id=?1 AND is_trashed=0",[&selected],|r|r.get(0)).context("study is unavailable")?;
        let sources=Sources::load(tx,&selected)?;
        let canonical=|id:&str| sources.aliases.get(id).cloned().unwrap_or_else(||id.to_owned());
        let branch=options.branch_node_id.as_ref().map(|raw| -> Result<String> {
            let keys=sources.nodes.keys().chain(sources.aliases.keys()).map(|id| (id,canonical(id))).collect::<Vec<_>>();
            let exact=keys.iter().filter(|(id,_)|id.eq_ignore_ascii_case(raw)).map(|(_,id)|id.clone()).collect::<BTreeSet<_>>();
            let ids=if exact.is_empty(){let token=raw.trim().to_ascii_lowercase();ensure!(!token.is_empty(),"empty branch selector");keys.iter().filter(|(id,_)|id.to_ascii_lowercase().starts_with(&token)).map(|(_,id)|id.clone()).collect()}else{exact};
            ensure!(ids.len()==1,"Missing or ambiguous branch {raw}");
            Ok(ids.into_iter().next().unwrap())
        }).transpose()?;
        let deck=options.deck_name.as_deref().map(str::trim).filter(|d|!d.is_empty()).map(str::to_owned)
            .unwrap_or_else(||branch.as_ref().and_then(|id|sources.nodes.get(id)).filter(|n| !n.title.trim().is_empty()).map(|n|format!("{title} · {}",n.title)).unwrap_or(title));
        let children=sources.parents.iter().fold(HashMap::<String,Vec<String>>::new(),|mut map,(id,parents)|{
            for p in parents {map.entry(canonical(p)).or_default().push(id.clone());} map
        });
        let mut allowed=HashSet::new();
        if let Some(root)=&branch {
            let mut stack=vec![root.clone()];while let Some(n)=stack.pop(){if allowed.insert(n.clone()) {if let Some(c)=children.get(&n){stack.extend(c.iter().cloned());}}}
        }
        let mut prior=HashMap::<(bool,String),Vec<Flashcard>>::new();
        {
            let mut stmt=tx.prepare("SELECT payload_json FROM flashcards WHERE study_set_id=?1 AND (deck_name=?2 OR trim(deck_name)='') ORDER BY id")?;
            for raw in stmt.query_map(params![selected,deck],|r|r.get::<_,String>(0))? {
                let card:Flashcard=serde_json::from_str(&raw?)?;
                let k=card.source_node_id.as_deref().map(canonical).filter(|id|sources.nodes.contains_key(id)).map(|id|(true,id))
                    .or_else(||card.source_excerpt_id.clone().map(|id|(false,id)));
                if let Some(k)=k {prior.entry(k).or_default().push(card);}
            }
        }
        let mut linked=HashSet::new();
        let mut jobs=Vec::new();
        let mut ids=sources.nodes.keys().filter(|id|!sources.aliases.contains_key(*id)).collect::<Vec<_>>();ids.sort();
        for id in ids {
            let n=&sources.nodes[id];
            linked.extend(n.excerpt.iter().chain(&n.merged).cloned());
            if branch.is_some()&&!allowed.contains(id) || !matches(n.color,&n.tags){continue;}
            let structural=!children.is_empty() && sources.parents.get(id).is_none_or(Vec::is_empty);
            if structural && n.excerpt.is_none() && n.merged.is_empty() && n.comments.is_empty() && !has_cloze_markup(&n.title)
                && matches!(n.body.trim(),""|"核心知识框架根节点"){continue;}
            if emphasis {
                let yes=std::iter::once(&n.title).chain(std::iter::once(&n.body)).chain(&n.comments).any(|s|has_cloze_markup(s))
                    || n.excerpt.iter().chain(&n.merged).filter_map(|id|sources.excerpts.get(id))
                        .any(|e|has_cloze_markup(&e.effective_cloze_markup()))
                    || n.excerpt.as_ref().and_then(|id|sources.excerpts.get(id)).is_some_and(|e|e.is_emphasis);
                if !yes {continue;}
            }
            jobs.push((true,id.clone()));
        }
        if branch.is_none() {
            linked.extend(sources.excerpts.values().filter(|e| e.linked_node_id.as_deref().is_some_and(|id|sources.nodes.contains_key(&canonical(id)))).map(|e|e.id.clone()));
            let mut q=tx.prepare("SELECT excerpt_id,group_id,is_origin FROM virtual_excerpt_members WHERE study_set_id=?1")?;
            let mirrors=q.query_map([&selected], |r|Ok((r.get::<_,String>(0)?,r.get::<_,String>(1)?,r.get::<_,bool>(2)?)))?.collect::<rusqlite::Result<Vec<_>>>()?;
            let covered=mirrors.iter().filter(|(id,_,_)|linked.contains(id)).map(|(_,g,_)|g).collect::<HashSet<_>>();
            for (id,g,origin) in &mirrors {if !origin || covered.contains(g){linked.insert(id.clone());}}
            let mut all=sources.excerpts.values().collect::<Vec<_>>();all.sort_by(|a,b|a.created_at.total_cmp(&b.created_at).then(a.id.cmp(&b.id)));
            for e in all {if !linked.contains(&e.id) && matches(e.color_index,&e.tags)
                && (!emphasis || e.is_emphasis || has_cloze_markup(&e.effective_cloze_markup())){jobs.push((false,e.id.clone()));}}
        }
        let mut result=Vec::new();
        for (node,id) in jobs {
            let mut seed=Flashcard::new(selected,&deck,"","","");
            if node {seed.source_node_id=Some(id.clone());} else {seed.source_excerpt_id=Some(id.clone());}
            seed.question_mode=preferred;
            let Some(base)=sources.derive(&seed)? else {continue;};
            let pool=prior.remove(&(node,id.clone())).unwrap_or_default();
            let cards=save_generated(tx,&sources,&id,&deck,base,pool,options.split_cloze)?;
            result.extend(cards);
        }
        Ok(result)
    })
    }
}

fn pick<'a>(cards: &'a [Flashcard], raw: &str) -> Result<&'a Flashcard> {
    let id = raw.trim();
    ensure!(!id.is_empty(), "empty card selector");
    if let Some(c) = cards.iter().find(|c| c.id == id) {
        return Ok(c);
    }
    let id = id.to_ascii_lowercase();
    let mut matches = cards
        .iter()
        .filter(|c| c.id.to_ascii_lowercase().starts_with(&id));
    let first = matches
        .next()
        .with_context(|| format!("Card {raw} not found in selected scope"))?;
    ensure!(matches.next().is_none(), "Ambiguous card prefix {raw}");
    Ok(first)
}
impl AexusDatabase {
    pub fn refresh_existing_review_cards(
        &self,
        scope: Option<&str>,
        deck: Option<&str>,
        raw_ids: &[String],
    ) -> Result<Value> {
        self.with_transaction(|tx|{
        let cards:Vec<Flashcard>={
            let mut stmt=tx.prepare("SELECT f.payload_json FROM flashcards f LEFT JOIN study_sets s ON s.id=f.study_set_id
                WHERE coalesce(s.is_trashed,0)=0 AND (?1 IS NULL OR f.study_set_id=?1) AND (?2 IS NULL OR f.deck_name=?2) ORDER BY f.id")?;
            let mut cards=Vec::new();
            for raw in stmt.query_map(params![scope,deck], |r|r.get::<_,String>(0))? {cards.push(serde_json::from_str(&raw?)?);}
            cards
        };
        let selected:BTreeSet<String>=if raw_ids.is_empty(){cards.iter().map(|c|c.id.clone()).collect()}
            else {raw_ids.iter().map(|id|Ok(pick(&cards,id)?.id.clone())).collect::<Result<_>>()?};
        let mut sources=HashMap::new();let mut splits=HashMap::new();
        let mut updated_ids=Vec::new();let (mut unchanged,mut unlinked,mut unavailable,mut unmatched)=(0usize,0usize,0usize,0usize);
        for card in cards.iter().filter(|c|selected.contains(&c.id)){
            if card.source_node_id.is_none() && card.source_excerpt_id.is_none(){unlinked+=1;continue;}
            if !sources.contains_key(&card.study_set_id){sources.insert(card.study_set_id.clone(),Sources::load(tx,&card.study_set_id)?);}
            let Some(mut updated)=sources[&card.study_set_id].derive(card)? else{unavailable+=1;continue;};
            if !card.is_question_manually_edited.unwrap_or(false) && split_ordinal(&card.id).is_some() {
                let key=(&card.study_set_id,&card.deck_name,card.source_node_id.as_deref(),
                    if card.source_node_id.is_none(){card.source_excerpt_id.as_deref()}else{None});
                let assignment=splits.entry(key).or_insert_with(||{
                    let peers=cards.iter().filter(|c|c.study_set_id==card.study_set_id && c.deck_name==card.deck_name
                        && split_ordinal(&c.id).is_some() && c.source_node_id==card.source_node_id
                        && (c.source_node_id.is_some() || c.source_excerpt_id==card.source_excerpt_id)).collect::<Vec<_>>();
                    split_assignments(&peers,&updated.cloze_markup)
                });
                let Some(&(g,i,count))=assignment.get(&card.id) else{unmatched+=1;continue;};
                updated.question_mode=Mode::Cloze;updated.front_title=format!("{} ({i}/{count})",updated.front_title);
                updated.cloze_markup=cloze_text(&updated.cloze_markup,ClozeText::Isolate(g));
                updated.front_prompt=cloze_text(&updated.cloze_markup,ClozeText::Mask);
            }
            if &updated==card {unchanged+=1;continue;}
            update_existing(tx,card,&updated)?;updated_ids.push(card.id.clone());
        }
        Ok(json!({"requestedCount":selected.len(),"updatedCount":updated_ids.len(),"updatedCardIDs":updated_ids,
            "unchangedCount":unchanged,"skippedCount":unlinked+unavailable+unmatched,"missingCardCount":0,"unlinkedCardCount":unlinked,
            "unavailableSourceCount":unavailable,"unmatchedSplitClozeCount":unmatched}))
    })
    }
}
