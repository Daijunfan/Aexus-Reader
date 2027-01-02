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
        if !stability.is_finite() || stability <= 0.0 {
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

    fn finite_positive(v: f64) -> f64 {
        if v.is_finite() && v > 0.0 {
            v
        } else {
            0.0
        }
    }

    pub fn retrievability_of(&self, card: &Flashcard, now_ms: f64) -> f64 {
        let stability = Self::finite_positive(card.stability);
        let sm2_interval = Self::finite_positive(card.sm2_interval);
        let effective_stability = if stability > 0.0 {
            stability
        } else if sm2_interval > 0.0 {
            sm2_interval
        } else {
            Self::finite_positive(card.scheduled_days)
        };
        if card.state == FlashcardState::New || effective_stability <= 0.0 {
            return 0.0;
        }
        let ref_ms = card.last_reviewed_at.unwrap_or(card.created_at);
        let elapsed_days = if now_ms.is_finite() && ref_ms.is_finite() {
            ((now_ms - ref_ms) / 86_400_000.0).max(0.0)
        } else {
            0.0
        };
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
        let base_s = Self::finite_positive(current_s).max(0.01);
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
        let base_s = Self::finite_positive(stability).max(0.01);
        let clamped_d = Self::clamp_difficulty(difficulty);
        let clamped_r = if retrievability.is_finite() {
            retrievability.clamp(0.0, 1.0)
        } else {
            0.0
        };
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
        let base_s = Self::finite_positive(stability).max(0.01);
        let clamped_d = Self::clamp_difficulty(difficulty);
        let clamped_r = if retrievability.is_finite() {
            retrievability.clamp(0.0, 1.0)
        } else {
            0.0
        };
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
        if !stability.is_finite() || stability <= 0.0 {
            return 1.0;
        }
        let retention = parameters::normalized_retention(self.fsrs_parameters.desired_retention);
        let maximum = parameters::interval_limit(self.fsrs_parameters.maximum_interval_days);
        let raw = (stability / Self::FSRS_FACTOR) * (retention.powf(1.0 / Self::FSRS_DECAY) - 1.0);
        let mut days = raw.round().clamp(1.0, maximum);
        if self.fsrs_parameters.enable_fuzz && days >= 4.0 {
            let hash_val = card_seed
                .bytes()
                .fold(5381u64, |acc, b| acc.wrapping_shl(5).wrapping_add(acc).wrapping_add(b as u64));
            let unit = (hash_val % 1000) as f64 / 1000.0;
            let fuzz = 0.95 + 0.10 * unit;
            days = (days * fuzz).round().clamp(1.0, maximum);
        }
        days
    }

    fn card_interval(&self, stability: f64, card: &Flashcard, grade: &str) -> f64 {
        // The default preview path never hashes a seed. Keep native seed spelling for fuzz.
        if self.fsrs_parameters.enable_fuzz {
            self.next_interval_days(stability, &format!("{}{grade}-{}", card.id, card.reps))
        } else {
            self.next_interval_days(stability, "")
        }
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
        let sm2_ivl = Self::finite_positive(card.sm2_interval);
        let sched_days = Self::finite_positive(card.scheduled_days);
        let prev_interval = if sm2_ivl > 0.0 { sm2_ivl } else { sched_days };
        let card_stability = Self::finite_positive(card.stability);
        let stability_before = if card_stability > 0.0 { card_stability } else { prev_interval };
        let difficulty_before = Self::clamp_difficulty(card.difficulty);
        let elapsed_days = card.last_reviewed_at.map_or(0.0, |last| {
            if now_ms.is_finite() && last.is_finite() {
                ((now_ms - last) / 86_400_000.0).max(0.0)
            } else {
                0.0
            }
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
            scheduled_days: updated.scheduled_days,
            updated_card: updated,
            review_log,
            interval_seconds,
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
        let maximum = parameters::interval_limit(self.fsrs_parameters.maximum_interval_days);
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
                        let easy_days = self.card_interval(s0, updated, "");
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
                        let good_days = self.card_interval(new_s, updated, "");
                        let days = if rating == ReviewRating::Easy {
                            (good_days * 1.35).round().max(good_days + 1.0).min(maximum)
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
                    let hard_days = self.card_interval(hard_s, updated, "-h");
                    let good_days = self
                        .card_interval(good_s, updated, "-g")
                        .max(hard_days + 1.0)
                        .min(maximum);
                    let easy_days = self
                        .card_interval(easy_s, updated, "-e")
                        .max(good_days + 1.0)
                        .min(maximum);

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
        let maximum = parameters::interval_limit(self.sm2_parameters.maximum_interval_days);
        let minimum_ease = self.sm2_parameters.minimum_ease_factor.max(1.3);
        let prev_ef = if updated.sm2_ease_factor.is_finite() && updated.sm2_ease_factor > 0.0 {
            updated.sm2_ease_factor
        } else {
            self.sm2_parameters.initial_ease_factor
        }
        .max(minimum_ease);
        let q = match rating {
            ReviewRating::Again => 1.0,
            ReviewRating::Hard => 3.0,
            ReviewRating::Good => 4.0,
            ReviewRating::Easy => 5.0,
        };
        let next_ef = if matches!(state_before, FlashcardState::New | FlashcardState::Learning) {
            prev_ef
        } else {
            (prev_ef + (0.1 - (5.0 - q) * (0.08 + (5.0 - q) * 0.02))).max(minimum_ease)
        };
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
                if matches!(
                    state_before,
                    FlashcardState::New | FlashcardState::Learning | FlashcardState::Relearning
                ) || prev_interval < 1.0
                {
                    updated.state = if state_before == FlashcardState::Relearning {
                        FlashcardState::Relearning
                    } else {
                        FlashcardState::Learning
                    };
                    interval_seconds = 6.0 * 60.0;
                    updated.sm2_interval = interval_seconds / 86_400.0;
                } else {
                    let hard_days = (prev_interval * 1.2)
                        .round()
                        .clamp(1.0, maximum);
                    updated.state = FlashcardState::Review;
                    updated.sm2_interval = hard_days;
                    interval_seconds = hard_days * 86_400.0;
                }
            }
            ReviewRating::Good => {
                let good_days = if matches!(
                    state_before,
                    FlashcardState::New | FlashcardState::Learning | FlashcardState::Relearning
                ) || prev_interval < 1.0
                {
                    self.sm2_parameters.graduating_interval_days.max(1.0).min(maximum)
                } else if prev_interval < 2.0 {
                    6.0_f64.min(maximum)
                } else {
                    (prev_interval * next_ef).round().max(prev_interval + 1.0)
                        .min(maximum)
                };
                updated.state = FlashcardState::Review;
                updated.sm2_interval = good_days;
                interval_seconds = good_days * 86_400.0;
            }
            ReviewRating::Easy => {
                let easy_days = if matches!(
                    state_before,
                    FlashcardState::New | FlashcardState::Learning | FlashcardState::Relearning
                ) || prev_interval < 1.0
                {
                    self.sm2_parameters.easy_interval_days.max(1.0).min(maximum)
                } else if prev_interval < 2.0 {
                    8.0_f64.min(maximum)
                } else {
                    (prev_interval * next_ef * 1.3)
                        .round()
                        .max(prev_interval + 2.0)
                        .min(maximum)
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
    format_interval(seconds, ["分钟", "小时", "天", "个月", "年"], false)
}

pub fn format_interval_compact(seconds: f64) -> String {
    format_interval(seconds, ["m", "h", "d", "mo", "y"], true)
}

fn format_interval(seconds: f64, units: [&str; 5], compact: bool) -> String {
    // Native labels have a one-minute floor. Only Chinese drops tenths at 10 months/years.
    let s = seconds.max(60.0);
    let days = s / 86_400.0;
    let (value, unit) = if s < 3600.0 {
        (s / 60.0, units[0])
    } else if s < 86_400.0 {
        (s / 3600.0, units[1])
    } else if days < 30.0 {
        (days, units[2])
    } else {
        let (value, unit) = if days < 365.0 {
            (days / 30.0, units[3])
        } else {
            (days / 365.0, units[4])
        };
        if compact || value < 10.0 {
            return format!("{value:.1}{unit}");
        }
        (value, unit)
    };
    format!("{}{unit}", value.round() as i64)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn interval_labels_match_native_boundaries() {
        let day = 86_400.0;
        for (seconds, chinese, compact) in [
            (0.0, "1分钟", "1m"),
            (89.9, "1分钟", "1m"),
            (90.0, "2分钟", "2m"),
            (30.0 * day, "1.0个月", "1.0mo"),
            (300.0 * day, "10个月", "10.0mo"),
            (315.0 * day, "11个月", "10.5mo"),
            (365.0 * day, "1.0年", "1.0y"),
            (3650.0 * day, "10年", "10.0y"),
        ] {
            assert_eq!(format_interval_chinese(seconds), chinese);
            assert_eq!(format_interval_compact(seconds), compact);
        }
    }

    #[test]
    fn invalid_limits_and_legacy_weights_follow_native_defaults() {
        let mut scheduler = FSRSv5Scheduler::default();
        scheduler.fsrs_parameters.desired_retention = f64::NAN;
        scheduler.fsrs_parameters.maximum_interval_days = f64::NAN;
        assert_eq!(scheduler.next_interval_days(10.0, ""), 10.0);
        scheduler.fsrs_parameters.weights.truncate(17);
        assert_eq!(
            scheduler.next_short_term_stability(3.0, ReviewRating::Good),
            FSRSv5Scheduler::default().next_short_term_stability(3.0, ReviewRating::Good)
        );

        scheduler.fsrs_parameters.maximum_interval_days = 0.0;
        scheduler.sm2_parameters.maximum_interval_days = -1.0;
        let mut card = Flashcard::new("study", "deck", "", "", "");
        card.state = FlashcardState::Review;
        card.sm2_interval = 12.0;
        for algorithm in [ReviewAlgorithm::Fsrs, ReviewAlgorithm::Sm2] {
            let previews = scheduler.preview_all_ratings(&card, Some(algorithm), card.created_at);
            for preview in &previews[1..] {
                assert_eq!(preview.scheduled_days, 1.0);
            }
        }
    }

    #[test]
    fn previews_keep_card_and_review_log_in_sync_across_transitions() {
        let mut scheduler = FSRSv5Scheduler::default();
        scheduler.fsrs_parameters.enable_fuzz = true;
        let mut card = Flashcard::new("study", "deck", "", "", "");
        card.id = "AEXUS".into();
        card.reps = 7;
        assert_eq!(
            scheduler.card_interval(200.0, &card, "-g"),
            scheduler.next_interval_days(200.0, "AEXUS-g-7")
        );
        for state in [
            FlashcardState::New,
            FlashcardState::Learning,
            FlashcardState::Review,
            FlashcardState::Relearning,
        ] {
            card.state = state;
            card.stability = if state == FlashcardState::New { 0.0 } else { 20.0 };
            card.last_reviewed_at = (state != FlashcardState::New).then_some(card.created_at);
            for algorithm in [ReviewAlgorithm::Fsrs, ReviewAlgorithm::Sm2] {
                for elapsed in [60_000.0, 86_400_000.0] {
                    let now = card.created_at + elapsed;
                    for rating in ReviewRating::ALL {
                        let preview = scheduler.schedule(&card, rating, Some(algorithm), 0, now);
                        let updated = &preview.updated_card;
                        let log = &preview.review_log;
                        assert_eq!(log.card_id, card.id);
                        assert_eq!(log.study_set_id, card.study_set_id);
                        assert_eq!(log.algorithm, algorithm);
                        assert_eq!(log.rating, rating);
                        assert_eq!(log.state_before, state);
                        assert_eq!(log.duration_ms, 100);
                        assert_eq!(log.reviewed_at, now);
                        assert_eq!(Some(log.reviewed_at), updated.last_reviewed_at);
                        assert_eq!(log.stability_after, updated.stability);
                        assert_eq!(log.difficulty_after, updated.difficulty);
                        assert_eq!(log.scheduled_days, updated.scheduled_days);
                        assert_eq!(log.scheduled_days, preview.scheduled_days);
                        assert_eq!(updated.due_at, now + preview.interval_seconds * 1000.0);
                    }
                }
            }
        }
    }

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
        // New/Learning cards freeze EF to prevent pre-graduation ease hell.
        let expected = [(2.8, 0.2), (2.8, 0.2), (2.8, 1.0), (2.8, 4.0)];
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
        assert!((easy.updated_card.difficulty - 2.2).abs() < 1e-10);
    }

    #[test]
    fn fsrs_and_sm2_sanitize_non_finite_and_preserve_relearning_and_max_clamp() {
        let mut scheduler = FSRSv5Scheduler::default();
        scheduler.sm2_parameters.maximum_interval_days = 3.0;
        let mut card = Flashcard::new("study", "Deck", "T", "P", "B");
        card.state = FlashcardState::Review;
        card.stability = f64::INFINITY;
        card.sm2_ease_factor = f64::NAN;
        card.sm2_interval = f64::NAN;
        card.scheduled_days = 10.0;
        card.last_reviewed_at = Some(1_700_000_000_000.0 - 5.0 * 86_400_000.0);
        let now = 1_700_000_000_000.0;

        let fsrs_p = scheduler.schedule(&card, ReviewRating::Good, Some(ReviewAlgorithm::Fsrs), 1000, now);
        assert!(fsrs_p.updated_card.stability.is_finite() && fsrs_p.updated_card.stability > 5.0);
        assert!(fsrs_p.updated_card.due_at.is_finite());

        let mut relearn = Flashcard::new("study", "Deck", "T", "P", "B");
        relearn.state = FlashcardState::Relearning;
        relearn.sm2_interval = 0.01;
        let hard = scheduler.schedule(&relearn, ReviewRating::Hard, Some(ReviewAlgorithm::Sm2), 1000, now);
        assert_eq!(hard.updated_card.state, FlashcardState::Relearning);

        let new_card = Flashcard::new("study", "Deck", "T", "P", "B");
        let easy_clamped = scheduler.schedule(&new_card, ReviewRating::Easy, Some(ReviewAlgorithm::Sm2), 1000, now);
        assert_eq!(easy_clamped.updated_card.scheduled_days, 3.0);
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
