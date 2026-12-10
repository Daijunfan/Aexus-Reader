use super::{authored, branch, sheet, task, tree, CatalogEntry};
use crate::Skeleton::*;

pub(super) fn append(catalog: &mut Vec<CatalogEntry>) {
    catalog.extend([
        authored("weekly-planner", "Weekly Planner", "Personal",
            "Balance focus, commitments, errands and recovery.",
            vec![
                sheet("Week", "Design a purposeful week", Mindmap, "lavender",
                    "Start with the three most meaningful outcomes. Leave spare capacity for unexpected commitments.",
                    vec![
                        tree("Top priorities", vec![
                            task("Finish one meaningful deliverable", "", 0),
                            task("Schedule two focus blocks", "", 0),
                            task("Review commitments", "", 0),
                        ]),
                        branch("Work", &["Project milestones", "Meetings", "Email batch"]),
                        branch("Home", &["Groceries", "Household maintenance", "Budget check"]),
                        branch("Health & energy", &["Movement", "Sleep routine", "Rest"]),
                        branch("Relationships", &["Family time", "Catch up with a friend"]),
                        branch("Reflection", &["What worked?", "What to change next week?"]),
                    ]),
            ]),
        authored("personal-goals", "Personal Goals", "Personal",
            "Turn a long-term intention into manageable habits.",
            vec![
                sheet("Goals", "Build a more intentional year", Mindmap, "morandi",
                    "Write goals as actions you control. Review monthly and adjust based on your circumstances.",
                    vec![
                        branch("Learning", &["Choose a skill", "Practice weekly", "Create a small project"]),
                        branch("Career", &["Identify strengths", "Build a portfolio", "Ask for feedback"]),
                        branch("Well-being", &["Protect sleep", "Make time outdoors", "Schedule breaks"]),
                        branch("Finances", &["Track spending", "Review savings goal", "Plan purchases"]),
                        branch("Relationships", &["Make regular contact", "Plan shared activities"]),
                    ]),
                sheet("Monthly reflection", "Progress review", Right, "morandi",
                    "Choose a few small changes instead of adding more commitments.",
                    vec![
                        branch("Wins", &["What improved?", "What did I enjoy?"]),
                        branch("Challenges", &["What got in the way?", "What can I simplify?"]),
                        branch("Next month", &["One priority", "One habit", "One thing to stop"]),
                    ]),
            ]),
        authored("travel-plan", "Travel Plan", "Personal",
            "Plan an itinerary and practical preparations.",
            vec![
                sheet("Trip itinerary", "Weekend city exploration", TimelineVertical, "ocean",
                    "Replace examples with your actual reservations, opening hours and transportation details.",
                    vec![
                        branch("Before departure", &["Confirm accommodation", "Pack essentials", "Download offline maps"]),
                        branch("Day 1 · Arrive", &["Check in", "Explore nearby streets", "Early dinner"]),
                        branch("Day 2 · Explore", &["Visit museum", "Walk through park", "Try local food"]),
                        branch("Day 3 · Return", &["Breakfast", "Check out", "Allow travel buffer"]),
                    ]),
                sheet("Packing & budget", "Travel preparation", Tree, "paper",
                    "Keep sensitive document numbers out of a shared copy.",
                    vec![
                        branch("Documents", &["Identification", "Reservation confirmations", "Emergency contacts"]),
                        branch("Packing", &["Weather-appropriate clothing", "Charger", "Reusable bottle"]),
                        branch("Budget", &["Transport", "Accommodation", "Meals", "Activities", "Contingency"]),
                    ]),
            ]),
        authored("habit-review", "Habit Review", "Personal",
            "Identify cues, routines, rewards and small adjustments.",
            vec![
                sheet("Habit loop", "Read consistently", Clockwise, "forest",
                    "Make the habit easy enough to repeat. Use missed days as feedback, not as a reason to quit.",
                    vec![
                        branch("Cue", &["After breakfast", "Book visible on desk"]),
                        branch("Routine", &["Read ten pages", "Capture one idea"]),
                        branch("Reward", &["Mark completion", "Enjoy a quiet break"]),
                        branch("Friction", &["Phone distractions", "Unclear reading choice"]),
                        branch("Adjust", &["Set phone aside", "Choose book in advance", "Reduce minimum on busy days"]),
                    ]),
            ]),
        authored("home-project", "Home Project", "Personal",
            "Organize a home improvement from idea to finish.",
            vec![
                sheet("Home project", "Create a comfortable reading corner", TreeLeft, "paper",
                    "Measure first, then choose items within your budget and space constraints.",
                    vec![
                        branch("Requirements", &["Good lighting", "Comfortable seating", "Space for books"]),
                        branch("Measure", &["Room dimensions", "Outlet locations", "Clearances"]),
                        branch("Materials", &["Lamp", "Chair", "Shelving"]),
                        tree("Actions", vec![
                            task("Sketch layout", "", 40),
                            task("Compare options", "", 0),
                            task("Assemble and arrange", "", 0),
                        ]),
                        branch("Review", &["Comfort", "Lighting at night", "Storage access"]),
                    ]),
            ]),
    ]);
}
