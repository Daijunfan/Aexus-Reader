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

#[test]
fn audit_remediation_closes_file_exfil_ocr_fallback_and_page_scope_bypasses() {
    let fx = setup_fixture();

    // Seed bookmarks, nested TOC (with blocked child on page 5), mindmap nodes (allowed + blocked), and a local secret file
    let secret_file = fx._dir.path().join("host_secret.txt");
    std::fs::write(&secret_file, "TOP_SECRET_HOST_CONTENT").unwrap();
    let secret_img = fx._dir.path().join("host_secret.png");
    std::fs::write(&secret_img, b"fake").unwrap();

    let toc_payload = r#"[
        {"title":"Allowed Chapter","page":1,"children":[
            {"title":"Blocked Subchapter","page":5,"children":[]}
        ]}
    ]"#;
    let toc_set = run_cli(
        &fx.db_path,
        &["doc", "toc-replace", &fx.doc_id, "--one-based", "--items", toc_payload, "--json"],
        &[],
        None,
    );
    assert!(toc_set.status.success());

    let bm_ok = run_cli(&fx.db_path, &["doc", "bookmark", &fx.doc_id, "--page", "0"], &[], None);
    let bm_blk = run_cli(&fx.db_path, &["doc", "bookmark", &fx.doc_id, "--page", "4"], &[], None);
    assert!(bm_ok.status.success() && bm_blk.status.success());

    let mm_tree = serde_json::json!([
        {"title": "Allowed Node", "documentId": fx.doc_id, "pageIndex": 0},
        {"title": "Blocked Node P5", "documentId": fx.doc_id, "pageIndex": 4}
    ])
    .to_string();
    let mm_import = run_cli(
        &fx.db_path,
        &["mindmap", "import-tree", "--studyset", &fx.study_id, "--items", &mm_tree, "--json"],
        &[],
        None,
    );
    assert!(mm_import.status.success());
    let mm_val: Value = serde_json::from_slice(&mm_import.stdout).unwrap();
    let blocked_node_id = mm_val["rootNodeIDs"][1].as_str().unwrap().to_owned();

    // Scoped policy allowing pages 1-2 with all capabilities enabled (so capability checks pass and file/page guards must catch!)
    let scoped_all_caps = AiPermissionPolicy {
        preset: AiPermissionPreset::Scoped,
        page_scope: AiPageScope {
            mode: AiPageScopeMode::AllowOnly,
            ranges: "1-2".into(),
            document_id: Some(fx.doc_id.clone()),
        },
        capabilities: AiCapabilities::all(),
    };
    let policy_json = serde_json::to_string(&scoped_all_caps).unwrap();
    let envs = [("AEXUS_AI_POLICY", policy_json.as_str())];

    // TB-P0-2: doc ocr <arbitrary_local_file> must return exit code 3 POLICY_DENIED
    let ocr_local = run_cli(
        &fx.db_path,
        &["doc", "ocr", secret_img.to_str().unwrap(), "--json"],
        &envs,
        None,
    );
    assert_eq!(ocr_local.status.code(), Some(3));
    assert!(String::from_utf8_lossy(&ocr_local.stderr).contains("POLICY_DENIED"));

    // TB-P0-3: mindmap node-create --file <arbitrary_host_file> must return exit code 3 POLICY_DENIED
    let file_exfil = run_cli(
        &fx.db_path,
        &[
            "mindmap",
            "node-create",
            "--studyset",
            &fx.study_id,
            "--title",
            "Leak",
            "--file",
            secret_file.to_str().unwrap(),
            "--json",
        ],
        &envs,
        None,
    );
    assert_eq!(file_exfil.status.code(), Some(3));
    assert!(String::from_utf8_lossy(&file_exfil.stderr).contains("POLICY_DENIED"));

    // TB-P0-3: doc render-page --out <arbitrary_path> must return exit code 3 POLICY_DENIED
    let out_write = fx._dir.path().join("leak.png");
    let render_out = run_cli(
        &fx.db_path,
        &[
            "doc",
            "render-page",
            &fx.doc_id,
            "-p",
            "0",
            "--out",
            out_write.to_str().unwrap(),
            "--json",
        ],
        &envs,
        None,
    );
    assert_eq!(render_out.status.code(), Some(3));

    // TB-P0-4: mindmap tree & list omit blocked page node; mindmap get rejects blocked node with exit code 3
    let tree_out = run_cli(
        &fx.db_path,
        &["mindmap", "tree", "--studyset", &fx.study_id, "--json"],
        &envs,
        None,
    );
    assert!(tree_out.status.success());
    let tree_str = String::from_utf8_lossy(&tree_out.stdout);
    assert!(tree_str.contains("Allowed Node"));
    assert!(!tree_str.contains("Blocked Node P5"));

    let get_blocked = run_cli(
        &fx.db_path,
        &["mindmap", "get", &blocked_node_id, "--studyset", &fx.study_id, "--json"],
        &envs,
        None,
    );
    assert_eq!(get_blocked.status.code(), Some(3));

    // TB-P0-4: doc bookmarks & doc info filter out blocked page 5 bookmark; doc bookmark on page 5 rejected
    let bms_out = run_cli(&fx.db_path, &["doc", "bookmarks", &fx.doc_id, "--json"], &envs, None);
    assert!(bms_out.status.success());
    let bms: Value = serde_json::from_slice(&bms_out.stdout).unwrap();
    assert_eq!(bms.as_array().unwrap().len(), 1);
    assert_eq!(bms[0]["pageIndex"], 0);

    let bm_denied = run_cli(
        &fx.db_path,
        &["doc", "bookmark", &fx.doc_id, "--page", "4", "--json"],
        &envs,
        None,
    );
    assert_eq!(bm_denied.status.code(), Some(3));

    // TB-P0-4: doc toc --import-to-mindmap rejects nested blocked child with exit code 3
    let toc_import_denied = run_cli(
        &fx.db_path,
        &["doc", "toc", &fx.doc_id, "--import-to-mindmap", "--studyset", &fx.study_id, "--json"],
        &envs,
        None,
    );
    assert_eq!(toc_import_denied.status.code(), Some(3));
}

