//! Import and export formats, arguments and library transfer dispatch.
use super::{
    all_topics, anki_commands, document, find_folder, import_local_document, nonempty,
    scoped_export, study_set, AexusDatabase, ImportedNotebookPackage, Output,
    PreferenceCatalog, StudySet,
};
use anyhow::{Context, Result};
use clap::Subcommand;
use serde_json::json;
use std::path::PathBuf;

#[derive(clap::Args)]
pub(super) struct ImportFile {
    /// Source path or explicit package/outline format followed by the source path.
    first: PathBuf,
    source: Option<PathBuf>,
    #[arg(long, visible_alias = "folder-id")]
    folder: Option<String>,
    #[arg(long)]
    title: Option<String>,
}
impl ImportFile {
    pub(super) fn run(self, db: &AexusDatabase, out: &Output) -> Result<()> {
        let (path, kind) = if let Some(source) = self.source {
            let raw = self
                .first
                .to_str()
                .context("invalid import format")?
                .to_ascii_lowercase();
            let kind = match raw.as_str() {
                "opml" | "import-opml" => "opml",
                "md" | "markdown" | "import-md" => "markdown",
                "mn4" | "marginnotes" | "import-mn4" => "marginnotes",
                "anki" | "apkg" | "import-anki" | "import-apkg" => "apkg",
                "pkg" | "opkg" | "import-pkg" | "import-opkg" => "package",
                _ => anyhow::bail!("unknown import format {raw}"),
            };
            (source, Some(kind))
        } else {
            (self.first, None)
        };
        import_file(
            db,
            out,
            anki_commands::ImportArgs {
                path,
                folder: self.folder,
                title: self.title,
            },
            kind,
        )
    }
}

#[derive(Subcommand)]
pub(super) enum ExportAction {
    Verify {
        path: PathBuf,
    },
    #[command(alias = "annotated-pdf")]
    Pdf {
        #[arg(long)]
        doc: Option<String>,
        #[arg(long)]
        studyset: Option<String>,
        #[arg(long, value_parser=["flattened","editable","source"], default_value="flattened")]
        pdf_mode: String,
        #[arg(long, aliases=["page-range", "pdf-range"], default_value="all")]
        pages: String,
        #[arg(long, conflicts_with = "no_margin_column")]
        margin_column: bool,
        #[arg(long)]
        no_margin_column: bool,
        #[arg(long)]
        margin_width: Option<f64>,
        #[arg(long)]
        theme: Option<String>,
        #[arg(long)]
        out: PathBuf,
    },
    #[command(visible_alias = "md")]
    Markdown(scoped_export::Text),
    #[command(visible_alias = "obsidian-md")]
    Obsidian(scoped_export::Text),
    Opml(scoped_export::Text),
    Svg(scoped_export::Image),
    Png(scoped_export::Image),
    Pkg {
        #[arg(long, conflicts_with = "doc", required_unless_present = "doc")]
        studyset: Option<String>,
        #[arg(long)]
        doc: Option<String>,
        #[arg(long)]
        include_docs: bool,
        #[arg(long, conflicts_with = "no_include_history")]
        include_history: bool,
        #[arg(long)]
        no_include_history: bool,
        #[arg(long)]
        out: PathBuf,
    },
    #[command(alias = "import-opkg")]
    ImportPkg(anki_commands::ImportArgs),
    ImportMn4(anki_commands::ImportArgs),
    ImportOpml(anki_commands::ImportArgs),
    #[command(name = "import-md", visible_alias = "import-markdown")]
    ImportMd(anki_commands::ImportArgs),
    #[command(visible_alias = "apkg")]
    Anki(anki_commands::ExportArgs),
    #[command(visible_alias = "import-apkg")]
    ImportAnki(anki_commands::ImportArgs),
    #[command(visible_alias = "openpkg")]
    Opkg(anki_commands::OpkgArgs),
}


