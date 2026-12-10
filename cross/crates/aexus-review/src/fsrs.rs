mod model;
mod parameters;

use chrono::Utc;
use uuid::Uuid;

pub use model::{
    CardRect, Flashcard, FlashcardQuestionMode, FlashcardState, ReviewAlgorithm, ReviewLog,
    ReviewRating, ReviewSchedulePreview, ReviewUndoSnapshot,
};
pub use parameters::{FSRSv5Parameters, SM2Parameters};

#[derive(Debug, Clone, PartialEq)]
pub struct FSRSv5Scheduler {
    pub algorithm: ReviewAlgorithm,
    pub fsrs_parameters: FSRSv5Parameters,
    pub sm2_parameters: SM2Parameters,
}

impl Default for FSRSv5Scheduler {
    fn default() -> Self {
        Self {
            algorithm: ReviewAlgorithm::Fsrs,
            fsrs_parameters: FSRSv5Parameters::default(),
            sm2_parameters: SM2Parameters::default(),
        }
    }
}

impl FSRSv5Scheduler {
    const FSRS_DECAY: f64 = -0.5;
    const FSRS_FACTOR: f64 = 19.0 / 81.0;

    pub fn new(algorithm: ReviewAlgorithm, desired_retention: f64) -> Self {
        Self {
            algorithm,
            fsrs_parameters: FSRSv5Parameters::with_retention(desired_retention),
            sm2_parameters: SM2Parameters::default(),
        }
    }

    pub fn clamp_difficulty(d: f64) -> f64 {
        if !d.is_finite() {
            5.0
        } else {
            d.clamp(1.0, 10.0)
        }
    }

    pub fn map_difficulty_to_sm2_ease(d: f64) -> f64 {
        let normalized = (10.0 - Self::clamp_difficulty(d)) / 9.0;
        (1.3 + normalized * 1.5).max(1.3)
    }

    pub fn map_sm2_ease_to_difficulty(ef: f64) -> f64 {
        let normalized = (ef.clamp(1.3, 2.8) - 1.3) / 1.5;
        Self::clamp_difficulty(10.0 - normalized * 9.0)
    }

    pub fn retrievability(&self, stability: f64, elapsed_days: f64) -> f64 {
        if stability <= 0.0 {
            return 0.0;
        }
        let t = elapsed_days.max(0.0);
        if t == 0.0 {
            return 1.0;
        }
        let r = (1.0 + Self::FSRS_FACTOR * (t / stability)).powf(Self::FSRS_DECAY);
        if r.is_finite() {
            r.clamp(0.0, 1.0)
        } else {
            0.0
        }
    }

    pub fn retrievability_of(&self, card: &Flashcard, now_ms: f64) -> f64 {
        let effective_stability = if card.stability > 0.0 {
            card.stability
        } else if card.sm2_interval > 0.0 {
            card.sm2_interval
        } else {
            0.0
        };
        if card.state == FlashcardState::New || effective_stability <= 0.0 {
            return 0.0;
        }
        let ref_ms = card.last_reviewed_at.unwrap_or(card.created_at);
        let elapsed_days = ((now_ms - ref_ms) / 86_400_000.0).max(0.0);
        self.retrievability(effective_stability, elapsed_days)
    }

    pub fn initial_stability(&self, rating: ReviewRating) -> f64 {
        let idx = ((rating.raw_value() - 1).clamp(0, 3)) as usize;
        self.fsrs_parameters.weight(idx).max(0.01)
    }

    pub fn initial_difficulty(&self, rating: ReviewRating) -> f64 {
        let w = |index| self.fsrs_parameters.weight(index);
        let g = rating.raw_value() as f64;
        let raw = w(4) - (w(5) * (g - 1.0)).exp() + 1.0;
        Self::clamp_difficulty(raw)
    }

