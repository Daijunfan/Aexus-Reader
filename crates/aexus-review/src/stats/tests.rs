use super::*;
use crate::fsrs::ReviewAlgorithm;

fn noon(day: NaiveDate) -> f64 {
    Local
        .from_local_datetime(&day.and_hms_opt(12, 0, 0).unwrap())
        .earliest()
        .unwrap()
        .timestamp_millis() as f64
}
fn log(day: NaiveDate, rating: ReviewRating) -> ReviewLog {
    ReviewLog {
        id: day.to_string(),
        card_id: "card".into(),
        study_set_id: "study".into(),
        rating,
        algorithm: ReviewAlgorithm::default(),
        state_before: FlashcardState::New,
        stability_before: 0.0,
        stability_after: 1.0,
        difficulty_before: 5.0,
        difficulty_after: 5.0,
        scheduled_days: 1.0,
        duration_ms: 1000,
        reviewed_at: noon(day),
    }
}

#[test]
fn calendar_is_week_aligned_and_keeps_zero_and_future_days() {
    let today = NaiveDate::from_ymd_opt(2024, 3, 10).unwrap();
    let logs = vec![
        log(today, ReviewRating::Good),
        log(today, ReviewRating::Again),
        log(today - Duration::days(1), ReviewRating::Easy),
        log(today - Duration::days(2), ReviewRating::Hard),
        log(today - Duration::days(400), ReviewRating::Good),
    ];
    let s = compute_review_stats(&[], &logs, noon(today));
    assert_eq!(s.heatmap.len(), 371);
    assert_eq!(
        NaiveDate::parse_from_str(&s.heatmap[0].date, "%Y-%m-%d")
            .unwrap()
            .weekday()
            .num_days_from_sunday(),
        0
    );
    assert_eq!(
        NaiveDate::parse_from_str(&s.heatmap[370].date, "%Y-%m-%d")
            .unwrap()
            .weekday()
            .num_days_from_sunday(),
        6
    );
    assert_eq!(s.heatmap.iter().filter(|d| d.is_future).count(), 6);
    assert_eq!(s.heatmap.iter().map(|d| d.count).sum::<usize>(), 4);
    let current = s
        .heatmap
        .iter()
        .find(|d| d.date == today.to_string())
        .unwrap();
    assert_eq!(current.ratings, [1, 0, 1, 0]);
    assert_eq!(
        (
            s.reviewed_today,
            s.streak_days,
            s.longest_streak_days,
            s.active_days
        ),
        (2, 3, 3, 3)
    );
    assert_eq!(s.total_reviews, 5);
    assert!((s.retention_rate - 0.8).abs() < 1e-9);
}

#[test]
fn forecast_includes_overdue_and_later_today_without_double_counting() {
    let today = NaiveDate::from_ymd_opt(2024, 11, 3).unwrap();
    let mut overdue = Flashcard::new("study", "A", "Overdue", "", "");
    overdue.due_at = noon(today - Duration::days(2));
    let mut later = overdue.clone();
    later.id = "later".into();
    later.due_at = noon(today) + 3600000.0;
    later.state = FlashcardState::Review;
    later.stability = 3.0;
    let mut tomorrow = later.clone();
    tomorrow.id = "tomorrow".into();
    tomorrow.due_at = noon(today + Duration::days(1));
    tomorrow.state = FlashcardState::Learning;
    tomorrow.stability = 60.0;
    tomorrow.deck_name = "B".into();
    let mut distant = tomorrow.clone();
    distant.id = "distant".into();
    distant.due_at = noon(today + Duration::days(14));
    distant.stability = 2.0;
    let s = compute_review_stats(&[overdue, later, tomorrow, distant], &[], noon(today));
    assert_eq!(s.due_cards, 1);
    assert_eq!(s.forecast.len(), 14);
    assert_eq!(
        (
            s.forecast[0].due_count,
            s.forecast[0].learning_count,
            s.forecast[0].review_count
        ),
        (2, 1, 1)
    );
    assert_eq!(s.forecast[1].due_count, 1);
    assert_eq!(s.forecast.iter().map(|d| d.due_count).sum::<usize>(), 3);
    assert_eq!(s.stability_distribution, [1, 1, 1, 0, 1]);
    assert_eq!(s.decks.iter().map(|d| d.total_cards).sum::<usize>(), 4);
    assert_eq!(s.decks[0].new_due, 1);
    assert_eq!(s.decks[0].review_due, 0);
}

#[test]
fn empty_and_yesterday_streaks_are_finite_and_keep_complete_calendars() {
    let today = NaiveDate::from_ymd_opt(2024, 2, 29).unwrap();
    let empty = compute_review_stats(&[], &[], noon(today));
    assert_eq!(
        (
            empty.streak_days,
            empty.longest_streak_days,
            empty.active_days
        ),
        (0, 0, 0)
    );
    assert_eq!(empty.heatmap.len(), 371);
    assert!(empty.heatmap.iter().all(|d| d.count == 0 && d.level == 0));
    assert_eq!(empty.average_retrievability, 1.0);
    assert!(serde_json::to_string(&empty).unwrap().contains("forecast"));
    let s = compute_review_stats(
        &[],
        &[log(today - Duration::days(1), ReviewRating::Good)],
        noon(today),
    );
    assert_eq!(s.streak_days, 1);
    assert_eq!(s.reviewed_today, 0);
}

#[test]
fn longest_streak_counts_historical_runs_beyond_365_days() {
    let today = NaiveDate::from_ymd_opt(2026, 6, 15).unwrap();
    let mut logs = vec![log(today, ReviewRating::Good)];
    for offset in 410..416 {
        logs.push(log(today - Duration::days(offset), ReviewRating::Good));
    }
    let s = compute_review_stats(&[], &logs, noon(today));
    assert_eq!(s.streak_days, 1);
    assert_eq!(s.longest_streak_days, 6);
}
