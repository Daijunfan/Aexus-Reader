use aexus_core::models::{AexusDocument, DocumentFormat, ExcerptInsertionMode, StudySet};
use aexus_core::{AexusDatabase, PreferenceCatalog};
use aexus_mind::{Sheet, Topic, Workbook};
use anyhow::{Context, Result};
use serde_json::Value;
use std::path::Path;
use std::process::Command;

const MODE: &str = "excerpt.default-insertion-mode";

#[test]
fn offline_excerpt_parent_still_creates_a_child_with_sibling_default() -> Result<()> {
    let dir = tempfile::tempdir()?;
    let path = dir.path().join("reader.sqlite");
    let db = AexusDatabase::open(&path)?;
    let doc = AexusDocument::new("source", "source.pdf", DocumentFormat::Pdf, 1, 0);
    db.upsert_document(&doc)?;
    let study = StudySet::new("study", vec![doc.id.clone()]);
    assert_eq!(study.excerpt_insertion_mode, ExcerptInsertionMode::Sibling);
    let parent = Topic::new("parent");
    let id = parent.id.clone();
    let root = Topic::with_children("root", vec![parent]);
    db.create_study_with_workbook(&study, &Workbook::single_sheet(Sheet::new("sheet", root)))?;
    db.set_kv(&format!("focused_node_{}", study.id), &id)?;
    cli(
        &path,
        &[
            "--offline",
            "excerpt",
            "create",
            "--studyset",
            &study.id,
            "--doc",
            &doc.id,
            "--parent",
            &id,
            "--text",
            "from CLI",
        ],
    )?;
    let (_, book) = db.get_study_workbook(&study.id)?.context("workbook")?;
    let branches = &book.sheets[0].root.children;
    assert_eq!(branches.len(), 1);
    assert_eq!(branches[0].children[0].title, "from CLI");
    Ok(())
}

fn cli(path: &Path, args: &[&str]) -> Result<Value> {
    let output = Command::new(env!("CARGO_BIN_EXE_aexus-reader"))
        .env_remove("AEXUS_READER_SOCK")
        .args(["--json", "--db"])
        .arg(path)
        .args(args)
        .output()?;
    anyhow::ensure!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    Ok(serde_json::from_slice(&output.stdout)?)
}

fn study_fixture(db: &AexusDatabase) -> Result<(AexusDocument, StudySet, String)> {
    let image = db.storage_root().join("source.png");
    image::RgbaImage::new(80, 80).save(&image)?;
    let doc = AexusDocument::new(
        "source",
        image.to_string_lossy(),
        DocumentFormat::Image,
        1,
        0,
    );
    db.upsert_document(&doc)?;
    let study = StudySet::new("study", vec![doc.id.clone()]);
    let anchor = Topic::new("anchor");
    let id = anchor.id.clone();
    let branch = Topic::with_children("branch", vec![anchor, Topic::new("next")]);
    let root = Topic::with_children("root", vec![Topic::with_children("level1", vec![branch])]);
    let book = Workbook::new(vec![
        Sheet::new("first", Topic::new("first")),
        Sheet::new("active", root),
    ]);
    db.create_study_with_workbook(&study, &book)?;
    Ok((doc, study, id))
}

const CAPTURES: [(&str, &[&str]); 2] = [
    ("create", &[]),
    (
        "create-rect",
        &["--add-node", "--normalized", "--rect", "0,0,0.5,0.5"],
    ),
];

fn offline_capture(
    path: &Path,
    study: &str,
    doc: &str,
    verb: &str,
    text: &str,
    extra: &[&str],
) -> Result<Value> {
    let mut args = vec![
        "--offline",
        "excerpt",
        verb,
        "--studyset",
        study,
        "--doc",
        doc,
        "--text",
        text,
    ];
    args.extend_from_slice(extra);
    cli(path, &args)
}

