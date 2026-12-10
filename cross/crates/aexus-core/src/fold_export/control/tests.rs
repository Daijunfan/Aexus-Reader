use super::*;
use anyhow::Result;
use std::sync::Barrier;

#[test]
fn queued_cancel_and_reuse_cannot_take_another_runs_state() -> Result<()> {
    let queued = FoldExportControl::new();
    assert_eq!(queued.request_cancel(), FoldExportCancelResult::CancelRequested);
    assert_eq!(queued.begin().err().expect("cancel before start").kind, FoldExportErrorKind::Cancelled);
    assert_eq!(queued.state(), FoldExportState::Cancelled);
    assert_eq!(queued.begin().err().expect("one use").kind, FoldExportErrorKind::AlreadyStarted);

    let running = FoldExportControl::new();
    let guard = running.begin()?;
    assert_eq!(running.request_cancel(), FoldExportCancelResult::CancelRequested);
    assert_eq!(running.begin().err().expect("another call").kind, FoldExportErrorKind::AlreadyStarted);
    assert_eq!(running.state(), FoldExportState::CancelRequested);
    let failed = guard.finish::<()>(Err(FoldExportError::new(FoldExportErrorKind::Pdf, "native failure")));
    assert_eq!(failed.expect_err("accepted cancellation").kind, FoldExportErrorKind::Cancelled);
    assert_eq!(running.state(), FoldExportState::Cancelled);
    Ok(())
}

#[test]
fn publishing_reports_too_late_and_preserves_real_failure() -> Result<()> {
    let control = FoldExportControl::new();
    let guard = control.begin()?;
    control.try_begin_publish()?;
    assert_eq!(control.request_cancel(), FoldExportCancelResult::TooLate);
    let failed = guard.finish::<()>(Err(FoldExportError::new(FoldExportErrorKind::Io, "rename failed")));
    assert_eq!(failed.expect_err("real failure").kind, FoldExportErrorKind::Io);
    assert_eq!(control.request_cancel(), FoldExportCancelResult::Finished { state: FoldExportState::Failed });
    assert_eq!(control.publication(), FoldExportPublication::NotPublished);
    let unknown = FoldExportControl::new();
    let abandoned = unknown.begin()?;
    unknown.try_begin_publish()?;
    drop(abandoned);
    assert_eq!(unknown.state(), FoldExportState::Failed);
    assert_eq!(unknown.publication(), FoldExportPublication::Unknown);
    assert_eq!(unknown.begin().err().expect("cannot retry unknown publication").kind, FoldExportErrorKind::AlreadyStarted);
    let dropped = FoldExportControl::new();
    drop(dropped.begin()?);
    assert_eq!(dropped.state(), FoldExportState::Failed);
    Ok(())
}

#[test]
fn cancel_and_publication_have_exactly_one_winner() -> Result<()> {
    let control = FoldExportControl::new();
    let guard = control.begin()?;
    let barrier = Arc::new(Barrier::new(3));
    let cancel = control.clone();
    let cancel_barrier = barrier.clone();
    let cancel = std::thread::spawn(move || {
        cancel_barrier.wait();
        cancel.request_cancel()
    });
    let publish = control.clone();
    let publish_barrier = barrier.clone();
    let publish = std::thread::spawn(move || {
        publish_barrier.wait();
        publish.try_begin_publish()
    });
    barrier.wait();
    let cancel = cancel.join().expect("cancel thread");
    match publish.join().expect("publish thread") {
        Ok(()) => {
            assert_eq!(cancel, FoldExportCancelResult::TooLate);
            control.committed();
            guard.finish(Ok(()))?;
            assert_eq!(control.state(), FoldExportState::Committed);
            assert_eq!(control.publication(), FoldExportPublication::Committed);
        }
        Err(error) => {
            assert_eq!(error.kind, FoldExportErrorKind::Cancelled);
            assert_eq!(cancel, FoldExportCancelResult::CancelRequested);
            assert_eq!(guard.finish::<()>(Err(error)).expect_err("cancelled").kind, FoldExportErrorKind::Cancelled);
            assert_eq!(control.state(), FoldExportState::Cancelled);
        }
    }
    Ok(())
}
