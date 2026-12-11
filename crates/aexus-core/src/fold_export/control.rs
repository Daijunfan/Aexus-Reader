use super::types::{FoldExportError, FoldExportErrorKind};
use serde::{Deserialize, Serialize};
use std::sync::atomic::{AtomicU8, Ordering};
use std::sync::Arc;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
#[repr(u8)]
pub enum FoldExportState {
    Ready,
    Running,
    CancelRequested,
    Publishing,
    Committed,
    Cancelled,
    Failed,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "status", rename_all = "camelCase")]
pub enum FoldExportCancelResult {
    CancelRequested,
    TooLate,
    Finished { state: FoldExportState },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum FoldExportPublication {
    NotPublished,
    Unknown,
    Committed,
}

/// One export owns this state. Queue cancellation and publication contend on the
/// same atomic; a running synchronous native call remains cooperative.
#[derive(Debug, Clone)]
pub struct FoldExportControl(Arc<AtomicU8>);

// Distinguish a queued cancellation from a running cancellation in the same
// atomic so a second export cannot consume or finish the first export's state.
const CANCELLED_BEFORE_START: u8 = 7;
const FAILED_DURING_PUBLISH: u8 = 8;

impl Default for FoldExportControl {
    fn default() -> Self { Self::new() }
}

impl FoldExportControl {
    pub fn new() -> Self { Self(Arc::new(AtomicU8::new(FoldExportState::Ready as u8))) }

    pub fn state(&self) -> FoldExportState {
        match self.0.load(Ordering::Acquire) {
            0 => FoldExportState::Ready,
            1 => FoldExportState::Running,
            2 | CANCELLED_BEFORE_START => FoldExportState::CancelRequested,
            3 => FoldExportState::Publishing,
            4 => FoldExportState::Committed,
            5 => FoldExportState::Cancelled,
            _ => FoldExportState::Failed,
        }
    }

    /// A panic during rename cannot prove whether the destination was replaced.
    /// Ordinary returned IO errors retain the known NotPublished outcome.
    pub fn publication(&self) -> FoldExportPublication {
        match self.0.load(Ordering::Acquire) {
            3 | FAILED_DURING_PUBLISH => FoldExportPublication::Unknown,
            4 => FoldExportPublication::Committed,
            _ => FoldExportPublication::NotPublished,
        }
    }

    fn transition(&self, before: FoldExportState, after: FoldExportState) -> bool {
        self.0.compare_exchange(before as u8, after as u8, Ordering::AcqRel, Ordering::Acquire).is_ok()
    }

    pub fn request_cancel(&self) -> FoldExportCancelResult {
        loop {
            let state = self.state();
            match state {
                FoldExportState::Ready => {
                    if self.0.compare_exchange(
                        state as u8, CANCELLED_BEFORE_START, Ordering::AcqRel, Ordering::Acquire,
                    ).is_ok() { return FoldExportCancelResult::CancelRequested; }
                }
                FoldExportState::Running => {
                    if self.transition(state, FoldExportState::CancelRequested) {
                        return FoldExportCancelResult::CancelRequested;
                    }
                }
                FoldExportState::CancelRequested => return FoldExportCancelResult::CancelRequested,
                FoldExportState::Publishing => return FoldExportCancelResult::TooLate,
                state => return FoldExportCancelResult::Finished { state },
            }
        }
    }

    pub(super) fn begin(&self) -> Result<RunGuard, FoldExportError> {
        loop {
            match self.0.load(Ordering::Acquire) {
                0 => {
                    if self.transition(FoldExportState::Ready, FoldExportState::Running) {
                        return Ok(RunGuard { control: self.clone(), armed: true });
                    }
                }
                CANCELLED_BEFORE_START => {
                    if self.0.compare_exchange(
                        CANCELLED_BEFORE_START, FoldExportState::Cancelled as u8,
                        Ordering::AcqRel, Ordering::Acquire,
                    ).is_ok() { return Err(FoldExportError::cancelled()); }
                }
                _ => return Err(FoldExportError::new(
                    FoldExportErrorKind::AlreadyStarted, "This export control has already been used",
                )),
            }
        }
    }

    pub(super) fn check(&self) -> Result<(), FoldExportError> {
        match self.state() {
            FoldExportState::CancelRequested | FoldExportState::Cancelled => Err(FoldExportError::cancelled()),
            FoldExportState::Committed | FoldExportState::Failed => Err(FoldExportError::new(
                FoldExportErrorKind::AlreadyStarted, "Export has already finished",
            )),
            _ => Ok(()),
        }
    }

    pub(super) fn try_begin_publish(&self) -> Result<(), FoldExportError> {
        if self.transition(FoldExportState::Running, FoldExportState::Publishing) { return Ok(()); }
        self.check()?;
        Err(FoldExportError::new(FoldExportErrorKind::AlreadyStarted, "Export is not ready to publish"))
    }

    pub(super) fn committed(&self) {
        self.0.store(FoldExportState::Committed as u8, Ordering::Release);
    }

    fn abandoned(&self) {
        loop {
            let previous = self.0.load(Ordering::Acquire);
            let next = match previous {
                1 => FoldExportState::Failed as u8,
                2 => FoldExportState::Cancelled as u8,
                3 => FAILED_DURING_PUBLISH,
                _ => return,
            };
            if self.0.compare_exchange(previous, next, Ordering::AcqRel, Ordering::Acquire).is_ok() { return; }
        }
    }

    fn finish_failure(&self) -> bool {
        loop {
            let state = self.state();
            let next = match state {
                FoldExportState::CancelRequested => FoldExportState::Cancelled,
                FoldExportState::Running | FoldExportState::Publishing => FoldExportState::Failed,
                _ => return state == FoldExportState::Cancelled,
            };
            if self.transition(state, next) { return next == FoldExportState::Cancelled; }
        }
    }
}

pub(super) struct RunGuard {
    control: FoldExportControl,
    armed: bool,
}

impl RunGuard {
    pub(super) fn finish<T>(mut self, result: Result<T, FoldExportError>) -> Result<T, FoldExportError> {
        let result = match result {
            Err(error) => {
                if self.control.finish_failure() { Err(FoldExportError::cancelled()) }
                else { Err(error) }
            }
            result => result,
        };
        self.armed = false;
        result
    }
}

impl Drop for RunGuard {
    fn drop(&mut self) {
        if self.armed { self.control.abandoned(); }
    }
}

#[cfg(test)]
mod tests;