#[test]
fn offline_captures_follow_saved_focus_on_its_sheet_and_ignore_unavailable_focus() -> Result<()> {
    let dir = tempfile::tempdir()?;
    let path = dir.path().join("reader.sqlite");
    let db = AexusDatabase::open(&path)?;
    let (doc, study, id) = study_fixture(&db)?;
    let focus = |target: &str| {
        cli(
            &path,
            &[
                "--offline",
                "mindmap",
                "node-focus",
                "--studyset",
                &study.id,
                target,
            ],
        )
    };
    let capture = |verb: &str, text: &str, extra: &[&str]| -> Result<Workbook> {
        offline_capture(&path, &study.id, &doc.id, verb, text, extra)?;
        Ok(db.load_or_create_workbook(&study.id)?.1)
    };
    assert_eq!(focus(&id)?["focusedNodeID"], id);
    for mode in ["sibling", "child"] {
        PreferenceCatalog::set(&db, MODE, mode)?;
        for (verb, extra) in CAPTURES {
            let title = format!("{mode}-{verb}");
            let book = capture(verb, &title, extra)?;
            let sheet = &book.sheets[1];
            let peers = &sheet.root.children[0].children[0].children;
            assert_eq!(peers[0].id, id);
            if mode == "sibling" {
                assert_eq!(peers[1].title, title);
            } else {
                assert_eq!(peers[0].children.last().unwrap().title, title);
            }
        }
    }
    let first = capture("create", "override", &["--sheet", "0"])?;
    assert_eq!(first.sheets[0].root.children[0].title, "override");
    PreferenceCatalog::set(&db, MODE, "root")?;
    let root = capture("create", "branch", &[])?;
    assert_eq!(root.sheets[0].root.children.last().unwrap().title, "branch");
    PreferenceCatalog::set(&db, MODE, "floating")?;
    let floating = capture("create", "float", &[])?;
    assert_eq!(floating.sheets[0].floating[0].title, "float");

    PreferenceCatalog::set(&db, MODE, "sibling")?;
    focus("--clear")?;
    let cleared = capture("create", "cleared", &[])?;
    assert_eq!(
        cleared.sheets[0].root.children.last().unwrap().title,
        "cleared"
    );
    focus(&id)?;
    let (rev, mut book) = db.load_or_create_workbook(&study.id)?;
    book.sheets[1]
        .remove_topic(&id)
        .context("remove focused topic")?;
    db.save_study_workbook(&study.id, &book, Some(rev))?;
    assert_eq!(db.get_kv(&format!("focused_node_{}", study.id))?, Some(id));
    let stale = capture("create", "deleted", &["--sheet", "1"])?;
    assert_eq!(
        stale.sheets[1].root.children.last().unwrap().title,
        "deleted"
    );
    Ok(())
}

#[test]
fn anchor_survives_reopen_and_focus_clear_and_follows_the_current_parent() -> Result<()> {
    let dir = tempfile::tempdir()?;
    let path = dir.path().join("reader.sqlite");
    let db = AexusDatabase::open(&path)?;
    let (doc, mut study, id) = study_fixture(&db)?;
    study.excerpt_insertion_mode = ExcerptInsertionMode::Child;
    db.upsert_study_set(&study)?;
    db.set_excerpt_anchor(&study.id, Some(&format!(" {id} ")))?;
    let capture = |verb, text, extra: &[&str]| -> Result<Workbook> {
        offline_capture(&path, &study.id, &doc.id, verb, text, extra)?;
        Ok(db.load_or_create_workbook(&study.id)?.1)
    };
    let focus = |target| {
        cli(
            &path,
            &[
                "--offline",
                "mindmap",
                "node-focus",
                "--studyset",
                &study.id,
                target,
            ],
        )
    };
    focus("next")?;
    let focused = capture("create", "after focus", &[])?;
    let peers = &focused.sheets[1].root.children[0].children[0].children;
    assert_eq!(peers[2].title, "after focus");
    let new_parent = peers[1].id.clone();
    focus("--clear")?;
    assert_eq!(
        db.get_excerpt_anchor(&study.id)?.as_deref(),
        Some(id.as_str())
    );
    let remembered = capture("create", "remembered", &[])?;
    assert_eq!(
        remembered.sheets[1].root.children[0].children[0].children[1].title,
        "remembered"
    );

    cli(
        &path,
        &[
            "--offline",
            "mindmap",
            "node-reparent",
            &id,
            "--studyset",
            &study.id,
            "--parent",
            &new_parent,
        ],
    )?;
    db.set_kv(&format!("focused_node_{}", study.id), "deleted")?;
    let moved = capture("create-rect", "moved", CAPTURES[1].1)?;
    let peers = &moved.sheets[1].find(&new_parent).unwrap().children;
    assert_eq!(peers[0].id, id);
    assert_eq!(peers[1].title, "moved");

    PreferenceCatalog::set(&db, MODE, "child")?;
    for (verb, extra) in CAPTURES {
        capture(verb, verb, extra)?;
    }
    let (_, book) = db.load_or_create_workbook(&study.id)?;
    let children = &book.sheets[1].find(&id).unwrap().children;
    assert_eq!(
        children
            .iter()
            .map(|n| n.title.as_str())
            .collect::<Vec<_>>(),
        ["create", "create-rect"]
    );
    db.set_excerpt_anchor(&study.id, Some("deleted"))?;
    let stale = capture("create", "fallback", &[])?;
    assert_eq!(stale.sheets[0].root.children[0].title, "fallback");
    Ok(())
}

