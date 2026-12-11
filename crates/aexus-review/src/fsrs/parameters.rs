use serde::{Deserialize, Serialize};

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
    pub(super) fn weight(&self, index: usize) -> f64 {
        let supported = if self.weights.len() >= 19 { 19 } else if self.weights.len() >= 17 { 17 } else { 0 };
        if index < supported && self.weights[index].is_finite() {
            self.weights[index]
        } else {
            Self::DEFAULT_WEIGHTS[index]
        }
    }

    pub fn with_retention(desired_retention: f64) -> Self {
        Self {
            weights: Self::DEFAULT_WEIGHTS.to_vec(),
            desired_retention: normalized_retention(desired_retention),
            maximum_interval_days: 36500.0,
            enable_fuzz: false,
        }
    }
}

// Public fields can also arrive via serde without passing through the constructor.
pub(super) fn normalized_retention(value: f64) -> f64 {
    if value.is_finite() {
        value.clamp(0.70, 0.97)
    } else {
        0.90
    }
}

pub(super) fn interval_limit(value: f64) -> f64 {
    if value.is_finite() {
        value.max(1.0)
    } else {
        36500.0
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
