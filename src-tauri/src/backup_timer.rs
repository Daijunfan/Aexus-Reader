use crate::AppState;
use std::sync::mpsc::{channel, RecvTimeoutError, Sender};
use std::thread::JoinHandle;
use std::time::Duration;
use tauri::Manager;

struct BackupTimer {
    stop: Option<Sender<()>>,
    worker: Option<JoinHandle<()>>,
}

impl Drop for BackupTimer {
    fn drop(&mut self) {
        self.stop.take();
        if let Some(worker) = self.worker.take() {
            let _ = worker.join();
        }
    }
}

pub fn install<R: tauri::Runtime>(app: &tauri::App<R>) -> std::io::Result<()> {
    let db = std::sync::Arc::downgrade(&app.state::<AppState>().db);
    let (stop, signal) = channel();
    let worker = std::thread::Builder::new()
        .name("aexus-local-backup".into())
        .spawn(move || {
            let mut wait = Duration::from_secs(5);
            loop {
                match signal.recv_timeout(wait) {
                    Err(RecvTimeoutError::Timeout) => {}
                    _ => break,
                }
                let Some(db) = db.upgrade() else {
                    break;
                };
                if let Err(error) = aexus_core::backup::run_due_backup(&db, false) {
                    eprintln!("Local backup: {error:#}");
                }
                wait = Duration::from_secs(60);
            }
        })?;
    app.manage(BackupTimer {
        stop: Some(stop),
        worker: Some(worker),
    });
    Ok(())
}