#[test]
fn r2_cli_page_scope_and_path_redaction_guards_hold() {
    let fx = setup_fixture();

    // Seed TOC with allowed page 1 and blocked page 5
    let toc_payload = r#"[
        {"title":"Allowed Chapter","page":1,"children":[
            {"title":"Blocked Subchapter","page":5,"children":[]}
        ]}
    ]"#;
    assert!(run_cli(
        &fx.db_path,
        &["doc", "toc-replace", &fx.doc_id, "--one-based", "--items", toc_payload, "--json"],
        &[],
        None,
    )
    .status
    .success());

    // Seed bookmarks on page 0 (allowed) and page 4 (blocked)
    assert!(run_cli(&fx.db_path, &["doc", "bookmark", &fx.doc_id, "--page", "0"], &[], None)
        .status
        .success());
    assert!(run_cli(&fx.db_path, &["doc", "bookmark", &fx.doc_id, "--page", "4"], &[], None)
        .status
        .success());

    // Seed mindmap nodes: Allowed Node (page 0), Blocked Ancestor P5 (page 4) with Allowed Child P2 (page 1)
    let mm_tree = serde_json::json!([
        {"title": "Allowed Node", "documentId": fx.doc_id, "pageIndex": 0},
        {
            "title": "Blocked Ancestor P5",
            "documentId": fx.doc_id,
            "pageIndex": 4,
            "children": [
                {"title": "Allowed Child P2", "documentId": fx.doc_id, "pageIndex": 1}
            ]
        }
    ])
    .to_string();
    let mm_import = run_cli(
        &fx.db_path,
        &["mindmap", "import-tree", "--studyset", &fx.study_id, "--items", &mm_tree, "--json"],
        &[],
        None,
    );
    assert!(mm_import.status.success());
    let mm_val: Value = serde_json::from_slice(&mm_import.stdout).unwrap();
    let allowed_node_id = mm_val["rootNodeIDs"][0].as_str().unwrap().to_owned();
    let blocked_node_id = mm_val["rootNodeIDs"][1].as_str().unwrap().to_owned();

    // Generate flashcards unrestricted (creates cards for both allowed P2 and blocked P5) and rate both
    let gen_unrestricted = run_cli(
        &fx.db_path,
        &["review", "generate-from-study", "--studyset", &fx.study_id, "--json"],
        &[],
        None,
    );
    assert!(
        gen_unrestricted.status.success(),
        "unrestricted generate failed: {}",
        String::from_utf8_lossy(&gen_unrestricted.stderr)
    );
    let cards: Vec<Value> = serde_json::from_slice(&gen_unrestricted.stdout).unwrap();
    let allowed_card_id = cards
        .iter()
        .find(|c| c["pageIndex"] == 1 || c["pageIndex"] == 0)
        .expect("allowed card")["id"]
        .as_str()
        .unwrap()
        .to_owned();
    let blocked_card_id = cards
        .iter()
        .find(|c| c["pageIndex"] == 4)
        .expect("blocked card")["id"]
        .as_str()
        .unwrap()
        .to_owned();
    assert!(run_cli(&fx.db_path, &["review", "rate", &allowed_card_id, "good", "--json"], &[], None)
        .status
        .success());
    assert!(run_cli(&fx.db_path, &["review", "rate", &blocked_card_id, "good", "--json"], &[], None)
        .status
        .success());

    // Fetch allowed excerpt ID for excerpt merge test
    let ex_list = run_cli(
        &fx.db_path,
        &["excerpt", "list", "--studyset", &fx.study_id, "--json"],
        &[],
        None,
    );
    let excerpts: Vec<Value> = serde_json::from_slice(&ex_list.stdout).unwrap();
    let allowed_excerpt_id = excerpts
        .iter()
        .find(|e| e["pageIndex"] == 1)
        .expect("allowed excerpt")["id"]
        .as_str()
        .unwrap()
        .to_owned();

    // Scoped policy allowing pages 1-2 with all capabilities enabled
    let scoped_all_caps = AiPermissionPolicy {
        preset: AiPermissionPreset::Scoped,
        page_scope: AiPageScope {
            mode: AiPageScopeMode::AllowOnly,
            ranges: "1-2".into(),
            document_id: Some(fx.doc_id.clone()),
        },
        capabilities: AiCapabilities::all(),
    };
    let policy_json = serde_json::to_string(&scoped_all_caps).unwrap();
    let envs = [("AEXUS_AI_POLICY", policy_json.as_str())];

    // R2-P0-1: review generate-from-study, remove-card, reset-deck reject blocked-page scope; decks/logs filter
    let gen_denied = run_cli(
        &fx.db_path,
        &["review", "generate-from-study", "--studyset", &fx.study_id, "--json"],
        &envs,
        None,
    );
    assert_eq!(gen_denied.status.code(), Some(3));
    assert!(String::from_utf8_lossy(&gen_denied.stderr).contains("POLICY_DENIED"));

    let rm_denied = run_cli(
        &fx.db_path,
        &["review", "delete", &blocked_card_id, "--json"],
        &envs,
        None,
    );
    assert_eq!(rm_denied.status.code(), Some(3));
    assert!(!String::from_utf8_lossy(&rm_denied.stdout).contains("Blocked"));

    let reset_denied = run_cli(
        &fx.db_path,
        &["review", "reset-deck", "--studyset", &fx.study_id, "--json"],
        &envs,
        None,
    );
    assert_eq!(reset_denied.status.code(), Some(3));

    let logs_out = run_cli(
        &fx.db_path,
        &["review", "logs", "--studyset", &fx.study_id, "--json"],
        &envs,
        None,
    );
    assert!(logs_out.status.success());
    let logs_arr: Vec<Value> = serde_json::from_slice(&logs_out.stdout).unwrap();
    assert!(logs_arr.iter().all(|l| l["cardID"] != blocked_card_id));
    assert!(logs_arr.iter().any(|l| l["cardID"] == allowed_card_id));

    let decks_out = run_cli(
        &fx.db_path,
        &["review", "decks", "--studyset", &fx.study_id, "--json"],
        &envs,
        None,
    );
    assert!(decks_out.status.success());
    let decks_arr: Vec<Value> = serde_json::from_slice(&decks_out.stdout).unwrap();
    let total_visible: u64 = decks_arr
        .iter()
        .map(|d| d["totalCards"].as_u64().unwrap_or(0))
        .sum();
    assert!(total_visible < cards.len() as u64);

    // R2-P0-2: mindmap node-merge, node-clone, node-edit, node-focus, node-reparent, delete, rename, excerpt merge --into-node
    for args in [
        vec!["mindmap", "node-merge", &allowed_node_id, "--from", &blocked_node_id, "--studyset", &fx.study_id, "--json"],
        vec!["mindmap", "clone", &blocked_node_id, "--studyset", &fx.study_id, "--json"],
        vec!["mindmap", "edit", &blocked_node_id, "--title", "Hacked", "--studyset", &fx.study_id, "--json"],
        vec!["mindmap", "focus", &blocked_node_id, "--studyset", &fx.study_id, "--json"],
        vec!["mindmap", "reparent", &allowed_node_id, "--parent", &blocked_node_id, "--studyset", &fx.study_id, "--json"],
        vec!["mindmap", "delete", &blocked_node_id, "--studyset", &fx.study_id, "--json"],
        vec!["mindmap", "rename", &blocked_node_id, "Hacked", "--studyset", &fx.study_id, "--json"],
        vec!["excerpt", "merge", &allowed_excerpt_id, "--into-node", &blocked_node_id, "--json"],
    ] {
        let res = run_cli(&fx.db_path, &args, &envs, None);
        assert_eq!(
            res.status.code(),
            Some(3),
            "expected POLICY_DENIED for {args:?}, got stdout={} stderr={}",
            String::from_utf8_lossy(&res.stdout),
            String::from_utf8_lossy(&res.stderr)
        );
    }

    // R2-P0-3: doc toc-replace --items '[]' rejected when blocked TOC exists; toc-add filters output
    let toc_wipe = run_cli(
        &fx.db_path,
        &["doc", "toc-replace", &fx.doc_id, "--items", "[]", "--json"],
        &envs,
        None,
    );
    assert_eq!(toc_wipe.status.code(), Some(3));

    let toc_add = run_cli(
        &fx.db_path,
        &["doc", "toc-add", &fx.doc_id, "--title", "Allowed Added", "--page", "1", "--json"],
        &envs,
        None,
    );
    assert!(toc_add.status.success());
    let toc_add_str = String::from_utf8_lossy(&toc_add.stdout);
    assert!(toc_add_str.contains("Allowed Added"));
    assert!(!toc_add_str.contains("Blocked Subchapter"));

    // R2-P0-4: doc bookmark, pin, smart-crop, library trash sanitize document & filter bookmarks
    let bm_json = run_cli(
        &fx.db_path,
        &["doc", "bookmark", &fx.doc_id, "--page", "1", "--json"],
        &envs,
        None,
    );
    assert!(bm_json.status.success());
    let bm_val: Value = serde_json::from_slice(&bm_json.stdout).unwrap();
    assert_eq!(bm_val["filePath"], REDACTED_PATH_MARKER);
    assert_eq!(bm_val["originalFilePath"], REDACTED_PATH_MARKER);
    assert!(!bm_val["bookmarks"]
        .as_array()
        .unwrap()
        .iter()
        .any(|p| p == 4));

    let bm_human = run_cli(
        &fx.db_path,
        &["doc", "bookmark", &fx.doc_id, "--page", "1"],
        &envs,
        None,
    );
    assert!(bm_human.status.success());
    assert!(!String::from_utf8_lossy(&bm_human.stdout).contains('4'));

    let pin_out = run_cli(&fx.db_path, &["doc", "pin", &fx.doc_id, "--json"], &envs, None);
    assert!(pin_out.status.success());
    let pin_val: Value = serde_json::from_slice(&pin_out.stdout).unwrap();
    assert_eq!(pin_val["filePath"], REDACTED_PATH_MARKER);
    assert_eq!(pin_val["originalFilePath"], REDACTED_PATH_MARKER);

    // R2-P2-1: breadcrumb redacts blocked ancestor title
    let mm_list = run_cli(
        &fx.db_path,
        &["mindmap", "list", "--studyset", &fx.study_id, "--json"],
        &envs,
        None,
    );
    assert!(mm_list.status.success());
    let mm_rows: Vec<Value> = serde_json::from_slice(&mm_list.stdout).unwrap();
    let child_row = mm_rows
        .iter()
        .find(|r| r["title"] == "Allowed Child P2")
        .expect("allowed child row");
    let crumb = child_row["breadcrumb"].as_str().unwrap();
    assert!(crumb.contains("[redacted]"), "expected [redacted] in {crumb}");
    assert!(
        !crumb.contains("Blocked Ancestor P5"),
        "blocked ancestor leaked in {crumb}"
    );

    // R2-P2-1: filename matching gated on should_redact_paths (even under read_only without page restriction)
    let ro_json = serde_json::to_string(&AiPermissionPolicy::read_only()).unwrap();
    let ro_envs = [("AEXUS_AI_POLICY", ro_json.as_str())];

    let search_names = run_cli(
        &fx.db_path,
        &["search", "--names", "original", "--json"],
        &ro_envs,
        None,
    );
    assert!(search_names.status.success());
    let sn_arr: Vec<Value> = serde_json::from_slice(&search_names.stdout).unwrap();
    assert_eq!(sn_arr.len(), 0);

    let list_search = run_cli(
        &fx.db_path,
        &["doc", "list", "--search", "original", "--json"],
        &ro_envs,
        None,
    );
    assert!(list_search.status.success());
    let ls_arr: Vec<Value> = serde_json::from_slice(&list_search.stdout).unwrap();
    assert_eq!(ls_arr.len(), 0);

    // Trash doc and verify library trash sanitizes paths
    assert!(run_cli(&fx.db_path, &["doc", "delete", &fx.doc_id], &[], None)
        .status
        .success());
    let trash_out = run_cli(&fx.db_path, &["library", "trash", "--json"], &ro_envs, None);
    assert!(trash_out.status.success());
    let trash_val: Value = serde_json::from_slice(&trash_out.stdout).unwrap();
    assert_eq!(trash_val["trashedDocuments"][0]["filePath"], REDACTED_PATH_MARKER);
    assert_eq!(
        trash_val["trashedDocuments"][0]["originalFilePath"],
        REDACTED_PATH_MARKER
    );
}