    pub fn next_difficulty(&self, current_d: f64, rating: ReviewRating) -> f64 {
        let w = |index| self.fsrs_parameters.weight(index);
        let g = rating.raw_value() as f64;
        let clamped_d = Self::clamp_difficulty(current_d);
        let delta_d = -w(6) * (g - 3.0);
        let damped = clamped_d + delta_d * ((10.0 - clamped_d) / 9.0);
        let target_easy = self.initial_difficulty(ReviewRating::Easy);
        let reverted = w(7) * target_easy + (1.0 - w(7)) * damped;
        Self::clamp_difficulty(reverted)
    }

    pub fn next_short_term_stability(&self, current_s: f64, rating: ReviewRating) -> f64 {
        let w = |index| self.fsrs_parameters.weight(index);
        let g = rating.raw_value() as f64;
        let base_s = current_s.max(0.01);
        let next = base_s * (w(17) * (g - 3.0 + w(18))).exp();
        if next.is_finite() {
            next.max(0.01)
        } else {
            base_s
        }
    }

    pub fn next_recall_stability(
        &self,
        difficulty: f64,
        stability: f64,
        retrievability: f64,
        rating: ReviewRating,
    ) -> f64 {
        let w = |index| self.fsrs_parameters.weight(index);
        let base_s = stability.max(0.01);
        let clamped_d = Self::clamp_difficulty(difficulty);
        let clamped_r = retrievability.clamp(0.0, 1.0);
        let hard_penalty = if rating == ReviewRating::Hard {
            w(15)
        } else {
            1.0
        };
        let easy_bonus = if rating == ReviewRating::Easy {
            w(16)
        } else {
            1.0
        };
        let growth = w(8).exp()
            * (11.0 - clamped_d)
            * base_s.powf(-w(9))
            * ((w(10) * (1.0 - clamped_r)).exp() - 1.0)
            * hard_penalty
            * easy_bonus;
        let next = base_s * (1.0 + growth.max(0.0));
        if next.is_finite() {
            next.max(0.01)
        } else {
            base_s
        }
    }

    pub fn next_forget_stability(
        &self,
        difficulty: f64,
        stability: f64,
        retrievability: f64,
    ) -> f64 {
        let w = |index| self.fsrs_parameters.weight(index);
        let base_s = stability.max(0.01);
        let clamped_d = Self::clamp_difficulty(difficulty);
        let clamped_r = retrievability.clamp(0.0, 1.0);
        let raw = w(11)
            * clamped_d.powf(-w(12))
            * ((base_s + 1.0).powf(w(13)) - 1.0)
            * (w(14) * (1.0 - clamped_r)).exp();
        let capped = raw.max(0.01).min(base_s);
        if capped.is_finite() {
            capped
        } else {
            (base_s * 0.25).max(0.01)
        }
    }

    pub fn next_interval_days(&self, stability: f64, card_seed: &str) -> f64 {
        if stability <= 0.0 {
            return 1.0;
        }
        let raw = (stability / Self::FSRS_FACTOR)
            * (self
                .fsrs_parameters
                .desired_retention
                .powf(1.0 / Self::FSRS_DECAY)
                - 1.0);
        let mut days = raw
            .round()
            .clamp(1.0, self.fsrs_parameters.maximum_interval_days);
        if self.fsrs_parameters.enable_fuzz && days >= 4.0 {
            let hash_val = card_seed
                .bytes()
                .fold(5381u64, |acc, b| acc.wrapping_shl(5).wrapping_add(acc).wrapping_add(b as u64));
            let unit = (hash_val % 1000) as f64 / 1000.0;
            let fuzz = 0.95 + 0.10 * unit;
            days = (days * fuzz)
                .round()
                .clamp(1.0, self.fsrs_parameters.maximum_interval_days);
        }
        days
    }

