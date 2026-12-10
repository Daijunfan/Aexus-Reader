use super::{authored, branch, sheet, strings, tree, CatalogEntry, SheetSeed, TopicSeed};
use crate::Skeleton::*;

pub(super) fn append(catalog: &mut Vec<CatalogEntry>) {
    catalog.extend([
        authored("brainstorm", "Brainstorming", "Ideation",
            "Diverge, cluster and decide without losing promising ideas.",
            vec![
                SheetSeed {
                    links: vec![
                        ["Guided sample project", "Test with five people", "Validate"].map(str::to_owned),
                    ],
                    boundaries: vec![
                        strings(&["Diverge", "People", "Pain points", "Wild ideas"]),
                    ],
                    ..sheet("Idea canvas", "How might we improve onboarding?", Mindmap, "aurora",
                        "Start with a concrete question. Add ideas freely, then group and select a few experiments.",
                        vec![
                            TopicSeed {
                                notes: "Who feels the problem most?".into(),
                                ..branch("People", &["New customers", "Returning users", "Support team"])
                            },
                            branch("Pain points", &["Too many choices", "Unclear next step", "Repeated questions"]),
                            branch("Wild ideas", &["Interactive checklist", "Guided sample project", "Personalized welcome"]),
                            branch("Constraints", &["No account required", "Accessible by default", "Works offline"]),
                            branch("Quick wins", &["Simplify first screen", "Add contextual hints", "Show a completed example"]),
                            branch("Next experiments", &["Sketch three flows", "Test with five people", "Compare activation"]),
                        ])
                },
            ]),
        authored("scamper", "SCAMPER", "Ideation",
            "Seven creative prompts for improving an existing product.",
            vec![
                sheet("SCAMPER", "Redesign the everyday notebook", Clockwise, "candy",
                    "Explore each verb independently before selecting combinations. Keep ideas concrete and testable.",
                    vec![
                        branch("Substitute", &["Reusable paper", "Different binding"]),
                        branch("Combine", &["Notebook + planner", "Notes + habit tracker"]),
                        branch("Adapt", &["Borrow card sorting", "Use color-coded sections"]),
                        branch("Modify", &["Pocket-size edition", "Fold-out reference pages"]),
                        branch("Put to another use", &["Travel journal", "Meeting log"]),
                        branch("Eliminate", &["Remove redundant pages", "Reduce setup"]),
                        branch("Reverse", &["Start from outcomes", "Use back-to-front prompts"]),
                    ]),
            ]),
        authored("six-thinking-hats", "Six Thinking Hats", "Ideation",
            "Separate evidence, feelings, risks, benefits and ideas.",
            vec![
                sheet("Thinking hats", "Should we launch a pilot?", Mindmap, "classic",
                    "Move through one perspective at a time; the blue hat captures decisions and follow-up.",
                    vec![
                        branch("White · facts", &["Current usage", "Known constraints", "Missing evidence"]).labelled(&["Evidence"]),
                        branch("Red · feelings", &["Customer frustration", "Team confidence"]).labelled(&["Intuition"]),
                        branch("Black · risks", &["Support capacity", "Reliability concerns"]).labelled(&["Caution"]),
                        branch("Yellow · benefits", &["Faster learning", "Early feedback"]).labelled(&["Value"]),
                        branch("Green · alternatives", &["Limited beta", "Partner trial", "Prototype only"]).labelled(&["Ideas"]),
                        branch("Blue · process", &["Agree criteria", "Timebox decision", "Record next steps"]).labelled(&["Facilitation"]),
                    ]),
            ]),
        authored("concept-map", "Concept Map", "Ideation",
            "Show how concepts support or influence one another.",
            vec![
                SheetSeed {
                    links: vec![
                        ["Protected lanes", "Cycling", "Enable"].map(str::to_owned),
                        ["Public transit", "Lower emissions", "Supports"].map(str::to_owned),
                        ["Integrated fares", "Better access", "Improves"].map(str::to_owned),
                    ],
                    ..sheet("Concept network", "Sustainable transport", Mindmap, "forest",
                        "Use labeled relationships for connections that are not parent–child hierarchies.",
                        vec![
                            branch("Demand", &["Commuting", "Delivery", "Leisure"]),
                            branch("Modes", &["Walking", "Cycling", "Public transit"]),
                            branch("Infrastructure", &["Protected lanes", "Transit hubs", "Charging points"]),
                            branch("Outcomes", &["Lower emissions", "Better access", "Safer streets"]),
                            branch("Policies", &["Parking reform", "Integrated fares", "Street design"]),
                        ])
                },
            ]),
        authored("decision-map", "Decision Map", "Ideation",
            "Break a decision into options, criteria and validation.",
            vec![
                SheetSeed {
                    summaries: vec![
                        strings(&["Compare", "Paper sketch", "Clickable mockup", "Native prototype"]),
                    ],
                    ..sheet("Decision", "Choose a prototyping approach", Logic, "academic",
                        "Document what is being decided, which evidence matters and why the chosen option wins.",
                        vec![
                            branch("Define the goal", &["Test core assumptions", "Minimize build time"]),
                            tree("Options", vec![
                                branch("Paper sketch", &["Fastest iteration", "Low interaction fidelity"]),
                                branch("Clickable mockup", &["Test navigation", "Moderate setup"]),
                                branch("Native prototype", &["Real performance", "Higher effort"]),
                            ]).structured(Organization),
                            branch("Criteria", &["Learning value", "Time required", "Reversibility"]),
                            branch("Decision record", &["Selected option", "Reason", "Review date"]),
                        ])
                },
            ]),
    ]);
}
