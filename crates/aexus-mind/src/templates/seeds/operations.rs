use super::{authored, branch, node, sheet, task, tree, CatalogEntry, TopicSeed};
use crate::Skeleton::*;

pub(super) fn append(catalog: &mut Vec<CatalogEntry>) {
    catalog.extend([
        authored("root-cause", "Root Cause Analysis", "Operations",
            "Use a real fishbone diagram to investigate a recurring problem.",
            vec![
                sheet("Fishbone", "Repeated delivery delays", FishboneRight, "morandi",
                    "Treat causes as hypotheses, not facts. Validate with evidence and avoid blaming individuals.",
                    vec![
                        branch("People", &["Unclear ownership", "Training gaps", "Staff availability"]),
                        branch("Methods", &["Approval queue", "Handoff ambiguity", "Rework"]),
                        branch("Equipment", &["Unreliable tools", "Slow builds", "Manual steps"]),
                        branch("Materials", &["Missing inputs", "Late dependencies", "Quality issues"]),
                        branch("Measurement", &["No lead-time baseline", "Incomplete status tracking"]),
                        branch("Environment", &["Interruptions", "Competing priorities", "Time zone gaps"]),
                    ]),
                sheet("Countermeasures", "Test the strongest causes", Logic, "morandi",
                    "Choose a measurable countermeasure for each validated root cause.",
                    vec![
                        tree("Evidence", vec![
                            task("Measure queue time", "Operations", 0),
                            task("Review recent handoffs", "Team lead", 0),
                        ]),
                        tree("Experiments", vec![
                            task("Clarify decision owner", "", 0),
                            task("Automate repeated check", "", 0),
                        ]),
                        branch("Evaluation", &["Compare lead time", "Check unintended effects", "Keep or revise"]),
                    ]),
            ]),
        authored("five-whys", "Five Whys", "Operations",
            "Trace an observed issue toward a testable root cause.",
            vec![
                sheet("Why chain", "Late customer response", LogicLeft, "academic",
                    "Do not force exactly five causes. Stop at a plausible, actionable cause supported by evidence.",
                    vec![
                        tree("Why 1 · Request waited", vec![
                            tree("Why 2 · Ownership unclear", vec![
                                tree("Why 3 · No triage rule", vec![
                                    tree("Why 4 · Process changed", vec![
                                        TopicSeed {
                                            notes: "Check whether this explanation fits actual evidence.".into(),
                                            ..node("Why 5 · Review missed").labelled(&["Hypothesis"])
                                        },
                                    ]),
                                ]),
                            ]),
                        ]),
                        branch("Evidence", &["Request timestamps", "Assignment records", "Process change notes"]),
                        branch("Countermeasure", &["Assign triage owner", "Document routing rule", "Review response time"]),
                    ]),
            ]),
        authored("incident-retrospective", "Incident Retrospective", "Operations",
            "Review impact, response, evidence and corrective action.",
            vec![
                sheet("Incident timeline", "Service interruption review", TimelineHorizontalUp, "graphite",
                    "Use actual timestamps and verified observations. Keep uncertainty visible.",
                    vec![
                        branch("Detection", &["Monitoring signal", "Initial report"]),
                        branch("Assessment", &["Scope affected", "Confirm severity"]),
                        branch("Response", &["Assign coordinator", "Apply mitigation"]),
                        branch("Recovery", &["Validate service", "Communicate restoration"]),
                        branch("Follow-up", &["Collect evidence", "Document decisions"]),
                    ]),
                sheet("Learning review", "Make recurrence less likely", FishboneLeft, "graphite",
                    "Create action items with owners and success criteria. Focus on system conditions rather than blame.",
                    vec![
                        branch("Detection", &["Alert quality", "Visibility gaps"]),
                        branch("Response", &["Role clarity", "Runbook accuracy"]),
                        branch("Dependencies", &["Change coordination", "External assumptions"]),
                        branch("Validation", &["Test coverage", "Rollback readiness"]),
                        tree("Actions", vec![
                            task("Improve detection", "Operations", 0),
                            task("Practice recovery", "Team", 0),
                        ]),
                    ]),
            ]),
        authored("process-map", "Process Map", "Operations",
            "Document a repeatable workflow with inputs and quality checks.",
            vec![
                sheet("Workflow", "Handle a customer request", TimelineHorizontalDown, "ocean",
                    "Add decision rules, responsibilities and expected outputs at each stage.",
                    vec![
                        branch("Receive", &["Capture request", "Confirm contact"]),
                        branch("Triage", &["Classify need", "Set priority"]),
                        branch("Investigate", &["Collect context", "Reproduce issue"]),
                        branch("Resolve", &["Apply solution", "Verify result"]),
                        branch("Close", &["Confirm outcome", "Record learning"]),
                    ]),
                sheet("Standard operating procedure", "Customer request playbook", TreeTable, "academic",
                    "Use this hierarchical table to keep inputs and outputs visible under each activity.",
                    vec![
                        tree("Receive", vec![
                            branch("Input", &["Customer message", "Context"]),
                            branch("Output", &["Tracked request", "Acknowledgement"]),
                        ]),
                        tree("Triage", vec![
                            branch("Input", &["Request details"]),
                            branch("Output", &["Priority", "Assigned owner"]),
                        ]),
                        tree("Resolve", vec![
                            branch("Input", &["Reproduction steps"]),
                            branch("Output", &["Solution", "Validation"]),
                        ]),
                        tree("Close", vec![
                            branch("Input", &["Confirmed outcome"]),
                            branch("Output", &["Record", "Follow-up action"]),
                        ]),
                    ]),
            ]),
        authored("quality-checklist", "Quality Checklist", "Operations",
            "Define inspection criteria and corrective actions.",
            vec![
                sheet("Quality controls", "Document quality review", TreeTableVertical, "forest",
                    "Mark a check complete only when its evidence is available. Add corrective actions for failed criteria.",
                    vec![
                        tree("Content", vec![
                            branch("Check", &["Complete sections", "Accurate claims"]),
                            branch("Evidence", &["Reviewed source notes", "Approved outline"]),
                        ]),
                        tree("Presentation", vec![
                            branch("Check", &["Readable text", "Consistent formatting"]),
                            branch("Evidence", &["Visual inspection", "Export preview"]),
                        ]),
                        tree("Delivery", vec![
                            branch("Check", &["Correct file format", "Working links"]),
                            branch("Evidence", &["Open exported file", "Confirm recipient needs"]),
                        ]),
                    ]),
            ]),
    ]);
}
