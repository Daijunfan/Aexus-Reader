use super::{authored, branch, node, sheet, task, tree, CatalogEntry};
use crate::Skeleton::*;

pub(super) fn append(catalog: &mut Vec<CatalogEntry>) {
    catalog.extend([
        authored("swot", "SWOT Analysis", "Strategy",
            "Compare internal capabilities with external conditions.",
            vec![
                sheet("SWOT", "Independent software business", Matrix, "forest",
                    "Separate internal from external factors. Rank by impact and likelihood, then turn findings into actions.",
                    vec![
                        branch("Strengths", &["Fast native experience", "Local-first privacy", "Focused team"]).labelled(&["Internal"]),
                        branch("Weaknesses", &["Limited awareness", "Incomplete compatibility", "Small support capacity"]).labelled(&["Internal"]),
                        branch("Opportunities", &["Demand for offline tools", "Education partnerships", "Automation workflows"]).labelled(&["External"]),
                        branch("Threats", &["Established competitors", "Format changes", "Rising expectations"]).labelled(&["External"]),
                    ]),
                sheet("Response strategy", "Convert insight into action", Logic, "forest",
                    "For each major factor define an action, owner and evidence of progress.",
                    vec![
                        branch("Build on strengths", &["Demonstrate speed", "Publish clear privacy commitments"]),
                        branch("Improve weaknesses", &["Prioritize format fixtures", "Build onboarding resources"]),
                        branch("Capture opportunities", &["Create educator examples", "Document automation"]),
                        branch("Mitigate threats", &["Monitor compatibility", "Set clear quality gates"]),
                    ]),
            ]),
        authored("business-model", "Business Model Canvas", "Strategy",
            "Explore customer value, delivery and financial viability.",
            vec![
                sheet("Business model", "Neighborhood repair studio", Matrix, "paper",
                    "Use the nine blocks as hypotheses. Validate the riskiest assumptions first.",
                    vec![
                        branch("Customer segments", &["Households", "Small businesses", "Students"]),
                        branch("Value propositions", &["Affordable repair", "Transparent estimates", "Less waste"]),
                        branch("Channels", &["Walk-in studio", "Referral partners", "Local directory"]),
                        branch("Customer relationships", &["Repair updates", "Maintenance guidance"]),
                        branch("Revenue streams", &["Service fees", "Maintenance plans"]),
                        branch("Key resources", &["Experienced technicians", "Tools and parts"]),
                        branch("Key activities", &["Diagnosis", "Repair", "Quality checks"]),
                        branch("Key partners", &["Parts suppliers", "Community groups"]),
                        branch("Cost structure", &["Labor", "Rent", "Inventory"]),
                    ]),
            ]),
        authored("okr", "Objectives & Key Results", "Strategy",
            "Translate ambitious objectives into measurable outcomes.",
            vec![
                sheet("Quarterly OKRs", "Make onboarding effortless", Organization, "ocean",
                    "Example targets are illustrative. Replace with your baseline, target, owner and review cadence.",
                    vec![
                        tree("Objective 1 · Activation", vec![
                            task("First map completion ≥ 80%", "Product", 35),
                            task("Median start time < 2 minutes", "Design", 20),
                        ]),
                        tree("Objective 2 · Reliability", vec![
                            task("Import success ≥ 99%", "Engineering", 55),
                            task("Reduce critical bugs to zero", "QA", 40),
                        ]),
                        tree("Objective 3 · Adoption", vec![
                            task("Publish 20 usable examples", "Content", 15),
                            task("Increase return visits by 15%", "Research", 0),
                        ]),
                    ]),
            ]),
        authored("competitive-analysis", "Competitive Analysis", "Strategy",
            "Compare alternatives consistently across decision criteria.",
            vec![
                sheet("Comparison", "Landscape of note-taking tools", Matrix, "graphite",
                    "Describe observable strengths and trade-offs; do not use invented market-share or performance figures.",
                    vec![
                        branch("Native maps", &["Structured thinking", "Rich diagram editing", "Local files"]),
                        branch("Document editors", &["Long-form writing", "Simple collaboration", "Linear organization"]),
                        branch("Whiteboards", &["Spatial exploration", "Flexible canvas", "Facilitation"]),
                        branch("Paper workflows", &["No setup", "Tactile capture", "Manual sharing"]),
                    ]),
                sheet("Differentiation", "Where we can win", Mindmap, "graphite",
                    "Support every positioning claim with a specific validation method.",
                    vec![
                        branch("Customer need", &["Quick idea capture", "Trust in file ownership"]),
                        branch("Unique value", &["Native editing", "Portable artifacts"]),
                        branch("Evidence needed", &["Workflow interviews", "Usability benchmark"]),
                        branch("Positioning", &["Audience", "Promise", "Proof"]),
                    ]),
            ]),
        authored("risk-register", "Risk Register", "Strategy",
            "Identify, assess, mitigate and monitor project risks.",
            vec![
                sheet("Risks", "Release risk review", Left, "sunset",
                    "Record likelihood, impact, mitigation and owner. Reassess at each review rather than treating this as a static list.",
                    vec![
                        tree("Compatibility", vec![
                            task("Unknown format extensions", "Codec", 50),
                            node("Mitigation: test real archives"),
                        ]).labelled(&["High impact"]),
                        tree("Performance", vec![
                            task("Dense map redraw", "Canvas", 25),
                            node("Mitigation: benchmark 5,000 nodes"),
                        ]).labelled(&["High impact"]),
                        tree("Schedule", vec![
                            task("Integration bottleneck", "Lead", 0),
                            node("Mitigation: reserve regression window"),
                        ]).labelled(&["Medium impact"]),
                        tree("Adoption", vec![
                            task("Unfamiliar shortcuts", "Design", 10),
                            node("Mitigation: onboarding examples"),
                        ]).labelled(&["Medium impact"]),
                    ]),
            ]),
    ]);
}