    pub fn schedule(
        &self,
        card: &Flashcard,
        rating: ReviewRating,
        override_algorithm: Option<ReviewAlgorithm>,
        duration_ms: i32,
        now_ms: f64,
    ) -> ReviewSchedulePreview {
        let algorithm = override_algorithm.unwrap_or(self.algorithm);
        let prev_interval = match algorithm {
            ReviewAlgorithm::Fsrs => card.sm2_interval.max(0.0),
            ReviewAlgorithm::Sm2 if card.sm2_interval > 0.0 => card.sm2_interval,
            ReviewAlgorithm::Sm2 => card.scheduled_days.max(0.0),
        };
        let stability_before = if card.stability > 0.0 { card.stability } else { prev_interval };
        let difficulty_before = Self::clamp_difficulty(card.difficulty);
        let elapsed_days = card.last_reviewed_at.map_or(0.0, |last| {
            ((now_ms - last) / 86_400_000.0).max(0.0)
        });
        let r_before = if card.state == FlashcardState::New || stability_before <= 0.0 {
            1.0
        } else {
            let stability = match algorithm {
                ReviewAlgorithm::Fsrs => stability_before,
                ReviewAlgorithm::Sm2 => stability_before.max(0.1),
            };
            self.retrievability(stability, elapsed_days)
        };
        let mut updated = card.clone();
        updated.elapsed_days = elapsed_days;
        updated.reps = card.reps.saturating_add(1);
        updated.last_reviewed_at = Some(now_ms);
        let interval_seconds = match algorithm {
            ReviewAlgorithm::Fsrs => {
                self.schedule_fsrs(&mut updated, rating, stability_before, difficulty_before, r_before)
            }
            ReviewAlgorithm::Sm2 => self.schedule_sm2(&mut updated, rating, prev_interval),
        };
        updated.due_at = now_ms + interval_seconds * 1000.0;

        let review_log = ReviewLog {
            id: Uuid::new_v4().to_string().to_uppercase(),
            card_id: card.id.clone(),
            study_set_id: card.study_set_id.clone(),
            rating,
            algorithm,
            state_before: card.state,
            stability_before,
            stability_after: updated.stability,
            difficulty_before,
            difficulty_after: updated.difficulty,
            scheduled_days: updated.scheduled_days,
            duration_ms: duration_ms.max(100),
            reviewed_at: now_ms,
        };

        let pred_due_days = interval_seconds / 86_400.0;
        let r_at_due = self.retrievability(updated.stability, pred_due_days);

        ReviewSchedulePreview {
            rating,
            algorithm,
            updated_card: updated,
            review_log,
            interval_seconds,
            scheduled_days: pred_due_days,
            formatted_interval: format_interval_chinese(interval_seconds),
            compact_english_interval: format_interval_compact(interval_seconds),
            retrievability_before: r_before,
            predicted_retrievability_at_due: r_at_due,
        }
    }

    pub fn preview_all_ratings(
        &self,
        card: &Flashcard,
        override_algorithm: Option<ReviewAlgorithm>,
        now_ms: f64,
    ) -> Vec<ReviewSchedulePreview> {
        ReviewRating::ALL
            .iter()
            .map(|&rating| self.schedule(card, rating, override_algorithm, 1500, now_ms))
            .collect()
    }

