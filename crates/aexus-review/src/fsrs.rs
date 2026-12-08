use chrono::Utc;
use serde::{Deserialize, Serialize};
use uuid::Uuid;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum FlashcardQuestionMode {
    Cloze,
    TitleToContent,
    ExcerptToComment,
    FrontBack,
}

impl Default for FlashcardQuestionMode {
    fn default() -> Self {
        Self::TitleToContent
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ReviewAlgorithm {
    Fsrs,
    Sm2,
}

impl Default for ReviewAlgorithm {
    fn default() -> Self {
        Self::Fsrs
    }
}

impl ReviewAlgorithm {
    pub fn from_str_opt(s: &str) -> Option<Self> {
        match s.trim().to_ascii_lowercase().as_str() {
            "fsrs" | "fsrs5" | "fsrsv5" => Some(Self::Fsrs),
            "sm2" | "sm-2" => Some(Self::Sm2),
            _ => None,
        }
    }

    pub fn as_str(&self) -> &'static str {
        match self {
            Self::Fsrs => "fsrs",
            Self::Sm2 => "sm2",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum ReviewRating {
    Again = 1,
    Hard = 2,
    Good = 3,
    Easy = 4,
}

impl ReviewRating {
    pub const ALL: [ReviewRating; 4] = [
        ReviewRating::Again,
        ReviewRating::Hard,
        ReviewRating::Good,
        ReviewRating::Easy,
    ];

    pub fn from_i32(v: i32) -> Option<Self> {
        match v {
            1 => Some(Self::Again),
            2 => Some(Self::Hard),
            3 => Some(Self::Good),
            4 => Some(Self::Easy),
            _ => None,
        }
    }

    pub fn from_str_opt(s: &str) -> Option<Self> {
        match s.trim().to_ascii_lowercase().as_str() {
            "1" | "again" | "重来" => Some(Self::Again),
            "2" | "hard" | "困难" => Some(Self::Hard),
            "3" | "good" | "良好" => Some(Self::Good),
            "4" | "easy" | "简单" => Some(Self::Easy),
            _ => None,
        }
    }

    pub fn raw_value(self) -> i32 {
        self as i32
    }
}

impl Serialize for ReviewRating {
    fn serialize<S>(&self, serializer: S) -> Result<S::Ok, S::Error>
    where
        S: serde::Serializer,
    {
        serializer.serialize_i32(*self as i32)
    }
}

impl<'de> Deserialize<'de> for ReviewRating {
    fn deserialize<D>(deserializer: D) -> Result<Self, D::Error>
    where
        D: serde::Deserializer<'de>,
    {
        let raw = i32::deserialize(deserializer)?;
        ReviewRating::from_i32(raw)
            .ok_or_else(|| serde::de::Error::custom(format!("invalid rating: {raw}")))
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum FlashcardState {
    New = 0,
    Learning = 1,
    Review = 2,
    Relearning = 3,
}

impl Default for FlashcardState {
    fn default() -> Self {
        Self::New
    }
}

impl FlashcardState {
    pub fn from_i32(v: i32) -> Self {
        match v {
            1 => Self::Learning,
            2 => Self::Review,
            3 => Self::Relearning,
            _ => Self::New,
        }
    }

    pub fn raw_value(self) -> i32 {
        self as i32
    }

    pub fn queue_priority(self) -> u8 {
        match self {
            Self::Relearning => 0,
            Self::Learning => 1,
            Self::Review => 2,
            Self::New => 3,
        }
    }
}

impl Serialize for FlashcardState {
    fn serialize<S>(&self, serializer: S) -> Result<S::Ok, S::Error>
    where
        S: serde::Serializer,
    {
        serializer.serialize_i32(*self as i32)
    }
}

impl<'de> Deserialize<'de> for FlashcardState {
    fn deserialize<D>(deserializer: D) -> Result<Self, D::Error>
    where
        D: serde::Deserializer<'de>,
    {
        let raw = i32::deserialize(deserializer)?;
        Ok(FlashcardState::from_i32(raw))
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CardRect {
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
    #[serde(default)]
    pub is_normalized: bool,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Flashcard {
    pub id: String,
    #[serde(rename = "studySetID")]
    pub study_set_id: String,
    #[serde(default = "default_deck_name")]
    pub deck_name: String,
    #[serde(rename = "sourceNodeID", default)]
    pub source_node_id: Option<String>,
    #[serde(rename = "sourceExcerptID", default)]
    pub source_excerpt_id: Option<String>,
    #[serde(rename = "documentID", default)]
    pub document_id: Option<String>,
    #[serde(default)]
    pub page_index: Option<i32>,
    #[serde(default)]
    pub highlight_rect: Option<CardRect>,
    #[serde(default)]
    pub question_mode: FlashcardQuestionMode,
    #[serde(default)]
    pub front_title: String,
    #[serde(default)]
    pub front_prompt: String,
    #[serde(default)]
    pub back_content: String,
    #[serde(default)]
    pub cloze_markup: String,
    #[serde(default)]
    pub is_question_manually_edited: Option<bool>,
    #[serde(default)]
    pub image_path: Option<String>,
    #[serde(default)]
    pub tags: Vec<String>,
    #[serde(default)]
    pub color_index: i32,
    #[serde(default)]
    pub is_starred: bool,
    #[serde(default)]
    pub stability: f64,
    #[serde(default = "default_difficulty")]
    pub difficulty: f64,
    #[serde(default)]
    pub elapsed_days: f64,
    #[serde(default)]
    pub scheduled_days: f64,
    #[serde(default)]
    pub reps: i32,
    #[serde(default)]
    pub lapses: i32,
    #[serde(default)]
    pub state: FlashcardState,
    #[serde(default = "default_sm2_ease")]
    pub sm2_ease_factor: f64,
    #[serde(default)]
    pub sm2_interval: f64,
    /// Milliseconds since UNIX epoch (100% compatible with v3 Swift JSONEncoder `.millisecondsSince1970`)
    pub due_at: f64,
    #[serde(default)]
    pub last_reviewed_at: Option<f64>,
    pub created_at: f64,
}

fn default_deck_name() -> String {
    "默认卡片组".to_string()
}

fn default_difficulty() -> f64 {
    5.0
}

fn default_sm2_ease() -> f64 {
    2.5
}

impl Flashcard {
    pub fn new(
        study_set_id: impl Into<String>,
        deck_name: impl Into<String>,
        front_title: impl Into<String>,
        front_prompt: impl Into<String>,
        back_content: impl Into<String>,
    ) -> Self {
        let now_ms = now_millis();
        Self {
            id: Uuid::new_v4().to_string().to_uppercase(),
            study_set_id: study_set_id.into(),
            deck_name: deck_name.into(),
            source_node_id: None,
            source_excerpt_id: None,
            document_id: None,
            page_index: None,
            highlight_rect: None,
            question_mode: FlashcardQuestionMode::TitleToContent,
            front_title: front_title.into(),
            front_prompt: front_prompt.into(),
            back_content: back_content.into(),
            cloze_markup: String::new(),
            is_question_manually_edited: None,
            image_path: None,
            tags: Vec::new(),
            color_index: 0,
            is_starred: false,
            stability: 0.0,
            difficulty: 5.0,
            elapsed_days: 0.0,
            scheduled_days: 0.0,
            reps: 0,
            lapses: 0,
            state: FlashcardState::New,
            sm2_ease_factor: 2.5,
            sm2_interval: 0.0,
            due_at: now_ms,
            last_reviewed_at: None,
            created_at: now_ms,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ReviewLog {
    pub id: String,
    #[serde(rename = "cardID")]
    pub card_id: String,
    #[serde(rename = "studySetID")]
    pub study_set_id: String,
    pub rating: ReviewRating,
    #[serde(default)]
    pub algorithm: ReviewAlgorithm,
    #[serde(default)]
    pub state_before: FlashcardState,
    #[serde(default)]
    pub stability_before: f64,
    #[serde(default)]
    pub stability_after: f64,
    #[serde(default)]
    pub difficulty_before: f64,
    #[serde(default)]
    pub difficulty_after: f64,
    #[serde(default)]
    pub scheduled_days: f64,
    #[serde(default = "default_duration_ms")]
    pub duration_ms: i32,
    pub reviewed_at: f64,
}

fn default_duration_ms() -> i32 {
    1500
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FSRSv5Parameters {
    pub weights: Vec<f64>,
    pub desired_retention: f64,
    pub maximum_interval_days: f64,
    pub enable_fuzz: bool,
}

impl FSRSv5Parameters {
    pub const DEFAULT_WEIGHTS: [f64; 19] = [
        0.40255, 1.18385, 3.17300, 15.69105, 7.19490, 0.53450, 1.46040, 0.00460, 1.54575, 0.11920,
        1.01925, 1.93950, 0.11000, 0.29605, 2.26980, 0.23150, 2.98980, 0.51655, 0.66210,
    ];

    /// Older FSRS configurations contain 17 long-term weights. The two
    /// short-term weights were introduced by v5 and inherit native defaults.
    fn weight(&self, index: usize) -> f64 {
        let supported = if self.weights.len() >= 19 { 19 } else if self.weights.len() >= 17 { 17 } else { 0 };
        if index < supported && self.weights[index].is_finite() {
            self.weights[index]
        } else {
            Self::DEFAULT_WEIGHTS[index]
        }
    }

    pub fn with_retention(desired_retention: f64) -> Self {
        let clamped = if desired_retention.is_finite() {
            desired_retention.clamp(0.70, 0.97)
        } else {
            0.90
        };
        Self {
            weights: Self::DEFAULT_WEIGHTS.to_vec(),
            desired_retention: clamped,
            maximum_interval_days: 36500.0,
            enable_fuzz: false,
        }
    }
}

impl Default for FSRSv5Parameters {
    fn default() -> Self {
        Self::with_retention(0.90)
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SM2Parameters {
    pub initial_ease_factor: f64,
    pub minimum_ease_factor: f64,
    pub graduating_interval_days: f64,
    pub easy_interval_days: f64,
    pub maximum_interval_days: f64,
}

impl Default for SM2Parameters {
    fn default() -> Self {
        Self {
            initial_ease_factor: 2.5,
            minimum_ease_factor: 1.3,
            graduating_interval_days: 1.0,
            easy_interval_days: 4.0,
            maximum_interval_days: 36500.0,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ReviewSchedulePreview {
    pub rating: ReviewRating,
    pub algorithm: ReviewAlgorithm,
    pub updated_card: Flashcard,
    pub review_log: ReviewLog,
    pub interval_seconds: f64,
    pub scheduled_days: f64,
    pub formatted_interval: String,
    pub compact_english_interval: String,
    pub retrievability_before: f64,
    pub predicted_retrievability_at_due: f64,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ReviewUndoSnapshot {
    pub id: String,
    pub previous_card: Flashcard,
    pub updated_card: Flashcard,
    pub inserted_log: ReviewLog,
}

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
        match override_algorithm.unwrap_or(self.algorithm) {
            ReviewAlgorithm::Fsrs => self.schedule_fsrs(card, rating, duration_ms, now_ms),
            ReviewAlgorithm::Sm2 => self.schedule_sm2(card, rating, duration_ms, now_ms),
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
        card: &Flashcard,
        rating: ReviewRating,
        duration_ms: i32,
        now_ms: f64,
    ) -> ReviewSchedulePreview {
        let state_before = card.state;
        let stability_before = if card.stability > 0.0 {
            card.stability
        } else {
            card.sm2_interval.max(0.0)
        };
        let difficulty_before = Self::clamp_difficulty(card.difficulty);
        let elapsed_days = match card.last_reviewed_at {
            Some(last) => ((now_ms - last) / 86_400_000.0).max(0.0),
            None => 0.0,
        };
        let r_before = if state_before == FlashcardState::New || stability_before <= 0.0 {
            1.0
        } else {
            self.retrievability(stability_before, elapsed_days)
        };

        let mut updated = card.clone();
        updated.elapsed_days = elapsed_days;
        updated.reps = card.reps.saturating_add(1);
        updated.last_reviewed_at = Some(now_ms);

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
                            .next_interval_days(s0, &format!("{}-{}", card.id, updated.reps));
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
                    ReviewRating::Again => {
                        updated.state = if state_before == FlashcardState::Relearning {
                            FlashcardState::Relearning
                        } else {
                            FlashcardState::Learning
                        };
                        interval_seconds = 60.0;
                        updated.scheduled_days = interval_seconds / 86_400.0;
                    }
                    ReviewRating::Hard => {
                        updated.state = state_before;
                        interval_seconds = 6.0 * 60.0;
                        updated.scheduled_days = interval_seconds / 86_400.0;
                    }
                    ReviewRating::Good => {
                        let good_days = self
                            .next_interval_days(new_s, &format!("{}-{}", card.id, updated.reps))
                            .max(1.0);
                        updated.state = FlashcardState::Review;
                        updated.scheduled_days = good_days;
                        interval_seconds = good_days * 86_400.0;
                    }
                    ReviewRating::Easy => {
                        let good_days = self
                            .next_interval_days(new_s, &format!("{}-{}", card.id, updated.reps))
                            .max(1.0);
                        let easy_days = (good_days * 1.35)
                            .round()
                            .max(good_days + 1.0)
                            .min(self.fsrs_parameters.maximum_interval_days);
                        updated.state = FlashcardState::Review;
                        updated.scheduled_days = easy_days;
                        interval_seconds = easy_days * 86_400.0;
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
                    updated.lapses = card.lapses.saturating_add(1);
                    updated.state = FlashcardState::Relearning;
                    interval_seconds = 10.0 * 60.0;
                    updated.scheduled_days = interval_seconds / 86_400.0;
                } else {
                    let (hard_s, good_s, easy_s) = if elapsed_days < 1.0 {
                        (
                            self.next_short_term_stability(base_s, ReviewRating::Hard),
                            self.next_short_term_stability(base_s, ReviewRating::Good),
                            self.next_short_term_stability(base_s, ReviewRating::Easy),
                        )
                    } else {
                        (
                            self.next_recall_stability(
                                difficulty_before,
                                base_s,
                                r_before,
                                ReviewRating::Hard,
                            ),
                            self.next_recall_stability(
                                difficulty_before,
                                base_s,
                                r_before,
                                ReviewRating::Good,
                            ),
                            self.next_recall_stability(
                                difficulty_before,
                                base_s,
                                r_before,
                                ReviewRating::Easy,
                            ),
                        )
                    };
                    let hard_days = self
                        .next_interval_days(hard_s, &format!("{}-h-{}", card.id, updated.reps))
                        .max(1.0);
                    let good_days = self
                        .next_interval_days(good_s, &format!("{}-g-{}", card.id, updated.reps))
                        .max(hard_days + 1.0)
                        .min(self.fsrs_parameters.maximum_interval_days);
                    let easy_days = self
                        .next_interval_days(easy_s, &format!("{}-e-{}", card.id, updated.reps))
                        .max(good_days + 1.0)
                        .min(self.fsrs_parameters.maximum_interval_days);

                    updated.state = FlashcardState::Review;
                    match rating {
                        ReviewRating::Hard => {
                            updated.stability = hard_s;
                            updated.scheduled_days = hard_days;
                            interval_seconds = hard_days * 86_400.0;
                        }
                        ReviewRating::Good => {
                            updated.stability = good_s;
                            updated.scheduled_days = good_days;
                            interval_seconds = good_days * 86_400.0;
                        }
                        ReviewRating::Easy => {
                            updated.stability = easy_s;
                            updated.scheduled_days = easy_days;
                            interval_seconds = easy_days * 86_400.0;
                        }
                        ReviewRating::Again => {
                            interval_seconds = 600.0;
                        }
                    }
                }
            }
        }

        updated.sm2_interval = updated.scheduled_days;
        updated.sm2_ease_factor = Self::map_difficulty_to_sm2_ease(updated.difficulty);
        updated.due_at = now_ms + interval_seconds * 1000.0;

        let review_log = ReviewLog {
            id: Uuid::new_v4().to_string().to_uppercase(),
            card_id: card.id.clone(),
            study_set_id: card.study_set_id.clone(),
            rating,
            algorithm: ReviewAlgorithm::Fsrs,
            state_before,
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
            algorithm: ReviewAlgorithm::Fsrs,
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

    fn schedule_sm2(
        &self,
        card: &Flashcard,
        rating: ReviewRating,
        duration_ms: i32,
        now_ms: f64,
    ) -> ReviewSchedulePreview {
        let state_before = card.state;
        let prev_ef = if card.sm2_ease_factor > 0.0 {
            card.sm2_ease_factor.max(self.sm2_parameters.minimum_ease_factor)
        } else {
            self.sm2_parameters.initial_ease_factor
        };
        let prev_interval = if card.sm2_interval > 0.0 {
            card.sm2_interval
        } else {
            card.scheduled_days.max(0.0)
        };
        let stability_before = if card.stability > 0.0 {
            card.stability
        } else {
            prev_interval
        };
        let difficulty_before = Self::clamp_difficulty(card.difficulty);
        let elapsed_days = match card.last_reviewed_at {
            Some(last) => ((now_ms - last) / 86_400_000.0).max(0.0),
            None => 0.0,
        };
        let r_before = if state_before == FlashcardState::New || stability_before <= 0.0 {
            1.0
        } else {
            self.retrievability(stability_before.max(0.1), elapsed_days)
        };

        let q = match rating {
            ReviewRating::Again => 1.0,
            ReviewRating::Hard => 3.0,
            ReviewRating::Good => 4.0,
            ReviewRating::Easy => 5.0,
        };
        let next_ef = (prev_ef + (0.1 - (5.0 - q) * (0.08 + (5.0 - q) * 0.02)))
            .max(self.sm2_parameters.minimum_ease_factor);

        let mut updated = card.clone();
        updated.elapsed_days = elapsed_days;
        updated.reps = card.reps.saturating_add(1);
        updated.last_reviewed_at = Some(now_ms);
        updated.sm2_ease_factor = next_ef;

        let interval_seconds: f64;
        match rating {
            ReviewRating::Again => {
                updated.lapses = card.lapses.saturating_add(i32::from(state_before == FlashcardState::Review));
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
                updated.scheduled_days = updated.sm2_interval;
            }
            ReviewRating::Hard => {
                if matches!(state_before, FlashcardState::New | FlashcardState::Learning)
                    || prev_interval < 1.0
                {
                    updated.state = FlashcardState::Learning;
                    interval_seconds = 6.0 * 60.0;
                    updated.sm2_interval = interval_seconds / 86_400.0;
                    updated.scheduled_days = updated.sm2_interval;
                } else {
                    let hard_days = (prev_interval * 1.2)
                        .round()
                        .clamp(1.0, self.sm2_parameters.maximum_interval_days);
                    updated.state = FlashcardState::Review;
                    updated.sm2_interval = hard_days;
                    updated.scheduled_days = hard_days;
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
                updated.scheduled_days = good_days;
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
                updated.scheduled_days = easy_days;
                interval_seconds = easy_days * 86_400.0;
            }
        }

        let effective_days = if updated.scheduled_days > 0.0 { updated.scheduled_days } else { interval_seconds / 86_400.0 * 4.0 };
        updated.stability = effective_days.max(0.2);
        updated.difficulty = Self::map_sm2_ease_to_difficulty(next_ef);
        updated.due_at = now_ms + interval_seconds * 1000.0;

        let review_log = ReviewLog {
            id: Uuid::new_v4().to_string().to_uppercase(),
            card_id: card.id.clone(),
            study_set_id: card.study_set_id.clone(),
            rating,
            algorithm: ReviewAlgorithm::Sm2,
            state_before,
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
            algorithm: ReviewAlgorithm::Sm2,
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
}

pub fn now_millis() -> f64 {
    Utc::now().timestamp_millis() as f64
}

pub fn format_interval_chinese(seconds: f64) -> String {
    let s = seconds.max(0.0);
    if s < 60.0 {
        format!("{}秒", s.round().max(1.0) as i64)
    } else if s < 3600.0 {
        format!("{}分钟", (s / 60.0).round().max(1.0) as i64)
    } else if s < 86_400.0 {
        format!("{}小时", (s / 3600.0).round().max(1.0) as i64)
    } else {
        let days = s / 86_400.0;
        if days < 30.0 {
            format!("{}天", days.round().max(1.0) as i64)
        } else if days < 365.0 {
            format!("{:.1}个月", days / 30.0)
        } else {
            format!("{:.1}年", days / 365.0)
        }
    }
}

pub fn format_interval_compact(seconds: f64) -> String {
    let s = seconds.max(0.0);
    if s < 60.0 {
        format!("{}s", s.round().max(1.0) as i64)
    } else if s < 3600.0 {
        format!("{}m", (s / 60.0).round().max(1.0) as i64)
    } else if s < 86_400.0 {
        format!("{}h", (s / 3600.0).round().max(1.0) as i64)
    } else {
        let days = s / 86_400.0;
        if days < 30.0 {
            format!("{}d", days.round().max(1.0) as i64)
        } else if days < 365.0 {
            format!("{:.1}mo", days / 30.0)
        } else {
            format!("{:.1}y", days / 365.0)
        }
    }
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
