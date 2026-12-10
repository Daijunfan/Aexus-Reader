use super::{branch, node, structure, tree, CatalogEntry};
use crate::Skeleton::*;

pub(super) fn append(catalog: &mut Vec<CatalogEntry>) {
    catalog.extend([
        structure(Mindmap, "aurora", "Plan a creative project",
            "Start with one main idea. Add related ideas as branches and extend them into specific topics.",
            vec![
                branch("Explore", &["Define the question", "Collect examples"]),
                branch("Design", &["Sketch alternatives", "Choose direction"]),
                branch("Build", &["Create prototype", "Review details"]),
                branch("Share", &["Prepare story", "Collect feedback"]),
            ]),
        CatalogEntry::Variant { variant: Clockwise, sample: Mindmap },
        CatalogEntry::Variant { variant: Left, sample: Mindmap },
        CatalogEntry::Variant { variant: Right, sample: Mindmap },
        structure(Logic, "academic", "Product positioning",
            "Use a logical hierarchy to break a conclusion into ordered supporting arguments.",
            vec![
                branch("Audience", &["Primary users", "Unmet need"]),
                branch("Value", &["Core promise", "Evidence"]),
                branch("Delivery", &["Prototype", "Validate", "Improve"]),
            ]),
        structure(Bracket, "paper", "Research synthesis",
            "Use brace groups to connect a category with its constituent elements.",
            vec![
                branch("Observations", &["Interview notes", "Survey themes"]),
                branch("Patterns", &["Recurring problems", "Common goals"]),
                branch("Decisions", &["Opportunity", "Next experiment"]),
            ]),
        structure(Organization, "ocean", "Project team",
            "Represent reporting lines and areas of responsibility. Add roles beneath their parent group.",
            vec![
                branch("Product", &["Research", "Design"]),
                branch("Engineering", &["Platform", "Applications"]),
                branch("Operations", &["Quality", "Support"]),
            ]),
        structure(Tree, "forest", "Knowledge library",
            "Use an indented hierarchy to organize nested information such as sections and files.",
            vec![
                branch("Foundations", &["Principles", "Glossary"]),
                tree("Guides", vec![
                    branch("Getting started", &["Install", "First project"]),
                    node("Troubleshooting"),
                ]),
                branch("Reference", &["API", "Examples"]),
            ]),
        structure(TimelineHorizontal, "lavender", "Launch sequence",
            "Add chronological milestones with relevant details. Replace the stages and add real dates for your project.",
            vec![
                branch("01 · Discover", &["Interviews", "Scope"]),
                branch("02 · Design", &["Prototype", "Review"]),
                branch("03 · Build", &["Implementation", "Testing"]),
                branch("04 · Launch", &["Release", "Feedback"]),
            ]),
        CatalogEntry::Variant { variant: TimelineVertical, sample: TimelineHorizontal },
        structure(FishboneLeft, "morandi", "Delivery delays",
            "Place the effect at the head of the fishbone. Group potential causes on ribs; validate them against evidence.",
            vec![
                branch("People", &["Training", "Handoffs"]),
                branch("Methods", &["Approvals", "Planning"]),
                branch("Tools", &["Reliability", "Automation"]),
                branch("Materials", &["Availability", "Quality"]),
                branch("Environment", &["Interruptions", "Capacity"]),
                branch("Measurement", &["Metrics", "Feedback"]),
            ]),
        CatalogEntry::Variant { variant: FishboneRight, sample: FishboneLeft },
        structure(Matrix, "classic", "Impact and effort",
            "Use separate matrix cells for comparison groups. Keep each group's criteria consistent.",
            vec![
                branch("Quick wins", &["High impact", "Low effort"]),
                branch("Strategic bets", &["High impact", "High effort"]),
                branch("Fill-ins", &["Low impact", "Low effort"]),
                branch("Defer", &["Low impact", "High effort"]),
            ]),
        CatalogEntry::Variant { variant: Counterclockwise, sample: Mindmap },
        CatalogEntry::Variant { variant: LogicLeft, sample: Logic },
        CatalogEntry::Variant { variant: BracketLeft, sample: Bracket },
        CatalogEntry::Variant { variant: OrganizationUp, sample: Organization },
        CatalogEntry::Variant { variant: TreeLeft, sample: Tree },
        CatalogEntry::Variant { variant: TimelineHorizontalUp, sample: TimelineHorizontal },
        CatalogEntry::Variant { variant: TimelineHorizontalDown, sample: TimelineHorizontal },
        CatalogEntry::Variant { variant: MatrixColumn, sample: Matrix },
        structure(TreeTable, "academic", "Operating playbook",
            "Use nested table blocks to express hierarchical whole-part relationships, not independent matrix quadrants.",
            vec![
                tree("Discover", vec![
                    branch("Input", &["Brief", "Evidence"]),
                    branch("Output", &["Scope", "Criteria"]),
                ]),
                tree("Execute", vec![
                    branch("Tasks", &["Implement", "Review"]),
                    branch("Checks", &["Quality", "Acceptance"]),
                ]),
                tree("Improve", vec![
                    branch("Results", &["Outcome", "Feedback"]),
                    branch("Actions", &["Retain", "Adjust"]),
                ]),
            ]),
        CatalogEntry::Variant { variant: TreeTableVertical, sample: TreeTable },
    ]);
}
