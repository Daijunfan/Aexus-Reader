use crate::{Sheet, Skeleton, Topic, Workbook};

fn branch(title: &str, leaves: &[&str]) -> Topic {
    Topic::with_children(
        title,
        leaves.iter().map(|title| Topic::new(*title)).collect(),
    )
}

pub fn workbook() -> Workbook {
    use Skeleton::*;
    let mut sheets = Vec::new();
    for kind in Skeleton::ALL {
        let (root, theme) = match kind {
            Mindmap | Clockwise | Counterclockwise | Left | Right => (
                Topic::with_children(
                    "Design a better day",
                    vec![
                        branch("Focus", &["Deep work", "Prioritize"]),
                        branch("Energy", &["Exercise", "Rest"]),
                        branch("Learning", &["Read", "Practice"]),
                        branch("Connect", &["Team", "Friends"]),
                    ],
                ),
                if kind == Clockwise {
                    "sunset"
                } else {
                    "aurora"
                },
            ),
            Logic | LogicLeft => (
                Topic::with_children(
                    "Product strategy",
                    vec![
                        branch("Why", &["Customer problem", "Evidence"]),
                        branch("What", &["Core value", "Differentiation"]),
                        branch("How", &["Prototype", "Validate", "Launch"]),
                    ],
                ),
                "academic",
            ),
            Bracket | BracketLeft => (
                Topic::with_children(
                    "Research synthesis",
                    vec![
                        branch("Observations", &["Interviews", "Survey results"]),
                        branch("Patterns", &["Recurring needs", "Friction"]),
                        branch("Decisions", &["Opportunity", "Next experiment"]),
                    ],
                ),
                "paper",
            ),
            Organization | OrganizationUp => (
                Topic::with_children(
                    "Leadership",
                    vec![
                        branch("Engineering", &["Platform", "Applications"]),
                        branch("Product", &["Design", "Research"]),
                        branch("Operations", &["Finance", "People"]),
                    ],
                ),
                "ocean",
            ),
            Tree | TreeLeft => (
                Topic::with_children(
                    "Knowledge base",
                    vec![
                        branch("Foundations", &["Principles", "Glossary"]),
                        branch("Guides", &["Getting started", "Troubleshooting"]),
                        branch("Reference", &["API", "Examples"]),
                    ],
                ),
                "forest",
            ),
            TimelineHorizontal
            | TimelineHorizontalUp
            | TimelineHorizontalDown
            | TimelineVertical => (
                Topic::with_children(
                    "Release roadmap",
                    vec![
                        branch("01 / Discover", &["Interviews", "Scope"]),
                        branch("02 / Design", &["Prototype", "Review"]),
                        branch("03 / Build", &["Implementation", "Testing"]),
                        branch("04 / Launch", &["Release", "Feedback"]),
                    ],
                ),
                "lavender",
            ),
            FishboneLeft | FishboneRight => (
                Topic::with_children(
                    "Delivery delays",
                    vec![
                        branch("People", &["Skills", "Handoffs"]),
                        branch("Process", &["Approval", "Planning"]),
                        branch("Tools", &["Reliability", "Automation"]),
                        branch("Materials", &["Availability", "Quality"]),
                        branch("Environment", &["Interruptions", "Capacity"]),
                        branch("Measurement", &["Metrics", "Feedback"]),
                    ],
                ),
                "morandi",
            ),
            Matrix | MatrixColumn => (
                Topic::with_children(
                    "Priority matrix",
                    vec![
                        branch("High impact", &["Quick wins", "Strategic bets"]),
                        branch("Low impact", &["Fill-ins", "Avoid"]),
                        branch("Follow-up", &["Owner", "Review date"]),
                    ],
                ),
                "classic",
            ),
            TreeTable | TreeTableVertical => (
                Topic::with_children(
                    "Operating playbook",
                    vec![
                        branch("Discover", &["Input", "Owner", "Deliverable"]),
                        branch("Execute", &["Tasks", "Checks", "Evidence"]),
                        branch("Review", &["Results", "Lessons", "Next action"]),
                    ],
                ),
                "academic",
            ),
        };
        let mut sheet = Sheet::new(kind.title_zh(), root);
        sheet.skeleton = kind;
        sheet.theme = theme.into();
        sheets.push(sheet);
    }
    let mut planning = branch(
        "Discovery",
        &["Interview users", "Map pain points", "Prioritize evidence"],
    );
    planning.skeleton = Some(Logic);
    let mut roadmap = branch("Roadmap", &["Research", "Prototype", "Pilot", "Release"]);
    roadmap.skeleton = Some(TimelineHorizontal);
    let mut risks = Topic::with_children(
        "Risk analysis",
        vec![
            branch("People", &["Handoffs"]),
            branch("Process", &["Dependencies"]),
            branch("Tools", &["Reliability"]),
            branch("Quality", &["Validation"]),
        ],
    );
    risks.skeleton = Some(FishboneRight);
    let mut team = Topic::with_children(
        "Team",
        vec![
            branch("Engineering", &["Platform", "Apps"]),
            branch("Design", &["Research", "UI"]),
        ],
    );
    team.skeleton = Some(Organization);
    let mut mixed = Sheet::new(
        "Mixed structures",
        Topic::with_children("Launch plan", vec![planning, roadmap, risks, team]),
    );
    mixed.theme = "ocean".into();
    sheets.push(mixed);
    Workbook::new(sheets)
}
