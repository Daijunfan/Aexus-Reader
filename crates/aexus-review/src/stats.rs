use crate::fsrs::{FSRSv5Scheduler, Flashcard, FlashcardState, ReviewLog, ReviewRating};
use chrono::{Datelike, Duration, Local, NaiveDate, TimeZone};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, HashMap};

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HeatmapDay {
    pub date: String,
    pub count: usize,
    pub level: u8,
    pub ratings: [usize; 4],
    pub is_future: bool,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ForecastDay {
    pub date: String,
    pub due_count: usize,
    pub learning_count: usize,
    pub review_count: usize,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DeckStats {
    pub name: String,
    pub total_cards: usize,
    pub new_due: usize,
    pub learning_due: usize,
    pub review_due: usize,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ReviewStats {
    pub total_cards: usize,
    pub due_cards: usize,
    pub new_cards: usize,
    pub learning_cards: usize,
    pub review_cards: usize,
    pub relearning_cards: usize,
    pub reviewed_today: usize,
    pub total_reviews: usize,
    pub retention_rate: f64,
    pub average_stability: f64,
    pub average_difficulty: f64,
    pub average_retrievability: f64,
    pub streak_days: usize,
    pub longest_streak_days: usize,
    pub active_days: usize,
    pub heatmap: Vec<HeatmapDay>,
    pub forecast: Vec<ForecastDay>,
    pub stability_distribution: [usize; 5],
    pub decks: Vec<DeckStats>,
}

fn local_date(milliseconds: f64) -> Option<NaiveDate> {
    if !milliseconds.is_finite() {
        return None;
    }
    Local
        .timestamp_millis_opt(milliseconds as i64)
        .single()
        .map(|d| d.date_naive())
}

pub fn compute_review_stats(cards: &[Flashcard], logs: &[ReviewLog], now_ms: f64) -> ReviewStats {
    let today = local_date(now_ms).unwrap_or_else(|| Local::now().date_naive());
    let scheduler = FSRSv5Scheduler::default();
    let mut counts = [0usize; 4];
    let mut due_cards = 0;
    let mut stability_sum = 0.0;
    let mut difficulty_sum = 0.0;
    let mut retrievability_sum = 0.0;
    let mut stability_n = 0;
    let mut stability_distribution = [0usize; 5];
    let mut decks: BTreeMap<String, DeckStats> = BTreeMap::new();
    let mut forecast: Vec<_> = (0..14)
        .map(|offset| ForecastDay {
            date: (today + Duration::days(offset)).to_string(),
            due_count: 0,
            learning_count: 0,
            review_count: 0,
        })
        .collect();

    for card in cards {
        let state = card.state.raw_value() as usize;
        counts[state] += 1;
        let due = card.due_at <= now_ms;
        due_cards += usize::from(due);
        let stability = if card.stability > 0.0 {
            card.stability
        } else {
            card.sm2_interval.max(0.2)
        };
        if card.state != FlashcardState::New {
            stability_sum += stability;
            difficulty_sum += FSRSv5Scheduler::clamp_difficulty(card.difficulty);
            retrievability_sum += scheduler.retrievability_of(card, now_ms);
            stability_n += 1;
        }
        let bucket = if card.state == FlashcardState::New
            || (card.stability <= 0.0 && card.sm2_interval <= 0.0)
        {
            0
        } else if stability < 3.0 {
            1
        } else if stability < 15.0 {
            2
        } else if stability < 60.0 {
            3
        } else {
            4
        };
        stability_distribution[bucket] += 1;
        // Local calendar dates preserve day buckets through daylight-saving transitions.
        // Today's forecast includes overdue cards and cards due later today.
        if let Some(date) = local_date(card.due_at) {
            let offset = (date - today).num_days().max(0) as usize;
            if let Some(day) = forecast.get_mut(offset) {
                day.due_count += 1;
                if card.state == FlashcardState::Review {
                    day.review_count += 1;
                } else {
                    day.learning_count += 1;
                }
            }
        }
        let deck = decks
            .entry(card.deck_name.clone())
            .or_insert_with(|| DeckStats {
                name: card.deck_name.clone(),
                total_cards: 0,
                new_due: 0,
                learning_due: 0,
                review_due: 0,
            });
        deck.total_cards += 1;
        if due {
            match card.state {
                FlashcardState::New => deck.new_due += 1,
                FlashcardState::Learning | FlashcardState::Relearning => deck.learning_due += 1,
                FlashcardState::Review => deck.review_due += 1,
            }
        }
    }

    let mut days: HashMap<NaiveDate, [usize; 4]> = HashMap::new();
    let mut passed = 0;
    for log in logs {
        let Some(date) = local_date(log.reviewed_at) else {
            continue;
        };
        days.entry(date).or_default()[log.rating as usize - 1] += 1;
        passed += usize::from(log.rating != ReviewRating::Again);
    }
    let count_on = |date: NaiveDate| days.get(&date).map_or(0, |r| r.iter().sum::<usize>());
    let reviewed_today = count_on(today);
    let mut active: Vec<_> = (0..365)
        .map(|n| count_on(today - Duration::days(n)))
        .filter(|&n| n > 0)
        .collect();
    active.sort_unstable();
    let q1 = active.get(active.len() / 4).copied().unwrap_or(2).max(1);
    let q2 = active
        .get(active.len() / 2)
        .copied()
        .unwrap_or(6)
        .max(q1 + 1);
    let q3 = active
        .get(active.len() * 3 / 4)
        .copied()
        .unwrap_or(15)
        .max(q2 + 1);
    // Match the native 53-column Sunday-to-Saturday calendar, including future cells.
    let end = today + Duration::days(i64::from(6 - today.weekday().num_days_from_sunday()));
    let start = end - Duration::days(370);
    let heatmap = (0..371)
        .map(|offset| {
            let date = start + Duration::days(offset);
            let count = count_on(date);
            let level = match count {
                0 => 0,
                n if n <= q1 => 1,
                n if n <= q2 => 2,
                n if n <= q3 => 3,
                _ => 4,
            };
            HeatmapDay {
                date: date.to_string(),
                count,
                level,
                ratings: days.get(&date).copied().unwrap_or_default(),
                is_future: date > today,
            }
        })
        .collect();
    let mut streak_days = 0;
    let start_offset = i64::from(reviewed_today == 0);
    while count_on(today - Duration::days(start_offset + streak_days as i64)) > 0 {
        streak_days += 1;
    }
    let mut all_dates: Vec<NaiveDate> = days.keys().copied().filter(|&d| d <= today).collect();
    all_dates.sort_unstable();
    let mut longest_streak_days = streak_days;
    let mut run = 0usize;
    let mut prev: Option<NaiveDate> = None;
    for date in all_dates {
        if prev.is_some_and(|p| date == p + Duration::days(1)) {
            run += 1;
        } else {
            run = 1;
        }
        longest_streak_days = longest_streak_days.max(run);
        prev = Some(date);
    }
    ReviewStats {
        total_cards: cards.len(),
        due_cards,
        new_cards: counts[0],
        learning_cards: counts[1],
        review_cards: counts[2],
        relearning_cards: counts[3],
        reviewed_today,
        total_reviews: logs.len(),
        retention_rate: if logs.is_empty() {
            1.0
        } else {
            passed as f64 / logs.len() as f64
        },
        average_stability: if stability_n == 0 {
            0.0
        } else {
            stability_sum / stability_n as f64
        },
        average_difficulty: if stability_n == 0 {
            5.0
        } else {
            difficulty_sum / stability_n as f64
        },
        average_retrievability: if stability_n == 0 {
            1.0
        } else {
            retrievability_sum / stability_n as f64
        },
        streak_days,
        longest_streak_days,
        active_days: active.len(),
        heatmap,
        forecast,
        stability_distribution,
        decks: decks.into_values().collect(),
    }
}

#[cfg(test)]
mod tests;