#[test]
fn offline_deep_delete_clears_focus_and_both_captures_return_to_root() -> Result<()> {
    for (depth, cascade) in [(2, false), (2, true), (3, false), (3, true)] {
        let dir = tempfile::tempdir()?;
        let path = dir.path().join("reader.sqlite");
        let db = AexusDatabase::open(&path)?;
        let (doc, study, _) = study_fixture(&db)?;
        let mind = |verb: &str, extra: &[&str]| {
            let mut args = vec!["--offline", "mindmap", verb, "--studyset", &study.id];
            args.extend_from_slice(extra);
            cli(&path, &args)
        };
        // CLI-created ancestors can omit linkedNodeIDs from their node details.
        let a = mind("node-create", &["--title", "A"])?;
        let a = a["id"].as_str().context("A")?;
        let b = mind("node-create", &["--title", "B", "--parent", a])?;
        let b = b["id"].as_str().context("B")?;
        let c = mind("node-create", &["--title", "C", "--parent", b])?;
        let c = c["id"].as_str().context("C")?;
        let target = if depth == 2 { b } else { c };
        assert_eq!(mind("node-focus", &[target])?["focusedNodeID"], target);
        let mut args = vec![target];
        if cascade {
            args.push("--cascade");
        }
        let deleted = mind("delete", &args)?;
        assert_eq!(
            deleted["deletedCount"],
            if cascade && depth == 2 { 2 } else { 1 }
        );
        for key in ["focused_node", "focused_branch"] {
            assert!(db
                .get_kv(&format!("{key}_{}", study.id))?
                .unwrap_or_default()
                .is_empty());
        }
        for (verb, extra) in CAPTURES {
            offline_capture(&path, &study.id, &doc.id, verb, verb, extra)?;
        }
        let (_, book) = db.get_study_workbook(&study.id)?.context("workbook")?;
        let sheet = &book.sheets[0];
        assert!(sheet.find(target).is_none());
        assert_eq!(sheet.find(b).is_some(), depth == 3);
        if depth == 2 && !cascade {
            assert_eq!(sheet.parent_of(c).as_deref(), Some(a));
        } else {
            assert!(sheet.find(c).is_none());
        }
        let roots = &sheet.root.children;
        assert_eq!(roots[0].id, a);
        assert_eq!(roots[1].title, "create");
        assert_eq!(roots[2].title, "create-rect");
    }
    Ok(())
}