    fn schedule_fsrs(
        &self,
        updated: &mut Flashcard,
        rating: ReviewRating,
        stability_before: f64,
        difficulty_before: f64,
        r_before: f64,
    ) -> f64 {
        let state_before = updated.state;
        let interval_seconds: f64;

        match state_before {
            FlashcardState::New => {
                let s0 = self.initial_stability(rating);
                let d0 = self.initial_difficulty(rating);
                updated.stability = s0;
                updated.difficulty = d0;
                match rating {
                    ReviewRating::Again => {
                        updated.state = FlashcardState::Learning;
                        interval_seconds = 60.0;
                        updated.scheduled_days = interval_seconds / 86_400.0;
                    }
                    ReviewRating::Hard => {
                        updated.state = FlashcardState::Learning;
                        interval_seconds = 5.0 * 60.0;
                        updated.scheduled_days = interval_seconds / 86_400.0;
                    }
                    ReviewRating::Good => {
                        updated.state = FlashcardState::Learning;
                        interval_seconds = 10.0 * 60.0;
                        updated.scheduled_days = interval_seconds / 86_400.0;
                    }
                    ReviewRating::Easy => {
                        let easy_days = self
                            .next_interval_days(s0, &format!("{}-{}", updated.id, updated.reps));
                        updated.state = FlashcardState::Review;
                        updated.scheduled_days = easy_days;
                        interval_seconds = easy_days * 86_400.0;
                    }
                }
            }
            FlashcardState::Learning | FlashcardState::Relearning => {
                let base_s = if stability_before > 0.0 {
                    stability_before
                } else {
                    self.initial_stability(rating)
                };
                let new_d = self.next_difficulty(difficulty_before, rating);
                let new_s = self.next_short_term_stability(base_s, rating);
                updated.difficulty = new_d;
                updated.stability = new_s;
                match rating {
                    ReviewRating::Again | ReviewRating::Hard => {
                        updated.state = state_before;
                        interval_seconds = if rating == ReviewRating::Again { 60.0 } else { 6.0 * 60.0 };
                        updated.scheduled_days = interval_seconds / 86_400.0;
                    }
                    ReviewRating::Good | ReviewRating::Easy => {
                        let good_days = self
                            .next_interval_days(new_s, &format!("{}-{}", updated.id, updated.reps))
                            .max(1.0);
                        let days = if rating == ReviewRating::Easy {
                            (good_days * 1.35).round().max(good_days + 1.0)
                                .min(self.fsrs_parameters.maximum_interval_days)
                        } else {
                            good_days
                        };
                        updated.state = FlashcardState::Review;
                        updated.scheduled_days = days;
                        interval_seconds = days * 86_400.0;
                    }
                }
            }
            FlashcardState::Review => {
                let base_s = stability_before.max(0.1);
                let new_d = self.next_difficulty(difficulty_before, rating);
                updated.difficulty = new_d;
                if rating == ReviewRating::Again {
                    let forget_s = self.next_forget_stability(difficulty_before, base_s, r_before);
                    updated.stability = forget_s;
                    updated.lapses = updated.lapses.saturating_add(1);
                    updated.state = FlashcardState::Relearning;
                    interval_seconds = 10.0 * 60.0;
                    updated.scheduled_days = interval_seconds / 86_400.0;
                } else {
                    let next_stability = |grade| {
                        if updated.elapsed_days < 1.0 {
                            self.next_short_term_stability(base_s, grade)
                        } else {
                            self.next_recall_stability(difficulty_before, base_s, r_before, grade)
                        }
                    };
                    let [hard_s, good_s, easy_s] = [ReviewRating::Hard, ReviewRating::Good, ReviewRating::Easy]
                        .map(next_stability);
                    let hard_days = self
                        .next_interval_days(hard_s, &format!("{}-h-{}", updated.id, updated.reps))
                        .max(1.0);
                    let good_days = self
                        .next_interval_days(good_s, &format!("{}-g-{}", updated.id, updated.reps))
                        .max(hard_days + 1.0)
                        .min(self.fsrs_parameters.maximum_interval_days);
                    let easy_days = self
                        .next_interval_days(easy_s, &format!("{}-e-{}", updated.id, updated.reps))
                        .max(good_days + 1.0)
                        .min(self.fsrs_parameters.maximum_interval_days);

                    let (stability, days) = match rating {
                        ReviewRating::Hard => (hard_s, hard_days),
                        ReviewRating::Good => (good_s, good_days),
                        ReviewRating::Easy => (easy_s, easy_days),
                        ReviewRating::Again => unreachable!("lapses use the forgetting branch"),
                    };
                    updated.state = FlashcardState::Review;
                    updated.stability = stability;
                    updated.scheduled_days = days;
                    interval_seconds = days * 86_400.0;
                }
            }
        }

        updated.sm2_interval = updated.scheduled_days;
        updated.sm2_ease_factor = Self::map_difficulty_to_sm2_ease(updated.difficulty);
        interval_seconds
    }

