use super::archive::{archive_names, directory_archive, read_zip_json};
use super::manifest::{array, hash, string, valid_name};
use anyhow::{ensure, Context, Result};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::collections::{BTreeMap, BTreeSet};
use std::fs::{self, File};
use std::io;
use std::path::Path;
use zip::ZipArchive;

type Members = BTreeMap<String, String>;

fn declared(v: &Value, k: &str) -> Result<u64> {
    v[k].as_u64().with_context(|| format!("包清单缺少计数 {k}"))
}

fn match_hash(hashes: &Members, name: &str, expected: &str) -> Result<()> {
    ensure!(
        hashes.get(name).is_some_and(|actual| actual == expected),
        "包成员缺失或摘要不符 {name}"
    );
    Ok(())
}

fn check_index(index: &Value, owner: &Value, hashes: &Members, native: bool) -> Result<()> {
    ensure!(
        index["formatVersion"] == 1 && index["owner"] == *owner,
        "版本索引归属错误"
    );
    for v in index["versions"].as_array().context("缺少版本列表")? {
        let info = &v["info"];
        string(info, "id")?;
        if native {
            ensure!(info["owner"] == *owner, "版本归属错误");
            let records = v["records"].as_object().context("缺少版本记录")?;
            let assets = v["assets"].as_object().context("缺少版本资产")?;
            ensure!(
                declared(info, "recordCount")? == records.len() as u64
                    && declared(info, "assetCount")? == assets.len() as u64,
                "版本记录数错误"
            );
            let mut fingerprint =
                json!({"owner":owner,"title":info["title"],"records":records,"assets":assets});
            if let Some(rev) = info.get("sourceRevisionSHA256").filter(|v| !v.is_null()) {
                fingerprint["sourceRevisionSHA256"] = rev.clone();
            }
            fingerprint.sort_all_objects();
            ensure!(
                hash(&serde_json::to_vec(&fingerprint)?) == string(info, "digest")?,
                "版本清单摘要错误"
            );
            for h in v["records"]
                .as_object()
                .context("缺少版本记录")?
                .values()
                .chain(
                    v["assets"]
                        .as_object()
                        .context("缺少版本资产")?
                        .values()
                        .map(|a| &a["hash"]),
                )
            {
                let digest = h.as_str().context("无效版本对象摘要")?;
                match_hash(hashes, &format!("History/Objects/{digest}"), digest)?;
            }
        } else {
            ensure!(
                info["ownerKind"] == owner["kind"]
                    && (info["ownerID"] == owner["id"] || info["ownerId"] == owner["id"]),
                "版本归属错误"
            );
            for r in v["refs"].as_array().context("缺少版本引用")? {
                let digest = string(r, "hash")?;
                match_hash(hashes, &format!("History/Objects/{digest}"), digest)?;
            }
        }
    }
    Ok(())
}

fn check_history(zip: &mut ZipArchive<File>, hashes: &Members, owner: &Value) -> Result<()> {
    for (name, native) in [
        ("History/index.json", true),
        ("History/cross-index.json", false),
    ] {
        if hashes.contains_key(name) {
            check_index(&read_zip_json(zip, name)?.0, owner, hashes, native)?;
        }
    }
    Ok(())
}

