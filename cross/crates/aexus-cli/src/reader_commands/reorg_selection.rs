#[derive(Subcommand)]
pub(super) enum ReorgAction {
    Reorder {
        document: String,
        #[arg(long, value_delimiter = ',', required = true)]
        order: Vec<String>,
        #[command(flatten)]
        guard: ReorgGuard,
    },
    Create {
        #[arg(long, default_value = "重组文档")]
        title: String,
        #[arg(long)]
        folder: Option<String>,
        #[command(flatten)]
        input: SelectionInput,
        #[command(flatten)]
        scope: SelectionScope,
    },
    Append {
        document: String,
        #[command(flatten)]
        input: SelectionInput,
        #[command(flatten)]
        guard: ReorgGuard,
    },
    List {
        document: String,
        #[command(flatten)]
        scope: SelectionScope,
    },
    Source {
        document: String,
        #[arg(
            long,
            conflicts_with = "occurrence",
            required_unless_present = "occurrence"
        )]
        page: Option<usize>,
        #[arg(long)]
        occurrence: Option<uuid::Uuid>,
        #[command(flatten)]
        scope: SelectionScope,
    },
    Remove {
        document: String,
        #[command(flatten)]
        span: Occurrences,
        #[command(flatten)]
        guard: ReorgGuard,
    },
    Inherit {
        document: String,
        #[command(flatten)]
        span: Occurrences,
        #[command(flatten)]
        anchors: AnchorSelection,
        #[command(flatten)]
        guard: ReorgGuard,
    },
    Refresh {
        document: String,
        #[command(flatten)]
        guard: ReorgGuard,
    },
}

impl ReorgAction {
    pub(super) fn mutates_history(&self) -> bool {
        !matches!(self, Self::List { .. } | Self::Source { .. })
    }
}

#[derive(clap::Args)]
pub(super) struct SelectionScope {
    #[arg(long, short = 's', alias = "studyset-id")]
    studyset: Option<String>,
}

impl SelectionScope {
    fn options(self, db: &AexusDatabase) -> Result<serde_json::Value> {
        let study = self
            .studyset
            .as_deref()
            .map(|key| study_set(db, key, false))
            .transpose()?;
        Ok(json!({"studyset": study.map(|s|s.id)}))
    }
}

#[derive(clap::Args)]
pub(super) struct ReorgGuard {
    #[command(flatten)]
    scope: SelectionScope,
    /// All current occurrence UUIDs, in their expected order.
    #[arg(long, value_delimiter = ',')]
    if_order: Vec<uuid::Uuid>,
}

impl ReorgGuard {
    fn options(self, db: &AexusDatabase) -> Result<serde_json::Value> {
        let mut v = self.scope.options(db)?;
        if !self.if_order.is_empty() {
            v["ifOrder"] = json!(self
                .if_order
                .iter()
                .map(|u| u.to_string().to_uppercase())
                .collect::<Vec<_>>());
        }
        Ok(v)
    }
}

#[derive(clap::Args)]
pub(super) struct Occurrences {
    #[arg(long, conflicts_with_all=["pages","occurrences"], required_unless_present_any=["pages","occurrences"])]
    page: Option<usize>,
    #[arg(long, conflicts_with = "occurrences")]
    pages: Option<String>,
    #[arg(long, value_delimiter = ',')]
    occurrences: Vec<uuid::Uuid>,
}

impl Occurrences {
    fn extend(self, o: &mut serde_json::Value) {
        o["page"] = json!(self.page);
        o["pages"] = json!(self.pages);
        if !self.occurrences.is_empty() {
            o["occurrences"] = json!(self
                .occurrences
                .iter()
                .map(|u| u.to_string().to_uppercase())
                .collect::<Vec<_>>());
        }
    }
}

#[derive(clap::Args)]
pub(super) struct AnchorSelection {
    #[arg(long, value_parser=["pages","selection","contents"])]
    kind: Option<String>,
    #[arg(long, allow_hyphen_values = true)]
    rect: Option<String>,
    #[arg(long, value_delimiter = ',')]
    excerpt: Vec<String>,
    #[arg(long, conflicts_with = "no_normalized", requires = "rect")]
    normalized: bool,
    #[arg(long, requires = "rect")]
    no_normalized: bool,
}

impl AnchorSelection {
    fn extend(self, o: &mut serde_json::Value) -> Result<()> {
        o["kind"] = json!(self.kind);
        if !self.excerpt.is_empty() {
            o["excerpt"] = json!(self.excerpt);
        }
        if let Some(text) = self.rect {
            let values = text
                .split(',')
                .map(|n| n.trim().parse::<f64>())
                .collect::<std::result::Result<Vec<_>, _>>()?;
            let [x, y, w, h] = values.as_slice() else {
                anyhow::bail!("--rect requires x,y,width,height")
            };
            anyhow::ensure!(
                values.iter().all(|v| v.is_finite()) && *w > 0.0 && *h > 0.0,
                "rectangle must be finite with positive dimensions"
            );
            let normalized = self.normalized
                || (!self.no_normalized && values.iter().all(|v| (0.0..=1.0).contains(v)));
            o["rect"] = json!({"x":x,"y":y,"width":w,"height":h,"isNormalized":normalized});
        }
        Ok(())
    }
}

