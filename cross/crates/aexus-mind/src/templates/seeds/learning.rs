use super::{authored, branch, sheet, CatalogEntry};
use crate::Skeleton::*;

pub(super) fn append(catalog: &mut Vec<CatalogEntry>) {
    catalog.extend([
        authored("study-plan", "Study Plan", "Learning",
            "Plan a learning cycle from baseline to practice and review.",
            vec![
                sheet("Learning plan", "Learn Swift fundamentals", TimelineHorizontal, "academic",
                    "Set realistic weekly practice time. Test recall rather than only rereading material.",
                    vec![
                        branch("Week 1 · Foundations", &["Variables and types", "Control flow", "Simple functions"]),
                        branch("Week 2 · Data models", &["Structs and enums", "Optionals", "Collections"]),
                        branch("Week 3 · Application", &["Build a small CLI", "Parse a JSON file"]),
                        branch("Week 4 · Review", &["Refactor exercise", "Explain trade-offs", "Retest weak areas"]),
                    ]),
                sheet("Practice log", "What I can explain", Right, "academic",
                    "Replace the example topics with concepts you actually find easy or difficult.",
                    vec![
                        branch("Know well", &["Value vs reference semantics", "Pattern matching"]),
                        branch("Needs practice", &["Concurrency", "Error handling"]),
                        branch("Next exercises", &["Implement Codable model", "Write a small async operation"]),
                        branch("Review prompts", &["Why use a struct?", "What makes a value Sendable?"]),
                    ]),
            ]),
        authored("cornell-notes", "Cornell Notes", "Learning",
            "Capture cues, detailed notes and a concise summary.",
            vec![
                sheet("Lecture notes", "Introduction to databases", Bracket, "paper",
                    "After class, write cues and a summary from memory. Cover the detailed notes while testing yourself.",
                    vec![
                        branch("Cue questions", &["What is a primary key?", "Why normalize?", "When use an index?"]),
                        branch("Detailed notes", &["Tables contain rows and columns", "Keys identify records", "Indexes speed selected lookups", "Transactions group changes"]),
                        branch("Examples", &["Student table", "Course enrollment", "Unique student ID"]),
                        branch("Summary", &["Organize data consistently", "Choose keys and relationships carefully"]),
                        branch("Recall practice", &["Explain a foreign key", "Sketch a two-table schema"]),
                    ]),
            ]),
        authored("lesson-plan", "Lesson Plan", "Learning",
            "Align learning objectives, activities and assessment.",
            vec![
                sheet("Lesson", "Understand the water cycle", Clockwise, "ocean",
                    "Match assessment to objectives and adapt activities to the learner's needs.",
                    vec![
                        branch("Learning objectives", &["Name the major stages", "Explain why evaporation occurs", "Draw the cycle"]),
                        branch("Warm-up", &["Observe a glass of water", "Predict what happens"]),
                        branch("Explain", &["Evaporation", "Condensation", "Precipitation", "Collection"]),
                        branch("Activity", &["Sketch a model", "Label arrows", "Explain to a partner"]),
                        branch("Assessment", &["Exit ticket", "One misconception check"]),
                        branch("Extension", &["Compare local weather", "Investigate groundwater"]),
                    ]),
            ]),
        authored("research-paper", "Research Paper Outline", "Learning",
            "Organize a question, evidence, argument and limitations.",
            vec![
                sheet("Research outline", "How green spaces affect urban life", Tree, "academic",
                    "Use placeholders for results until the research is conducted. Cite actual sources and report limitations.",
                    vec![
                        branch("Introduction", &["Context", "Research gap", "Research question"]),
                        branch("Literature review", &["Health outcomes", "Urban planning", "Environmental equity"]),
                        branch("Methods", &["Sample", "Data collection", "Analysis plan"]),
                        branch("Results", &["Main finding", "Secondary patterns", "Uncertainty"]),
                        branch("Discussion", &["Interpretation", "Alternative explanations", "Limitations"]),
                        branch("Conclusion", &["Answer to question", "Practical implications", "Future work"]),
                    ]),
                sheet("Evidence map", "Claims and supporting evidence", Mindmap, "morandi",
                    "Replace generic claims with testable claims and link them to verified evidence.",
                    vec![
                        branch("Claim 1", &["Source and method", "Relevant finding", "Confidence"]),
                        branch("Claim 2", &["Source and method", "Relevant finding", "Confidence"]),
                        branch("Counterarguments", &["Confounding factors", "Contradictory evidence"]),
                        branch("Open questions", &["Missing populations", "Longitudinal evidence"]),
                    ]),
            ]),
        authored("book-notes", "Book Notes", "Learning",
            "Record ideas, arguments and applications from a reading.",
            vec![
                sheet("Reading map", "A book worth revisiting", Mindmap, "lavender",
                    "Capture your own paraphrases and observations. Separate quoted material from interpretation.",
                    vec![
                        branch("Core thesis", &["Author's central claim", "Why it matters"]),
                        branch("Key concepts", &["Concept A", "Concept B", "Concept C"]),
                        branch("Evidence", &["Examples", "Sources", "Reasoning"]),
                        branch("Questions", &["What is unclear?", "What might contradict it?"]),
                        branch("Applications", &["Personal workflow", "Team practice", "Further reading"]),
                        branch("Review", &["One-sentence summary", "Three remembered ideas"]),
                    ]),
            ]),
    ]);
}
