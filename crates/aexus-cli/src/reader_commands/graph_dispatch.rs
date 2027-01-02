use super::*;

pub(super) fn all_topics(workbook: &Workbook) -> impl Iterator<Item = (usize, &Topic)> {
    workbook.topics()
}

pub(super) enum TopicMatch<'a> {
    Missing,
    Unique(usize, &'a Topic),
    Ambiguous(u8),
}

pub(super) fn matching_topic(
    workbook: &Workbook,
    rank: impl Fn(&Topic) -> Option<u8>,
) -> TopicMatch<'_> {
    let mut lowest = None;
    let mut result = TopicMatch::Missing;
    for (sheet, topic) in all_topics(workbook) {
        let Some(score) = rank(topic) else { continue };
        if lowest.is_none_or(|best| score < best) {
            lowest = Some(score);
            result = TopicMatch::Unique(sheet, topic);
        } else if lowest == Some(score) {
            result = TopicMatch::Ambiguous(score);
            if score == 0 {
                break;
            }
        }
    }
    result
}

pub(super) fn id_prefix(id: &str, token: &str) -> bool {
    id.as_bytes()
        .get(..token.len())
        .is_some_and(|prefix| prefix.eq_ignore_ascii_case(token.as_bytes()))
}

pub(super) fn resolve_topic(workbook: &Workbook, token: &str) -> Result<(usize, String)> {
    let token = nonempty(token, "topic")?;
    let hit = matching_topic(workbook, |topic| {
        if excerpt_merge::aliases(topic).any(|id| id.eq_ignore_ascii_case(token)) {
            Some(0)
        } else if topic.title.eq_ignore_ascii_case(token) {
            Some(1)
        } else if excerpt_merge::aliases(topic).any(|id| id_prefix(id, token)) {
            Some(2)
        } else {
            None
        }
    });
    match hit {
        TopicMatch::Unique(sheet, topic) => Ok((sheet, topic.id.clone())),
        TopicMatch::Ambiguous(_) => anyhow::bail!("ambiguous topic {token}"),
        TopicMatch::Missing => anyhow::bail!("topic not found"),
    }
}

pub(super) fn mindmap(
    db: &AexusDatabase,
    output: &Output,
    action: MindmapAction,
    offline: bool,
) -> Result<()> {
    let (studyset, action) = match action {
        MindmapAction::Annotation(a) => return a.run(db, output),
        MindmapAction::Extended(a) => {
            let record = a.run(db, None, false)?;
            return output.emit(&record, || record.to_string());
        }
        MindmapAction::LayoutMode(args) => return study_layout::run(db, output, args, !offline),
        MindmapAction::VerifyLinkage { studyset } => {
            return verify_linkage(db, output, &selected_study(db, studyset.as_deref())?);
        }
        MindmapAction::Get { id, studyset } => (studyset, OutlineAction::Get { id }),
        MindmapAction::Rename { id, title, studyset } => {
            (studyset, OutlineAction::Rename { id, title })
        }
        MindmapAction::Collapse { id, studyset } => (studyset, OutlineAction::Collapse { id }),
        MindmapAction::Expand { id, studyset } => (studyset, OutlineAction::Expand { id }),
    };
    outline(db, output, studyset.as_deref(), action)
}

pub(super) fn outline(
    db: &AexusDatabase,
    output: &Output,
    study: Option<&str>,
    action: OutlineAction,
) -> Result<()> {
    if let OutlineAction::Extended(a) = action {
        let record = a.run(db, study, true)?;
        return output.emit(&record, || record.to_string());
    }
    let study = selected_study(db, study)?;
    let (revision, mut wb) = db.load_or_create_workbook(&study.id)?;
    let mut result = match action {
        OutlineAction::Extended(_) => unreachable!(),
        OutlineAction::Get { id } => {
            let (i, id) = resolve_topic(&wb, &id)?;
            let topic = wb.sheets[i]
                .find(&id)
                .ok_or_else(|| anyhow!("topic disappeared"))?;
            if ai_guard::is_page_restricted() {
                let caps = db.with_conn(|c| excerpt_merge::all_captures(c, &study.id))?;
                if !ai_guard::topic_allowed(topic, Some(&caps)) {
                    return Err(ai_guard::PolicyDenied(format!(
                        "topic '{}' references a page outside the allowed AI page scope",
                        topic.id
                    ))
                    .into());
                }
            }
            return output.emit(topic, || format!("{}  {}", topic.id, topic.title));
        }
        OutlineAction::Rename { id, title } => {
            let (i, id) = resolve_topic(&wb, &id)?;
            let topic = wb.sheets[i]
                .find_mut(&id)
                .ok_or_else(|| anyhow!("topic disappeared"))?;
            if ai_guard::is_page_restricted() && !ai_guard::topic_allowed(topic, None) {
                return Err(ai_guard::PolicyDenied(format!(
                    "topic '{}' references a page outside the allowed AI page scope",
                    topic.id
                ))
                .into());
            }
            topic.title = nonempty(&title, "title")?.into();
            json!({"id":id,"title":topic.title})
        }
        OutlineAction::Collapse { id } => set_collapsed(&mut wb, &id, true)?,
        OutlineAction::Expand { id } => set_collapsed(&mut wb, &id, false)?,
    };
    result["revision"] = json!(db.save_study_workbook(&study.id, &wb, Some(revision))?);
    output.emit(&result, || result.to_string())
}