#[test]
fn mindmap_import_tree_blocks_restricted_parent_and_cross_doc_allow_only() {
    let fx = setup_fixture();
    let other_doc_path = fx._dir.path().join("other_secret.pdf");
    std::fs::write(&other_doc_path, b"%PDF-1.4\nother").unwrap();
    let mut other_doc = AexusDocument::new(
        "Other Doc",
        other_doc_path.to_string_lossy(),
        DocumentFormat::Pdf,
        5,
        32,
    );
    other_doc.id = "doc-other-2".into();
    let db = AexusDatabase::open(&fx.db_path).expect("open db");
    db.upsert_document(&other_doc).unwrap();
    drop(db);

    let blocked_node = run_cli(
        &fx.db_path,
        &[
            "mindmap",
            "node-create",
            "--studyset",
            &fx.study_id,
            "--title",
            "Blocked P7 Node",
            "--doc",
            &fx.doc_id,
            "--page",
            "6",
            "--json",
        ],
        &[],
        None,
    );
    assert!(blocked_node.status.success());
    let blocked_node_id = serde_json::from_slice::<Value>(&blocked_node.stdout).unwrap()["id"]
        .as_str()
        .unwrap()
        .to_owned();

    let scoped = AiPermissionPolicy {
        preset: AiPermissionPreset::Scoped,
        page_scope: AiPageScope {
            mode: AiPageScopeMode::AllowOnly,
            ranges: "1-3".into(),
            document_id: Some(fx.doc_id.clone()),
        },
        capabilities: AiCapabilities::all(),
    };
    let policy_json = serde_json::to_string(&scoped).unwrap();
    let envs = [("AEXUS_AI_POLICY", policy_json.as_str())];

    // 1. import-tree targeting a blocked-page parent node must fail with POLICY_DENIED (exit 3).
    let import_under_blocked = run_cli(
        &fx.db_path,
        &[
            "mindmap",
            "import-tree",
            "--studyset",
            &fx.study_id,
            "--parent",
            &blocked_node_id,
            "--items",
            r#"[{"title":"Injected Child"}]"#,
            "--json",
        ],
        &envs,
        None,
    );
    assert_eq!(
        import_under_blocked.status.code(),
        Some(3),
        "import-tree under blocked parent must exit 3, got stderr={}",
        String::from_utf8_lossy(&import_under_blocked.stderr)
    );

    // 2. import-tree attaching a cross-document ID with page_index: None under AllowOnly must exit 3.
    let cross_doc_import = run_cli(
        &fx.db_path,
        &[
            "mindmap",
            "import-tree",
            "--studyset",
            &fx.study_id,
            "--items",
            r#"[{"title":"Cross Doc Node","documentID":"doc-other-2"}]"#,
            "--json",
        ],
        &envs,
        None,
    );
    assert_eq!(
        cross_doc_import.status.code(),
        Some(3),
        "import-tree with cross-doc documentID must exit 3, got stderr={}",
        String::from_utf8_lossy(&cross_doc_import.stderr)
    );

    // 3. node-create attaching a cross-document ID without --page under AllowOnly must exit 3.
    let cross_doc_create = run_cli(
        &fx.db_path,
        &[
            "mindmap",
            "node-create",
            "--studyset",
            &fx.study_id,
            "--title",
            "Cross Doc Direct",
            "--doc",
            "doc-other-2",
            "--json",
        ],
        &envs,
        None,
    );
    assert_eq!(
        cross_doc_create.status.code(),
        Some(3),
        "node-create with cross-doc --doc must exit 3, got stderr={}",
        String::from_utf8_lossy(&cross_doc_create.stderr)
    );
}