fn study(zip: &mut ZipArchive<File>, hashes: &Members, report: &mut Value) -> Result<()> {
    let m = read_zip_json(zip, "manifest.json")?.0;
    let (study, _) = read_zip_json(zip, "studyset.json")?;
    ensure!(
        m["schema"] == "com.aexus.reader.pkg.v1"
            && m["formatVersion"] == 1
            && study["formatVersion"] == 1,
        "不支持的学习集包"
    );
    let id = string(&m, "studySetID")?;
    ensure!(
        string(&study["studySet"], "id")? == id && m["studySetTitle"] == study["studySet"]["title"],
        "学习集身份不一致"
    );
    match_hash(hashes, "studyset.json", string(&m, "payloadSHA256")?)?;
    if m.get("crossPayloadSHA256").is_some() || hashes.contains_key("studyset-cross.json") {
        match_hash(
            hashes,
            "studyset-cross.json",
            string(&m, "crossPayloadSHA256")?,
        )?;
        let cross = read_zip_json(zip, "studyset-cross.json")?.0;
        ensure!(
            cross["studySet"]["id"] == id && cross["formatVersion"] == 1,
            "跨端扩展与学习集不一致"
        );
    }
    for (key, field) in [
        ("documents", "documentCount"),
        ("annotations", "annotationCount"),
        ("excerpts", "excerptCount"),
        ("nodes", "nodeCount"),
        ("frames", "frameCount"),
        ("crossLinks", "crossLinkCount"),
        ("flashcards", "flashcardCount"),
        ("reviewLogs", "reviewLogCount"),
    ] {
        ensure!(
            array(&study, key)?.len() as u64 == declared(&m, field)?,
            "学习包计数不一致 {field}"
        );
    }
    if let Some(entries) = m.get("assetSHA256ByRelativePath").filter(|v| !v.is_null()) {
        let entries = entries.as_object().context("无效资产哈希清单")?;
        for (f, h) in entries {
            match_hash(hashes, f, h.as_str().context("无效资产摘要")?)?;
        }
        ensure!(
            hashes
                .keys()
                .filter(|f| f.starts_with("Media/")
                    || f.starts_with("Documents/")
                    || f.starts_with("History/"))
                .all(|f| entries.contains_key(f)),
            "存在未声明的资产"
        );
    }
    let directories = m["bundledDocumentPackages"].as_object();
    if let Some(dirs) = directories {
        for (dir, entries) in dirs {
            ensure!(
                valid_name(dir) && dir.starts_with("Documents/"),
                "文档目录名无效"
            );
            let entries = entries
                .as_array()
                .context("文档目录成员清单无效")?
                .iter()
                .map(|v| v.as_str().context("文档目录成员名无效"))
                .collect::<Result<BTreeSet<_>>>()?;
            let prefix = format!("{dir}/");
            let actual = hashes
                .keys()
                .filter(|n| n.starts_with(&prefix))
                .map(String::as_str)
                .collect::<BTreeSet<_>>();
            ensure!(actual == entries, "文档目录清单与实际不一致 {dir}");
        }
    }
    for field in [
        "mediaFiles",
        "bundledDocuments",
        "bundledOriginalDocuments",
        "bundledVirtualPDFBases",
    ] {
        if let Some(entries) = m.get(field).filter(|v| !v.is_null()) {
            for name in entries.as_object().context("无效包成员清单")?.values() {
                let name = name.as_str().context("无效包成员名")?;
                ensure!(
                    hashes.contains_key(name) || directories.is_some_and(|d| d.contains_key(name)),
                    "缺少包成员 {name}"
                );
            }
        }
    }
    if let Some(h) = m["versionHistoryPath"].as_str() {
        ensure!(
            h == "History/index.json" && hashes.contains_key(h),
            "版本历史索引缺失"
        );
    }
    check_history(zip, hashes, &json!({"kind":"study","id":id}))?;
    report["studySetTitle"] = m["studySetTitle"].clone();
    report["nodeCount"] = m["nodeCount"].clone();
    report["excerptCount"] = m["excerptCount"].clone();
    report["cardCount"] = m["flashcardCount"].clone();
    report["revlogCount"] = m["reviewLogCount"].clone();
    report["mediaFileCount"] = json!(m["mediaFiles"].as_object().context("缺少媒体清单")?.len());
    Ok(())
}

