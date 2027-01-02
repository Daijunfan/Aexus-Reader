#[derive(clap::Args)]
pub(super) struct ReviewOpen {
    #[arg(
        value_name = "DECK",
        required_unless_present = "studyset",
        conflicts_with = "studyset"
    )]
    id: Option<String>,
    #[arg(long,short='s',aliases=["deck-id","id","studyset-id"])]
    studyset: Option<String>,
}
#[derive(clap::Args)]
pub(super) struct ReviewControls {
    #[command(flatten)]
    scope: Scope,
    #[arg(value_name = "TAB", conflicts_with = "tab")]
    positional_tab: Option<String>,
    #[arg(long, alias = "view")]
    tab: Option<String>,
    #[arg(long, alias = "id")]
    card: Option<String>,
    #[arg(long)]
    deck: Option<String>,
    #[arg(long, alias = "context")]
    drawer: Option<String>,
    #[arg(long)]
    rating: Option<String>,
    #[arg(long, alias = "document")]
    doc: Option<String>,
    #[arg(long)]
    tag: Option<String>,
    #[arg(long, allow_hyphen_values = true)]
    color: Option<String>,
    #[arg(long)]
    sort: Option<String>,
    #[arg(long, alias = "query")]
    search: Option<String>,
    #[arg(long)]
    selected_cards: Option<String>,
    #[arg(long,num_args=0..=1,default_missing_value="true",default_value_t=false,action=clap::ArgAction::Set)]
    persisted: bool,
    #[arg(long,aliases=["revealed","back"],num_args=0..=1,default_missing_value="true",conflicts_with="no_flip")]
    flip: Option<bool>,
    #[arg(long)]
    no_flip: bool,
    #[arg(long,num_args=0..=1,default_missing_value="true",conflicts_with="no_front")]
    front: Option<bool>,
    #[arg(long)]
    no_front: bool,
    #[arg(long,alias="left",num_args=0..=1,default_missing_value="true",conflicts_with="no_queue_sidebar")]
    queue_sidebar: Option<bool>,
    #[arg(long)]
    no_queue_sidebar: bool,
    #[arg(long,num_args=0..=1,default_missing_value="true",conflicts_with="no_due_only")]
    due_only: Option<bool>,
    #[arg(long)]
    no_due_only: bool,
    #[arg(long,alias="starred",num_args=0..=1,default_missing_value="true",conflicts_with="no_starred_only")]
    starred_only: Option<bool>,
    #[arg(long)]
    no_starred_only: bool,
    #[arg(long,num_args=0..=1,default_missing_value="true",conflicts_with="no_single_line")]
    single_line: Option<bool>,
    #[arg(long)]
    no_single_line: bool,
    #[arg(long,num_args=0..=1,default_missing_value="true",conflicts_with="no_multi_select")]
    multi_select: Option<bool>,
    #[arg(long)]
    no_multi_select: bool,
}