#[derive(clap::Args)]
pub(super) struct SelectionInput {
    #[arg(long)]
    from: Option<String>,
    #[arg(long, conflicts_with = "pages")]
    page: Option<usize>,
    #[arg(long)]
    pages: Option<String>,
    /// Repeat to append multiple table-of-contents sections in the given order.
    #[arg(long)]
    chapter: Vec<String>,
    #[arg(long)]
    selections_file: Option<PathBuf>,
    #[command(flatten)]
    anchors: AnchorSelection,
}

impl SelectionInput {
    fn extend(self, db: &AexusDatabase, o: &mut serde_json::Value, stdin: bool) -> Result<()> {
        if self.selections_file.is_some() || stdin {
            anyhow::ensure!(
                self.from.is_none()
                    && self.page.is_none()
                    && self.pages.is_none()
                    && self.chapter.is_empty()
                    && self.anchors.kind.is_none()
                    && self.anchors.rect.is_none()
                    && self.anchors.excerpt.is_empty(),
                "a selection batch cannot be combined with a single-source selection"
            );
            let batch: serde_json::Value = match self.selections_file {
                Some(path) if path != std::path::Path::new("-") => {
                    anyhow::ensure!(!stdin, "choose --stdin or --selections-file");
                    serde_json::from_reader(std::io::BufReader::new(std::fs::File::open(path)?))?
                }
                _ => serde_json::from_reader(std::io::stdin().lock())?,
            };
            anyhow::ensure!(
                batch.as_array().is_some_and(|a| !a.is_empty()),
                "expected a nonempty JSON selection array"
            );
            o["selections"] = batch;
        } else {
            o["from"] = json!(
                available_pdf(
                    db,
                    self.from
                        .as_deref()
                        .ok_or_else(|| anyhow!("choose --from, --selections-file or --stdin"))?
                )?
                .id
            );
            o["page"] = json!(self.page);
            o["pages"] = json!(self.pages);
            if !self.chapter.is_empty() {
                o["chapter"] = json!(self.chapter);
            }
            self.anchors.extend(o)?;
        }
        Ok(())
    }
}

pub(super) fn reorg(
    db: &AexusDatabase,
    output: &Output,
    action: ReorgAction,
    stdin: bool,
) -> Result<()> {
    anyhow::ensure!(
        !stdin
            || matches!(
                &action,
                ReorgAction::Create { .. } | ReorgAction::Append { .. }
            ),
        "--stdin requires doc reorg create or append"
    );
    let (verb, target, options) = match action {
        ReorgAction::Reorder {
            document,
            order,
            guard,
        } => {
            let mut o = guard.options(db)?;
            o["order"] = json!(order);
            ("reorder", Some(document), o)
        }
        ReorgAction::Create {
            title,
            folder,
            input,
            scope,
        } => {
            nonempty(&title, "title")?;
            let mut o = scope.options(db)?;
            o["title"] = json!(title);
            o["folder"] = json!(folder
                .as_deref()
                .map(|f| destination(db, f))
                .transpose()?
                .flatten());
            input.extend(db, &mut o, stdin)?;
            ("create", None, o)
        }
        ReorgAction::Append {
            document,
            input,
            guard,
        } => {
            let mut o = guard.options(db)?;
            input.extend(db, &mut o, stdin)?;
            ("append", Some(document), o)
        }
        ReorgAction::List { document, scope } => ("list", Some(document), scope.options(db)?),
        ReorgAction::Source {
            document,
            page,
            occurrence,
            scope,
        } => {
            let mut o = scope.options(db)?;
            o["page"] = json!(page);
            o["occurrence"] = json!(occurrence.map(|u| u.to_string().to_uppercase()));
            ("source", Some(document), o)
        }
        ReorgAction::Inherit {
            document,
            span,
            anchors,
            guard,
        } => {
            let mut o = guard.options(db)?;
            span.extend(&mut o);
            anchors.extend(&mut o)?;
            ("inherit", Some(document), o)
        }
        ReorgAction::Remove {
            document,
            span,
            guard,
        } => {
            let mut o = guard.options(db)?;
            span.extend(&mut o);
            ("remove", Some(document), o)
        }
        ReorgAction::Refresh { document, guard } => ("refresh", Some(document), guard.options(db)?),
    };
    let id = target
        .as_deref()
        .map(|s| available_pdf(db, s))
        .transpose()?
        .map(|doc| doc.id);
    let result = aexus_core::document_ops::reorg_document(db, verb, id.as_deref(), &options)?;
    output.emit(&result, || match result.as_array() {
        Some(rows) => rows
            .iter()
            .map(|r| r.to_string())
            .collect::<Vec<_>>()
            .join("\n"),
        None => result.to_string(),
    })
}
