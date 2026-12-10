use super::{authored, branch, sheet, task, tree, CatalogEntry};
use crate::Skeleton::*;

pub(super) fn append(catalog: &mut Vec<CatalogEntry>) {
    catalog.extend([
        authored("organization-chart", "Organization Chart", "Teams",
            "Show responsibility and reporting lines across functions.",
            vec![
                sheet("Organization", "Studio leadership", Organization, "ocean",
                    "Replace role names with actual responsibilities. Avoid listing sensitive personal information.",
                    vec![
                        tree("Product", vec![
                            branch("Research", &["Customer insight"]),
                            branch("Design", &["Experience design"]),
                        ]),
                        tree("Engineering", vec![
                            branch("Platform", &["Infrastructure"]),
                            branch("Applications", &["Native products"]),
                        ]),
                        tree("Operations", vec![
                            branch("Finance", &["Budget"]),
                            branch("People", &["Hiring and support"]),
                        ]),
                    ]),
            ]),
        authored("stakeholder-map", "Stakeholder Map", "Teams",
            "Plan engagement based on interest and influence.",
            vec![
                sheet("Stakeholders", "New internal tool rollout", MatrixColumn, "lavender",
                    "Assess stakeholder needs, not personal worth. Update the map as priorities change.",
                    vec![
                        branch("High influence · High interest", &["Sponsor", "Team leads"]).labelled(&["Manage closely"]),
                        branch("High influence · Low interest", &["Department head", "Budget owner"]).labelled(&["Keep satisfied"]),
                        branch("Low influence · High interest", &["Early adopters", "Support agents"]).labelled(&["Keep informed"]),
                        branch("Low influence · Low interest", &["Adjacent teams", "Occasional users"]).labelled(&["Monitor"]),
                    ]),
            ]),
        authored("team-charter", "Team Charter", "Teams",
            "Make purpose, working agreements and decision rights clear.",
            vec![
                sheet("Charter", "Cross-functional project team", Mindmap, "aurora",
                    "Discuss each agreement together; revisit it as the team learns.",
                    vec![
                        branch("Purpose", &["Deliver useful outcomes", "Share learning"]),
                        branch("Roles", &["Product owns priorities", "Design owns experience", "Engineering owns implementation"]),
                        branch("Working agreements", &["Write down decisions", "Respect focus time", "Surface blockers early"]),
                        branch("Decision rules", &["Seek relevant input", "Assign a clear owner", "Record rationale"]),
                        branch("Cadence", &["Weekly planning", "Regular review", "Monthly retrospective"]),
                        branch("Success", &["Customer value", "Quality", "Healthy collaboration"]),
                    ]),
            ]),
        authored("raci", "Responsibility Matrix", "Teams",
            "Clarify who is responsible, accountable, consulted and informed.",
            vec![
                sheet("Responsibility matrix", "Website launch ownership", TreeTable, "academic",
                    "Each deliverable should have one accountable owner. Adapt the roles to your organization.",
                    vec![
                        tree("Requirements", vec![
                            branch("Responsible", &["Product"]),
                            branch("Accountable", &["Project lead"]),
                            branch("Consulted", &["Design", "Engineering"]),
                            branch("Informed", &["Support"]),
                        ]),
                        tree("Implementation", vec![
                            branch("Responsible", &["Engineering"]),
                            branch("Accountable", &["Technical lead"]),
                            branch("Consulted", &["Design"]),
                            branch("Informed", &["Product"]),
                        ]),
                        tree("Acceptance", vec![
                            branch("Responsible", &["QA"]),
                            branch("Accountable", &["Project lead"]),
                            branch("Consulted", &["Product", "Engineering"]),
                            branch("Informed", &["Support"]),
                        ]),
                    ]),
            ]),
        authored("retrospective", "Team Retrospective", "Teams",
            "Reflect on outcomes and choose concrete changes.",
            vec![
                sheet("Retrospective", "Improve our next sprint", Matrix, "candy",
                    "Invite each person to contribute. Pick one or two experiments and agree how to evaluate them.",
                    vec![
                        branch("Keep", &["Early feedback", "Small review batches", "Clear daily goals"]),
                        branch("Stop", &["Unclear handoffs", "Last-minute scope changes"]),
                        branch("Start", &["Shared decision log", "Earlier validation"]),
                        tree("Experiments", vec![
                            task("Try a shorter planning meeting", "Facilitator", 0),
                            task("Review handoff checklist", "Team lead", 0),
                        ]),
                    ]),
            ]),
    ]);
}
