#[derive(clap::Args)]
pub(super) struct DueArgs {
    #[command(flatten)]
    scope: Scope,
    #[arg(long)]
    deck: Option<String>,
    #[arg(long)]
    state: Option<String>,
    #[arg(long, short = 'c', value_parser = clap::value_parser!(i32).range(0..=15))]
    color: Option<i32>,
    #[arg(long, alias = "tags", value_delimiter = ',')]
    tag: Vec<String>,
    #[arg(long)]
    all: bool,
    #[arg(long, short = 'n')]
    limit: Option<usize>,
}
#[derive(clap::Args)]
pub(super) struct RateArgs {
    #[command(flatten)]
    scope: Scope,
    #[arg(value_name = "CARD")]
    id: Option<String>,
    #[arg(value_name = "GRADE")]
    grade: Option<String>,
    #[arg(long, alias = "id", conflicts_with = "id")]
    card: Option<String>,
    #[arg(long)]
    next: bool,
    #[arg(long, alias = "grade", short = 'r', conflicts_with = "grade")]
    rating: Option<String>,
    #[arg(long,aliases=["algo","scheduler"])]
    algorithm: Option<String>,
    #[arg(long)]
    retention: Option<f64>,
    #[arg(long,default_value_t=1500,value_parser=clap::value_parser!(i32).range(0..))]
    duration_ms: i32,
    #[arg(long)]
    deck: Option<String>,
}
#[derive(clap::Args)]
pub(super) struct StatsArgs {
    #[command(flatten)]
    scope: Scope,
    #[arg(long)]
    deck: Option<String>,
}
#[derive(clap::Args)]
pub(super) struct CardArgs {
    #[command(flatten)]
    scope: Scope,
    #[arg(required_unless_present = "card", conflicts_with = "card")]
    id: Option<String>,
    #[arg(long, alias = "id")]
    card: Option<String>,
}
#[derive(clap::Args)]
pub(super) struct ResetArgs {
    #[command(flatten)]
    scope: Scope,
    #[arg(long)]
    deck: Option<String>,
    #[arg(long, alias = "id", conflicts_with = "id")]
    card: Option<String>,
    id: Option<String>,
}
impl Action {
    pub(super) fn uses_host(&self) -> bool {
        matches!(
            self,
            Self::Open(_)
                | Self::Ui(ReviewControls {
                    persisted: false,
                    ..
                })
        )
    }
    pub(super) fn mutates_history(&self) -> bool {
        matches!(
            self,
            Self::Undo { .. }
                | Self::GenerateFromStudy(_)
                | Self::Sync(_)
                | Self::Refresh { .. }
                | Self::ResetDeck(_)
                | Self::Delete(_)
                | Self::Rate(_)
                | Self::Ui(_)
                | Self::Create { .. }
                | Self::Edit { .. }
                | Self::Star { .. }
                | Self::Reschedule { .. }
                | Self::DeckRename { .. }
                | Self::DeckDelete { .. }
                | Self::NodeAdd { .. }
                | Self::NodeRemove { .. }
        )
    }
}
fn parse_algorithm(raw: &str) -> Result<ReviewAlgorithm> {
    if raw.eq_ignore_ascii_case("fsrs-v5") {
        return Ok(ReviewAlgorithm::Fsrs);
    }
    ReviewAlgorithm::from_str_opt(raw).with_context(|| format!("Unknown scheduler {raw}"))
}
fn parse_grade(raw: &str) -> Result<ReviewRating> {
    match raw.trim().to_lowercase().as_str() {
        "1" | "again" | "fail" | "重复" | "重来" => Ok(ReviewRating::Again),
        "2" | "hard" | "困难" | "难" => Ok(ReviewRating::Hard),
        "3" | "good" | "良好" | "一般" | "中" => Ok(ReviewRating::Good),
        "4" | "easy" | "简单" | "容易" | "易" => Ok(ReviewRating::Easy),
        _ => Err(anyhow!("Unknown rating {raw}")),
    }
}
fn optional_reload(db: &AexusDatabase, offline: bool) -> bool {
    !offline
        && super::native_socket::request_control(
            db,
            "app.reload",
            json!({}),
            std::time::Duration::from_millis(500),
        )
        .is_ok()
}
fn due_filtered(db: &AexusDatabase, out: &Output, a: DueArgs) -> Result<()> {
    let sid = study(db, a.scope)?;
    let state = a
        .state
        .as_deref()
        .map(|s| match s.to_ascii_lowercase().as_str() {
            "new" | "0" => Ok(FlashcardState::New),
            "learning" | "1" => Ok(FlashcardState::Learning),
            "review" | "2" => Ok(FlashcardState::Review),
            "relearning" | "3" => Ok(FlashcardState::Relearning),
            _ => Err(anyhow!("Unknown card state {s}")),
        })
        .transpose()?;
    let mut cards = db.list_flashcards(sid.as_deref(), (!a.all).then(now_millis))?;
    let tags = a
        .tag
        .iter()
        .map(|s| s.trim())
        .filter(|s| !s.is_empty())
        .collect::<HashSet<_>>();
    cards.retain(|c| {
        flashcard_allowed(c)
            && a.deck
                .as_deref()
                .filter(|d| !d.is_empty())
                .is_none_or(|d| c.deck_name == d)
            && state.is_none_or(|s| c.state == s)
            && a.color.is_none_or(|color| c.color_index == color)
            && (tags.is_empty() || c.tags.iter().any(|t| tags.contains(t.as_str())))
    });
    if let Some(n) = a.limit.filter(|n| *n > 0) {
        cards.truncate(n);
    }
    let ids = cards.iter().map(|c| c.id.clone()).collect();
    let human = cards
        .iter()
        .map(|c| format!("{}  [{}] {}", c.id, c.deck_name, c.front_title))
        .collect::<Vec<_>>()
        .join("\n");
    write_output(out, json!(cards), ids, human)
}
fn rate_one(db: &AexusDatabase, out: &Output, a: RateArgs, offline: bool) -> Result<()> {
    let sid = study(db, a.scope)?;
    let raw = a.card.or(a.id);
    let next = a.next
        || raw
            .as_deref()
            .is_some_and(|s| s.eq_ignore_ascii_case("next"));
    ensure!(
        !a.next
            || raw
                .as_deref()
                .is_none_or(|s| s.eq_ignore_ascii_case("next")),
        "Choose either --next or a card ID"
    );
    let cards = db.list_flashcards(sid.as_deref(), next.then(now_millis))?;
    let c = if next {
        cards
            .iter()
            .find(|c| flashcard_allowed(c) && a.deck.as_deref().is_none_or(|d| c.deck_name == d))
            .context("No due flashcard in selected scope")?
    } else {
        let picked = pick(&cards, raw.as_deref().context("Missing card ID or next")?)?;
        check_flashcard_allowed(picked)?;
        picked
    };
    let grade = parse_grade(a.rating.or(a.grade).as_deref().unwrap_or("good"))?;
    let algorithm = a.algorithm.as_deref().map(parse_algorithm).transpose()?;
    if let Some(retention) = a.retention {
        ensure!(
            retention.is_finite() && retention > 0. && retention < 1.,
            "--retention must be between 0 and 1"
        );
    }
    let preview =
        db.rate_flashcard_with_options(&c.id, grade, a.duration_ms, algorithm, a.retention)?;
    optional_reload(db, offline);
    let mut data = serde_json::to_value(&preview)?;
    data["card"] = json!(preview.updated_card);
    data["log"] = json!(preview.review_log);
    write_output(
        out,
        data,
        vec![c.id.clone()],
        format!("Rated {} · {}", c.id, preview.formatted_interval),
    )
}
include!("review_stats.rs");
fn reset_deck(db: &AexusDatabase, out: &Output, a: ResetArgs, offline: bool) -> Result<()> {
    let sid = study(db, a.scope)?;
    let selector = a.card.or(a.id);
    ensure!(
        sid.is_some() || selector.is_some(),
        "Select a study set or card to reset"
    );
    let id = selector
        .as_deref()
        .map(|s| -> Result<String> {
            let cards = db.list_flashcards(sid.as_deref(), None)?;
            let picked = pick(&cards, s)?;
            check_flashcard_allowed(picked)?;
            Ok(picked.id.clone())
        })
        .transpose()?;
    if id.is_none() && ai_guard::is_page_restricted() {
        let cards = db.list_flashcards(sid.as_deref(), None)?;
        for c in cards.iter().filter(|c| {
            a.deck
                .as_deref()
                .filter(|d| !d.is_empty())
                .is_none_or(|d| c.deck_name == d)
        }) {
            check_flashcard_allowed(c)?;
        }
    }
    let count = db.reset_review_progress(sid.as_deref(), a.deck.as_deref(), id.as_deref())?;
    optional_reload(db, offline);
    write_output(
        out,
        json!({"resetCount":count,"studySetID":sid,"deckName":a.deck}),
        vec![count.to_string()],
        format!("Reset {count} cards"),
    )
}
fn remove_card(db: &AexusDatabase, out: &Output, a: CardArgs, offline: bool) -> Result<()> {
    let sid = study(db, a.scope)?;
    let cards = db.list_flashcards(sid.as_deref(), None)?;
    let c = pick(
        &cards,
        a.card.or(a.id).as_deref().context("Missing card ID")?,
    )?;
    check_flashcard_allowed(c)?;
    db.delete_flashcard(&c.id)?;
    optional_reload(db, offline);
    write_output(
        out,
        json!({"deleted":true,"cardID":c.id,"frontTitle":c.front_title}),
        vec![c.id.clone()],
        format!("Deleted {}", c.front_title),
    )
}
