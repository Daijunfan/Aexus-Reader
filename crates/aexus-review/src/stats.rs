use crate::fsrs::{FSRSv5Scheduler, Flashcard, FlashcardState, ReviewLog, ReviewRating};
use chrono::{Duration, Local, TimeZone};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HeatmapDay {
    pub date: String,
    pub count: usize,
    pub level: u8,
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
    pub streak_days: usize,
    pub heatmap: Vec<HeatmapDay>,
}

pub fn compute_review_stats(
    cards: &[Flashcard],
    logs: &[ReviewLog],
    now_ms: f64,
) -> ReviewStats {
    let mut due_cards = 0usize;
    let mut new_cards = 0usize;
    let mut learning_cards = 0usize;
    let mut review_cards = 0usize;
    let mut relearning_cards = 0usize;
    let mut stability_sum = 0.0;
    let mut stability_n = 0usize;
    let mut difficulty_sum = 0.0;

    for c in cards {
        if c.due_at <= now_ms {
            due_cards += 1;
        }
        match c.state {
            FlashcardState::New => new_cards += 1,
            FlashcardState::Learning => learning_cards += 1,
            FlashcardState::Review => review_cards += 1,
            FlashcardState::Relearning => relearning_cards += 1,
        }
        if c.state != FlashcardState::New {
            stability_sum += if c.stability > 0.0 { c.stability } else { c.sm2_interval.max(0.2) };
            difficulty_sum += FSRSv5Scheduler::clamp_difficulty(c.difficulty);
            stability_n += 1;
        }
    }

    let now_dt = Local
        .timestamp_millis_opt(now_ms as i64)
        .single()
        .unwrap_or_else(Local::now).date_naive();
    let today_str = now_dt.format("%Y-%m-%d").to_string();

    let mut day_counts: HashMap<String, usize> = HashMap::new();
    let mut passed = 0usize;
    for l in logs {
        let Some(dt) = Local.timestamp_millis_opt(l.reviewed_at as i64).single() else { continue };
        let key = dt.format("%Y-%m-%d").to_string();
        *day_counts.entry(key).or_insert(0) += 1;
        if l.rating != ReviewRating::Again {
            passed += 1;
        }
    }

    let reviewed_today = *day_counts.get(&today_str).unwrap_or(&0);
    let retention_rate = if logs.is_empty() {
        1.0
    } else {
        passed as f64 / logs.len() as f64
    };

    // Adapt intensity to the user's own non-zero daily counts over the displayed year.
    let mut active: Vec<_> = (0..365).filter_map(|i| {
        day_counts.get(&(now_dt - Duration::days(i)).format("%Y-%m-%d").to_string()).copied()
    }).collect();
    active.sort_unstable();
    let q1 = active.get(active.len() / 4).copied().unwrap_or(2);
    let q2 = active.get(active.len() / 2).copied().unwrap_or(6).max(q1 + 1);
    let q3 = active.get(active.len() * 3 / 4).copied().unwrap_or(15).max(q2 + 1);
    let mut heatmap = Vec::with_capacity(365);
    for offset in (0..365).rev() {
        let day = now_dt - Duration::days(offset);
        let key = day.format("%Y-%m-%d").to_string();
        let count = *day_counts.get(&key).unwrap_or(&0);
        let level = match count {
            0 => 0,
            n if n <= q1 => 1,
            n if n <= q2 => 2,
            n if n <= q3 => 3,
            _ => 4,
        };
        heatmap.push(HeatmapDay {
            date: key,
            count,
            level,
        });
    }

    // Streak days ending today (or yesterday if not reviewed today yet)
    let mut streak_days = 0usize;
    let start_offset = if reviewed_today > 0 { 0 } else { 1 };
    for offset in start_offset.. {
        let day = now_dt - Duration::days(offset);
        let key = day.format("%Y-%m-%d").to_string();
        if *day_counts.get(&key).unwrap_or(&0) > 0 {
            streak_days += 1;
        } else {
            break;
        }
    }

    ReviewStats {
        total_cards: cards.len(),
        due_cards,
        new_cards,
        learning_cards,
        review_cards,
        relearning_cards,
        reviewed_today,
        total_reviews: logs.len(),
        retention_rate,
        average_stability: if stability_n > 0 {
            stability_sum / stability_n as f64
        } else {
            0.0
        },
        average_difficulty: if stability_n == 0 {
            5.0
        } else {
            difficulty_sum / stability_n as f64
        },
        streak_days,
        heatmap,
    }
}
