use super::{authored, branch, node, sheet, strings, task, tree, CatalogEntry, SheetSeed, TopicSeed};
use crate::Skeleton::*;

pub(super) fn featured(catalog: &mut Vec<CatalogEntry>) {
    catalog.extend([
        authored("mixed-launch-plan", "Mixed-Structure Launch Plan", "Projects",
            "Combine planning, team hierarchy, root-cause analysis and a readiness matrix in a single editable map.",
            vec![
                SheetSeed {
                    links: vec![
                        ["Success criteria", "Release decision", "Gate"].map(str::to_owned),
                        ["Compatibility cases", "Missing fixtures", "Investigate"].map(str::to_owned),
                    ],
                    ..sheet("Launch dashboard", "Launch a new local-first product", Mindmap, "ocean",
                        "This editable example demonstrates genuinely mixed structures in one map. Use a logic chart for evidence, timeline for sequence, org chart for ownership, fishbone for causes and matrix for release readiness.",
                        vec![
                            tree("Discovery", vec![
                                branch("Audience", &["Independent professionals", "Small teams"]),
                                branch("Evidence", &["Observe actual workflows", "Test a first-run prototype"]),
                                TopicSeed {
                                    markers: strings(&["priority-1"]),
                                    callout: Some("Agree before launch".into()),
                                    notes: "Replace sample criteria with measured targets.".into(),
                                    ..node("Success criteria")
                                },
                            ]).structured(Logic),
                            tree("Delivery sequence", vec![
                                branch("01 · Design", &["Agree scope", "Review interaction"]),
                                branch("02 · Build", &["Implement", "Test"]),
                                branch("03 · Release", &["Package", "Verify install"]),
                            ]).structured(TimelineHorizontalDown),
                            tree("Delivery team", vec![
                                branch("Product lead", &["Scope", "Priorities"]),
                                branch("Engineering lead", &["Implementation", "Integration"]),
                                branch("Quality lead", &["Acceptance", "Regression"]),
                            ]).structured(Organization),
                            tree("Potential launch delays", vec![
                                branch("Process", &["Late approvals", "Unclear ownership"]),
                                branch("Tools", &["Slow builds", "Missing fixtures"]),
                                branch("Dependencies", &["Format ambiguity", "Packaging changes"]),
                            ]).structured(FishboneRight),
                            tree("Readiness matrix", vec![
                                tree("Ready", vec![
                                    task("Core workflow", "Product", 100),
                                    TopicSeed {
                                        markers: strings(&["task-done"]),
                                        ..node("Demo workbook")
                                    },
                                ]),
                                tree("At risk", vec![
                                    task("Compatibility cases", "Engineering", 55),
                                    TopicSeed {
                                        markers: strings(&["priority-1"]),
                                        ..node("Visual regression")
                                    },
                                ]),
                                tree("Blocked", vec![
                                    task("External acceptance", "QA", 0),
                                    TopicSeed {
                                        callout: Some("Do not release until resolved".into()),
                                        ..node("Release decision")
                                    },
                                ]),
                            ]).structured(Matrix),
                        ])
                },
                sheet("Acceptance playbook", "Release acceptance", TreeTableVertical, "academic",
                    "Use nested table groups to collect concrete acceptance scenarios and evidence.",
                    vec![
                        tree("Functionality", vec![
                            branch("Scenarios", &["Create a map", "Edit branches"]),
                            branch("Evidence", &["Native interaction run", "Regression results"]),
                        ]),
                        tree("Compatibility", vec![
                            branch("Scenarios", &["Open real archive", "Save and reopen"]),
                            branch("Evidence", &["Fixture set", "Round-trip report"]),
                        ]),
                        tree("Delivery", vec![
                            branch("Scenarios", &["Install package", "Run CLI"]),
                            branch("Evidence", &["Signed bundle", "Usage guide"]),
                        ]),
                    ]),
            ]),
        authored("zh-project-planning", "项目规划与交付", "Projects",
            "中文项目模板：目标、里程碑、团队职责、风险分析与交付验收。",
            vec![
                SheetSeed {
                    links: vec![
                        ["真实场景测试", "发布决策", "验收依据"].map(str::to_owned),
                    ],
                    ..sheet("项目总览", "新产品研发计划", Mindmap, "aurora",
                        "将示例内容替换为真实项目数据。每个里程碑必须有可验证的输出，风险应落实到负责人和缓解措施。",
                        vec![
                            tree("目标与范围", vec![
                                branch("用户价值", &["核心需求", "使用场景"]),
                                branch("验收目标", &["可用性", "稳定性"]),
                            ]).structured(Logic),
                            tree("研发里程碑", vec![
                                branch("需求确认", &["调研", "范围评审"]),
                                branch("开发迭代", &["功能实现", "接口联调"]),
                                branch("发布验收", &["真实场景测试", "交付文档"]),
                            ]).structured(TimelineHorizontal),
                            tree("团队职责", vec![
                                branch("产品与设计", &["需求梳理", "体验设计"]),
                                branch("研发与测试", &["实现优化", "质量验收"]),
                            ]).structured(Organization),
                            tree("延期风险", vec![
                                branch("需求", &["范围变化", "优先级冲突"]),
                                branch("技术", &["兼容问题", "性能瓶颈"]),
                                branch("协作", &["接口依赖", "联调反馈"]),
                            ]).structured(FishboneLeft),
                            tree("待办事项", vec![
                                task("完成核心功能", "研发", 60).scheduled(-2, 4),
                                task("验证真实用户场景", "测试", 0).scheduled(5, 8),
                                TopicSeed {
                                    markers: strings(&["priority-1"]),
                                    callout: Some("必须有真实验收证据".into()),
                                    ..node("发布决策")
                                },
                            ]).structured(Tree),
                        ])
                },
                sheet("复盘与改进", "项目复盘", Matrix, "morandi",
                    "复盘的目标是下一轮行动，而不是追责。选择可执行且可衡量的改进。",
                    vec![
                        branch("保留", &["及时沟通", "明确写入边界", "阶段验收"]),
                        branch("停止", &["未经验证的结论", "过度并行修改"]),
                        branch("开始", &["真实操作压测", "问题复现记录", "统一集成检查"]),
                        tree("改进任务", vec![
                            task("补充验收标准", "负责人", 0),
                            task("优化协作流程", "团队", 0),
                        ]),
                    ]),
            ]),
    ]);
}