#[test]
fn round1_blitz_security_bypasses_receipts_and_cli_parity() {
    let fx = setup_fixture();
    let other_pdf = fx._dir.path().join("other.pdf");
    generate_blank_notebook_pdf(&other_pdf, "blank", 3).expect("generate other pdf");
    let db = AexusDatabase::open(&fx.db_path).expect("open db");
    let other_doc = AexusDocument::new(
        "Other Book",
        other_pdf.to_string_lossy().as_ref(),
        DocumentFormat::Pdf,
        3,
        512,
    );
    db.upsert_document(&other_doc).expect("upsert other doc");
    let other_doc_id = other_doc.id.clone();

    // Seed a flashcard on blocked page 4 (1-based P.5) and rate it so review_undo exists
    let mut blocked_card = aexus_review::Flashcard::new(
        &fx.study_id,
        "DeckA",
        "Blocked Card",
        "Secret Front",
        "Secret Back",
    );
    blocked_card.document_id = Some(fx.doc_id.clone());
    blocked_card.page_index = Some(4);
    db.upsert_flashcard(&blocked_card).expect("upsert card");
    let rated = db
        .rate_flashcard(&blocked_card.id, aexus_review::ReviewRating::Good, 500)
        .expect("rate card");
    let blocked_log_id = rated.review_log.id.clone();
    drop(db);

    // 1. ReadOnly blocks category mutations, allows category list and doc/study read queries
    let ro_json = serde_json::to_string(&AiPermissionPolicy::read_only()).unwrap();
    let ro_envs = [("AEXUS_AI_POLICY", ro_json.as_str())];
    assert_eq!(
        run_cli(&fx.db_path, &["category", "create", "BlockedCat"], &ro_envs, None)
            .status
            .code(),
        Some(3)
    );
    assert!(run_cli(&fx.db_path, &["category", "list", "--json"], &ro_envs, None)
        .status
        .success());
    assert!(run_cli(&fx.db_path, &["doc", "tag", &fx.doc_id, "list", "--json"], &ro_envs, None)
        .status
        .success());
    assert!(run_cli(&fx.db_path, &["study", "auto-add", &fx.study_id, "--json"], &ro_envs, None)
        .status
        .success());
    assert!(run_cli(&fx.db_path, &["study", "layout", &fx.study_id, "--json"], &ro_envs, None)
        .status
        .success());

    // 2. doc tag-add registers category and does not swallow "list" as a verb
    let tag_add = run_cli(
        &fx.db_path,
        &["doc", "tag-add", &fx.doc_id, "list,Physics", "--json"],
        &[],
        None,
    );
    assert!(
        tag_add.status.success(),
        "doc tag-add failed: {}",
        String::from_utf8_lossy(&tag_add.stderr)
    );
    let tag_val: Value = serde_json::from_slice(&tag_add.stdout).unwrap();
    let tags: Vec<&str> = tag_val["tags"]
        .as_array()
        .unwrap()
        .iter()
        .filter_map(Value::as_str)
        .collect();
    assert!(tags.contains(&"list"), "tag 'list' must not be swallowed: {tags:?}");
    assert!(tags.contains(&"Physics"));

    let cat_list = run_cli(&fx.db_path, &["category", "list", "--json"], &[], None);
    assert!(cat_list.status.success());
    assert!(String::from_utf8_lossy(&cat_list.stdout).contains("Physics"));

    // 3. Scoped page restriction blocks clone/merge/undo/redo/doc delete/doc rename on other_doc/review undo/review ui
    let scoped = AiPermissionPolicy {
        preset: AiPermissionPreset::Scoped,
        page_scope: AiPageScope {
            mode: AiPageScopeMode::AllowOnly,
            ranges: "1-2".into(),
            document_id: Some(fx.doc_id.clone()),
        },
        capabilities: AiCapabilities::all(),
    };
    let scoped_json = serde_json::to_string(&scoped).unwrap();
    let scoped_envs = [("AEXUS_AI_POLICY", scoped_json.as_str())];

    for blocked in [
        vec!["study", "clone", &fx.study_id],
        vec!["undo"],
        vec!["redo"],
        vec!["doc", "delete", &fx.doc_id],
        vec!["doc", "rename", &other_doc_id, "Hijacked"],
        vec!["doc", "pin", &other_doc_id],
        vec!["doc", "tag-add", &other_doc_id, "Evil"],
        vec!["review", "undo", &blocked_log_id],
        vec!["review", "ui", "--persisted", "--card", &blocked_card.id],
        vec!["review", "ui", "--persisted", "--doc", &other_doc_id],
    ] {
        let out = run_cli(&fx.db_path, &blocked, &scoped_envs, None);
        assert_eq!(
            out.status.code(),
            Some(3),
            "expected POLICY_DENIED for {blocked:?}, got stderr={} stdout={}",
            String::from_utf8_lossy(&out.stderr),
            String::from_utf8_lossy(&out.stdout)
        );
        assert!(
            !String::from_utf8_lossy(&out.stdout).contains("Secret Back"),
            "blocked card leaked for {blocked:?}"
        );
    }

    // 4. Annotation & note remove receipts include documentID and studySetID
    let ann_add = run_cli(
        &fx.db_path,
        &[
            "doc",
            "annotation",
            "--studyset",
            &fx.study_id,
            "add",
            &fx.doc_id,
            "--page",
            "0",
            "--kind",
            "rect",
            "--rect",
            "0.1,0.1,0.2,0.05",
            "--json",
        ],
        &[],
        None,
    );
    assert!(ann_add.status.success(), "{}", String::from_utf8_lossy(&ann_add.stderr));
    let ann_id = serde_json::from_slice::<Value>(&ann_add.stdout).unwrap()["id"]
        .as_str()
        .unwrap()
        .to_owned();
    let ann_rm = run_cli(
        &fx.db_path,
        &[
            "doc",
            "annotation",
            "--studyset",
            &fx.study_id,
            "remove",
            &fx.doc_id,
            &ann_id,
            "--json",
        ],
        &[],
        None,
    );
    assert!(ann_rm.status.success(), "{}", String::from_utf8_lossy(&ann_rm.stderr));
    let ann_rm_val: Value = serde_json::from_slice(&ann_rm.stdout).unwrap();
    assert_eq!(ann_rm_val["documentID"], fx.doc_id);
    assert_eq!(ann_rm_val["studySetID"], fx.study_id);

    let md_path = fx._dir.path().join("notes.md");
    std::fs::write(&md_path, "# Title\n\nSingle page markdown.").unwrap();
    let db = AexusDatabase::open(&fx.db_path).expect("open db");
    let md_doc = AexusDocument::new(
        "Markdown Note",
        md_path.to_string_lossy().as_ref(),
        DocumentFormat::Markdown,
        1,
        32,
    );
    db.upsert_document(&md_doc).expect("upsert md doc");
    drop(db);
    assert!(run_cli(
        &fx.db_path,
        &["study", "attach-doc", &fx.study_id, "--doc", &md_doc.id, "--json"],
        &[],
        None,
    )
    .status
    .success());

    let note_id = "note-rm-test-1".to_owned();
    let note_payload = serde_json::json!({
        "id": note_id,
        "documentID": fx.doc_id,
        "studySetID": fx.study_id,
        "pageIndex": 0,
        "anchorX": 0.5,
        "anchorY": 0.5,
        "displayMode": "margin",
        "blocks": [],
        "strokes": [],
        "revision": 1,
        "createdAt": 1.0,
        "updatedAt": 1.0
    })
    .to_string();
    let db = AexusDatabase::open(&fx.db_path).expect("open db");
    db.with_conn(|conn| {
        conn.execute(
            "INSERT INTO pdf_extended_notes (id, document_id, study_set_id, page_index, revision, payload_json) VALUES (?1, ?2, ?3, 0, 1, ?4)",
            rusqlite::params![note_id, fx.doc_id, fx.study_id, note_payload],
        )?;
        Ok(())
    })
    .expect("seed extended note");
    drop(db);
    let note_rm = run_cli(
        &fx.db_path,
        &[
            "doc",
            "note",
            "--studyset",
            &fx.study_id,
            "remove",
            &fx.doc_id,
            &note_id,
            "--json",
        ],
        &[],
        None,
    );
    assert!(note_rm.status.success(), "{}", String::from_utf8_lossy(&note_rm.stderr));
    let note_rm_val: Value = serde_json::from_slice(&note_rm.stdout).unwrap();
    assert_eq!(note_rm_val["documentID"], fx.doc_id);
    assert_eq!(note_rm_val["studySetID"], fx.study_id);

    // 5. doc pin / smart-crop idempotent default true + --toggle, doc bookmark --note
    let pin1 = run_cli(&fx.db_path, &["doc", "pin", &fx.doc_id, "--json"], &[], None);
    let pin2 = run_cli(&fx.db_path, &["doc", "pin", &fx.doc_id, "--json"], &[], None);
    assert_eq!(serde_json::from_slice::<Value>(&pin1.stdout).unwrap()["isPinned"], true);
    assert_eq!(serde_json::from_slice::<Value>(&pin2.stdout).unwrap()["isPinned"], true);
    let pin_toggle = run_cli(
        &fx.db_path,
        &["doc", "pin", &fx.doc_id, "--toggle", "--json"],
        &[],
        None,
    );
    assert_eq!(serde_json::from_slice::<Value>(&pin_toggle.stdout).unwrap()["isPinned"], false);

    let bm_note = run_cli(
        &fx.db_path,
        &["doc", "bookmark", &fx.doc_id, "--page", "1", "--note", "Important proof", "--json"],
        &[],
        None,
    );
    assert!(bm_note.status.success(), "{}", String::from_utf8_lossy(&bm_note.stderr));
    let bms = run_cli(&fx.db_path, &["doc", "bookmarks", &fx.doc_id, "--json"], &[], None);
    let bm_arr: Value = serde_json::from_slice(&bms.stdout).unwrap();
    assert_eq!(bm_arr[0]["note"], "Important proof");

    // 6. Silent clamps rejected: excerpt create-rect --page 99 and review due --color 99
    let rect_oob = run_cli(
        &fx.db_path,
        &[
            "excerpt",
            "create-rect",
            &md_doc.id,
            "--page",
            "99",
            "--rect",
            "0.1,0.1,0.2,0.2",
        ],
        &[],
        None,
    );
    assert!(!rect_oob.status.success());
    assert!(
        String::from_utf8_lossy(&rect_oob.stderr).contains("outside document"),
        "expected out-of-bounds page error, got: {}",
        String::from_utf8_lossy(&rect_oob.stderr)
    );
    assert!(!run_cli(&fx.db_path, &["review", "due", "--color", "99"], &[], None)
        .status
        .success());

    // 7. Review parity: create, edit, star, reschedule, deck-rename, membership, deck-delete
    let created_card = run_cli(
        &fx.db_path,
        &[
            "review",
            "create",
            "--studyset",
            &fx.study_id,
            "--deck",
            "ManualDeck",
            "--front-title",
            "Q1",
            "--front-prompt",
            "What is FSRS?",
            "--back",
            "Spaced repetition",
            "--json",
        ],
        &[],
        None,
    );
    assert!(created_card.status.success(), "{}", String::from_utf8_lossy(&created_card.stderr));
    let card_id = serde_json::from_slice::<Value>(&created_card.stdout).unwrap()["id"]
        .as_str()
        .unwrap()
        .to_owned();
    assert!(run_cli(
        &fx.db_path,
        &["review", "edit", &card_id, "--back", "Free Spaced Repetition Scheduler", "--json"],
        &[],
        None,
    )
    .status
    .success());
    assert!(run_cli(&fx.db_path, &["review", "star", &card_id, "--json"], &[], None)
        .status
        .success());
    assert!(run_cli(
        &fx.db_path,
        &["review", "reschedule", &card_id, "--due-today", "--json"],
        &[],
        None,
    )
    .status
    .success());
    assert!(run_cli(
        &fx.db_path,
        &["review", "deck-rename", "--studyset", &fx.study_id, "ManualDeck", "RenamedDeck", "--json"],
        &[],
        None,
    )
    .status
    .success());
    assert!(run_cli(
        &fx.db_path,
        &["review", "membership", "--studyset", &fx.study_id, "--json"],
        &[],
        None,
    )
    .status
    .success());
    assert!(run_cli(
        &fx.db_path,
        &["review", "deck-delete", "--studyset", &fx.study_id, "RenamedDeck", "--json"],
        &[],
        None,
    )
    .status
    .success());

    // 7b. Excerpt update/attach + frame update + link update + review node-add/node-remove
    let ex_created = run_cli(
        &fx.db_path,
        &[
            "excerpt",
            "create",
            "--studyset",
            &fx.study_id,
            "--doc",
            &fx.doc_id,
            "--page",
            "0",
            "--text",
            "Initial excerpt",
            "--add-to-map=false",
            "--json",
        ],
        &[],
        None,
    );
    assert!(ex_created.status.success(), "{}", String::from_utf8_lossy(&ex_created.stderr));
    let ex_id = serde_json::from_slice::<Value>(&ex_created.stdout).unwrap()["id"]
        .as_str()
        .unwrap()
        .to_owned();
    let ex_upd = run_cli(
        &fx.db_path,
        &[
            "excerpt",
            "update",
            &ex_id,
            "--text",
            "Updated excerpt text",
            "--tag-add",
            "Key",
            "--color",
            "3",
            "--json",
        ],
        &[],
        None,
    );
    assert!(ex_upd.status.success(), "{}", String::from_utf8_lossy(&ex_upd.stderr));
    assert_eq!(
        serde_json::from_slice::<Value>(&ex_upd.stdout).unwrap()["text"],
        "Updated excerpt text"
    );
    let ex_att = run_cli(
        &fx.db_path,
        &["excerpt", "attach", &ex_id, "--json"],
        &[],
        None,
    );
    assert!(ex_att.status.success(), "{}", String::from_utf8_lossy(&ex_att.stderr));
    let attached_node_id = serde_json::from_slice::<Value>(&ex_att.stdout).unwrap()["linkedNodeID"]
        .as_str()
        .expect("attached excerpt linkedNodeID")
        .to_owned();

    let n2 = run_cli(
        &fx.db_path,
        &[
            "mindmap",
            "node-create",
            "--studyset",
            &fx.study_id,
            "--title",
            "Second Node",
            "--json",
        ],
        &[],
        None,
    );
    assert!(n2.status.success(), "{}", String::from_utf8_lossy(&n2.stderr));
    let n2_id = serde_json::from_slice::<Value>(&n2.stdout).unwrap()["id"]
        .as_str()
        .unwrap()
        .to_owned();

    let fr_create = run_cli(
        &fx.db_path,
        &[
            "frame",
            "--studyset",
            &fx.study_id,
            "create",
            "--title",
            "Group A",
            "--nodes",
            &attached_node_id,
            "--json",
        ],
        &[],
        None,
    );
    assert!(fr_create.status.success(), "{}", String::from_utf8_lossy(&fr_create.stderr));
    let fr_id = serde_json::from_slice::<Value>(&fr_create.stdout).unwrap()["id"]
        .as_str()
        .unwrap()
        .to_owned();
    let fr_upd = run_cli(
        &fx.db_path,
        &[
            "frame",
            "--studyset",
            &fx.study_id,
            "update",
            &fr_id,
            "--title",
            "Group B",
            "--color",
            "2",
            "--json",
        ],
        &[],
        None,
    );
    assert!(fr_upd.status.success(), "{}", String::from_utf8_lossy(&fr_upd.stderr));
    assert_eq!(
        serde_json::from_slice::<Value>(&fr_upd.stdout).unwrap()["title"],
        "Group B"
    );

    let lk_create = run_cli(
        &fx.db_path,
        &[
            "link",
            "--studyset",
            &fx.study_id,
            "create",
            "--from",
            &attached_node_id,
            "--to",
            &n2_id,
            "--label",
            "relates",
            "--json",
        ],
        &[],
        None,
    );
    assert!(lk_create.status.success(), "{}", String::from_utf8_lossy(&lk_create.stderr));
    let lk_id = serde_json::from_slice::<Value>(&lk_create.stdout).unwrap()["id"]
        .as_str()
        .unwrap()
        .to_owned();
    let lk_upd = run_cli(
        &fx.db_path,
        &[
            "link",
            "--studyset",
            &fx.study_id,
            "update",
            &lk_id,
            "--label",
            "causes",
            "--style",
            "dashed",
            "--json",
        ],
        &[],
        None,
    );
    assert!(lk_upd.status.success(), "{}", String::from_utf8_lossy(&lk_upd.stderr));
    assert_eq!(
        serde_json::from_slice::<Value>(&lk_upd.stdout).unwrap()["label"],
        "causes"
    );

    assert!(run_cli(
        &fx.db_path,
        &[
            "review",
            "node-add",
            "--studyset",
            &fx.study_id,
            "--node",
            &attached_node_id,
            "--deck",
            "NodeDeck",
            "--json",
        ],
        &[],
        None,
    )
    .status
    .success());
    assert!(run_cli(
        &fx.db_path,
        &[
            "review",
            "node-remove",
            "--studyset",
            &fx.study_id,
            "--node",
            &attached_node_id,
            "--deck",
            "NodeDeck",
            "--json",
        ],
        &[],
        None,
    )
    .status
    .success());

    // 8. Selective restore-trash & empty-trash
    assert!(run_cli(&fx.db_path, &["doc", "delete", &fx.doc_id], &[], None).status.success());
    assert!(run_cli(&fx.db_path, &["doc", "delete", &other_doc_id], &[], None).status.success());
    let restore_one = run_cli(
        &fx.db_path,
        &["library", "restore-trash", "--doc", &fx.doc_id, "--json"],
        &[],
        None,
    );
    assert!(restore_one.status.success(), "{}", String::from_utf8_lossy(&restore_one.stderr));
    let purge_other = run_cli(
        &fx.db_path,
        &["library", "empty-trash", "--doc", &other_doc_id, "--json"],
        &[],
        None,
    );
    assert!(purge_other.status.success(), "{}", String::from_utf8_lossy(&purge_other.stderr));
    let purge_val: Value = serde_json::from_slice(&purge_other.stdout).unwrap();
    assert_eq!(purge_val["purgedDocumentCount"], 1);
    assert!(run_cli(&fx.db_path, &["doc", "info", &fx.doc_id, "--json"], &[], None)
        .status
        .success());
}