fn set_collapsed(workbook: &mut Workbook, token: &str, collapsed: bool) -> Result<serde_json::Value> {
    let (sheet, id) = resolve_topic(workbook, token)?;
    workbook.sheets[sheet]
        .find_mut(&id)
        .ok_or_else(|| anyhow!("topic disappeared"))?
        .collapsed = collapsed;
    Ok(json!({"id":id,"collapsed":collapsed}))
}

pub(super) fn verify_linkage(db: &AexusDatabase, output: &Output, study: &StudySet) -> Result<()> {
    let (revision, workbook) = db
        .get_study_workbook(&study.id)?
        .ok_or_else(|| anyhow!("study has no workbook"))?;
    let excerpts = db.list_excerpts(Some(&study.id), None)?;
    let topics = all_topics(&workbook);
    let records: BTreeMap<_, _> = excerpts.iter().map(|e| (e.id.as_str(), e)).collect();
    let mut found = HashSet::new();
    let mut issues = Vec::new();
    for (_, topic) in topics {
        let mut sources = std::collections::BTreeSet::new();
        if let Some(id) = topic.excerpt_id() {
            sources.insert(id);
        }
        for key in [
            "aexus.margin.excerptIDs",
            "aexusMergedExcerptIDs",
            "mergedExcerptIDs",
        ] {
            if let Some(ids) = topic.extras.get(key).and_then(|v| v.as_array()) {
                sources.extend(ids.iter().filter_map(|v| v.as_str()));
            }
        }
        let addresses = topic.extras.get("aexusSources").and_then(|v| v.as_array());
        if let Some(addresses) = addresses {
            for address in addresses {
                let get = |key: &str, alias: &str| address.get(key).or_else(|| address.get(alias));
                let Some(source) = get("excerptID", "aexusExcerptID").and_then(|v| v.as_str())
                else {
                    continue;
                };
                sources.insert(source);
                if let Some(record) = records.get(source) {
                    let number = |key: &str, alias: &str| {
                        get(key, alias)
                            .and_then(|v| v.as_i64().or_else(|| v.as_str()?.parse().ok()))
                    };
                    if get("documentID", "aexusDocumentID")
                        .is_some_and(|v| v.as_str() != Some(record.document_id.as_str()))
                        || (get("pageIndex", "aexusPageIndex").is_some()
                            && number("pageIndex", "aexusPageIndex")
                                != Some(i64::from(record.page_index)))
                        || (get("colorIndex", "aexusColorIndex").is_some()
                            && number("colorIndex", "aexusColorIndex")
                                != Some(i64::from(record.color_index)))
                    {
                        issues.push(format!(
                            "merged source address mismatch: {source} / {}",
                            topic.id
                        ));
                    }
                }
            }
        }
        for source in sources {
            if !found.insert(source) {
                issues.push(format!("excerpt {source} belongs to multiple nodes"));
            }
            let Some(excerpt) = records.get(source) else {
                issues.push(format!("{} references missing excerpt {source}", topic.id));
                continue;
            };
            let symmetric = excerpt.linked_node_id.as_deref().is_some_and(|id| {
                excerpt_merge::aliases(topic).any(|owner| owner.eq_ignore_ascii_case(id))
            });
            if !symmetric {
                issues.push(format!("{source} does not link back to {}", topic.id));
            }
            if topic.excerpt_id() == Some(source)
                && (topic.color_index() != Some(excerpt.color_index)
                    || topic.document_id() != Some(excerpt.document_id.as_str())
                    || topic.page_index() != Some(excerpt.page_index))
            {
                issues.push(format!("source metadata mismatch: {source} / {}", topic.id));
            }
        }
    }
    for excerpt in &excerpts {
        if excerpt.linked_node_id.is_some() && !found.contains(excerpt.id.as_str()) {
            issues.push(format!(
                "{} references a missing or asymmetric node",
                excerpt.id
            ));
        }
    }
    let ok = issues.is_empty();
    let report = json!({"ok":ok,"studySetID":study.id,"revision":revision,"linkedExcerpts":found.len(),"issues":issues});
    output.emit(&report, || format!("{}", report))?;
    anyhow::ensure!(ok, "linkage verification failed");
    Ok(())
}
