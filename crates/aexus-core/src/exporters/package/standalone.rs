use super::*;
use base64::engine::general_purpose::URL_SAFE_NO_PAD;

pub(super) fn fingerprint(path: &Path) -> Result<Value> {
    let meta = fs::symlink_metadata(path)?;
    ensure!(!meta.file_type().is_symlink(), "源文件为符号链接");
    if meta.is_file() {
        return Ok(json!({"size":meta.len(),"sha256":digest_file(path)?}));
    }
    ensure!(meta.is_dir(), "源文件类型无效");
    let mut members = BTreeMap::new();
    let mut size = 0u64;
    for entry in walkdir::WalkDir::new(path).min_depth(1) {
        let e = entry?;
        ensure!(!e.file_type().is_symlink(), "文档包含外部链接");
        if e.file_type().is_dir() {
            continue;
        }
        ensure!(e.file_type().is_file(), "未知文档包成员");
        let key = e
            .path()
            .strip_prefix(path)?
            .to_str()
            .context("无法交换非 UTF-8 路径")?
            .replace(std::path::MAIN_SEPARATOR, "/");
        ensure!(valid_name(&key), "无效的文档成员路径");
        size = size
            .checked_add(e.metadata()?.len())
            .context("源文档过大")?;
        members.insert(key, digest_file(e.path())?);
    }
    Ok(json!({"size":size,"sha256":hash(&serde_json::to_vec(&members)?),"directory":true}))
}

pub(super) fn resolve_references(
    conn: &Connection,
    bundle: &Value,
    manifest: &Value,
) -> Result<BTreeMap<String, String>> {
    let mut wanted = BTreeMap::<String, (String, String, Value)>::new();
    if let Some(refs) = manifest["crossSourceReferences"].as_object() {
        for (name, desc) in refs {
            ensure!(
                valid_name(name) && name.starts_with("SourceRefs/"),
                "无效的原文引用"
            );
            wanted.insert(
                name.clone(),
                (
                    string(desc, "kind")?.into(),
                    string(desc, "format")?.into(),
                    desc["fingerprint"].clone(),
                ),
            );
        }
    }
    for doc in array(bundle, "documents")? {
        let id = string(doc, "id")?;
        if let Some(sig) = manifest["readingFingerprints"].get(id) {
            let name = string(doc, "filePath")?;
            wanted.entry(name.into()).or_insert_with(|| {
                (
                    "reading".into(),
                    doc["format"].as_str().unwrap_or("").into(),
                    sig.clone(),
                )
            });
        }
    }
    let mut found = BTreeMap::new();
    if wanted.is_empty() {
        return Ok(found);
    }
    let mut q = conn.prepare("SELECT payload_json FROM documents ORDER BY is_trashed,id")?;
    let mut candidates = Vec::new();
    for r in q.query_map([], |r| r.get::<_, String>(0))? {
        candidates.push(serde_json::from_str::<Value>(&r?)?);
    }
    let mut cache = BTreeMap::<PathBuf, Value>::new();
    for (name, (role, format, signature)) in wanted {
        let hash = string(&signature, "sha256")?;
        ensure!(
            hash.len() == 64 && hash.bytes().all(|b| b.is_ascii_hexdigit()),
            "源文件指纹无效"
        );
        let len = signature["size"].as_u64().context("源文件指纹大小无效")?;
        for doc in &candidates {
            if doc["format"] != format {
                continue;
            }
            let keys = match role.as_str() {
                "reading" => ["/filePath", "/originalFilePath"],
                "original" => ["/originalFilePath", "/filePath"],
                "base" => ["/virtualPDF/basePDFPath", "/filePath"],
                _ => return Err(anyhow!("未知源文件角色")),
            };
            for key in keys {
                let Some(raw) = doc.pointer(key).and_then(Value::as_str) else {
                    continue;
                };
                let path = Path::new(raw);
                if !cache.contains_key(path) {
                    let Ok(m) = fs::symlink_metadata(path) else {
                        continue;
                    };
                    if m.is_file() && m.len() != len {
                        continue;
                    }
                    if let Ok(fp) = fingerprint(path) {
                        cache.insert(path.to_owned(), fp);
                    }
                }
                if cache.get(path) == Some(&signature) {
                    found.insert(name.clone(), raw.into());
                    break;
                }
            }
            if found.contains_key(&name) {
                break;
            }
        }
        ensure!(
            found.contains_key(&name),
            "资料库找不到匹配指纹的源文件，请先导入原文或选择含源文件的包"
        );
    }
    Ok(found)
}