    fn schedule_sm2(
        &self,
        updated: &mut Flashcard,
        rating: ReviewRating,
        prev_interval: f64,
    ) -> f64 {
        let state_before = updated.state;
        let prev_ef = if updated.sm2_ease_factor > 0.0 {
            updated.sm2_ease_factor.max(self.sm2_parameters.minimum_ease_factor)
        } else {
            self.sm2_parameters.initial_ease_factor
        };
        let q = match rating {
            ReviewRating::Again => 1.0,
            ReviewRating::Hard => 3.0,
            ReviewRating::Good => 4.0,
            ReviewRating::Easy => 5.0,
        };
        let next_ef = (prev_ef + (0.1 - (5.0 - q) * (0.08 + (5.0 - q) * 0.02)))
            .max(self.sm2_parameters.minimum_ease_factor);
        updated.sm2_ease_factor = next_ef;

        let interval_seconds: f64;
        match rating {
            ReviewRating::Again => {
                updated.lapses = updated.lapses.saturating_add(i32::from(state_before == FlashcardState::Review));
                updated.state = if matches!(
                    state_before,
                    FlashcardState::Review | FlashcardState::Relearning
                ) {
                    FlashcardState::Relearning
                } else {
                    FlashcardState::Learning
                };
                interval_seconds = if state_before == FlashcardState::New {
                    60.0
                } else {
                    600.0
                };
                updated.sm2_interval = interval_seconds / 86_400.0;
            }
            ReviewRating::Hard => {
                if matches!(state_before, FlashcardState::New | FlashcardState::Learning)
                    || prev_interval < 1.0
                {
                    updated.state = FlashcardState::Learning;
                    interval_seconds = 6.0 * 60.0;
                    updated.sm2_interval = interval_seconds / 86_400.0;
                } else {
                    let hard_days = (prev_interval * 1.2)
                        .round()
                        .clamp(1.0, self.sm2_parameters.maximum_interval_days);
                    updated.state = FlashcardState::Review;
                    updated.sm2_interval = hard_days;
                    interval_seconds = hard_days * 86_400.0;
                }
            }
            ReviewRating::Good => {
                let good_days = if matches!(
                    state_before,
                    FlashcardState::New | FlashcardState::Learning
                ) || prev_interval < 1.0
                {
                    self.sm2_parameters.graduating_interval_days
                } else if prev_interval < 2.0 {
                    6.0
                } else {
                    (prev_interval * next_ef).round().max(prev_interval + 1.0)
                        .min(self.sm2_parameters.maximum_interval_days)
                };
                updated.state = FlashcardState::Review;
                updated.sm2_interval = good_days;
                interval_seconds = good_days * 86_400.0;
            }
            ReviewRating::Easy => {
                let easy_days = if matches!(
                    state_before,
                    FlashcardState::New | FlashcardState::Learning
                ) || prev_interval < 1.0
                {
                    self.sm2_parameters.easy_interval_days
                } else if prev_interval < 2.0 {
                    8.0
                } else {
                    (prev_interval * next_ef * 1.3)
                        .round()
                        .max(prev_interval + 2.0)
                        .min(self.sm2_parameters.maximum_interval_days)
                };
                updated.state = FlashcardState::Review;
                updated.sm2_interval = easy_days;
                interval_seconds = easy_days * 86_400.0;
            }
        }

        updated.scheduled_days = updated.sm2_interval;
        let effective_days = if updated.scheduled_days > 0.0 { updated.scheduled_days } else { interval_seconds / 86_400.0 * 4.0 };
        updated.stability = effective_days.max(0.2);
        updated.difficulty = Self::map_sm2_ease_to_difficulty(next_ef);
        interval_seconds
    }
}

pub fn now_millis() -> f64 {
    Utc::now().timestamp_millis() as f64
}

pub fn format_interval_chinese(seconds: f64) -> String {
    format_interval(seconds, ["秒", "分钟", "小时", "天", "个月", "年"])
}

pub fn format_interval_compact(seconds: f64) -> String {
    format_interval(seconds, ["s", "m", "h", "d", "mo", "y"])
}