#[test]
fn r3_scoped_guards_graph_annotations_legacy_updates_and_excerpt_cloze_reconciliation() {
    let fx = setup_fixture();

    // Seed a second document and a folder for Scoped document / folder guard checks.
    let other_doc_path = fx._dir.path().join("other_doc.md");
    std::fs::write(&other_doc_path, "# Other\n\nSecret doc.").unwrap();
    let db = AexusDatabase::open(&fx.db_path).expect("open db");
    let other_doc = AexusDocument::new(
        "Secret Other Doc",
        other_doc_path.to_string_lossy().as_ref(),
        DocumentFormat::Markdown,
        1,
        32,
    );
    db.upsert_document(&other_doc).expect("upsert other doc");
    let folder = aexus_core::models::CategoryFolder::new("Protected Folder", None);
    db.upsert_folder(&folder).expect("upsert folder");
    drop(db);

    // Create allowed-page excerpt (page 0 -> 1-based page 1) and restricted-page excerpt (page 3 -> 1-based page 4)
    let ex_allowed_out = run_cli(
        &fx.db_path,
        &[
            "excerpt",
            "create",
            "--studyset",
            &fx.study_id,
            "--doc",
            &fx.doc_id,
            "--page",
            "0",
            "--text",
            "Allowed alpha beta",
            "--cloze",
            "alpha",
            "--add-to-map=true",
            "--json",
        ],
        &[],
        None,
    );
    assert!(ex_allowed_out.status.success(), "{}", String::from_utf8_lossy(&ex_allowed_out.stderr));
    let ex_allowed: Value = serde_json::from_slice(&ex_allowed_out.stdout).unwrap();
    let ex_allowed_id = ex_allowed["id"].as_str().unwrap().to_owned();
    let allowed_node_id = ex_allowed["linkedNodeID"].as_str().unwrap().to_owned();

    let ex_secret_out = run_cli(
        &fx.db_path,
        &[
            "excerpt",
            "create",
            "--studyset",
            &fx.study_id,
            "--doc",
            &fx.doc_id,
            "--page",
            "3",
            "--text",
            "Restricted secret text",
            "--add-to-map=true",
            "--json",
        ],
        &[],
        None,
    );
    assert!(ex_secret_out.status.success(), "{}", String::from_utf8_lossy(&ex_secret_out.stderr));
    let ex_secret: Value = serde_json::from_slice(&ex_secret_out.stdout).unwrap();
    let secret_node_id = ex_secret["linkedNodeID"].as_str().unwrap().to_owned();

    // 1. excerpt update --text clears/recomputes stale UTF-16 cloze_spans.
    let upd_shift = run_cli(
        &fx.db_path,
        &[
            "excerpt",
            "update",
            &ex_allowed_id,
            "--text",
            "Prefix: Allowed alpha beta",
            "--json",
        ],
        &[],
        None,
    );
    assert!(upd_shift.status.success(), "{}", String::from_utf8_lossy(&upd_shift.stderr));
    let upd_shift_val: Value = serde_json::from_slice(&upd_shift.stdout).unwrap();
    assert_eq!(upd_shift_val["clozeSpans"][0]["location"], 16);
    assert_eq!(upd_shift_val["clozeSpans"][0]["length"], 5);

    let upd_clear = run_cli(
        &fx.db_path,
        &[
            "excerpt",
            "update",
            &ex_allowed_id,
            "--text",
            "Completely rewritten body",
            "--json",
        ],
        &[],
        None,
    );
    assert!(upd_clear.status.success(), "{}", String::from_utf8_lossy(&upd_clear.stderr));
    let upd_clear_val: Value = serde_json::from_slice(&upd_clear.stdout).unwrap();
    assert_eq!(upd_clear_val["clozeSpans"].as_array().unwrap().len(), 0);

    // 2. Create frames & links: one on allowed node, one touching restricted node.
    let fr_allowed = run_cli(
        &fx.db_path,
        &[
            "frame",
            "--studyset",
            &fx.study_id,
            "create",
            "--title",
            "Public Frame",
            "--nodes",
            &allowed_node_id,
            "--json",
        ],
        &[],
        None,
    );
    assert!(fr_allowed.status.success());
    let fr_secret = run_cli(
        &fx.db_path,
        &[
            "frame",
            "--studyset",
            &fx.study_id,
            "create",
            "--title",
            "Secret Frame",
            "--nodes",
            &secret_node_id,
            "--json",
        ],
        &[],
        None,
    );
    assert!(fr_secret.status.success());
    let fr_secret_id = serde_json::from_slice::<Value>(&fr_secret.stdout).unwrap()["id"]
        .as_str()
        .unwrap()
        .to_owned();

    let lk_secret = run_cli(
        &fx.db_path,
        &[
            "link",
            "--studyset",
            &fx.study_id,
            "create",
            "--from",
            &allowed_node_id,
            "--to",
            &secret_node_id,
            "--label",
            "Secret Link",
            "--json",
        ],
        &[],
        None,
    );
    assert!(lk_secret.status.success());
    let lk_secret_id = serde_json::from_slice::<Value>(&lk_secret.stdout).unwrap()["id"]
        .as_str()
        .unwrap()
        .to_owned();

    // 3. Seed an untagged XMind boundary & relationship directly in the workbook and ensure `update` succeeds (no QueryReturnedNoRows).
    let db = AexusDatabase::open(&fx.db_path).expect("open db");
    let (rev, mut wb) = db.load_or_create_workbook(&fx.study_id).unwrap();
    let untagged_b = aexus_mind::Boundary::new(vec![allowed_node_id.clone()], "Raw XMind Frame");
    let untagged_b_id = untagged_b.id.clone();
    wb.sheets[0].boundaries.push(untagged_b);
    let untagged_r = aexus_mind::Relationship::new(&wb.sheets[0].root.id, &allowed_node_id, "Raw Link");
    let untagged_r_id = untagged_r.id.clone();
    wb.sheets[0].relationships.push(untagged_r);
    db.save_study_workbook(&fx.study_id, &wb, Some(rev)).unwrap();
    drop(db);

    let upd_untagged_frame = run_cli(
        &fx.db_path,
        &[
            "frame",
            "--studyset",
            &fx.study_id,
            "update",
            &untagged_b_id,
            "--title",
            "Renamed XMind Frame",
            "--json",
        ],
        &[],
        None,
    );
    assert!(
        upd_untagged_frame.status.success(),
        "updating untagged XMind boundary must not fail with QueryReturnedNoRows: {}",
        String::from_utf8_lossy(&upd_untagged_frame.stderr)
    );
    let upd_untagged_link = run_cli(
        &fx.db_path,
        &[
            "link",
            "--studyset",
            &fx.study_id,
            "update",
            &untagged_r_id,
            "--label",
            "Renamed Raw Link",
            "--json",
        ],
        &[],
        None,
    );
    assert!(
        upd_untagged_link.status.success(),
        "updating untagged XMind relationship must not fail with QueryReturnedNoRows: {}",
        String::from_utf8_lossy(&upd_untagged_link.stderr)
    );

    // 4. Scoped AllowOnly (doc_id, pages 1-2):
    let scoped = AiPermissionPolicy {
        preset: AiPermissionPreset::Scoped,
        page_scope: AiPageScope {
            mode: AiPageScopeMode::AllowOnly,
            ranges: "1-2".into(),
            document_id: Some(fx.doc_id.clone()),
        },
        capabilities: AiCapabilities::all(),
    };
    let scoped_json = serde_json::to_string(&scoped).unwrap();
    let scoped_env = [("AEXUS_AI_POLICY", scoped_json.as_str())];

    // frame list & link list must NEVER leak Secret Frame / Secret Link
    let fl = run_cli(
        &fx.db_path,
        &["frame", "--studyset", &fx.study_id, "list", "--json"],
        &scoped_env,
        None,
    );
    assert!(fl.status.success(), "{}", String::from_utf8_lossy(&fl.stderr));
    let fl_text = String::from_utf8_lossy(&fl.stdout);
    assert!(fl_text.contains("Public Frame"));
    assert!(!fl_text.contains("Secret Frame"));

    let ll = run_cli(
        &fx.db_path,
        &["link", "--studyset", &fx.study_id, "list", "--json"],
        &scoped_env,
        None,
    );
    assert!(ll.status.success(), "{}", String::from_utf8_lossy(&ll.stderr));
    let ll_text = String::from_utf8_lossy(&ll.stdout);
    assert!(!ll_text.contains("Secret Link"));

    // frame/link create/update/delete touching restricted topic must return exit code 3 (POLICY_DENIED)
    for denied in [
        vec!["frame", "--studyset", &fx.study_id, "create", "--title", "Bad", "--nodes", &secret_node_id],
        vec!["frame", "--studyset", &fx.study_id, "update", &fr_secret_id, "--title", "Hacked"],
        vec!["frame", "--studyset", &fx.study_id, "delete", &fr_secret_id],
        vec!["link", "--studyset", &fx.study_id, "create", "--from", &allowed_node_id, "--to", &secret_node_id],
        vec!["link", "--studyset", &fx.study_id, "update", &lk_secret_id, "--label", "Hacked"],
        vec!["link", "--studyset", &fx.study_id, "delete", &lk_secret_id],
        vec!["doc", "info", &other_doc.id],
        vec!["study", "delete", &fx.study_id],
        vec!["study", "detach-doc", &fx.study_id, "--doc", &fx.doc_id],
        vec!["folder", "delete", &folder.id],
        vec!["review", "create", "--studyset", &fx.study_id, "--front-title", "Manual"],
        vec![
            "excerpt",
            "create",
            "--studyset",
            &fx.study_id,
            "--doc",
            &fx.doc_id,
            "--page",
            "0",
            "--text",
            "Sneaky child",
            "--parent",
            &secret_node_id,
        ],
    ] {
        let out = run_cli(&fx.db_path, &denied, &scoped_env, None);
        assert_eq!(
            out.status.code(),
            Some(3),
            "expected POLICY_DENIED (3) for {denied:?}, got {:?}, stderr={}",
            out.status.code(),
            String::from_utf8_lossy(&out.stderr)
        );
    }

    // excerpt attach --parent pointing to restricted node must also be POLICY_DENIED
    let unattached = run_cli(
        &fx.db_path,
        &[
            "excerpt",
            "create",
            "--studyset",
            &fx.study_id,
            "--doc",
            &fx.doc_id,
            "--page",
            "0",
            "--text",
            "Unattached allowed",
            "--add-to-map=false",
            "--json",
        ],
        &scoped_env,
        None,
    );
    assert!(unattached.status.success(), "{}", String::from_utf8_lossy(&unattached.stderr));
    let unattached_id = serde_json::from_slice::<Value>(&unattached.stdout).unwrap()["id"]
        .as_str()
        .unwrap()
        .to_owned();
    let attach_secret = run_cli(
        &fx.db_path,
        &["excerpt", "attach", &unattached_id, "--parent", &secret_node_id],
        &scoped_env,
        None,
    );
    assert_eq!(attach_secret.status.code(), Some(3));

    // excerpt: true, mindmap: false denies excerpt attach & --add-to-map=true
    let excerpt_only = AiPermissionPolicy {
        preset: AiPermissionPreset::Custom,
        page_scope: AiPageScope::default(),
        capabilities: AiCapabilities {
            read: true,
            excerpt: true,
            outline: false,
            mindmap: false,
            studyset: false,
        },
    };
    let ex_only_json = serde_json::to_string(&excerpt_only).unwrap();
    let ex_only_env = [("AEXUS_AI_POLICY", ex_only_json.as_str())];
    assert_eq!(
        run_cli(&fx.db_path, &["excerpt", "attach", &unattached_id], &ex_only_env, None)
            .status
            .code(),
        Some(3)
    );
    assert_eq!(
        run_cli(
            &fx.db_path,
            &[
                "excerpt",
                "create",
                "--studyset",
                &fx.study_id,
                "--doc",
                &fx.doc_id,
                "--page",
                "0",
                "--text",
                "No map cap",
                "--add-to-map=true",
            ],
            &ex_only_env,
            None,
        )
        .status
        .code(),
        Some(3)
    );
    // Plain excerpt create without --add-to-map succeeds and does NOT create a linked mindmap node
    let plain_ex = run_cli(
        &fx.db_path,
        &[
            "excerpt",
            "create",
            "--studyset",
            &fx.study_id,
            "--doc",
            &fx.doc_id,
            "--page",
            "0",
            "--text",
            "Excerpt only no map node",
            "--json",
        ],
        &ex_only_env,
        None,
    );
    assert!(plain_ex.status.success(), "{}", String::from_utf8_lossy(&plain_ex.stderr));
    let plain_val: Value = serde_json::from_slice(&plain_ex.stdout).unwrap();
    assert!(
        plain_val.get("linkedNodeID").is_none() || plain_val["linkedNodeID"].is_null(),
        "mindmap:false must not auto-attach excerpt to mind map"
    );
}
