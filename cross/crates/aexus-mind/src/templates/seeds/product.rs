use super::{authored, branch, sheet, task, tree, CatalogEntry, SheetSeed};
use crate::Skeleton::*;

pub(super) fn append(catalog: &mut Vec<CatalogEntry>) {
    catalog.extend([
        authored("product-discovery", "Product Discovery", "Product",
            "Turn customer problems into hypotheses and experiments.",
            vec![
                SheetSeed {
                    links: vec![
                        ["Sample map reduces friction", "Prototype sample flow", "Test"].map(str::to_owned),
                    ],
                    ..sheet("Discovery", "Improve first-run experience", Mindmap, "ocean",
                        "Capture observations before proposing solutions. Link each experiment to a hypothesis.",
                        vec![
                            branch("Audience", &["New users", "Power users", "Support agents"]),
                            branch("Research", &["Interview recent signups", "Observe task completion", "Review support themes"]),
                            branch("Problems", &["Unclear starting point", "Fear of losing work", "Hidden shortcuts"]),
                            branch("Hypotheses", &["Sample map reduces friction", "Visible autosave builds trust", "Inline hints improve speed"]),
                            tree("Experiments", vec![
                                task("Prototype sample flow", "Design", 25),
                                task("Run usability sessions", "Research", 0),
                                task("Measure completion", "Product", 0),
                            ]).structured(Right),
                            branch("Success signals", &["First map created", "Time to first edit", "Return within a week"]),
                        ])
                },
                sheet("Interview guide", "Customer interview", Right, "paper",
                    "Ask about actual past behavior; avoid leading participants toward the proposed feature.",
                    vec![
                        branch("Context", &["Tell me about your last project", "What tools did you use?"]),
                        branch("Current workflow", &["What happened first?", "Where did you pause?", "What did you do next?"]),
                        branch("Pain & workarounds", &["What was frustrating?", "How did you solve it?"]),
                        branch("Wrap-up", &["What would you change?", "May we follow up?"]),
                    ]),
            ]),
        authored("user-journey", "User Journey Map", "Product",
            "Map the sequence from discovery to ongoing use.",
            vec![
                sheet("Journey", "First week with a new app", TimelineHorizontal, "morandi",
                    "Add evidence, user goals and friction under each stage. Replace the example journey with observed behavior.",
                    vec![
                        branch("Discover", &["Sees recommendation", "Checks trust signals", "Needs clear benefits"]).labelled(&["Awareness"]),
                        branch("Evaluate", &["Compares alternatives", "Checks price and privacy", "Needs quick demo"]),
                        branch("Start", &["Opens sample", "Creates first map", "Needs guidance"]),
                        branch("Use", &["Adds real content", "Learns shortcuts", "Needs predictable editing"]),
                        branch("Return", &["Reopens recent work", "Shares export", "Needs continuity"]),
                    ]),
            ]),
        authored("feature-prioritization", "Feature Prioritization", "Product",
            "Compare high/low impact against implementation effort.",
            vec![
                sheet("Impact × effort", "Feature priority matrix", Matrix, "aurora",
                    "Estimate user impact and implementation effort consistently. Revisit assumptions when evidence changes.",
                    vec![
                        branch("High impact · Low effort", &["Keyboard hints", "Recent documents", "Export presets"]).labelled(&["Do first"]),
                        branch("High impact · High effort", &["Rich editor", "Advanced layout", "Import fidelity"]).labelled(&["Plan"]),
                        branch("Low impact · Low effort", &["Minor icon polish", "Extra color presets"]).labelled(&["Optional"]),
                        branch("Low impact · High effort", &["Rare transitions", "Complex customization"]).labelled(&["Defer"]),
                    ]),
            ]),
        authored("product-roadmap", "Product Roadmap", "Product",
            "Communicate outcome-driven horizons, not just feature lists.",
            vec![
                sheet("Roadmap", "Product direction", TimelineHorizontal, "midnight",
                    "Now/Next/Later horizons express relative confidence, not promised dates.",
                    vec![
                        branch("Now", &["Reliable editing", "Import compatibility", "Reduce first-run friction"]).labelled(&["Committed"]),
                        branch("Next", &["Reusable templates", "Advanced structures", "Better export controls"]).labelled(&["Planned"]),
                        branch("Later", &["Large-map performance", "Presentation polish", "Extensible workflow"]).labelled(&["Explore"]),
                        branch("Success", &["Task completion", "Crash-free sessions", "File round-trip accuracy"]),
                    ]),
                sheet("Release readiness", "Quality gates", Bracket, "academic",
                    "Define exit criteria before marking a release ready.",
                    vec![
                        branch("Functionality", &["Acceptance scenarios", "Regression checklist", "Compatibility fixtures"]),
                        branch("Experience", &["Keyboard navigation", "Accessibility", "Visual consistency"]),
                        branch("Operations", &["Packaging", "Documentation", "Rollback plan"]),
                    ]),
            ]),
        authored("product-requirements", "Product Requirements", "Product",
            "Connect scope, behavior and acceptance criteria.",
            vec![
                sheet("PRD", "Offline template gallery", Logic, "academic",
                    "Replace the example with your feature; make each acceptance criterion observable.",
                    vec![
                        branch("Problem", &["Blank canvas anxiety", "Repeated setup effort"]),
                        branch("Goals", &["Faster start", "Editable examples", "Works offline"]),
                        branch("Non-goals", &["Cloud marketplace", "Account requirement"]),
                        tree("Requirements", vec![
                            branch("Discover", &["Search", "Category filter", "Preview"]),
                            branch("Create", &["Open editable copy", "Fresh identifiers", "Preserve template original"]),
                            branch("Manage", &["Recent use", "Clear empty state"]),
                        ]).structured(Tree),
                        branch("Acceptance", &["New copy is independent", "All cards preview real geometry", "Keyboard selection works"]),
                        branch("Open questions", &["Localization", "Preview cache"]),
                    ]),
            ]),
    ]);
}
