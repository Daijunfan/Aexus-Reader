fn scoped_stats(db: &AexusDatabase, out: &Output, args: StatsArgs) -> Result<()> {
    let sid = study(db, args.scope)?;
    let mut cards = db.list_flashcards(sid.as_deref(), None)?;
    let mut logs = db.list_review_logs(sid.as_deref())?;
    if sid.is_none() {
        let trashed = db
            .list_study_sets(true)?
            .into_iter()
            .filter(|s| s.is_trashed)
            .map(|s| s.id)
            .collect::<HashSet<_>>();
        cards.retain(|c| !trashed.contains(&c.study_set_id));
        logs.retain(|l| !trashed.contains(&l.study_set_id));
    }
    if let Some(deck) = args.deck.as_deref().filter(|d| !d.is_empty()) {
        cards.retain(|c| c.deck_name == deck);
        let ids = cards.iter().map(|c| c.id.as_str()).collect::<HashSet<_>>();
        logs.retain(|l| ids.contains(l.card_id.as_str()));
    }
    let now = now_millis();
    let stats = compute_review_stats(&cards, &logs, now);
    let scheduler = scheduler(db)?;
    let today = Local
        .timestamp_millis_opt(now as i64)
        .single()
        .context("Invalid local date")?
        .date_naive();
    let day = |time: f64| {
        Local
            .timestamp_millis_opt(time as i64)
            .single()
            .map(|t| t.date_naive())
    };
    let mut active = BTreeSet::new();
    let mut today_pass = 0usize;
    for log in &logs {
        if let Some(date) = day(log.reviewed_at) {
            active.insert(date);
            if date == today && log.rating != ReviewRating::Again {
                today_pass += 1;
            }
        }
    }
    let mut longest = stats.streak_days;
    let mut consecutive = 0usize;
    for n in (0..=365).rev() {
        if active.contains(&(today - Duration::days(n))) {
            consecutive += 1;
            longest = longest.max(consecutive);
        } else {
            consecutive = 0;
        }
    }
    let mut forecast = [[0usize; 2]; 14];
    let mut buckets = [0usize; 5];
    let mut by_deck = BTreeMap::<&str, Vec<&Flashcard>>::new();
    let mut studied = 0usize;
    let mut retrievability_sum = 0.;
    for card in &cards {
        by_deck.entry(&card.deck_name).or_default().push(card);
        if let Some(due) = day(card.due_at) {
            let offset = (due - today).num_days().max(0) as usize;
            if let Some(row) = forecast.get_mut(offset) {
                row[usize::from(card.state == FlashcardState::Review)] += 1;
            }
        }
        let s = if card.stability > 0. {
            card.stability
        } else {
            card.sm2_interval
        };
        let bucket = if card.state == FlashcardState::New || s <= 0. {
            0
        } else if s < 3. {
            1
        } else if s < 15. {
            2
        } else if s < 60. {
            3
        } else {
            4
        };
        buckets[bucket] += 1;
        if card.state != FlashcardState::New {
            studied += 1;
            retrievability_sum += scheduler.retrievability_of(card, now);
        }
    }
    let forecast:Vec<_>=forecast.into_iter().enumerate().map(|(i,[learn,review])|{
        let date=today+Duration::days(i as i64);
        let label=match i {0=>"今日".into(),1=>"明日".into(),_=>date.format("%-m/%-d").to_string()};
        json!({"dayOffset":i,"dateKey":date.to_string(),"shortLabel":label,"dueCount":learn+review,"learningCount":learn,"reviewCount":review})
    }).collect();
    let distribution:Vec<_>=[("new","新卡未学"),("lt3d","< 3天 (短期)"),("3to14d","3~14天 (巩固)"),("15to60d","15~60天 (中期)"),("gt60d","60天+ (长期记忆)")]
        .into_iter().zip(buckets).map(|((id,label),count)|json!({"id":id,"label":label,"count":count,"ratio":count as f64/cards.len().max(1) as f64})).collect();
    let breakdown:Vec<_>=by_deck.into_iter().map(|(name,members)|{
        let mut counts=[0usize;3];let mut studied=0;let mut stability=0.;let mut r=0.;
        for card in &members {
            if card.due_at<=now {
                let i=match card.state{FlashcardState::New=>0,FlashcardState::Review=>2,_=>1};counts[i]+=1;
            }
            if card.state!=FlashcardState::New{
                studied+=1;stability+=if card.stability>0.{card.stability}else{card.sm2_interval}.max(0.2);
                r+=scheduler.retrievability_of(card,now);
            }
        }
        json!({"studySetID":members.first().map(|c|&c.study_set_id),"deckName":name,"totalCount":members.len(),
            "newCount":counts[0],"learningCount":counts[1],"dueReviewCount":counts[2],
            "averageStability":if studied==0{0.}else{stability/studied as f64},"averageRetrievability":if studied==0{1.}else{r/studied as f64}})
    }).collect();
    let mut data = json!(stats);
    for (key, val) in [
        ("studySetID", json!(sid)),
        ("deckName", json!(args.deck)),
        ("dueNow", json!(stats.due_cards)),
        (
            "learningCards",
            json!(stats.learning_cards + stats.relearning_cards),
        ),
        ("totalReviewsLogged", json!(stats.total_reviews)),
        (
            "todayRetentionRate",
            json!(if stats.reviewed_today == 0 {
                1.
            } else {
                today_pass as f64 / stats.reviewed_today as f64
            }),
        ),
        (
            "averageRetrievability",
            json!(if studied == 0 {
                1.
            } else {
                retrievability_sum / studied as f64
            }),
        ),
        ("currentStreakDays", json!(stats.streak_days)),
        ("longestStreakDays", json!(longest)),
        (
            "activeDaysLast365",
            json!(stats.heatmap.iter().filter(|d| d.count > 0).count()),
        ),
        ("forecast14Days", json!(forecast)),
        ("stabilityDistribution", json!(distribution)),
        ("deckBreakdowns", json!(breakdown)),
    ] {
        data[key] = val;
    }
    write_output(
        out,
        data,
        vec![stats.due_cards.to_string()],
        format!(
            "{} cards · {} due · {} reviews",
            stats.total_cards, stats.due_cards, stats.total_reviews
        ),
    )
}