#[test]
fn live_capture_uses_the_matching_selection_and_reloads_only_after_commit() -> Result<()> {
    use aexus_core::presentation::{DesktopRequest, PresentationHost};
    use serde_json::json;
    use std::sync::{mpsc, Arc};

    let dir = tempfile::tempdir()?;
    let path = dir.path().join("reader.sqlite");
    let db = Arc::new(AexusDatabase::open(&path)?);
    let (doc, study, id) = study_fixture(&db)?;
    let run = |args: &[&str]| cli(&path, args);
    // Persist a conflicting selection before mounting the live map.
    run(&[
        "--offline",
        "mindmap",
        "node-focus",
        "--studyset",
        &study.id,
        "next",
    ])?;
    let (tx, rx) = mpsc::channel();
    let owner = study.id.clone();
    let selected = id.clone();
    let view = db.clone();
    let host = PresentationHost::start_with_native_controls(db.clone(), move |req| {
        let DesktopRequest::Control(r) = req else {
            anyhow::bail!("unexpected request")
        };
        let result = match r.command.as_str() {
            "app.status" => json!({"activeStudySetID":owner,"activeRoute":{"kind":"study"}}),
            "mind.status" => {
                json!({"studySetID":owner,"sheetIndex":1,"selectedNodeIDs":[selected]})
            }
            "study.reload-workspace" => {
                let sid = r.args["studySetID"].as_str().context("missing study")?;
                anyhow::ensure!(sid == owner, "workspace switched");
                let (revision, _) = view.get_study_workbook(sid)?.context("missing book")?;
                tx.send((sid.to_owned(), revision))?;
                json!({"studySetID":sid})
            }
            _ => anyhow::bail!("unexpected command"),
        };
        Ok(Some(result))
    })?;
    assert_eq!(run(&["study", "state", &study.id])?["focusedNodeID"], id);
    let capture = |verb: &str, extra: &[&str]| -> Result<Workbook> {
        let mut args = vec!["excerpt", verb, "--studyset", &study.id, "--doc", &doc.id];
        args.extend_from_slice(extra);
        run(&args)?;
        let (revision, book) = db.load_or_create_workbook(&study.id)?;
        assert_eq!(rx.try_recv()?, (study.id.clone(), revision));
        Ok(book)
    };
    let sibling = capture("create", &["--text", "peer"])?;
    let peers = &sibling.sheets[1].root.children[0].children[0].children;
    assert_eq!(peers[1].title, "peer");
    assert_eq!(peers[2].title, "next");
    let forced = capture(
        "create",
        &["--text", "forced", "--parent", &id, "--sheet", "1"],
    )?;
    assert_eq!(
        forced.sheets[1].find(&id).unwrap().children[0].title,
        "forced"
    );
    let first = capture("create", &["--text", "first sheet", "--sheet", "0"])?;
    assert_eq!(first.sheets[0].root.children[0].title, "first sheet");
    PreferenceCatalog::set(&db, MODE, "child")?;
    let child = capture(
        "create-rect",
        &[
            "--rect",
            "0,0,0.5,0.5",
            "--normalized",
            "--add-node",
            "--text",
            "image",
        ],
    )?;
    assert_eq!(
        child.sheets[1].find(&id).unwrap().children[1].title,
        "image"
    );
    assert!(capture("create", &["--text", "invalid", "--parent", "missing"]).is_err());
    run(&[
        "--offline",
        "excerpt",
        "create",
        "--studyset",
        &study.id,
        "--doc",
        &doc.id,
        "--text",
        "offline",
    ])?;
    assert!(rx.try_recv().is_err());
    let (_, offline_book) = db.load_or_create_workbook(&study.id)?;
    let peers = &offline_book.sheets[1].root.children[0].children[0].children;
    assert_eq!(peers[2].title, "next");
    assert_eq!(peers[2].children[0].title, "offline");
    let other = StudySet::new("other", vec![doc.id.clone()]);
    db.upsert_study_set(&other)?;
    let saved = run(&[
        "excerpt",
        "create",
        "--studyset",
        &other.id,
        "--doc",
        &doc.id,
        "--text",
        "other",
    ])?;
    let other_book = db.load_or_create_workbook(&other.id)?.1;
    assert_eq!(
        saved["linkedNodeID"],
        other_book.sheets[0].root.children.last().unwrap().id
    );
    assert!(rx.try_recv().is_err());
    host.stop();
    run(&[
        "--offline",
        "mindmap",
        "node-focus",
        "--studyset",
        &study.id,
        &id,
    ])?;
    let detached = run(&[
        "excerpt",
        "create",
        "--studyset",
        &study.id,
        "--doc",
        &doc.id,
        "--text",
        "detached",
    ])?;
    let (_, book) = db.load_or_create_workbook(&study.id)?;
    let parent = book.sheets[1].find(&id).unwrap();
    assert_eq!(detached["linkedNodeID"], parent.children.last().unwrap().id);
    Ok(())
}
