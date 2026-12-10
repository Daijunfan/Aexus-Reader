use super::*;
use anyhow::anyhow;
use lopdf::{Dictionary, Object};

pub(super) fn destination(out: &Path, protected: &[PathBuf]) -> Result<PathBuf> {
    ensure!(
        out.file_name().is_some(),
        "PDF destination needs a filename"
    );
    let mut out = std::path::absolute(out)?;
    if !out
        .extension()
        .is_some_and(|v| v.eq_ignore_ascii_case("pdf"))
    {
        let mut name = out.file_name().context("missing PDF filename")?.to_owned();
        name.push(".pdf");
        out.set_file_name(name);
    }
    ensure_distinct(&out, protected)?;
    fs::create_dir_all(out.parent().context("missing output directory")?)?;
    Ok(out)
}
pub(in crate::pdf_engine) fn ensure_distinct(output: &Path, protected: &[PathBuf]) -> Result<()> {
    let existing = match fs::symlink_metadata(output) {
        Ok(m) => Some(m),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => None,
        Err(e) => return Err(e.into()),
    };
    if let Some(meta) = existing {
        ensure!(
            !meta.file_type().is_symlink() && meta.is_file(),
            "PDF destination is not a regular file"
        );
        let resolved = fs::canonicalize(output)?;
        for path in protected {
            if path.as_os_str().is_empty() {
                continue;
            }
            if let Ok(source) = fs::canonicalize(path) {
                ensure!(
                    resolved != source,
                    "cannot overwrite a source or attachment"
                );
                #[cfg(unix)]
                {
                    use std::os::unix::fs::MetadataExt;
                    let s = fs::metadata(source)?;
                    ensure!(
                        (meta.dev(), meta.ino()) != (s.dev(), s.ino()),
                        "PDF destination is a hard link to a protected source"
                    );
                }
            }
        }
    }
    Ok(())
}

// Preserve page links and their internal destinations. PDFium flattens annotations/forms;
// a fresh save can allocate new object numbers. References are copied by page identity.
pub(super) fn flatten(doc: &mut Document, execution: &PdfExportWork) -> Result<()> {
    execution.check()?;
    let mut links = Vec::new();
    let mut has_art = false;
    for (num, id) in doc.get_pages() {
        execution.check()?;
        let mut art = Vec::new();
        let mut retained = Vec::new();
        for item in page::annots(doc, id)? {
            let dict = doc.dereference(&item)?.1.as_dict()?;
            if dict.get(b"Subtype").and_then(Object::as_name).ok() == Some(b"Link".as_slice()) {
                retained.push(item);
            } else {
                art.push(item);
            }
        }
        has_art |= !art.is_empty();
        links.push((num, id, retained, art));
    }
    if !has_art {
        return Ok(());
    }
    for (_, id, _, art) in &links {
        execution.check()?;
        doc.get_dictionary_mut(*id)?.set("Annots", art.clone());
    }
    let mut bytes = Vec::new();
    doc.save_to(&mut bytes)?;
    let bytes = execution.with_pdfium(move |pdfium, execution| {
        let src = pdfium
            .load_pdf_from_byte_vec(bytes, None)
            .map_err(|e| anyhow!("load PDF for flattening: {e}"))?;
        for i in 0..src.pages().len() {
            execution.check()?;
            let mut page = src
                .pages()
                .get(i)
                .map_err(|e| anyhow!("read PDF page: {e}"))?;
            page.flatten()
                .map_err(|e| anyhow!("flatten PDF page {}: {e}", i + 1))?;
            execution.check()?;
        }
        execution.check()?;
        src.save_to_bytes()
            .map_err(|e| anyhow!("write flattened PDF: {e}"))
    })?;
    let mut dst = Document::load_mem(&bytes)?;
    execution.check()?;
    let pages = dst.get_pages();
    ensure!(
        pages.len() == links.len(),
        "PDF flattening changed the page count"
    );
    let mut refs = HashMap::new();
    for (num, old, _, _) in &links {
        refs.insert(*old, *pages.get(num).context("missing flattened page")?);
    }
    for (num, _, items, _) in links {
        execution.check()?;
        let id = pages[&num];
        let mut stored = Vec::new();
        for item in items {
            stored.push(transplant(&item, doc, &mut dst, &mut refs, 0)?);
        }
        if !stored.is_empty() {
            dst.get_dictionary_mut(id)?.set("Annots", stored);
        }
    }
    *doc = dst;
    Ok(())
}
pub(super) fn transplant(
    object: &Object,
    src: &Document,
    dst: &mut Document,
    refs: &mut HashMap<ObjectId, ObjectId>,
    depth: usize,
) -> Result<Object> {
    ensure!(depth < 128, "invalid PDF link object nesting");
    let dict = |d: &Dictionary,
                dst: &mut Document,
                refs: &mut HashMap<ObjectId, ObjectId>|
     -> Result<Dictionary> {
        let mut copied = Dictionary::new();
        for (k, v) in d.iter() {
            copied.set(k.clone(), transplant(v, src, dst, refs, depth + 1)?);
        }
        Ok(copied)
    };
    Ok(match object {
        Object::Reference(old) => {
            if let Some(&id) = refs.get(old) {
                Object::Reference(id)
            } else {
                let id = dst.new_object_id();
                refs.insert(*old, id);
                let value = transplant(src.get_object(*old)?, src, dst, refs, depth + 1)?;
                dst.objects.insert(id, value);
                Object::Reference(id)
            }
        }
        Object::Array(a) => Object::Array(
            a.iter()
                .map(|v| transplant(v, src, dst, refs, depth + 1))
                .collect::<Result<Vec<_>>>()?,
        ),
        Object::Dictionary(d) => Object::Dictionary(dict(d, dst, refs)?),
        Object::Stream(s) => {
            let mut copy = s.clone();
            copy.dict = dict(&s.dict, dst, refs)?;
            Object::Stream(copy)
        }
        v => v.clone(),
    })
}