pub(super) fn append(catalog: &mut Vec<CatalogEntry>) {
    catalog.extend([
        authored("project-plan", "Project Plan", "Projects",
            "Create a practical work breakdown with owners and milestones.",
            vec![
                SheetSeed {
                    links: vec![
                        ["Review prototype", "Implement pages", "Depends on"].map(str::to_owned),
                    ],
                    ..sheet("Work breakdown", "Launch a small website", Tree, "academic",
                        "Assign owners and progress to deliverables. The sample dates are relative to today; drag bars in the Tasks timeline to reschedule.",
                        vec![
                            tree("Discovery", vec![
                                task("Define audience", "Product", 100).scheduled(-6, -4),
                                task("Agree goals", "Lead", 80).scheduled(-4, -1),
                            ]),
                            tree("Design", vec![
                                task("Draft page structure", "Design", 60).scheduled(-1, 3),
                                task("Review prototype", "Design", 0).scheduled(3, 5),
                            ]),
                            tree("Build", vec![
                                task("Implement pages", "Engineering", 0).scheduled(5, 11),
                                task("Add accessible navigation", "Engineering", 0).scheduled(8, 12),
                            ]),
                            tree("Launch", vec![
                                task("Run regression checks", "QA", 0).scheduled(12, 15),
                                task("Publish and announce", "Lead", 0).scheduled(16, 17),
                            ]),
                        ])
                },
                sheet("Milestones", "Delivery sequence", TimelineHorizontal, "academic",
                    "Add actual dates when the schedule is agreed.",
                    vec![
                        branch("Kickoff", &["Agree scope", "Confirm roles"]),
                        branch("Design approved", &["Prototype reviewed", "Content ready"]),
                        branch("Feature complete", &["Core pages working", "Responsive checks"]),
                        branch("Launch", &["Quality gate passed", "Support plan ready"]),
                        branch("Review", &["Review feedback", "Prioritize improvements"]),
                    ]),
            ]),
        authored("sprint-planning", "Sprint Planning", "Projects",
            "Focus a sprint on a goal and a realistic work queue.",
            vec![
                sheet("Sprint", "Improve map editing", Matrix, "aurora",
                    "Limit work in progress. Keep acceptance criteria in task notes and move topics as work changes.",
                    vec![
                        tree("Backlog", vec![
                            task("Keyboard accessibility", "", 0),
                            task("Reduce repaint cost", "", 0),
                            task("Improve empty state", "", 0),
                        ]),
                        tree("Ready", vec![
                            task("Review drag preview", "Design", 0),
                            task("Add fixture coverage", "QA", 0),
                        ]),
                        tree("In progress", vec![
                            task("Refine node hit testing", "Engineering", 60),
                            task("Update quick-start guide", "Content", 30),
                        ]),
                        tree("Done", vec![
                            task("Confirm sprint goal", "Lead", 100),
                            task("Review feedback", "Product", 100),
                        ]),
                    ]),
            ]),
        authored("meeting-agenda", "Meeting Agenda", "Projects",
            "Plan a meeting with purpose, timeboxes and decisions.",
            vec![
                sheet("Agenda", "Weekly project review", TimelineVertical, "paper",
                    "Share context beforehand. Record decisions separately from discussion; give every action an owner.",
                    vec![
                        branch("00–05 min · Open", &["Confirm purpose", "Review prior decisions"]),
                        branch("05–15 min · Progress", &["Completed deliverables", "Changes since last review"]),
                        branch("15–30 min · Blockers", &["Clarify dependencies", "Decide escalation"]),
                        branch("30–40 min · Decisions", &["Select next priority", "Confirm trade-offs"]),
                        branch("40–45 min · Close", &["Assign actions", "Confirm follow-up"]),
                    ]),
            ]),
        authored("event-planning", "Event Planning", "Projects",
            "Coordinate program, venue, communications and contingency.",
            vec![
                sheet("Event plan", "Community design workshop", Mindmap, "candy",
                    "Use confirmed dates and budgets when available. Test the attendee journey end to end.",
                    vec![
                        branch("Purpose", &["Hands-on learning", "Meet local peers", "Collect feedback"]),
                        branch("Program", &["Welcome", "Design activity", "Group share", "Wrap-up"]),
                        branch("Logistics", &["Venue access", "Materials", "Registration", "Accessibility"]),
                        branch("Communications", &["Invitation", "Reminder", "Directions", "Thank-you note"]),
                        tree("Operations", vec![
                            task("Confirm room", "Organizer", 50),
                            task("Prepare activity kits", "Facilitator", 0),
                            task("Brief volunteers", "Coordinator", 0),
                        ]),
                        branch("Contingency", &["Backup materials", "Alternate room", "Contact list"]),
                    ]),
            ]),
        authored("release-checklist", "Release Checklist", "Projects",
            "Make quality gates and go/no-go decisions explicit.",
            vec![
                SheetSeed {
                    summaries: vec![
                        strings(&["Release evidence", "Build", "Test", "Package"]),
                    ],
                    ..sheet("Go / no-go", "Ship version 1.0", Bracket, "forest",
                        "All mandatory gates must pass. Attach actual evidence and record exceptions rather than hiding failures.",
                        vec![
                            tree("Build", vec![
                                task("Reproducible release build", "", 100),
                                task("Verify signature", "", 0),
                            ]),
                            tree("Test", vec![
                                task("Core regression suite", "", 70),
                                task("Native interaction acceptance", "", 0),
                                task("Real file import/export", "", 0),
                            ]),
                            tree("Package", vec![
                                task("Verify version and icon", "", 0),
                                task("Install on clean environment", "", 0),
                            ]),
                            tree("Communicate", vec![
                                task("Write release notes", "", 0),
                                task("Update help and known limitations", "", 0),
                            ]),
                            tree("Decide", vec![
                                task("Confirm no critical issues", "", 0),
                                task("Record rollback instructions", "", 0),
                            ]),
                        ])
                },
            ]),
    ]);
}