pub(super) fn export(db: &AexusDatabase, output: &Output, action: ExportAction, stdin: bool) -> Result<()> {
    match action {
        ExportAction::Verify { .. } => unreachable!(),
        ExportAction::Pkg {
            studyset,
            doc,
            include_docs,
            include_history,
            no_include_history,
            out,
        } => {
            let study = studyset
                .as_deref()
                .map(|id| study_set(db, id, false).map(|s| s.id))
                .transpose()?;
            let doc = doc
                .as_deref()
                .map(|id| document(db, id, false).map(|d| d.id))
                .transpose()?;
            let history = include_history || (include_docs && !no_include_history);
            aexus_core::exporters::export_notebook_package(
                db,
                study.as_deref(),
                doc.as_deref(),
                include_docs,
                history,
                &out,
            )?;
            output.emit(&json!({"studySetID":study,"documentID":doc,"includeDocuments":include_docs,"includeHistory":history,"out":out}), || format!("Exported {}",out.display()))?;
        }
        ExportAction::ImportPkg(args) => import_file(db, output, args, Some("package"))?,
        ExportAction::ImportMn4(args) => import_file(db, output, args, Some("marginnotes"))?,
        ExportAction::ImportMd(args) => import_file(db, output, args, Some("markdown"))?,
        ExportAction::ImportOpml(args) => import_file(db, output, args, Some("opml"))?,
        ExportAction::Pdf {
            doc,
            studyset,
            pdf_mode,
            pages,
            margin_column,
            no_margin_column,
            margin_width,
            theme,
            out,
        } => {
            use aexus_core::pdf_engine::{
                export_document_pdf, PdfExportMode, PdfExportOptions,
            };
            let doc = doc
                .as_deref()
                .map(|id| document(db, id, false).map(|d| d.id))
                .transpose()?;
            let study = studyset
                .as_deref()
                .map(|id| study_set(db, id, false).map(|s| s.id))
                .transpose()?;
            let mut options = PdfExportOptions {
                mode: match pdf_mode.as_str() {
                    "source" => PdfExportMode::Source,
                    "editable" => PdfExportMode::Editable,
                    _ => PdfExportMode::Flattened,
                },
                pages,
                ..Default::default()
            };
            if margin_column || no_margin_column {
                options.margin_column = margin_column;
            }
            if let Some(width) = margin_width {
                anyhow::ensure!(
                    width.is_finite() && width >= 0.0,
                    "margin width must be finite and nonnegative"
                );
                options.margin_width = width;
            }
            if let Some(theme) = theme.or(PreferenceCatalog::get(db, "theme")?) {
                options.theme = theme;
            }
            let result =
                export_document_pdf(db, doc.as_deref(), study.as_deref(), &out, &options)?;
            output.emit(&result, || {
                format!(
                    "Exported {} pages to {}",
                    result.exported_page_count,
                    out.display()
                )
            })?;
        }
        ExportAction::Markdown(a) => scoped_export::text(db, output, a, "markdown")?,
        ExportAction::Obsidian(a) => scoped_export::text(db, output, a, "obsidian")?,
        ExportAction::Opml(a) => scoped_export::text(db, output, a, "opml")?,
        ExportAction::Svg(a) => scoped_export::image(db, output, a, "svg")?,
        ExportAction::Png(a) => scoped_export::image(db, output, a, "png")?,
        ExportAction::Anki(args) => anki_commands::export(db, output, args, stdin)?,
        ExportAction::ImportAnki(args) => anki_commands::import(db, output, args)?,
        ExportAction::Opkg(args) => anki_commands::opkg(db, output, args, stdin)?,
    }
    Ok(())
}

fn import_file(
    db: &AexusDatabase,
    output: &Output,
    args: anki_commands::ImportArgs,
    kind: Option<&str>,
) -> Result<()> {
    let ext = args
        .path
        .extension()
        .and_then(|s| s.to_str())
        .unwrap_or("")
        .to_ascii_lowercase();
    let format = match kind {
        Some("package") => {
            anyhow::ensure!(
                matches!(
                    ext.as_str(),
                    "opkg" | "marginpkg" | "apkg" | "marginnotes" | "mn4"
                ),
                "expected a notebook, deck or MarginNotes package"
            );
            ext.as_str()
        }
        Some(kind) => kind,
        None => ext.as_str(),
    };
    if format == "apkg" {
        return anki_commands::import(db, output, args);
    }
    let folder = args
        .folder
        .as_deref()
        .map(|f| find_folder(db, f).map(|f| f.id))
        .transpose()?;
    let title = args
        .title
        .as_deref()
        .map(|t| nonempty(t, "title"))
        .transpose()?;
    let path = &args.path;
    match format {
        "marginpkg" | "opkg" => import_notebook(db, output, path, folder.as_deref(), title),
        "marginnotes" | "mn4" => {
            let study = aexus_core::exporters::import_legacy_marginnotes_sqlite_with_options(
                db,
                path,
                folder.as_deref(),
                title,
            )?;
            output.emit(&study, || {
                format!("Imported {} ({})", study.title, study.id)
            })
        }
        "markdown" | "md" | "opml" | "xmind" => {
            let wb = if format == "opml" {
                aexus_mind::import_outline(&std::fs::read_to_string(path)?, "opml")?
            } else if matches!(format, "md" | "markdown") {
                aexus_mind::parse_markdown_workbook(&std::fs::read_to_string(path)?)?
            } else {
                aexus_mind::read_xmind_file(path)?
            };
            let derived = wb
                .sheets
                .first()
                .map(|s| s.root.title.trim())
                .filter(|s| !s.is_empty())
                .or_else(|| path.file_stem().and_then(|s| s.to_str()))
                .unwrap_or("Imported outline");
            let mut study = StudySet::new(title.unwrap_or(derived).to_owned(), Vec::new());
            study.folder_id = folder;
            db.create_study_with_workbook(&study, &wb)?;
            let mut report = serde_json::to_value(&study)?;
            report["studySetID"] = json!(study.id);
            report["nodeCount"] = json!(all_topics(&wb).count());
            output.emit(&report, || {
                format!("Imported {} ({})", study.title, study.id)
            })
        }
        _ => {
            anyhow::ensure!(
                title.is_none(),
                "--title is supported for study and notebook imports"
            );
            let doc = import_local_document(db, path, folder)?;
            output.emit(&doc, || format!("Imported {} ({})", doc.title, doc.id))
        }
    }
}

fn import_notebook(
    db: &AexusDatabase,
    output: &Output,
    path: &std::path::Path,
    folder: Option<&str>,
    title: Option<&str>,
) -> Result<()> {
    match aexus_core::exporters::import_notebook_package_with_options(db, path, folder, title)? {
        ImportedNotebookPackage::Document(doc) => output.emit(&doc, || {
            format!("Imported document {} ({})", doc.title, doc.id)
        }),
        ImportedNotebookPackage::Study(study) => output.emit(&study, || {
            format!("Imported study {} ({})", study.title, study.id)
        }),
    }
}