fn document(zip: &mut ZipArchive<File>, hashes: &Members, report: &mut Value) -> Result<()> {
    let manifest = read_zip_json(zip, "manifest.json")?.0;
    let desc = read_zip_json(zip, "document.json")?.0;
    ensure!(
        manifest["schema"] == "com.aexus.reader.document-notebook.v1"
            && desc["owner"]["kind"] == "document",
        "文档包清单格式错误"
    );
    match_hash(hashes, "document.json", string(&manifest, "payloadSHA256")?)?;
    let owner = &desc["owner"];
    string(owner, "id")?;
    for (field, name) in [
        ("currentIndexHash", "Notebook/current.json"),
        ("historyIndexHash", "History/index.json"),
        ("crossHistoryIndexHash", "History/cross-index.json"),
    ] {
        if field == "currentIndexHash" || hashes.contains_key(name) || desc[field].is_string() {
            match_hash(hashes, name, string(&desc, field)?)?;
        }
    }
    let index = read_zip_json(zip, "Notebook/current.json")?.0;
    check_index(&index, owner, hashes, true)?;
    check_history(zip, hashes, owner)?;
    let versions = array(&index, "versions")?;
    ensure!(versions.len() == 1, "文档包应含单个当前快照");
    let v = &versions[0];
    let records = v["records"].as_object().context("缺少文档记录")?;
    ensure!(
        records.contains_key("document") && records.contains_key("format"),
        "缺少当前文档记录"
    );
    let mut ids = BTreeSet::new();
    for d in desc["documents"].as_array().context("文档包缺少文档清单")? {
        ensure!(ids.insert(string(&d["document"], "id")?), "重复文档标识");
        for role in ["reading", "original", "base"] {
            if let Some(src) = d.get(role).filter(|s| !s.is_null()) {
                let name = string(src, "name")?;
                ensure!(valid_name(name) && !name.contains('/'), "非法源文件名");
                let dir = src["directory"].as_bool().context("源文件类型无效")?;
                let members = src["members"].as_object().context("源成员清单无效")?;
                ensure!(
                    dir || members.len() == 1 && members.contains_key(""),
                    "源文件清单无效"
                );
                for (rel, h) in members {
                    ensure!(!dir || valid_name(rel), "源目录成员名无效");
                    let h = h.as_str().context("无效源文件摘要")?;
                    match_hash(hashes, &format!("History/Objects/{h}"), h)?;
                }
            }
        }
    }
    ensure!(ids.contains(string(owner, "id")?), "缺少包所属文档");
    report["documentTitle"] = v["info"]["title"].clone();
    report["excerptCount"] = json!(records
        .keys()
        .filter(|k| k.starts_with("excerpt:") || k.starts_with("excerpt/"))
        .count());
    report["mediaFileCount"] = json!(v["assets"].as_object().context("无效媒体清单")?.len());
    Ok(())
}

fn anki(path: &Path, hashes: &Members) -> Result<Value> {
    ensure!(hashes.contains_key("media"), "牌组缺少 media");
    let a = crate::anki_import::open_collection(path)?;
    let scalar = |sql: &str| -> Result<i64> { Ok(a.conn.query_row(sql, [], |r| r.get(0))?) };
    let check: String = a.conn.query_row("PRAGMA quick_check", [], |r| r.get(0))?;
    ensure!(
        check == "ok" && scalar("SELECT count(*) FROM col")? == 1,
        "牌组数据库损坏"
    );
    ensure!(
        scalar("SELECT count(*) FROM cards c LEFT JOIN notes n ON n.id=c.nid WHERE n.id IS NULL")?
            == 0,
        "牌组包含失去笔记的卡片"
    );
    let raw: String = a
        .conn
        .query_row("SELECT decks FROM col", [], |r| r.get(0))?;
    let decks: BTreeMap<String, Value> = serde_json::from_str(&raw)?;
    let deck = decks
        .iter()
        .filter_map(|(id, d)| Some((id, d["name"].as_str()?)))
        .filter(|(_, s)| !s.is_empty())
        .min_by_key(|(id, name)| (*id == "1" || *name == "Default", *id))
        .map(|(_, s)| s)
        .unwrap_or("Default");
    Ok(
        json!({"deckName":deck,"nodeCount":scalar("SELECT count(*) FROM notes")?,"cardCount":scalar("SELECT count(*) FROM cards")?,
        "clozeCardCount":scalar("SELECT count(*) FROM cards c JOIN notes n ON n.id=c.nid WHERE n.mid=1709880101002 OR n.flds LIKE '%{{c%::%'")?,
        "mediaFileCount":a.media.len(),"revlogCount":scalar("SELECT count(*) FROM revlog")?}),
    )
}

