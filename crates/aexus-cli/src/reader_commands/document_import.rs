use super::pdf_commands::{ocr_page, ReaderPage};
use super::{destination, study_set, AexusDatabase, AexusDocument, DocumentFormat, Output};
use aexus_core::document_ops::document_formats;
use aexus_core::import::import_local_document_with_options;
use anyhow::{ensure, Context, Result};
use std::collections::{HashMap, HashSet};
use std::fs;
use std::io::{self, BufRead, IsTerminal};
use std::path::{Path, PathBuf};

#[derive(clap::Args)]
pub(super) struct Args {
    #[arg(value_name = "PATH", num_args = 0..)]
    paths: Vec<PathBuf>,
    #[arg(long = "path", visible_alias = "file", value_name = "PATH")]
    additional: Vec<PathBuf>,
    #[arg(long, visible_alias = "folder-id")]
    folder: Option<String>,
    #[arg(long, short='s', aliases=["studyset-id", "study-set"])]
    studyset: Option<String>,
    #[arg(long, visible_alias = "tag", value_delimiter = ',')]
    tags: Vec<String>,
    #[arg(long)]
    title: Option<String>,
    #[arg(long)]
    ocr: bool,
    #[arg(long, default_value_t = 20, allow_hyphen_values = true)]
    max_ocr_pages: i32,
    #[arg(long = "lang", visible_alias = "languages", value_delimiter = ',')]
    languages: Vec<String>,
}

fn expanded(path: &Path) -> Result<PathBuf> {
    let path = if let Ok(suffix) = path.strip_prefix("~") {
        dirs::home_dir()
            .context("cannot resolve the home directory")?
            .join(suffix)
    } else {
        path.to_path_buf()
    };
    Ok(std::path::absolute(path)?)
}

/// Keep input order across roots and sort descendants within each root. A document
/// package is one candidate: attachments inside a Pages or RTFD bundle never leak out.
fn candidates(roots: Vec<PathBuf>) -> Result<Vec<PathBuf>> {
    let providers = document_formats();
    let mut formats = HashMap::new();
    for row in providers
        .as_array()
        .context("document provider catalog unavailable")?
    {
        formats.insert(
            row["fileExtension"]
                .as_str()
                .context("missing provider extension")?,
            row["directoryPackage"].as_bool().unwrap_or(false),
        );
    }
    let mut files = Vec::new();
    let mut seen = HashSet::new();
    for root in roots {
        let root = expanded(&root)?;
        let mut pending = vec![root.clone()];
        let mut group = Vec::new();
        while let Some(path) = pending.pop() {
            let meta = fs::metadata(&path).with_context(|| format!("open {}", path.display()))?;
            let extension = path
                .extension()
                .and_then(|s| s.to_str())
                .unwrap_or("")
                .to_ascii_lowercase();
            let provider = formats.get(extension.as_str()).copied();
            if meta.is_dir() && provider != Some(true) {
                for child in
                    fs::read_dir(&path).with_context(|| format!("list {}", path.display()))?
                {
                    let child = child?;
                    let kind = child.file_type()?;
                    if child.file_name().to_string_lossy().starts_with('.') || kind.is_symlink() {
                        continue;
                    }
                    if kind.is_file() || kind.is_dir() {
                        pending.push(child.path());
                    }
                }
            } else if provider.is_some() && (meta.is_file() || meta.is_dir()) {
                group.push(path);
            } else {
                ensure!(
                    path != root,
                    "unsupported document type: {}",
                    path.display()
                );
            }
        }
        group.sort();
        for file in group {
            if seen.insert(fs::canonicalize(&file)?) {
                files.push(file);
            }
        }
    }
    ensure!(
        !files.is_empty(),
        "no supported document files in the selected paths"
    );
    Ok(files)
}