fn open_review(db: &AexusDatabase, out: &Output, a: ReviewOpen, offline: bool) -> Result<()> {
    ensure!(!offline, "Opening a review deck requires a live reader");
    let study = study_set(
        db,
        a.studyset.or(a.id).as_deref().context("Missing deck ID")?,
        false,
    )?;
    let ack = super::live::ui(
        db,
        super::live::UiCommands::Open {
            surface: None,
            doc: None,
            studyset: None,
            review: Some(study.id.clone()),
            node: None,
            folder: None,
            page: None,
        },
    )?;
    write_output(
        out,
        ack,
        vec![study.id],
        format!("Opened review deck {}", study.title),
    )
}
fn cleared(raw: &str) -> &str {
    let s = raw.trim();
    if ["all", "any", "none", "clear"]
        .iter()
        .any(|v| s.eq_ignore_ascii_case(v))
    {
        ""
    } else {
        s
    }
}
fn ui_tab(raw: &str) -> Result<&'static str> {
    match raw.to_ascii_lowercase().as_str() {
        "deckhome" | "decks" | "home" => Ok("decks"),
        "due" | "duestage" | "duequeue" | "session" | "review" => Ok("dueQueue"),
        "cram" | "cramall" | "cramallstage" | "practiceall" | "practice" => Ok("practiceAll"),
        "incorrect" | "mistakes" => Ok("incorrect"),
        "browser" | "cardbrowser" | "list" | "cards" => Ok("browser"),
        "stats" | "heatmap" | "statsheatmap" | "analytics" => Ok("analytics"),
        _ => Err(anyhow!("Unknown review tab {raw}")),
    }
}
fn ui_drawer(raw: &str) -> Result<&'static str> {
    match raw.to_ascii_lowercase().as_str() {
        "sourcecard" => Ok("sourceCard"),
        "originalbookpdf" => Ok("originalBookPDF"),
        "mindmapposition" => Ok("mindMapPosition"),
        "dualsplit" => Ok("dualSplit"),
        "card" | "source-card" | "excerpt" => Ok("card"),
        "closed" | "none" | "false" | "off" => Ok("none"),
        "context" | "dual" | "both" | "split" | "on" | "true" => Ok("context"),
        "mindmap" | "map" | "node" | "brain" => Ok("mindmap"),
        "source" | "pdf" | "book" | "origin" | "document" => Ok("document"),
        _ => Err(anyhow!("Unknown review drawer {raw}")),
    }
}
fn review_controls(
    db: &AexusDatabase,
    out: &Output,
    a: ReviewControls,
    offline: bool,
) -> Result<()> {
    let mut scope = study(db, a.scope)?;
    let mut patch = serde_json::Map::new();
    let request_id = uuid::Uuid::new_v4().to_string().to_uppercase();
    if let Some(tab) = a.tab.or(a.positional_tab) {
        patch.insert("tab".into(), ui_tab(&tab)?.into());
    }
    if let Some(card) = a.card {
        let cards = db.list_flashcards(scope.as_deref(), None)?;
        let c = pick(&cards, &card)?;
        check_flashcard_allowed(c)?;
        scope = Some(c.study_set_id.clone());
        patch.insert("cardID".into(), c.id.clone().into());
    }
    if let Some(s) = &a.deck {
        patch.insert("deckName".into(), cleared(s).into());
    }
    let flag = |v: Option<bool>, n: bool| v.or(n.then_some(false));
    let multi = flag(a.multi_select, a.no_multi_select);
    let back = flag(a.flip, a.no_flip);
    let front = flag(a.front, a.no_front);
    ensure!(
        back.is_none() || front.is_none(),
        "Use --flip or --front once"
    );
    for (key, v) in [
        ("isBackRevealed", back.or(front.map(|f| !f))),
        ("compact", flag(a.single_line, a.no_single_line)),
        ("multiSelect", multi),
        ("dueOnly", flag(a.due_only, a.no_due_only)),
        ("leftSidebar", flag(a.queue_sidebar, a.no_queue_sidebar)),
        ("starredOnly", flag(a.starred_only, a.no_starred_only)),
    ] {
        if let Some(v) = v {
            patch.insert(key.into(), v.into());
        }
    }
    if let Some(raw) = a.selected_cards {
        let available = db.list_flashcards(scope.as_deref(), None)?;
        let mut ids = Vec::new();
        if !raw.trim().is_empty()
            && !matches!(raw.trim().to_ascii_lowercase().as_str(), "none" | "clear")
        {
            for s in raw.split(',').map(str::trim).filter(|s| !s.is_empty()) {
                let c = pick(&available, s)?;
                check_flashcard_allowed(c)?;
                ensure!(
                    scope.as_deref().is_none_or(|sid| sid == c.study_set_id),
                    "Selected cards must belong to one study"
                );
                scope = Some(c.study_set_id.clone());
                if !ids.contains(&c.id) {
                    ids.push(c.id.clone());
                }
            }
            ensure!(!ids.is_empty(), "Invalid card selection");
        }
        ensure!(
            multi != Some(false) || ids.is_empty(),
            "Selected cards require multi-selection"
        );
        patch.insert("selectedCardIDs".into(), json!(ids));
    }
    if let Some(s) = a.drawer {
        patch.insert("rightDrawer".into(), ui_drawer(&s)?.into());
    }
    if let Some(s) = a.rating {
        let r = if cleared(&s).is_empty() || s == "0" {
            0
        } else {
            parse_grade(&s)?.raw_value()
        };
        patch.insert("rating".into(), json!(r));
    }
    if scope.is_none() && !offline && !a.persisted {
        if let Ok(status) = super::native_socket::request_control(
            db,
            "app.status",
            json!({}),
            std::time::Duration::from_millis(220),
        ) {
            let route = status.get("activeRoute").or_else(|| status.get("route"));
            if let Some(r) = route.filter(|r| {
                r["kind"]
                    .as_str()
                    .is_some_and(|k| matches!(k, "review" | "reviewDeck"))
            }) {
                scope = r["studySetID"]
                    .as_str()
                    .or_else(|| r["studySetId"].as_str())
                    .map(str::to_owned);
            }
        }
    }
    if let Some(s) = a.doc {
        let target = cleared(&s);
        let doc_id = if target.is_empty() {
            String::new()
        } else {
            let d = document(db, target, false)?;
            ai_guard::check_document_allowed(&d.id)?;
            let cards = db.list_flashcards(scope.as_deref(), None)?;
            ensure!(
                cards
                    .iter()
                    .any(|c| flashcard_allowed(c)
                        && c.document_id.as_deref() == Some(d.id.as_str())
                        && a.deck
                            .as_deref()
                            .map(cleared)
                            .filter(|s| !s.is_empty())
                            .is_none_or(|s| s == c.deck_name)),
                "Document is not a card source in the selected scope"
            );
            d.id
        };
        patch.insert("documentID".into(), doc_id.into());
    }
    if let Some(s) = a.color {
        let n = if cleared(&s).is_empty() {
            -1
        } else {
            s.parse::<i32>()?
        };
        ensure!((-1..=15).contains(&n), "Invalid color");
        patch.insert("colorIndex".into(), n.into());
    }
    if let Some(s) = a.tag {
        patch.insert("tag".into(), cleared(&s).into());
    }
    if let Some(s) = a.search {
        patch.insert("search".into(), s.into());
    }
    if let Some(raw) = a.sort {
        let s = [
            "addedDateDescending",
            "dueDateAscending",
            "sourcePageOrder",
            "titleAlphabetical",
            "randomShuffle",
            "difficultyDescending",
        ]
        .into_iter()
        .find(|s| s.eq_ignore_ascii_case(&raw))
        .context("Unknown review queue sort")?;
        patch.insert("sort".into(), s.into());
    }
    ensure!(!patch.is_empty(), "No review UI change supplied");
    if let Some(s) = scope {
        patch.insert("studySetID".into(), s.into());
    }
    patch.insert("requestID".into(), request_id.clone().into());
    let mut payload = Value::Object(patch);
    db.set_kv("review.ui.command", &payload.to_string())?;
    let notified = optional_reload(db, offline || a.persisted);
    let mut applied = false;
    if notified {
        let deadline = std::time::Instant::now() + std::time::Duration::from_millis(600);
        loop {
            if let Some(reply) = db
                .get_kv("review.ui.applied")?
                .and_then(|v| serde_json::from_str::<Value>(&v).ok())
                .filter(|r| {
                    r["requestID"].as_str() == Some(request_id.as_str()) && r["applied"] == true
                })
            {
                payload["appliedState"] = reply;
                applied = true;
                break;
            }
            if std::time::Instant::now() >= deadline {
                break;
            }
            std::thread::sleep(std::time::Duration::from_millis(20));
        }
    }
    let message = if applied {
        "Review controls applied"
    } else {
        "Review controls queued for matching workspace"
    };
    payload["delivery"] = json!({"persisted":true,"liveWorkspaceNotified":notified,"applied":applied,"queued":!applied,"message":message});
    write_output(
        out,
        payload,
        vec![request_id],
        message.to_owned(),
    )
}
