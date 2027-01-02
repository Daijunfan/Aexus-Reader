use aexus_core::ai_policy::{
    AiCapabilities, AiPageScope, AiPageScopeMode, AiPermissionPolicy, AiPermissionPreset,
    AiPolicyEnvelope, REDACTED_PATH_MARKER,
};
use aexus_core::models::{AexusDocument, DocumentFormat, Excerpt, StudySet};
use aexus_core::pdf_engine::generate_blank_notebook_pdf;
use aexus_core::AexusDatabase;
use aexus_mind::{Sheet, Topic, Workbook};
use serde_json::Value;
use std::io::Write;
use std::path::Path;
use std::process::{Command, Output, Stdio};

fn cli_bin() -> &'static str {
    env!("CARGO_BIN_EXE_aexus-reader")
}

fn run_cli(
    db_path: &Path,
    args: &[&str],
    envs: &[(&str, &str)],
    stdin_data: Option<&str>,
) -> Output {
    let mut cmd = Command::new(cli_bin());
    cmd.arg("--db")
        .arg(db_path)
        .arg("--offline")
        .args(args)
        .env_remove("AEXUS_AI_POLICY")
        .env_remove("AEXUS_AI_POLICY_FILE")
        .env_remove("AEXUS_AI_POLICY_KEY")
        .env_remove("AEXUS_AI_BROKER_ADDR")
        .env_remove("AEXUS_AI_BROKER_TOKEN")
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    for (k, v) in envs {
        cmd.env(k, v);
    }
    if stdin_data.is_some() {
        cmd.stdin(Stdio::piped());
    } else {
        cmd.stdin(Stdio::null());
    }
    let mut child = cmd.spawn().expect("spawn aexus-reader");
    if let (Some(payload), Some(mut stdin)) = (stdin_data, child.stdin.take()) {
        stdin.write_all(payload.as_bytes()).expect("write stdin");
    }
    child.wait_with_output().expect("wait aexus-reader")
}

struct Fixture {
    _dir: tempfile::TempDir,
    db_path: std::path::PathBuf,
    doc_id: String,
    study_id: String,
}

fn setup_fixture() -> Fixture {
    let dir = tempfile::tempdir().expect("tempdir");
    let db_path = dir.path().join("reader.sqlite");
    let pdf_path = dir.path().join("sample.pdf");
    generate_blank_notebook_pdf(&pdf_path, "blank", 6).expect("generate pdf");

    let db = AexusDatabase::open(&db_path).expect("open db");
    let mut doc = AexusDocument::new(
        "AI Test Book",
        pdf_path.to_string_lossy().as_ref(),
        DocumentFormat::Pdf,
        6,
        1024,
    );
    doc.original_file_path = Some("/var/private/secret/original.pdf".into());
    db.upsert_document(&doc).expect("upsert doc");

    for page in 0..6 {
        let marker = format!("UNIQUE_PAGE_TOKEN_{} page {} body content", page + 1, page + 1);
        db.upsert_document_page(&doc.id, page, &doc.title, &marker, "")
            .expect("upsert page");
    }

    let study = StudySet::new("AI Study", vec![doc.id.clone()]);
    let workbook = Workbook::single_sheet(Sheet::new("Main", Topic::new("Central Root")));
    db.create_study_with_workbook(&study, &workbook)
        .expect("create study");

    let ex_allowed = Excerpt::new(&study.id, &doc.id, 1, "Allowed excerpt on page 2", 1);
    let ex_blocked = Excerpt::new(&study.id, &doc.id, 4, "Blocked excerpt on page 5", 2);
    db.capture_excerpt(ex_allowed, Some(false), 0, None)
        .expect("excerpt 1");
    db.capture_excerpt(ex_blocked, Some(false), 0, None)
        .expect("excerpt 2");

    Fixture {
        _dir: dir,
        db_path,
        doc_id: doc.id,
        study_id: study.id,
    }
}