fn format_interval(seconds: f64, units: [&str; 6]) -> String {
    let s = seconds.max(0.0);
    let days = s / 86_400.0;
    let (value, unit) = if s < 60.0 {
        (s, units[0])
    } else if s < 3600.0 {
        (s / 60.0, units[1])
    } else if s < 86_400.0 {
        (s / 3600.0, units[2])
    } else if days < 30.0 {
        (days, units[3])
    } else if days < 365.0 {
        return format!("{:.1}{}", days / 30.0, units[4]);
    } else {
        return format!("{:.1}{}", days / 365.0, units[5]);
    };
    format!("{}{unit}", value.round().max(1.0) as i64)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn fsrs_new_card_previews_match_spec() {
        let scheduler = FSRSv5Scheduler::default();
        let card = Flashcard::new("study-1", "默认卡片组", "FSRS", "Prompt", "Back");
        let now = 1_700_000_000_000.0;
        let previews = scheduler.preview_all_ratings(&card, None, now);
        assert_eq!(previews.len(), 4);
        assert_eq!(previews[0].formatted_interval, "1分钟");
        assert_eq!(previews[1].formatted_interval, "5分钟");
        assert_eq!(previews[2].formatted_interval, "10分钟");
        assert_eq!(previews[3].formatted_interval, "16天");
    }

    #[test]
    fn fsrs_review_monotonic_ordering() {
        let scheduler = FSRSv5Scheduler::default();
        let mut card = Flashcard::new("study-1", "Deck", "T", "P", "B");
        card.state = FlashcardState::Review;
        card.stability = 10.0;
        card.difficulty = 5.0;
        card.last_reviewed_at = Some(1_700_000_000_000.0 - 10.0 * 86_400_000.0);
        let previews = scheduler.preview_all_ratings(&card, None, 1_700_000_000_000.0);
        assert!(previews[1].scheduled_days < previews[2].scheduled_days);
        assert!(previews[2].scheduled_days < previews[3].scheduled_days);
    }

    #[test]
    fn native_secondary_scheduler_state_matches_each_grade() {
        let scheduler = FSRSv5Scheduler::new(ReviewAlgorithm::Sm2, 0.90);
        let card = Flashcard::new("study", "Deck", "Title", "Question", "Answer");
        let now = 1_700_000_000_000.0;
        let expected = [(6.04, 0.2), (3.64, 0.2), (2.8, 1.0), (2.2, 4.0)];
        for (&grade, &(difficulty, stability)) in ReviewRating::ALL.iter().zip(&expected) {
            let preview = scheduler.schedule(&card, grade, None, 1000, now);
            assert!((preview.updated_card.difficulty - difficulty).abs() < 1e-10);
            assert!((preview.updated_card.stability - stability).abs() < 1e-10);
            assert_eq!(preview.updated_card.stability, preview.review_log.stability_after);
        }
        for difficulty in [1.0, 2.8, 5.0, 6.04, 10.0] {
            let ease = FSRSv5Scheduler::map_difficulty_to_sm2_ease(difficulty);
            assert!((FSRSv5Scheduler::map_sm2_ease_to_difficulty(ease) - difficulty).abs() < 1e-10);
        }
        let first = scheduler.schedule(&card, ReviewRating::Good, None, 1000, now).updated_card;
        let easy = scheduler.schedule(&first, ReviewRating::Easy, None, 1000, now + 86_400_000.0);
        assert_eq!(easy.updated_card.sm2_interval, 8.0);
    }

    #[test]
    fn sm2_graduates_and_expands() {
        let scheduler = FSRSv5Scheduler::new(ReviewAlgorithm::Sm2, 0.90);
        let card = Flashcard::new("study-1", "Deck", "T", "P", "B");
        let now = 1_700_000_000_000.0;
        let p1 = scheduler.schedule(&card, ReviewRating::Good, None, 1200, now);
        assert_eq!(p1.updated_card.state, FlashcardState::Review);
        assert_eq!(p1.updated_card.scheduled_days, 1.0);
        let p2 = scheduler.schedule(
            &p1.updated_card,
            ReviewRating::Good,
            None,
            1200,
            now + 86_400_000.0,
        );
        assert_eq!(p2.updated_card.scheduled_days, 6.0);
    }
}