pub fn verify_export_package(path: &Path) -> Result<Value> {
    // All readers use one private snapshot, even if another process replaces the input.
    let dir = fs::symlink_metadata(path)?.is_dir();
    let mut snapshot = if dir {
        directory_archive(path)?
    } else {
        tempfile::NamedTempFile::new()?
    };
    let archive_size = if dir {
        0
    } else {
        io::copy(&mut File::open(path)?, snapshot.as_file_mut())?
    };
    let mut zip = ZipArchive::new(snapshot.reopen()?)?;
    let names = archive_names(&mut zip)?;
    let mut hashes = BTreeMap::new();
    let mut size = 0_u64;
    for name in &names {
        let mut f = zip.by_name(name)?;
        let mut h = Sha256::new();
        let n = io::copy(&mut f, &mut h)?;
        ensure!(f.size() == n, "成员大小不符 {name}");
        size = size.checked_add(n).context("成员总长度溢出")?;
        let h = hex::encode(h.finalize());
        if let Some(declared) = name.strip_prefix("History/Objects/") {
            ensure!(declared == h, "历史对象损坏 {name}");
        }
        hashes.insert(name.clone(), h);
    }
    let op = names.contains("opkg-manifest.json");
    let study_pkg = names.contains("studyset.json");
    let document_pkg = names.contains("document.json");
    let has_anki = names.contains("collection.anki2") || names.contains("collection.anki21");
    let kind = if op {
        "opkg"
    } else if study_pkg || document_pkg {
        "marginpkg"
    } else if has_anki {
        "apkg"
    } else {
        anyhow::bail!("无法识别的导出包");
    };
    if let Some(ext) = path
        .extension()
        .and_then(|s| s.to_str())
        .map(str::to_ascii_lowercase)
    {
        if matches!(ext.as_str(), "opkg" | "apkg" | "marginpkg") {
            ensure!(kind == ext, "包内容与扩展名不一致");
        }
    }
    ensure!(
        !(study_pkg && document_pkg) && (!op || (study_pkg && has_anki)),
        "学习包的组成不完整"
    );
    let mut report = json!({"ok":true,"packageType":kind,"path":path,"sizeBytes":if dir{size}else{archive_size},
        "studySetTitle":null,"deckName":null,"nodeCount":0,"excerptCount":0,"cardCount":0,"clozeCardCount":0,"mediaFileCount":0,"revlogCount":0});
    if study_pkg {
        study(&mut zip, &hashes, &mut report)?;
    }
    if document_pkg {
        document(&mut zip, &hashes, &mut report)?;
    }
    if has_anki {
        let counts = anki(snapshot.path(), &hashes)?;
        if op && hashes.contains_key("flashcards.apkg") {
            let mut nested = tempfile::NamedTempFile::new()?;
            io::copy(&mut zip.by_name("flashcards.apkg")?, nested.as_file_mut())?;
            let mut archive = ZipArchive::new(nested.reopen()?)?;
            let members = archive_names(&mut archive)?;
            let outer: BTreeSet<_> = hashes
                .keys()
                .filter(|n| {
                    matches!(
                        n.as_str(),
                        "collection.anki2" | "collection.anki21" | "media"
                    ) || n.bytes().all(|b| b.is_ascii_digit())
                })
                .cloned()
                .collect();
            ensure!(outer.is_subset(&members), "内嵌牌组成员缺失");
            for key in members {
                let mut digest = Sha256::new();
                io::copy(&mut archive.by_name(&key)?, &mut digest)?;
                if outer.contains(&key) {
                    match_hash(&hashes, &key, &hex::encode(digest.finalize()))?;
                }
            }
        }
        if op {
            let m = read_zip_json(&mut zip, "opkg-manifest.json")?.0;
            let study = read_zip_json(&mut zip, "manifest.json")?.0;
            ensure!(
                m["packageFormat"] == "aexus-opkg"
                    && m["formatVersion"] == 1
                    && m["studySetID"] == study["studySetID"]
                    && m["studySetTitle"] == study["studySetTitle"],
                "OPKG 学习集身份不一致"
            );
            for (key, expected) in [
                ("nodeCount", &report["nodeCount"]),
                ("excerptCount", &report["excerptCount"]),
                ("flashcardCount", &report["cardCount"]),
                ("ankiCardCount", &counts["cardCount"]),
            ] {
                ensure!(&m[key] == expected, "OPKG 实际计数不一致 {key}");
            }
            let media = declared(&m, "mediaFileCount")?;
            let anki_media = declared(&counts, "mediaFileCount")?;
            ensure!(
                media == anki_media
                    || media == anki_media.max(declared(&report, "mediaFileCount")?),
                "OPKG 媒体数量不一致"
            );
            ensure!(
                declared(&m, "revlogCount")?
                    == declared(&counts, "revlogCount")?.max(declared(&report, "revlogCount")?),
                "OPKG 复习记录数量不一致"
            );
            report["mediaFileCount"] = json!(media);
            report["deckName"] = json!(string(&m, "deckName")?);
            report["revlogCount"] = counts["revlogCount"].clone();
            report["clozeCardCount"] = counts["clozeCardCount"].clone();
            if report["cardCount"] == 0 {
                report["cardCount"] = counts["cardCount"].clone();
            }
        } else {
            report
                .as_object_mut()
                .context("报告格式错误")?
                .extend(counts.as_object().context("牌组统计格式错误")?.clone());
        }
    }
    Ok(report)
}