#[test]
fn doc_toc_replace_atomic_with_one_based_and_stdin() {
    let fx = setup_fixture();
    let payload = r#"[
        {"title":"Chapter 1","page":1,"children":[
            {"title":"Section 1.1","page":2,"children":[]}
        ]},
        {"title":"Chapter 2","page":4,"children":[]}
    ]"#;
    let out = run_cli(
        &fx.db_path,
        &["doc", "toc-replace", &fx.doc_id, "--one-based", "--stdin", "--json"],
        &[],
        Some(payload),
    );
    assert!(
        out.status.success(),
        "toc-replace failed: {}",
        String::from_utf8_lossy(&out.stderr)
    );
    let val: Value = serde_json::from_slice(&out.stdout).expect("json");
    assert_eq!(val["count"], 3);
    assert_eq!(val["items"][0]["title"], "Chapter 1");
    assert_eq!(val["items"][0]["pageIndex"], 0);
    assert_eq!(val["items"][0]["children"][0]["pageIndex"], 1);
    assert_eq!(val["items"][1]["pageIndex"], 3);

    let read_out = run_cli(&fx.db_path, &["doc", "toc", &fx.doc_id, "--json"], &[], None);
    assert!(read_out.status.success());
    let toc: Value = serde_json::from_slice(&read_out.stdout).expect("toc json");
    assert_eq!(toc.as_array().unwrap().len(), 2);
    assert_eq!(toc[0]["children"][0]["title"], "Section 1.1");
}

#[test]
fn mindmap_import_tree_creates_multi_level_nodes_atomically() {
    let fx = setup_fixture();
    let tree = serde_json::json!([
        {
            "title": "Core Architecture",
            "notes": "Summary of chapter 1",
            "color": 2,
            "tags": ["arch", "core"],
            "documentId": fx.doc_id,
            "pageIndex": 0,
            "children": [
                {
                    "title": "Broker Layer",
                    "children": [
                        {"title": "HMAC Policy Verification"}
                    ]
                },
                {"title": "Stream Parser"}
            ]
        }
    ])
    .to_string();

    let out = run_cli(
        &fx.db_path,
        &["mindmap", "import-tree", "--studyset", &fx.study_id, "--stdin", "--json"],
        &[],
        Some(&tree),
    );
    assert!(
        out.status.success(),
        "import-tree failed: {}",
        String::from_utf8_lossy(&out.stderr)
    );
    let val: Value = serde_json::from_slice(&out.stdout).expect("json");
    assert_eq!(val["importedCount"], 4);
    assert_eq!(val["rootNodeIDs"].as_array().unwrap().len(), 1);
    assert_eq!(val["nodeIDs"].as_array().unwrap().len(), 4);

    let db = AexusDatabase::open(&fx.db_path).expect("reopen db");
    let (_, wb) = db
        .get_study_workbook(&fx.study_id)
        .expect("load wb")
        .expect("wb exists");
    assert_eq!(wb.sheets[0].root.children.len(), 1);
    let core = &wb.sheets[0].root.children[0];
    assert_eq!(core.title, "Core Architecture");
    assert_eq!(core.children.len(), 2);
    assert_eq!(core.children[0].children[0].title, "HMAC Policy Verification");
}