fn key(kind: &str, id: &str) -> String {
    format!("{kind}/{}", URL_SAFE_NO_PAD.encode(id))
}
fn canonical(mut v: Value) -> Result<Vec<u8>> {
    v.sort_all_objects();
    Ok(serde_json::to_vec(&v)?)
}
fn setting(conn: &Connection, k: &str) -> Result<Option<String>> {
    Ok(conn
        .query_row("SELECT value FROM app_kv WHERE key=?", [k], |r| r.get(0))
        .optional()?)
}
fn snapshot(
    c: &Connection,
    id: &str,
    with_history: bool,
) -> Result<(Value, BTreeMap<String, Vec<u8>>)> {
    let doc = json_rows(
        c,
        "SELECT payload_json FROM documents WHERE id=? AND is_trashed=0",
        id,
    )?
    .pop()
    .context("文档不存在")?;
    let mut notes = BTreeMap::new();
    for p in doc["bookmarks"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(Value::as_i64)
    {
        if let Some(value) = setting(c, &format!("bookmark_note.{id}.{p}"))? {
            notes.insert(p.to_string(), value);
        }
    }
    let toc = |prefix: &str| -> Result<Option<Value>> {
        Ok(setting(c, &format!("{prefix}{id}"))?
            .map(|s| serde_json::from_str(&s))
            .transpose()?)
    };
    let mut bundle = json!({"note":{"bookmarks":doc.get("bookmarks").cloned().unwrap_or_else(||json!([])),"bookmarkNotes":notes,"customTOC":toc("custom_toc.")?,"virtualTOC":toc("virtual_toc.v1.")?,"layers":doc["inkLayers"],"folds":doc["pdfReadingFolds"]}});
    let mut native = Vec::new();
    for (k, t) in [
        ("excerpts", "excerpts"),
        ("annotations", "page_annotations"),
        ("pdfExtendedNotes", "pdf_extended_notes"),
    ] {
        bundle[k]=json!(json_rows(c,&format!("SELECT payload_json FROM {t} WHERE study_set_id='' AND document_id=? AND payload_json IS NOT NULL ORDER BY id"),id)?);
        native.extend(json_rows(c,&format!("SELECT json_object('collection','{k}','rowID',r.id) FROM {t} r JOIN native_geometry g ON g.table_name='{t}' AND g.row_id=r.id WHERE r.study_set_id='' AND r.document_id=?"),id)?);
    }
    bundle["nativeGeometryPending"] = json!(native);
    let mut pages=json_rows(c,"SELECT json_object('source',source_doc,'sourcePage',source_page,'destination',destination_doc,'destinationPage',destination_page,'occurrence',occurrence_id,'scope',study_set_id,'filters',json(filters_json)) FROM virtual_excerpt_pages WHERE study_set_id='' AND destination_doc=? ORDER BY occurrence_id",id)?;
    for p in &mut pages {
        if let Some(fs) = p["filters"].as_array_mut() {
            for filter in fs {
                if let Some(value) = filter.as_object_mut().and_then(|v| v.remove("excerptIDs")) {
                    filter["ids"] = value;
                }
            }
        }
    }
    let members=json_rows(c,"SELECT json_object('excerptID',excerpt_id,'groupID',group_id,'studySetID',study_set_id,'documentID',document_id,'pageIndex',page_index,'isOrigin',json(CASE is_origin WHEN 1 THEN 'true' ELSE 'false' END),'linkedNodeID',nullif(linked_node_id,'')) FROM virtual_excerpt_members WHERE study_set_id='' AND document_id=? ORDER BY excerpt_id",id)?;
    let mut deps = BTreeSet::from([id.to_owned()]);
    ids_in(&bundle, &mut deps);
    for p in &pages {
        deps.insert(string(p, "source")?.into());
        deps.insert(string(p, "destination")?.into());
    }
    bundle["virtual-links"] = json!({"pages":pages,"members":members});
    let mut hist = BTreeMap::new();
    if with_history {
        hist = capture_history(c, id, "document")?;
        if let Some(b) = hist.get("History/index.json") {
            let index: Value = serde_json::from_slice(b)?;
            for item in array(&index, "versions")? {
                if let Some(refs) = item["records"].as_object() {
                    for (name, h) in refs {
                        if name.starts_with("document-ref/") {
                            let h = h.as_str().context("版本对象键无效")?;
                            let data = hist
                                .get(&format!("History/Objects/{h}"))
                                .context("版本来源缺失")?;
                            let row: Value = serde_json::from_slice(data)?;
                            deps.insert(string(&row, "id")?.into());
                        }
                    }
                }
            }
        }
    }
    let mut docs = BTreeMap::new();
    let mut pending = Vec::from_iter(deps);
    while let Some(d) = pending.pop() {
        if docs.contains_key(&d) {
            continue;
        }
        let row = json_rows(c, "SELECT payload_json FROM documents WHERE id=?", &d)?
            .pop()
            .with_context(|| format!("缺少引用文档 {d}"))?;
        let mut more = BTreeSet::new();
        if let Some(layout) = row.get("virtualPDF") {
            ids_in(layout, &mut more);
        }
        pending.extend(more);
        docs.insert(d, row);
    }
    bundle["documents"] = json!(docs.into_values().collect::<Vec<_>>());
    Ok((bundle, hist))
}

struct Objects {
    bytes: BTreeMap<String, Vec<u8>>,
    files: BTreeMap<String, PathBuf>,
    protected: BTreeSet<PathBuf>,
}
impl Objects {
    fn put(&mut self, bytes: Vec<u8>) -> String {
        let h = hash(&bytes);
        self.bytes
            .entry(format!("History/Objects/{h}"))
            .or_insert(bytes);
        h
    }
    fn file(&mut self, p: &Path) -> Result<(String, u64)> {
        ensure!(
            fs::symlink_metadata(p)?.is_file(),
            "文档资产不是普通文件 {}",
            p.display()
        );
        let real = p.canonicalize()?;
        self.protected.insert(real.clone());
        let len = real.metadata()?.len();
        let h = digest_file(&real)?;
        self.files
            .entry(format!("History/Objects/{h}"))
            .or_insert(real);
        Ok((h, len))
    }
    fn source(&mut self, p: &Path) -> Result<Value> {
        let name = p
            .file_name()
            .and_then(|s| s.to_str())
            .context("源文件无名称")?;
        ensure!(valid_name(name), "不能跨平台还原的源文件名 {name}");
        let m = fs::symlink_metadata(p)?;
        let mut mem = BTreeMap::new();
        if m.is_dir() {
            self.protected.insert(p.canonicalize()?);
            for x in walkdir::WalkDir::new(p).min_depth(1) {
                let e = x?;
                ensure!(!e.file_type().is_symlink(), "源目录含符号链接");
                if e.file_type().is_dir() {
                    continue;
                }
                let tail = e
                    .path()
                    .strip_prefix(p)?
                    .to_str()
                    .context("不能还原的路径名")?
                    .replace(std::path::MAIN_SEPARATOR, "/");
                ensure!(valid_name(&tail), "无效成员名");
                mem.insert(tail, self.file(e.path())?.0);
            }
        } else {
            mem.insert(String::new(), self.file(p)?.0);
        }
        Ok(json!({"name":name,"directory":m.is_dir(),"members":mem}))
    }
}
fn swift_dates(v: &mut Value) {
    match v {
        Value::Array(xs) => {
            for x in xs {
                swift_dates(x)
            }
        }
        Value::Object(m) => {
            for (k, x) in m {
                if matches!(
                    k.as_str(),
                    "createdAt"
                        | "updatedAt"
                        | "lastOpenedAt"
                        | "lastReviewedAt"
                        | "dueAt"
                        | "reviewedAt"
                ) {
                    if let Some(ms) = x.as_f64() {
                        *x = json!(ms / 1000.0 - 978307200.0);
                    }
                } else {
                    swift_dates(x);
                }
            }
        }
        _ => (),
    }
}
fn record_docs(doc: &Value, root: &Path) -> Result<Value> {
    let locator = |path: &str| {
        let p = Path::new(path);
        for (folder, label) in [("ManagedDocuments", "managed:"), ("Media", "media:")] {
            if let Ok(rel) = p.strip_prefix(root.join(folder)) {
                return format!(
                    "{label}{}",
                    rel.to_string_lossy()
                        .replace(std::path::MAIN_SEPARATOR, "/")
                );
            }
        }
        format!("file:{path}")
    };
    let mut out = json!({"id":doc["id"],"title":doc["title"],"format":doc["format"],"pageCount":doc["pageCount"],"file":locator(string(doc,"filePath")?),"mediaInfo":doc["mediaInfo"]});
    for (pointer, name) in [
        ("/originalFilePath", "original"),
        ("/virtualPDF/basePDFPath", "base"),
    ] {
        if let Some(p) = doc.pointer(pointer).and_then(Value::as_str) {
            out[name] = json!(locator(p));
        }
    }
    if let Some(pages) = doc.pointer("/virtualPDF/pages").and_then(Value::as_array) {
        out["occurrences"]=json!(pages.iter().map(|p|json!({"id":p["id"],"documentID":p["documentID"],"pageIndex":p["pageIndex"],"selection":p["sourceSelection"],"sourceOccurrence":p["sourceOccurrenceID"],"recovered":p["recoveredSourceNotes"],"recoveredFolds":p["recoveredFoldIDs"]})).collect::<Vec<_>>());
    }
    Ok(out)
}
pub(super) fn export(
    db: &AexusDatabase,
    id: &str,
    with_docs: bool,
    with_history: bool,
    out: &Path,
) -> Result<()> {
    let (original, hist) = db.with_conn(|c| {
        let tx = c.transaction()?;
        let captured = snapshot(&tx, id, with_history)?;
        tx.commit()?;
        Ok(captured)
    })?;
    let mut bundle = original.clone();
    native_geometry(&mut bundle, &original)?;
    let mut objects = Objects {
        bytes: hist,
        files: BTreeMap::new(),
        protected: BTreeSet::new(),
    };
    let mut records = BTreeMap::new();
    let mut assets = BTreeMap::new();
    let mut size = 0u64;
    let mut docs = Vec::new();
    let mut title = None;
    for doc in array(&bundle, "documents")? {
        let d = string(doc, "id")?;
        if d == id {
            title = Some(string(doc, "title")?.to_owned());
        }
        let data = canonical(record_docs(doc, &db.storage_root())?)?;
        size += data.len() as u64;
        records.insert(key("document-ref", d), objects.put(data));
        let mut clean = doc.clone();
        let m = clean.as_object_mut().context("文档数据无效")?;
        for name in [
            "inkLayers",
            "pdfReadingFolds",
            "lastOpenedAt",
            "coverImagePath",
            "mediaPositionMilliseconds",
            "folderID",
        ] {
            m.remove(name);
        }
        clean["currentPage"] = 0.into();
        clean["readingProgress"] = 0.into();
        clean["bookmarks"] = json!([]);
        let mut desc = json!({});
        for (pointer, role) in [
            ("/filePath", "reading"),
            ("/originalFilePath", "original"),
            ("/virtualPDF/basePDFPath", "base"),
        ] {
            if let Some(raw) = doc
                .pointer(pointer)
                .and_then(Value::as_str)
                .filter(|s| !s.is_empty())
            {
                let path = Path::new(raw);
                if path.exists() {
                    objects.protected.insert(path.canonicalize()?);
                }
                if with_docs {
                    let f = objects.source(path)?;
                    *clean.pointer_mut(pointer).context("文档路径缺失")? = f["name"].clone();
                    desc[role] = f;
                } else if role == "reading" {
                    let fp = fingerprint(path)?;
                    desc["readingFingerprint"] = fp;
                    *clean.pointer_mut(pointer).context("文档路径缺失")? = json!(path
                        .file_name()
                        .and_then(|s| s.to_str())
                        .context("文件名无效")?);
                } else {
                    *clean.pointer_mut(pointer).context("文档路径缺失")? = Value::Null;
                }
            }
        }
        swift_dates(&mut clean);
        desc["document"] = clean;
        docs.push(desc);
    }
    let title = title.context("缺少根文档")?;
    for (name, data) in [
        ("format", b"1".to_vec()),
        ("document", canonical(bundle["note"].clone())?),
    ] {
        size += data.len() as u64;
        records.insert(name.into(), objects.put(data));
    }
    let links = &bundle["virtual-links"];
    if !array(links, "pages")?.is_empty() || !array(links, "members")?.is_empty() {
        let data = canonical(links.clone())?;
        size += data.len() as u64;
        records.insert("virtual-links".into(), objects.put(data));
    }
    for (collection, kind) in [
        ("excerpts", "excerpt"),
        ("annotations", "annotation"),
        ("pdfExtendedNotes", "paper"),
    ] {
        for row in array(&bundle, collection)? {
            let mut row = row.clone();
            let label = key(kind, string(&row, "id")?);
            let mut media = |v: &mut Value, key: String| -> Result<()> {
                if let Some(path) = v["imagePath"].as_str().filter(|p| !p.is_empty()) {
                    let p = Path::new(path);
                    let (h, n) = objects.file(p)?;
                    size += n;
                    let ext = p
                        .extension()
                        .and_then(|s| s.to_str())
                        .unwrap_or("")
                        .to_ascii_lowercase();
                    let ext = if ext.len() <= 12 && ext.bytes().all(|b| b.is_ascii_alphanumeric()) {
                        ext
                    } else {
                        String::new()
                    };
                    assets.insert(key.clone(), json!({"hash":h,"fileExtension":ext}));
                    v["imagePath"] = json!(format!("aexus-version-asset:{key}"));
                }
                Ok(())
            };
            if kind == "excerpt" {
                media(&mut row, format!("{label}/image"))?;
            }
            if kind == "paper" {
                if let Some(blocks) = row["blocks"].as_array_mut() {
                    for b in blocks {
                        let k = key("block", string(b, "id")?);
                        media(b, format!("{label}/{k}"))?;
                    }
                }
            }
            let data = canonical(row)?;
            size += data.len() as u64;
            records.insert(label, objects.put(data));
        }
    }
    let owner = json!({"kind":"document","id":id});
    let digest = hash(&canonical(
        json!({"owner":owner,"title":title,"records":records,"assets":assets}),
    )?);
    let info = json!({"id":Uuid::new_v4().to_string().to_uppercase(),"owner":owner,"title":title,"createdAt":Utc::now().timestamp_millis(),"reason":"manual","digest":digest,"recordCount":records.len(),"assetCount":assets.len(),"logicalBytes":size});
    let current = canonical(
        json!({"formatVersion":1,"owner":owner,"versions":[{"info":info,"records":records,"assets":assets}]}),
    )?;
    let mut descriptor = json!({"owner":owner,"documents":docs,"currentIndexHash":hash(&current)});
    if let Some(h) = objects.bytes.get("History/index.json") {
        descriptor["historyIndexHash"] = json!(hash(h));
    }
    if let Some(h) = objects.bytes.get("History/cross-index.json") {
        descriptor["crossHistoryIndexHash"] = json!(hash(h));
    }
    let payload = canonical(descriptor)?;
    objects.bytes.insert("manifest.json".into(),canonical(json!({"schema":"com.aexus.reader.document-notebook.v1","payloadSHA256":hash(&payload)}))?);
    objects.bytes.insert("document.json".into(), payload);
    objects
        .bytes
        .insert("Notebook/current.json".into(), current);
    let parent = out
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or(Path::new("."));
    fs::create_dir_all(parent)?;
    let target = parent
        .canonicalize()?
        .join(out.file_name().context("缺少文件名")?);
    ensure!(
        db.db_path.canonicalize().ok().as_ref() != Some(&target)
            && !objects.protected.iter().any(|p| target.starts_with(p)),
        "目标路径与源数据重合"
    );
    let mut temp = tempfile::NamedTempFile::new_in(parent)?;
    if out
        .extension()
        .and_then(|s| s.to_str())
        .is_some_and(|s| s.eq_ignore_ascii_case("json"))
    {
        let mut files = BTreeMap::new();
        for (k, p) in objects.files {
            let bytes = fs::read(p)?;
            ensure!(
                k == format!("History/Objects/{}", hash(&bytes)),
                "源文件发生变化"
            );
            files.insert(k, base64::engine::general_purpose::STANDARD.encode(bytes));
        }
        for (k, b) in objects.bytes {
            files.insert(k, base64::engine::general_purpose::STANDARD.encode(b));
        }
        serde_json::to_writer(
            temp.as_file_mut(),
            &json!({"schema":"com.aexus.reader.document-notebook.v1","files":files}),
        )?;
    } else {
        let mut zip = ZipWriter::new(temp.as_file_mut());
        for (k, p) in objects.files {
            if objects.bytes.contains_key(&k) {
                continue;
            }
            zip.start_file(k.as_str(), options())?;
            let mut src = File::open(p)?;
            let mut sha = Sha256::new();
            let mut buf = [0; 65536];
            loop {
                let n = src.read(&mut buf)?;
                if n == 0 {
                    break;
                }
                sha.update(&buf[..n]);
                zip.write_all(&buf[..n])?;
            }
            ensure!(
                k == format!("History/Objects/{}", hex::encode(sha.finalize())),
                "源文件在导出期间发生变化"
            );
        }
        for (k, b) in objects.bytes {
            zip.start_file(k, options())?;
            zip.write_all(&b)?;
        }
        zip.finish()?;
    }
    temp.as_file().sync_all()?;
    temp.persist(out)?;
    Ok(())
}

pub(super) fn json_zip(path: &Path) -> Result<tempfile::NamedTempFile> {
    let mut f = File::open(path)?;
    let mut magic = [0u8; 4];
    let n = f.read(&mut magic)?;
    let mut temp = tempfile::NamedTempFile::new()?;
    if n == 4 && magic == *b"PK\x03\x04" {
        io::copy(&mut File::open(path)?, temp.as_file_mut())?;
        return Ok(temp);
    }
    let obj: Value = serde_json::from_reader(File::open(path)?)?;
    let mut writer = ZipWriter::new(temp.as_file_mut());
    if obj["schema"] == "com.aexus.reader.document-notebook.v1" {
        let files = obj["files"].as_object().context("缺少文档包成员")?;
        for (name, item) in files {
            ensure!(valid_name(name), "无效的文档包成员名");
            writer.start_file(name.as_str(), options())?;
            writer.write_all(
                &base64::engine::general_purpose::STANDARD
                    .decode(item.as_str().context("文档成员编码无效")?)?,
            )?;
        }
    } else {
        ensure!(
            obj["formatVersion"] == 1 && obj["studySet"].is_object(),
            "无法识别笔记 JSON 包"
        );
        writer.start_file("studyset.json", options())?;
        serde_json::to_writer(&mut writer, &obj)?;
    }
    writer.finish()?;
    Ok(temp)
}
fn from_swift_dates(v: &mut Value) {
    match v {
        Value::Array(xs) => {
            for x in xs {
                from_swift_dates(x)
            }
        }
        Value::Object(m) => {
            for (k, x) in m {
                if matches!(
                    k.as_str(),
                    "createdAt"
                        | "updatedAt"
                        | "lastOpenedAt"
                        | "lastReviewedAt"
                        | "dueAt"
                        | "reviewedAt"
                ) {
                    if let Some(secs) = x.as_f64() {
                        *x = json!((secs + 978307200.0) * 1000.0);
                    }
                } else {
                    from_swift_dates(x);
                }
            }
        }
        _ => (),
    }
}
fn packed_file(stage: &Path, desc: &Value) -> Result<PathBuf> {
    let basename = string(desc, "name")?;
    ensure!(
        valid_name(basename) && !basename.contains('/'),
        "无效原文件名"
    );
    let dir = desc["directory"].as_bool().context("源文件类型无效")?;
    let members = desc["members"].as_object().context("缺少源文件清单")?;
    ensure!(
        dir || members.len() == 1 && members.contains_key(""),
        "普通源文件成员清单不完整"
    );
    let dst = stage
        .join("Sources")
        .join(Uuid::new_v4().to_string())
        .join(basename);
    if dir {
        fs::create_dir_all(&dst)?;
    }
    for (rel, val) in members {
        ensure!(!dir || valid_name(rel), "源目录成员名无效");
        let h = val.as_str().context("文件摘要错误")?;
        ensure!(
            h.len() == 64
                && h.bytes()
                    .all(|b| b.is_ascii_hexdigit() && !b.is_ascii_uppercase()),
            "无效源文件摘要"
        );
        let source = stage.join("History").join("Objects").join(h);
        let target = if dir { dst.join(rel) } else { dst.clone() };
        fs::create_dir_all(target.parent().context("无效目标")?)?;
        let mut from = File::open(&source)?;
        let mut to = fs::OpenOptions::new()
            .create_new(true)
            .write(true)
            .open(&target)?;
        io::copy(&mut from, &mut to)?;
        to.sync_all()?;
        ensure!(digest_file(&target)? == h, "包内源文件校验失败");
    }
    Ok(dst)
}
pub(super) fn import(
    db: &AexusDatabase,
    mut zip: ZipArchive<File>,
    destination: Destination<'_>,
) -> Result<AexusDocument> {
    let names = archive_names(&mut zip)?;
    let (permit, _) = read_zip_json(&mut zip, "manifest.json")?;
    let (descriptor, raw) = read_zip_json(&mut zip, "document.json")?;
    ensure!(
        permit["schema"] == "com.aexus.reader.document-notebook.v1"
            && string(&permit, "payloadSHA256")? == hash(&raw),
        "文档包清单无效"
    );
    let id = string(&descriptor["owner"], "id")?.to_owned();
    ensure!(descriptor["owner"]["kind"] == "document", "文档包归属无效");
    let receipt = format!("import.document.v1/{}", hash(&raw));
    let root = db.managed_documents_dir();
    fs::create_dir_all(&root)?;
    let stage = tempfile::Builder::new()
        .prefix("Notebook-")
        .tempdir_in(root.canonicalize()?)?;
    import_assets(&mut zip, &names, &Value::Null, stage.path())?;
    let (_, current) = read_zip_json(&mut zip, "Notebook/current.json")?;
    ensure!(
        hash(&current) == string(&descriptor, "currentIndexHash")?,
        "当前笔记快照校验错误"
    );
    fs::create_dir(stage.path().join("Notebook"))?;
    fs::write(stage.path().join("Notebook/current.json"), &current)?;
    for (k, p) in [
        ("historyIndexHash", "History/index.json"),
        ("crossHistoryIndexHash", "History/cross-index.json"),
    ] {
        let h = descriptor[k].as_str();
        ensure!(
            h.is_some() == names.contains(p),
            "文档包历史成员与描述不一致"
        );
        if let Some(sha) = h {
            ensure!(
                digest_file(&stage.path().join(p))? == sha,
                "文档包历史清单无效"
            );
        }
    }
    let current = read_indices(
        stage.path(),
        &Value::Null,
        &id,
        "document",
        &[("Notebook/current.json", true)],
    )?;
    ensure!(current.len() == 1, "文档包当前快照应恰好有一个版本");
    let current_id = current[0].id.clone();
    let hist = read_indices(
        stage.path(),
        &Value::Null,
        &id,
        "document",
        &[
            ("History/index.json", true),
            ("History/cross-index.json", false),
        ],
    )?;
    let mut docs = BTreeMap::new();
    let mut fingerprints = BTreeMap::new();
    for record in array(&descriptor, "documents")? {
        let mut d = record["document"].clone();
        let doc_id = string(&d, "id")?.to_owned();
        ensure!(!docs.contains_key(&doc_id), "重复的文档标识");
        from_swift_dates(&mut d);
        // Package data never grants authority to open a sender-supplied absolute path.
        let mut resolved = BTreeMap::new();
        for (role, pointer) in [
            ("reading", "/filePath"),
            ("original", "/originalFilePath"),
            ("base", "/virtualPDF/basePDFPath"),
        ] {
            if let Some(f) = record.get(role).filter(|v| !v.is_null()) {
                resolved.insert(role.to_string(), packed_file(stage.path(), f)?);
            }
            if let Some(value) = d.pointer_mut(pointer) {
                *value = Value::Null;
            }
        }
        if let Some(fp) = record.get("readingFingerprint").filter(|v| !v.is_null()) {
            fingerprints.insert(doc_id.clone(), fp.clone());
        }
        d["folderID"] = Value::Null;
        d["coverImagePath"] = Value::Null;
        docs.insert(doc_id, (d, resolved));
    }
    ensure!(docs.contains_key(&id), "包内缺少根文档");
    let(document,keep)=db.with_transaction(|conn|{
        destination.validate(conn)?;
        let existing=json_rows(conn,"SELECT payload_json FROM documents WHERE id=?",&id)?.pop();
        if setting(conn,&receipt)?.as_deref()==Some(&id){if let Some(row)=existing.as_ref(){return Ok((destination.document(conn,serde_json::from_value(row.clone())?)?,false));}}
        let typed=existing.is_some();
        for (doc_id,(source,paths)) in &docs{
            let old=json_rows(conn,"SELECT payload_json FROM documents WHERE id=?",doc_id)?.pop();
            if let Some(old)=old.as_ref(){ensure!(old["format"]==source["format"] && old["pageCount"]==source["pageCount"],"目标资料库存在不同文档 {doc_id}");}
            let mut d=old.clone().unwrap_or_else(||source.clone());
            for (role,pointer) in [("reading","/filePath"),("original","/originalFilePath"),("base","/virtualPDF/basePDFPath")]{
                let current=old.as_ref().and_then(|s|s.pointer(pointer)).and_then(Value::as_str).map(Path::new).filter(|p|p.exists());
                let path=if let Some(packed)=paths.get(role){
                    if let Some(current)=current{ensure!(fingerprint(current)?==fingerprint(packed)?,"已有同标识文档的源内容不同 {doc_id}");Some(current.to_owned())}else{Some(packed.clone())}
                }else if role=="reading"{
                    if let Some(fp)=fingerprints.get(doc_id){
                        let lookup=format!("SourceRefs/{}/reading",hash(doc_id.as_bytes()));let matches=resolve_references(conn,&Value::Null,&json!({"crossSourceReferences":{(lookup.clone()):{"kind":"reading","format":d["format"],"fingerprint":fp}}}))?;
                        Some(PathBuf::from(matches.get(&lookup).context("未找到匹配原文")?))
                    } else {Some(current.with_context(||format!("请先导入该笔记本的原文 {doc_id}"))?.to_owned())}
                }else{current.map(Path::to_owned)};
                if let Some(path)=path{let value=json!(path.to_string_lossy());if pointer=="/originalFilePath"{d["originalFilePath"]=value;}else if pointer=="/filePath"{d["filePath"]=value;}else{ensure!(d["virtualPDF"].is_object(),"源文档不是虚拟文档");d["virtualPDF"]["basePDFPath"]=value;}}
            }
            let typed:AexusDocument=serde_json::from_value(d.clone())?;db::write_document(conn,&typed)?;
            conn.execute("UPDATE documents SET payload_json=? WHERE id=?",params![d.to_string(),doc_id])?;
        }
        install_history(conn,stage.path(),&hist,&id)?;
        let had_current:bool=conn.query_row("SELECT EXISTS(SELECT 1 FROM notebook_versions WHERE id=?)",[&current_id],|r|r.get(0))?;
        install_history(conn,stage.path(),&current,&id)?;
        crate::versions::apply_packaged_document_current(conn,&current_id,&id,typed,&db.storage_root(),stage.path())?;
        if !had_current{conn.execute("DELETE FROM notebook_versions WHERE id=?",[&current_id])?;}
        conn.execute("INSERT OR REPLACE INTO app_kv(key,value)VALUES(?,?)",params![receipt,id])?;
        let doc=json_rows(conn,"SELECT payload_json FROM documents WHERE id=?",&id)?.pop().context("无法取得还原文档")?;
        Ok((destination.document(conn,serde_json::from_value(doc)?)?,true))
    })?;
    if keep {
        let retained = stage.keep();
        let _ = fs::remove_dir_all(retained.join("History"));
        let _ = fs::remove_dir_all(retained.join("Notebook"));
    }
    db.normalize_pending_geometry()?;
    Ok(document)
}