fn recognize_pages(
    db: &AexusDatabase,
    doc: &AexusDocument,
    maximum: i32,
    langs: &[String],
) -> Result<()> {
    if maximum == 0 || doc.format == DocumentFormat::Media {
        return Ok(());
    }
    let source_version = || -> Result<_> {
        let metadata = fs::metadata(&doc.file_path)?;
        Ok((
            metadata.len(),
            metadata.modified()?,
            metadata.created().ok(),
        ))
    };
    let expected = source_version()?;
    let reader = ReaderPage::new(db, doc.clone())?;
    for page in 0..maximum.min(doc.page_count) {
        ensure!(
            source_version()? == expected,
            "document file changed during OCR"
        );
        let result = (|| -> Result<()> {
            let (old_raw, old_ocr) = db.get_document_page_text(&doc.id, page)?;
            let raw = reader.raw(page, &old_raw)?;
            let text = ocr_page(&reader, page, langs)?;
            ensure!(
                source_version()? == expected,
                "document file changed during OCR"
            );
            db.save_imported_page_ocr_if_current(doc, page, &old_raw, &old_ocr, &raw, &text)?;
            Ok(())
        })();
        if let Err(error) = result {
            eprintln!("{} · OCR page {}: {error:#}", doc.title, page + 1);
        }
    }
    Ok(())
}

pub(super) fn run(db: &AexusDatabase, out: &Output, args: Args) -> Result<()> {
    let mut roots = args.paths;
    roots.extend(args.additional);
    if roots.is_empty() && !io::stdin().is_terminal() {
        for line in io::stdin().lock().lines() {
            let line = line?;
            let path = line.trim();
            if !path.is_empty() {
                roots.push(PathBuf::from(path));
            }
        }
    }
    ensure!(
        !roots.is_empty(),
        "supply document paths or pipe one path per line"
    );
    ensure!(
        !args.ocr || args.max_ocr_pages >= 0,
        "--max-ocr-pages must be nonnegative"
    );
    let folder = args
        .folder
        .as_deref()
        .map(|s| destination(db, s))
        .transpose()?
        .flatten();
    let study = args
        .studyset
        .as_deref()
        .map(|s| study_set(db, s, false))
        .transpose()?;
    let files = candidates(roots)?;
    let title = if files.len() == 1 {
        args.title
            .as_deref()
            .map(str::trim)
            .filter(|v| !v.is_empty())
    } else {
        None
    };
    let mut tags = Vec::new();
    for value in &args.tags {
        let value = value.trim().trim_start_matches('#').trim();
        if !value.is_empty() && !tags.iter().any(|tag| tag == value) {
            tags.push(value.to_owned());
        }
    }
    let languages = args
        .languages
        .into_iter()
        .map(|s| s.trim().to_owned())
        .filter(|s| !s.is_empty())
        .collect::<Vec<_>>();
    let mut docs = Vec::with_capacity(files.len());
    for file in files {
        let doc = import_local_document_with_options(
            db,
            &file,
            folder.clone(),
            title,
            &tags,
            study.as_ref().map(|s| s.id.as_str()),
        )
        .with_context(|| {
            format!(
                "import {} ({} documents already imported)",
                file.display(),
                docs.len()
            )
        })?;
        if args.ocr {
            if let Err(error) = recognize_pages(db, &doc, args.max_ocr_pages, &languages) {
                eprintln!("{} · OCR: {error:#}", doc.title);
            }
        }
        docs.push(doc);
    }
    if docs.len() == 1 {
        let doc = &docs[0];
        out.emit(doc, || {
            format!(
                "Imported {} ({})\n{} pages · {}",
                doc.title, doc.id, doc.page_count, doc.file_path
            )
        })
    } else {
        out.emit(&docs, || {
            let mut rows = docs
                .iter()
                .map(|d| {
                    format!(
                        "{}\t{}\t{:?}\t{}\t{}",
                        d.id, d.title, d.format, d.page_count, d.file_size
                    )
                })
                .collect::<Vec<_>>();
            rows.insert(0, "ID\tTITLE\tFORMAT\tPAGES\tBYTES".into());
            rows.push(format!("Imported {} documents.", docs.len()));
            rows.join("\n")
        })
    }
}