#[test]
fn ai_policy_deterministically_blocks_pages_capabilities_fts_leaks_and_redacts_paths() {
    let fx = setup_fixture();

    let scoped_read_only = AiPermissionPolicy {
        preset: AiPermissionPreset::Scoped,
        page_scope: AiPageScope {
            mode: AiPageScopeMode::AllowOnly,
            ranges: "1-2".into(),
            document_id: Some(fx.doc_id.clone()),
        },
        capabilities: AiCapabilities::read_only(),
    };
    let key = "test-broker-hmac-key";
    let envelope = AiPolicyEnvelope::sign(scoped_read_only, key.as_bytes()).expect("sign");
    let policy_file = fx._dir.path().join("policy.json");
    std::fs::write(&policy_file, serde_json::to_string(&envelope).unwrap()).unwrap();
    let policy_path_str = policy_file.to_string_lossy().into_owned();
    let envs = [
        ("AEXUS_AI_POLICY_FILE", policy_path_str.as_str()),
        ("AEXUS_AI_POLICY_KEY", key),
    ];

    // 1. Allowed page (0-based 1 => 1-based P.2) succeeds
    let ok_page = run_cli(
        &fx.db_path,
        &["doc", "page-text", &fx.doc_id, "1", "--json"],
        &envs,
        None,
    );
    assert!(
        ok_page.status.success(),
        "allowed page failed: {}",
        String::from_utf8_lossy(&ok_page.stderr)
    );
    assert!(String::from_utf8_lossy(&ok_page.stdout).contains("UNIQUE_PAGE_TOKEN_2"));

    // 2. Denied page (0-based 4 => 1-based P.5) returns exit code 3 + POLICY_DENIED
    let denied_page = run_cli(
        &fx.db_path,
        &["doc", "page-text", &fx.doc_id, "4", "--json"],
        &envs,
        None,
    );
    assert_eq!(denied_page.status.code(), Some(3));
    assert!(String::from_utf8_lossy(&denied_page.stderr).contains("POLICY_DENIED"));

    // 3. FTS search filters out hits from blocked pages (P.5 token must NOT leak; P.2 token IS returned)
    let search_blocked = run_cli(
        &fx.db_path,
        &["search", "UNIQUE_PAGE_TOKEN_5", "--json"],
        &envs,
        None,
    );
    assert!(search_blocked.status.success());
    let blocked_hits: Value = serde_json::from_slice(&search_blocked.stdout).unwrap();
    assert_eq!(blocked_hits.as_array().unwrap().len(), 0);

    let search_allowed = run_cli(
        &fx.db_path,
        &["search", "UNIQUE_PAGE_TOKEN_2", "--json"],
        &envs,
        None,
    );
    assert!(search_allowed.status.success());
    let allowed_hits: Value = serde_json::from_slice(&search_allowed.stdout).unwrap();
    assert_eq!(allowed_hits.as_array().unwrap().len(), 1);

    // 4. doc info redacts filePath and originalFilePath
    let info_out = run_cli(
        &fx.db_path,
        &["doc", "info", &fx.doc_id, "--json"],
        &envs,
        None,
    );
    assert!(info_out.status.success());
    let info_val: Value = serde_json::from_slice(&info_out.stdout).unwrap();
    assert_eq!(info_val["filePath"], REDACTED_PATH_MARKER);
    assert_eq!(info_val["originalFilePath"], REDACTED_PATH_MARKER);

    // 5. excerpt list filters out excerpts from blocked page 5
    let ex_list = run_cli(
        &fx.db_path,
        &["excerpt", "list", "--studyset", &fx.study_id, "--json"],
        &envs,
        None,
    );
    assert!(ex_list.status.success());
    let ex_arr: Value = serde_json::from_slice(&ex_list.stdout).unwrap();
    assert_eq!(ex_arr.as_array().unwrap().len(), 1);
    assert_eq!(ex_arr[0]["pageIndex"], 1);

    // 6. Disallowed capability mutations fail with exit code 3 + POLICY_DENIED
    let denied_excerpt = run_cli(
        &fx.db_path,
        &[
            "excerpt",
            "create",
            "--doc",
            &fx.doc_id,
            "--page",
            "0",
            "--text",
            "blocked write",
            "--json",
        ],
        &envs,
        None,
    );
    assert_eq!(denied_excerpt.status.code(), Some(3));
    assert!(String::from_utf8_lossy(&denied_excerpt.stderr).contains("POLICY_DENIED"));

    let denied_mindmap = run_cli(
        &fx.db_path,
        &[
            "mindmap",
            "import-tree",
            "--studyset",
            &fx.study_id,
            "--items",
            r#"[{"title":"Should fail"}]"#,
            "--json",
        ],
        &envs,
        None,
    );
    assert_eq!(denied_mindmap.status.code(), Some(3));

    // 7. Tampered HMAC signature fails closed with exit code 3
    let bad_envs = [
        ("AEXUS_AI_POLICY_FILE", policy_path_str.as_str()),
        ("AEXUS_AI_POLICY_KEY", "wrong-key"),
    ];
    let tampered = run_cli(
        &fx.db_path,
        &["doc", "info", &fx.doc_id, "--json"],
        &bad_envs,
        None,
    );
    assert_eq!(tampered.status.code(), Some(3));
    assert!(String::from_utf8_lossy(&tampered.stderr).contains("POLICY_DENIED"));
}
