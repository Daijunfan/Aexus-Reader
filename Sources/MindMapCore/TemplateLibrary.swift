import Foundation

/// Immutable, reusable template metadata. Every call constructs a new editable
/// workbook, including independent sheet, topic, relationship and grouping IDs.
public struct TemplateDescriptor: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let category: String
    public let subtitle: String
    public let skeleton: Skeleton
    public let theme: String
    /// Metadata is derived from the seeds without constructing UUIDs or layouts.
    public let sheetCount: Int
    public let topicCount: Int
    public let searchIndex: String
    fileprivate let sheets: [TemplateSheetSeed]

    fileprivate init(_ id: String, _ name: String, _ category: String, _ subtitle: String,
                     _ sheets: [TemplateSheetSeed]) {
        precondition(!sheets.isEmpty)
        self.id = id
        self.name = name
        self.category = category
        self.subtitle = subtitle
        self.skeleton = sheets[0].skeleton
        self.theme = sheets[0].theme
        self.sheets = sheets
        self.sheetCount = sheets.count
        self.topicCount = sheets.reduce(0) { $0 + $1.root.topicCount }
        var index = [id, name, category, subtitle]
        for sheet in sheets {
            index.append(contentsOf: [sheet.name, sheet.skeleton.rawValue, sheet.skeleton.title,
                                      sheet.skeleton.family, sheet.theme, ThemePalette.lookup(sheet.theme).name])
            index.append(contentsOf: sheet.root.searchTerms)
            index.append(contentsOf: sheet.links.map(\.title))
            index.append(contentsOf: sheet.boundaries.map(\.title))
            index.append(contentsOf: sheet.summaries.map(\.title))
        }
        self.searchIndex = index.joined(separator: " ")
    }

    public func makeWorkbook() -> Workbook {
        Workbook(sheets: sheets.map { $0.makeSheet() })
    }
}

fileprivate struct TemplateTopicSeed: Sendable {
    let title: String
    var children: [Self] = []
    var notes = ""
    var labels: [String] = []
    var markers: [String] = []
    var skeleton: Skeleton? = nil
    var shape: String? = nil
    var task: TaskInfo? = nil
    var schedule: ClosedRange<Int>? = nil
    var callout: String? = nil

    var topicCount: Int { 1 + children.reduce(0) { $0 + $1.topicCount } }

    var searchTerms: [String] {
        var words = [title, notes, callout ?? "", task?.assignee ?? ""]
        words.append(contentsOf: labels)
        words.append(contentsOf: markers)
        if let skeleton { words.append(contentsOf: [skeleton.rawValue, skeleton.title, skeleton.family]) }
        for child in children { words.append(contentsOf: child.searchTerms) }
        return words
    }

    func makeTopic() -> Topic {
        var topic = Topic(title: title, children: children.map { $0.makeTopic() })
        topic.notes = notes
        topic.labels = labels
        topic.markers = markers
        topic.skeleton = skeleton
        if let shape { topic.style.shape = shape }
        topic.task = task
        if let schedule,var task=topic.task {
            let calendar=Calendar.current
            let base=calendar.startOfDay(for:Date())
            let format=DateFormatter();format.locale=Locale(identifier:"en_US_POSIX");format.dateFormat="yyyy-MM-dd"
            if let start=calendar.date(byAdding:.day,value:schedule.lowerBound,to:base){task.start=format.string(from:start)}
            if let end=calendar.date(byAdding:.day,value:schedule.upperBound,to:base){task.due=format.string(from:end)}
            topic.task=task
        }
        topic.callout = callout
        return topic
    }
}

fileprivate struct TemplateLinkSeed: Sendable {
    let from: String
    let to: String
    let title: String
}

fileprivate struct TemplateGroupSeed: Sendable {
    let topics: [String]
    let title: String
}

fileprivate struct TemplateSheetSeed: Sendable {
    let name: String
    let root: TemplateTopicSeed
    let skeleton: Skeleton
    let theme: String
    var compact = false
    var numbering = false
    var links: [TemplateLinkSeed] = []
    var boundaries: [TemplateGroupSeed] = []
    var summaries: [TemplateGroupSeed] = []

    func makeSheet() -> Sheet {
        var central = root.makeTopic()
        central.style.fontSize = 22
        central.style.shape = skeleton == .fishboneLeft || skeleton == .fishboneRight ? "pill" : "rounded"
        var sheet = Sheet(title: name, root: central)
        sheet.skeleton = skeleton
        sheet.theme = theme
        sheet.options.compact = compact
        sheet.options.numbering = numbering
        // Names here are authored local references, never persistent IDs.
        // A unique name is required to resolve any annotation deterministically.
        var byName: [String: [UUID]] = [:]
        for topic in sheet.allTopics { byName[topic.title, default: []].append(topic.id) }
        func id(_ name: String) -> UUID? {
            guard let ids = byName[name], ids.count == 1 else { return nil }
            return ids[0]
        }
        sheet.relationships = links.compactMap { link in
            guard let source = id(link.from), let target = id(link.to) else { return nil }
            return Relationship(source: source, target: target, title: link.title)
        }
        sheet.boundaries = boundaries.compactMap { group in
            let ids = group.topics.compactMap(id)
            guard ids.count == group.topics.count, !ids.isEmpty else { return nil }
            return Boundary(topics: ids, title: group.title)
        }
        sheet.summaries = summaries.compactMap { group in
            let ids = group.topics.compactMap(id)
            guard ids.count == group.topics.count, !ids.isEmpty else { return nil }
            return Summary(topics: ids, title: group.title)
        }
        return sheet
    }
}

private func n(_ title: String, _ children: [TemplateTopicSeed] = [], note: String = "",
               labels: [String] = [], markers: [String] = [], skeleton: Skeleton? = nil,
               shape: String? = nil, callout: String? = nil) -> TemplateTopicSeed {
    TemplateTopicSeed(title: title, children: children, notes: note, labels: labels,
                      markers: markers, skeleton: skeleton, shape: shape, callout: callout)
}

private func b(_ title: String, _ items: [String], note: String = "",
               skeleton: Skeleton? = nil, labels: [String] = []) -> TemplateTopicSeed {
    n(title, items.map { n($0) }, note: note, labels: labels, skeleton: skeleton)
}

private func task(_ title: String, owner: String = "", progress: Int = 0,
                  note: String = "", labels: [String] = [], schedule: ClosedRange<Int>? = nil) -> TemplateTopicSeed {
    var info = TaskInfo()
    info.assignee = owner
    info.progress = progress
    var topic = n(title, note: note, labels: labels)
    topic.task = info
    topic.schedule = schedule
    return topic
}

private func s(_ name: String, _ root: String, _ skeleton: Skeleton, _ theme: String,
               _ branches: [TemplateTopicSeed], guide: String,
               compact: Bool = false, numbering: Bool = false,
               links: [TemplateLinkSeed] = [], boundaries: [TemplateGroupSeed] = [],
               summaries: [TemplateGroupSeed] = []) -> TemplateSheetSeed {
    TemplateSheetSeed(name: name, root: n(root, branches, note: guide),
                      skeleton: skeleton, theme: theme, compact: compact,
                      numbering: numbering, links: links, boundaries: boundaries,
                      summaries: summaries)
}

private func link(_ from: String, _ to: String, _ title: String) -> TemplateLinkSeed {
    TemplateLinkSeed(from: from, to: to, title: title)
}

private func group(_ title: String, _ topics: String...) -> TemplateGroupSeed {
    TemplateGroupSeed(topics: topics, title: title)
}

/// An offline catalog of concrete, editable examples. IDs are stable CLI keys;
/// the contents use no network requests, fixed dates, or external assets.
public enum TemplateLibrary {
    public static let all: [TemplateDescriptor] =
        workbookShowcases + starters + ideation + product + strategy + projects + learning + personal + operations + teams

    public static func lookup(_ id: String) -> TemplateDescriptor? {
        let key = id.trimmingCharacters(in: .whitespacesAndNewlines)
        return all.first { $0.id.caseInsensitiveCompare(key) == .orderedSame }
            ?? all.first { $0.name.caseInsensitiveCompare(key) == .orderedSame }
    }

    /// A local-only shared preference domain makes recent templates available
    /// to both the GUI and the terminal. Tests can use an isolated domain.
    private static var recentDefaults: UserDefaults? {
        UserDefaults(suiteName: ProcessInfo.processInfo.environment["AEXUS_TEMPLATE_HISTORY_DOMAIN"]
            ?? "org.aexus.mindmap.template-history")
    }

    public static var recentIDs: [String] {
        let saved = recentDefaults?.stringArray(forKey: "recentTemplateIDs") ?? []
        let valid = Set(all.map(\.id))
        var seen = Set<String>()
        return saved.filter { valid.contains($0) && seen.insert($0).inserted }
    }

    /// Record only a successfully chosen/created template, not a preview.
    public static func recordUse(_ id: String) {
        guard let template = lookup(id), let defaults = recentDefaults else { return }
        let ids = [template.id] + recentIDs.filter { $0 != template.id }
        defaults.set(Array(ids.prefix(12)), forKey: "recentTemplateIDs")
    }

    /// Shared gallery/CLI filtering. Every whitespace-delimited search term
    /// may occur anywhere in the descriptor or editable sample content.
    /// The skeleton filter refers to the template's primary sheet structure.
    public static func search(category: String? = nil, query: String? = nil,
                              skeleton: Skeleton? = nil, recent: Bool = false) -> [TemplateDescriptor] {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        let terms = (query ?? "").split(whereSeparator: \.isWhitespace).map(String.init)
        let category = category?.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidates = recent ? recentIDs.compactMap(lookup) : all
        return candidates.filter { template in
            (skeleton == nil || template.skeleton == skeleton) &&
            (category.map { $0.isEmpty || template.category.range(of: $0, options: options) != nil } ?? true) &&
            terms.allSatisfy { template.searchIndex.range(of: $0, options: options) != nil }
        }
    }

    private static let ideation: [TemplateDescriptor] = [
        .init("brainstorm", "Brainstorming", "Ideation", "Diverge, cluster and decide without losing promising ideas.", [
            s("Idea canvas", "How might we improve onboarding?", .mindmap, "aurora", [
                b("People", ["New customers", "Returning users", "Support team"], note: "Who feels the problem most?"),
                b("Pain points", ["Too many choices", "Unclear next step", "Repeated questions"]),
                b("Wild ideas", ["Interactive checklist", "Guided sample project", "Personalized welcome"]),
                b("Constraints", ["No account required", "Accessible by default", "Works offline"]),
                b("Quick wins", ["Simplify first screen", "Add contextual hints", "Show a completed example"]),
                b("Next experiments", ["Sketch three flows", "Test with five people", "Compare activation"]),
            ], guide: "Start with a concrete question. Add ideas freely, then group and select a few experiments.",
               links: [link("Guided sample project", "Test with five people", "Validate")],
               boundaries: [group("Diverge", "People", "Pain points", "Wild ideas")])
        ]),
        .init("scamper", "SCAMPER", "Ideation", "Seven creative prompts for improving an existing product.", [
            s("SCAMPER", "Redesign the everyday notebook", .clockwise, "candy", [
                b("Substitute", ["Reusable paper", "Different binding"]),
                b("Combine", ["Notebook + planner", "Notes + habit tracker"]),
                b("Adapt", ["Borrow card sorting", "Use color-coded sections"]),
                b("Modify", ["Pocket-size edition", "Fold-out reference pages"]),
                b("Put to another use", ["Travel journal", "Meeting log"]),
                b("Eliminate", ["Remove redundant pages", "Reduce setup"]),
                b("Reverse", ["Start from outcomes", "Use back-to-front prompts"]),
            ], guide: "Explore each verb independently before selecting combinations. Keep ideas concrete and testable.")
        ]),
        .init("six-thinking-hats", "Six Thinking Hats", "Ideation", "Separate evidence, feelings, risks, benefits and ideas.", [
            s("Thinking hats", "Should we launch a pilot?", .mindmap, "classic", [
                b("White · facts", ["Current usage", "Known constraints", "Missing evidence"], labels: ["Evidence"]),
                b("Red · feelings", ["Customer frustration", "Team confidence"], labels: ["Intuition"]),
                b("Black · risks", ["Support capacity", "Reliability concerns"], labels: ["Caution"]),
                b("Yellow · benefits", ["Faster learning", "Early feedback"], labels: ["Value"]),
                b("Green · alternatives", ["Limited beta", "Partner trial", "Prototype only"], labels: ["Ideas"]),
                b("Blue · process", ["Agree criteria", "Timebox decision", "Record next steps"], labels: ["Facilitation"])
            ], guide: "Move through one perspective at a time; the blue hat captures decisions and follow-up.")
        ]),
        .init("concept-map", "Concept Map", "Ideation", "Show how concepts support or influence one another.", [
            s("Concept network", "Sustainable transport", .mindmap, "forest", [
                b("Demand", ["Commuting", "Delivery", "Leisure"]),
                b("Modes", ["Walking", "Cycling", "Public transit"]),
                b("Infrastructure", ["Protected lanes", "Transit hubs", "Charging points"]),
                b("Outcomes", ["Lower emissions", "Better access", "Safer streets"]),
                b("Policies", ["Parking reform", "Integrated fares", "Street design"]),
            ], guide: "Use labeled relationships for connections that are not parent–child hierarchies.",
               links: [link("Protected lanes", "Cycling", "Enable"), link("Public transit", "Lower emissions", "Supports"),
                       link("Integrated fares", "Better access", "Improves")])
        ]),
        .init("decision-map", "Decision Map", "Ideation", "Break a decision into options, criteria and validation.", [
            s("Decision", "Choose a prototyping approach", .logic, "academic", [
                b("Define the goal", ["Test core assumptions", "Minimize build time"]),
                n("Options", [
                    b("Paper sketch", ["Fastest iteration", "Low interaction fidelity"]),
                    b("Clickable mockup", ["Test navigation", "Moderate setup"]),
                    b("Native prototype", ["Real performance", "Higher effort"])
                ], skeleton: .organization),
                b("Criteria", ["Learning value", "Time required", "Reversibility"]),
                b("Decision record", ["Selected option", "Reason", "Review date"]),
            ], guide: "Document what is being decided, which evidence matters and why the chosen option wins.",
               summaries: [group("Compare", "Paper sketch", "Clickable mockup", "Native prototype")])
        ]),
    ]

    private static let product: [TemplateDescriptor] = [
        .init("product-discovery", "Product Discovery", "Product", "Turn customer problems into hypotheses and experiments.", [
            s("Discovery", "Improve first-run experience", .mindmap, "ocean", [
                b("Audience", ["New users", "Power users", "Support agents"]),
                b("Research", ["Interview recent signups", "Observe task completion", "Review support themes"]),
                b("Problems", ["Unclear starting point", "Fear of losing work", "Hidden shortcuts"]),
                b("Hypotheses", ["Sample map reduces friction", "Visible autosave builds trust", "Inline hints improve speed"]),
                n("Experiments", [task("Prototype sample flow", owner: "Design", progress: 25),
                                  task("Run usability sessions", owner: "Research"),
                                  task("Measure completion", owner: "Product")], skeleton: .right),
                b("Success signals", ["First map created", "Time to first edit", "Return within a week"]),
            ], guide: "Capture observations before proposing solutions. Link each experiment to a hypothesis.",
               links: [link("Sample map reduces friction", "Prototype sample flow", "Test")]),
            s("Interview guide", "Customer interview", .right, "paper", [
                b("Context", ["Tell me about your last project", "What tools did you use?"]),
                b("Current workflow", ["What happened first?", "Where did you pause?", "What did you do next?"]),
                b("Pain & workarounds", ["What was frustrating?", "How did you solve it?"]),
                b("Wrap-up", ["What would you change?", "May we follow up?"]),
            ], guide: "Ask about actual past behavior; avoid leading participants toward the proposed feature.")
        ]),
        .init("user-journey", "User Journey Map", "Product", "Map the sequence from discovery to ongoing use.", [
            s("Journey", "First week with a new app", .timelineHorizontal, "morandi", [
                b("Discover", ["Sees recommendation", "Checks trust signals", "Needs clear benefits"], labels: ["Awareness"]),
                b("Evaluate", ["Compares alternatives", "Checks price and privacy", "Needs quick demo"]),
                b("Start", ["Opens sample", "Creates first map", "Needs guidance"]),
                b("Use", ["Adds real content", "Learns shortcuts", "Needs predictable editing"]),
                b("Return", ["Reopens recent work", "Shares export", "Needs continuity"]),
            ], guide: "Add evidence, user goals and friction under each stage. Replace the example journey with observed behavior.")
        ]),
        .init("feature-prioritization", "Feature Prioritization", "Product", "Compare high/low impact against implementation effort.", [
            s("Impact × effort", "Feature priority matrix", .matrix, "aurora", [
                b("High impact · Low effort", ["Keyboard hints", "Recent documents", "Export presets"], labels: ["Do first"]),
                b("High impact · High effort", ["Rich editor", "Advanced layout", "Import fidelity"], labels: ["Plan"]),
                b("Low impact · Low effort", ["Minor icon polish", "Extra color presets"], labels: ["Optional"]),
                b("Low impact · High effort", ["Rare transitions", "Complex customization"], labels: ["Defer"]),
            ], guide: "Estimate user impact and implementation effort consistently. Revisit assumptions when evidence changes.")
        ]),
        .init("product-roadmap", "Product Roadmap", "Product", "Communicate outcome-driven horizons, not just feature lists.", [
            s("Roadmap", "Product direction", .timelineHorizontal, "midnight", [
                b("Now", ["Reliable editing", "Import compatibility", "Reduce first-run friction"], labels: ["Committed"]),
                b("Next", ["Reusable templates", "Advanced structures", "Better export controls"], labels: ["Planned"]),
                b("Later", ["Large-map performance", "Presentation polish", "Extensible workflow"], labels: ["Explore"]),
                b("Success", ["Task completion", "Crash-free sessions", "File round-trip accuracy"]),
            ], guide: "Now/Next/Later horizons express relative confidence, not promised dates."),
            s("Release readiness", "Quality gates", .bracket, "academic", [
                b("Functionality", ["Acceptance scenarios", "Regression checklist", "Compatibility fixtures"]),
                b("Experience", ["Keyboard navigation", "Accessibility", "Visual consistency"]),
                b("Operations", ["Packaging", "Documentation", "Rollback plan"]),
            ], guide: "Define exit criteria before marking a release ready.")
        ]),
        .init("product-requirements", "Product Requirements", "Product", "Connect scope, behavior and acceptance criteria.", [
            s("PRD", "Offline template gallery", .logic, "academic", [
                b("Problem", ["Blank canvas anxiety", "Repeated setup effort"]),
                b("Goals", ["Faster start", "Editable examples", "Works offline"]),
                b("Non-goals", ["Cloud marketplace", "Account requirement"]),
                n("Requirements", [
                    b("Discover", ["Search", "Category filter", "Preview"]),
                    b("Create", ["Open editable copy", "Fresh identifiers", "Preserve template original"]),
                    b("Manage", ["Recent use", "Clear empty state"])
                ], skeleton: .tree),
                b("Acceptance", ["New copy is independent", "All cards preview real geometry", "Keyboard selection works"]),
                b("Open questions", ["Localization", "Preview cache"]),
            ], guide: "Replace the example with your feature; make each acceptance criterion observable.")
        ]),
    ]

    private static let strategy: [TemplateDescriptor] = [
        .init("swot", "SWOT Analysis", "Strategy", "Compare internal capabilities with external conditions.", [
            s("SWOT", "Independent software business", .matrix, "forest", [
                b("Strengths", ["Fast native experience", "Local-first privacy", "Focused team"], labels: ["Internal"]),
                b("Weaknesses", ["Limited awareness", "Incomplete compatibility", "Small support capacity"], labels: ["Internal"]),
                b("Opportunities", ["Demand for offline tools", "Education partnerships", "Automation workflows"], labels: ["External"]),
                b("Threats", ["Established competitors", "Format changes", "Rising expectations"], labels: ["External"]),
            ], guide: "Separate internal from external factors. Rank by impact and likelihood, then turn findings into actions."),
            s("Response strategy", "Convert insight into action", .logic, "forest", [
                b("Build on strengths", ["Demonstrate speed", "Publish clear privacy commitments"]),
                b("Improve weaknesses", ["Prioritize format fixtures", "Build onboarding resources"]),
                b("Capture opportunities", ["Create educator examples", "Document automation"]),
                b("Mitigate threats", ["Monitor compatibility", "Set clear quality gates"])
            ], guide: "For each major factor define an action, owner and evidence of progress.")
        ]),
        .init("business-model", "Business Model Canvas", "Strategy", "Explore customer value, delivery and financial viability.", [
            s("Business model", "Neighborhood repair studio", .matrix, "paper", [
                b("Customer segments", ["Households", "Small businesses", "Students"]),
                b("Value propositions", ["Affordable repair", "Transparent estimates", "Less waste"]),
                b("Channels", ["Walk-in studio", "Referral partners", "Local directory"]),
                b("Customer relationships", ["Repair updates", "Maintenance guidance"]),
                b("Revenue streams", ["Service fees", "Maintenance plans"]),
                b("Key resources", ["Experienced technicians", "Tools and parts"]),
                b("Key activities", ["Diagnosis", "Repair", "Quality checks"]),
                b("Key partners", ["Parts suppliers", "Community groups"]),
                b("Cost structure", ["Labor", "Rent", "Inventory"]),
            ], guide: "Use the nine blocks as hypotheses. Validate the riskiest assumptions first.")
        ]),
        .init("okr", "Objectives & Key Results", "Strategy", "Translate ambitious objectives into measurable outcomes.", [
            s("Quarterly OKRs", "Make onboarding effortless", .organization, "ocean", [
                n("Objective 1 · Activation", [task("First map completion ≥ 80%", owner: "Product", progress: 35),
                                             task("Median start time < 2 minutes", owner: "Design", progress: 20)]),
                n("Objective 2 · Reliability", [task("Import success ≥ 99%", owner: "Engineering", progress: 55),
                                              task("Reduce critical bugs to zero", owner: "QA", progress: 40)]),
                n("Objective 3 · Adoption", [task("Publish 20 usable examples", owner: "Content", progress: 15),
                                           task("Increase return visits by 15%", owner: "Research")]),
            ], guide: "Example targets are illustrative. Replace with your baseline, target, owner and review cadence.")
        ]),
        .init("competitive-analysis", "Competitive Analysis", "Strategy", "Compare alternatives consistently across decision criteria.", [
            s("Comparison", "Landscape of note-taking tools", .matrix, "graphite", [
                b("Native maps", ["Structured thinking", "Rich diagram editing", "Local files"]),
                b("Document editors", ["Long-form writing", "Simple collaboration", "Linear organization"]),
                b("Whiteboards", ["Spatial exploration", "Flexible canvas", "Facilitation"]),
                b("Paper workflows", ["No setup", "Tactile capture", "Manual sharing"]),
            ], guide: "Describe observable strengths and trade-offs; do not use invented market-share or performance figures."),
            s("Differentiation", "Where we can win", .mindmap, "graphite", [
                b("Customer need", ["Quick idea capture", "Trust in file ownership"]),
                b("Unique value", ["Native editing", "Portable artifacts"]),
                b("Evidence needed", ["Workflow interviews", "Usability benchmark"]),
                b("Positioning", ["Audience", "Promise", "Proof"]),
            ], guide: "Support every positioning claim with a specific validation method.")
        ]),
        .init("risk-register", "Risk Register", "Strategy", "Identify, assess, mitigate and monitor project risks.", [
            s("Risks", "Release risk review", .left, "sunset", [
                n("Compatibility", [task("Unknown format extensions", owner: "Codec", progress: 50),
                                    n("Mitigation: test real archives")], labels: ["High impact"]),
                n("Performance", [task("Dense map redraw", owner: "Canvas", progress: 25),
                                  n("Mitigation: benchmark 5,000 nodes")], labels: ["High impact"]),
                n("Schedule", [task("Integration bottleneck", owner: "Lead"),
                               n("Mitigation: reserve regression window")], labels: ["Medium impact"]),
                n("Adoption", [task("Unfamiliar shortcuts", owner: "Design", progress: 10),
                               n("Mitigation: onboarding examples")], labels: ["Medium impact"]),
            ], guide: "Record likelihood, impact, mitigation and owner. Reassess at each review rather than treating this as a static list.")
        ]),
    ]

    private static let projects: [TemplateDescriptor] = [
        .init("project-plan", "Project Plan", "Projects", "Create a practical work breakdown with owners and milestones.", [
            s("Work breakdown", "Launch a small website", .tree, "academic", [
                n("Discovery", [task("Define audience", owner: "Product", progress: 100, schedule: -6 ... -4),
                                task("Agree goals", owner: "Lead", progress: 80, schedule: -4 ... -1)]),
                n("Design", [task("Draft page structure", owner: "Design", progress: 60, schedule: -1 ... 3),
                             task("Review prototype", owner: "Design", schedule: 3 ... 5)]),
                n("Build", [task("Implement pages", owner: "Engineering", schedule: 5 ... 11),
                            task("Add accessible navigation", owner: "Engineering", schedule: 8 ... 12)]),
                n("Launch", [task("Run regression checks", owner: "QA", schedule: 12 ... 15),
                             task("Publish and announce", owner: "Lead", schedule: 16 ... 17)]),
            ], guide: "Assign owners and progress to deliverables. The sample dates are relative to today; drag bars in the Tasks timeline to reschedule.",
               links: [link("Review prototype", "Implement pages", "Depends on")]),
            s("Milestones", "Delivery sequence", .timelineHorizontal, "academic", [
                b("Kickoff", ["Agree scope", "Confirm roles"]),
                b("Design approved", ["Prototype reviewed", "Content ready"]),
                b("Feature complete", ["Core pages working", "Responsive checks"]),
                b("Launch", ["Quality gate passed", "Support plan ready"]),
                b("Review", ["Review feedback", "Prioritize improvements"]),
            ], guide: "Add actual dates when the schedule is agreed.")
        ]),
        .init("sprint-planning", "Sprint Planning", "Projects", "Focus a sprint on a goal and a realistic work queue.", [
            s("Sprint", "Improve map editing", .matrix, "aurora", [
                n("Backlog", [task("Keyboard accessibility"), task("Reduce repaint cost"), task("Improve empty state")]),
                n("Ready", [task("Review drag preview", owner: "Design"), task("Add fixture coverage", owner: "QA")]),
                n("In progress", [task("Refine node hit testing", owner: "Engineering", progress: 60),
                                  task("Update quick-start guide", owner: "Content", progress: 30)]),
                n("Done", [task("Confirm sprint goal", owner: "Lead", progress: 100),
                           task("Review feedback", owner: "Product", progress: 100)]),
            ], guide: "Limit work in progress. Keep acceptance criteria in task notes and move topics as work changes.")
        ]),
        .init("meeting-agenda", "Meeting Agenda", "Projects", "Plan a meeting with purpose, timeboxes and decisions.", [
            s("Agenda", "Weekly project review", .timelineVertical, "paper", [
                b("00–05 min · Open", ["Confirm purpose", "Review prior decisions"]),
                b("05–15 min · Progress", ["Completed deliverables", "Changes since last review"]),
                b("15–30 min · Blockers", ["Clarify dependencies", "Decide escalation"]),
                b("30–40 min · Decisions", ["Select next priority", "Confirm trade-offs"]),
                b("40–45 min · Close", ["Assign actions", "Confirm follow-up"]),
            ], guide: "Share context beforehand. Record decisions separately from discussion; give every action an owner.")
        ]),
        .init("event-planning", "Event Planning", "Projects", "Coordinate program, venue, communications and contingency.", [
            s("Event plan", "Community design workshop", .mindmap, "candy", [
                b("Purpose", ["Hands-on learning", "Meet local peers", "Collect feedback"]),
                b("Program", ["Welcome", "Design activity", "Group share", "Wrap-up"]),
                b("Logistics", ["Venue access", "Materials", "Registration", "Accessibility"]),
                b("Communications", ["Invitation", "Reminder", "Directions", "Thank-you note"]),
                n("Operations", [task("Confirm room", owner: "Organizer", progress: 50),
                                 task("Prepare activity kits", owner: "Facilitator"),
                                 task("Brief volunteers", owner: "Coordinator")]),
                b("Contingency", ["Backup materials", "Alternate room", "Contact list"]),
            ], guide: "Use confirmed dates and budgets when available. Test the attendee journey end to end.")
        ]),
        .init("release-checklist", "Release Checklist", "Projects", "Make quality gates and go/no-go decisions explicit.", [
            s("Go / no-go", "Ship version 1.0", .bracket, "forest", [
                n("Build", [task("Reproducible release build", progress: 100), task("Verify signature")]),
                n("Test", [task("Core regression suite", progress: 70), task("Native interaction acceptance"), task("Real file import/export")]),
                n("Package", [task("Verify version and icon"), task("Install on clean environment")]),
                n("Communicate", [task("Write release notes"), task("Update help and known limitations")]),
                n("Decide", [task("Confirm no critical issues"), task("Record rollback instructions")]),
            ], guide: "All mandatory gates must pass. Attach actual evidence and record exceptions rather than hiding failures.",
               summaries: [group("Release evidence", "Build", "Test", "Package")])
        ]),
    ]

    private static let learning: [TemplateDescriptor] = [
        .init("study-plan", "Study Plan", "Learning", "Plan a learning cycle from baseline to practice and review.", [
            s("Learning plan", "Learn Swift fundamentals", .timelineHorizontal, "academic", [
                b("Week 1 · Foundations", ["Variables and types", "Control flow", "Simple functions"]),
                b("Week 2 · Data models", ["Structs and enums", "Optionals", "Collections"]),
                b("Week 3 · Application", ["Build a small CLI", "Parse a JSON file"]),
                b("Week 4 · Review", ["Refactor exercise", "Explain trade-offs", "Retest weak areas"]),
            ], guide: "Set realistic weekly practice time. Test recall rather than only rereading material."),
            s("Practice log", "What I can explain", .right, "academic", [
                b("Know well", ["Value vs reference semantics", "Pattern matching"]),
                b("Needs practice", ["Concurrency", "Error handling"]),
                b("Next exercises", ["Implement Codable model", "Write a small async operation"]),
                b("Review prompts", ["Why use a struct?", "What makes a value Sendable?"]),
            ], guide: "Replace the example topics with concepts you actually find easy or difficult.")
        ]),
        .init("cornell-notes", "Cornell Notes", "Learning", "Capture cues, detailed notes and a concise summary.", [
            s("Lecture notes", "Introduction to databases", .bracket, "paper", [
                b("Cue questions", ["What is a primary key?", "Why normalize?", "When use an index?"]),
                b("Detailed notes", ["Tables contain rows and columns", "Keys identify records", "Indexes speed selected lookups", "Transactions group changes"]),
                b("Examples", ["Student table", "Course enrollment", "Unique student ID"]),
                b("Summary", ["Organize data consistently", "Choose keys and relationships carefully"]),
                b("Recall practice", ["Explain a foreign key", "Sketch a two-table schema"]),
            ], guide: "After class, write cues and a summary from memory. Cover the detailed notes while testing yourself.")
        ]),
        .init("lesson-plan", "Lesson Plan", "Learning", "Align learning objectives, activities and assessment.", [
            s("Lesson", "Understand the water cycle", .clockwise, "ocean", [
                b("Learning objectives", ["Name the major stages", "Explain why evaporation occurs", "Draw the cycle"]),
                b("Warm-up", ["Observe a glass of water", "Predict what happens"]),
                b("Explain", ["Evaporation", "Condensation", "Precipitation", "Collection"]),
                b("Activity", ["Sketch a model", "Label arrows", "Explain to a partner"]),
                b("Assessment", ["Exit ticket", "One misconception check"]),
                b("Extension", ["Compare local weather", "Investigate groundwater"]),
            ], guide: "Match assessment to objectives and adapt activities to the learner's needs.")
        ]),
        .init("research-paper", "Research Paper Outline", "Learning", "Organize a question, evidence, argument and limitations.", [
            s("Research outline", "How green spaces affect urban life", .tree, "academic", [
                b("Introduction", ["Context", "Research gap", "Research question"]),
                b("Literature review", ["Health outcomes", "Urban planning", "Environmental equity"]),
                b("Methods", ["Sample", "Data collection", "Analysis plan"]),
                b("Results", ["Main finding", "Secondary patterns", "Uncertainty"]),
                b("Discussion", ["Interpretation", "Alternative explanations", "Limitations"]),
                b("Conclusion", ["Answer to question", "Practical implications", "Future work"]),
            ], guide: "Use placeholders for results until the research is conducted. Cite actual sources and report limitations."),
            s("Evidence map", "Claims and supporting evidence", .mindmap, "morandi", [
                b("Claim 1", ["Source and method", "Relevant finding", "Confidence"]),
                b("Claim 2", ["Source and method", "Relevant finding", "Confidence"]),
                b("Counterarguments", ["Confounding factors", "Contradictory evidence"]),
                b("Open questions", ["Missing populations", "Longitudinal evidence"]),
            ], guide: "Replace generic claims with testable claims and link them to verified evidence.")
        ]),
        .init("book-notes", "Book Notes", "Learning", "Record ideas, arguments and applications from a reading.", [
            s("Reading map", "A book worth revisiting", .mindmap, "lavender", [
                b("Core thesis", ["Author's central claim", "Why it matters"]),
                b("Key concepts", ["Concept A", "Concept B", "Concept C"]),
                b("Evidence", ["Examples", "Sources", "Reasoning"]),
                b("Questions", ["What is unclear?", "What might contradict it?"]),
                b("Applications", ["Personal workflow", "Team practice", "Further reading"]),
                b("Review", ["One-sentence summary", "Three remembered ideas"]),
            ], guide: "Capture your own paraphrases and observations. Separate quoted material from interpretation.")
        ]),
    ]

    private static let personal: [TemplateDescriptor] = [
        .init("weekly-planner", "Weekly Planner", "Personal", "Balance focus, commitments, errands and recovery.", [
            s("Week", "Design a purposeful week", .mindmap, "lavender", [
                n("Top priorities", [task("Finish one meaningful deliverable"), task("Schedule two focus blocks"), task("Review commitments")]),
                b("Work", ["Project milestones", "Meetings", "Email batch"]),
                b("Home", ["Groceries", "Household maintenance", "Budget check"]),
                b("Health & energy", ["Movement", "Sleep routine", "Rest"]),
                b("Relationships", ["Family time", "Catch up with a friend"]),
                b("Reflection", ["What worked?", "What to change next week?"]),
            ], guide: "Start with the three most meaningful outcomes. Leave spare capacity for unexpected commitments.")
        ]),
        .init("personal-goals", "Personal Goals", "Personal", "Turn a long-term intention into manageable habits.", [
            s("Goals", "Build a more intentional year", .mindmap, "morandi", [
                b("Learning", ["Choose a skill", "Practice weekly", "Create a small project"]),
                b("Career", ["Identify strengths", "Build a portfolio", "Ask for feedback"]),
                b("Well-being", ["Protect sleep", "Make time outdoors", "Schedule breaks"]),
                b("Finances", ["Track spending", "Review savings goal", "Plan purchases"]),
                b("Relationships", ["Make regular contact", "Plan shared activities"]),
            ], guide: "Write goals as actions you control. Review monthly and adjust based on your circumstances."),
            s("Monthly reflection", "Progress review", .right, "morandi", [
                b("Wins", ["What improved?", "What did I enjoy?"]),
                b("Challenges", ["What got in the way?", "What can I simplify?"]),
                b("Next month", ["One priority", "One habit", "One thing to stop"]),
            ], guide: "Choose a few small changes instead of adding more commitments.")
        ]),
        .init("travel-plan", "Travel Plan", "Personal", "Plan an itinerary and practical preparations.", [
            s("Trip itinerary", "Weekend city exploration", .timelineVertical, "ocean", [
                b("Before departure", ["Confirm accommodation", "Pack essentials", "Download offline maps"]),
                b("Day 1 · Arrive", ["Check in", "Explore nearby streets", "Early dinner"]),
                b("Day 2 · Explore", ["Visit museum", "Walk through park", "Try local food"]),
                b("Day 3 · Return", ["Breakfast", "Check out", "Allow travel buffer"]),
            ], guide: "Replace examples with your actual reservations, opening hours and transportation details."),
            s("Packing & budget", "Travel preparation", .tree, "paper", [
                b("Documents", ["Identification", "Reservation confirmations", "Emergency contacts"]),
                b("Packing", ["Weather-appropriate clothing", "Charger", "Reusable bottle"]),
                b("Budget", ["Transport", "Accommodation", "Meals", "Activities", "Contingency"]),
            ], guide: "Keep sensitive document numbers out of a shared copy.")
        ]),
        .init("habit-review", "Habit Review", "Personal", "Identify cues, routines, rewards and small adjustments.", [
            s("Habit loop", "Read consistently", .clockwise, "forest", [
                b("Cue", ["After breakfast", "Book visible on desk"]),
                b("Routine", ["Read ten pages", "Capture one idea"]),
                b("Reward", ["Mark completion", "Enjoy a quiet break"]),
                b("Friction", ["Phone distractions", "Unclear reading choice"]),
                b("Adjust", ["Set phone aside", "Choose book in advance", "Reduce minimum on busy days"]),
            ], guide: "Make the habit easy enough to repeat. Use missed days as feedback, not as a reason to quit.")
        ]),
        .init("home-project", "Home Project", "Personal", "Organize a home improvement from idea to finish.", [
            s("Home project", "Create a comfortable reading corner", .treeLeft, "paper", [
                b("Requirements", ["Good lighting", "Comfortable seating", "Space for books"]),
                b("Measure", ["Room dimensions", "Outlet locations", "Clearances"]),
                b("Materials", ["Lamp", "Chair", "Shelving"]),
                n("Actions", [task("Sketch layout", progress: 40), task("Compare options"), task("Assemble and arrange")]),
                b("Review", ["Comfort", "Lighting at night", "Storage access"]),
            ], guide: "Measure first, then choose items within your budget and space constraints.")
        ]),
    ]

    private static let operations: [TemplateDescriptor] = [
        .init("root-cause", "Root Cause Analysis", "Operations", "Use a real fishbone diagram to investigate a recurring problem.", [
            s("Fishbone", "Repeated delivery delays", .fishboneRight, "morandi", [
                b("People", ["Unclear ownership", "Training gaps", "Staff availability"]),
                b("Methods", ["Approval queue", "Handoff ambiguity", "Rework"]),
                b("Equipment", ["Unreliable tools", "Slow builds", "Manual steps"]),
                b("Materials", ["Missing inputs", "Late dependencies", "Quality issues"]),
                b("Measurement", ["No lead-time baseline", "Incomplete status tracking"]),
                b("Environment", ["Interruptions", "Competing priorities", "Time zone gaps"]),
            ], guide: "Treat causes as hypotheses, not facts. Validate with evidence and avoid blaming individuals."),
            s("Countermeasures", "Test the strongest causes", .logic, "morandi", [
                n("Evidence", [task("Measure queue time", owner: "Operations"), task("Review recent handoffs", owner: "Team lead")]),
                n("Experiments", [task("Clarify decision owner"), task("Automate repeated check")]),
                b("Evaluation", ["Compare lead time", "Check unintended effects", "Keep or revise"]),
            ], guide: "Choose a measurable countermeasure for each validated root cause.")
        ]),
        .init("five-whys", "Five Whys", "Operations", "Trace an observed issue toward a testable root cause.", [
            s("Why chain", "Late customer response", .logicLeft, "academic", [
                n("Why 1 · Request waited", [
                    n("Why 2 · Ownership unclear", [
                        n("Why 3 · No triage rule", [
                            n("Why 4 · Process changed", [
                                n("Why 5 · Review missed", note: "Check whether this explanation fits actual evidence.", labels: ["Hypothesis"])
                            ])
                        ])
                    ])
                ]),
                b("Evidence", ["Request timestamps", "Assignment records", "Process change notes"]),
                b("Countermeasure", ["Assign triage owner", "Document routing rule", "Review response time"]),
            ], guide: "Do not force exactly five causes. Stop at a plausible, actionable cause supported by evidence.")
        ]),
        .init("incident-retrospective", "Incident Retrospective", "Operations", "Review impact, response, evidence and corrective action.", [
            s("Incident timeline", "Service interruption review", .timelineHorizontalUp, "graphite", [
                b("Detection", ["Monitoring signal", "Initial report"]),
                b("Assessment", ["Scope affected", "Confirm severity"]),
                b("Response", ["Assign coordinator", "Apply mitigation"]),
                b("Recovery", ["Validate service", "Communicate restoration"]),
                b("Follow-up", ["Collect evidence", "Document decisions"]),
            ], guide: "Use actual timestamps and verified observations. Keep uncertainty visible."),
            s("Learning review", "Make recurrence less likely", .fishboneLeft, "graphite", [
                b("Detection", ["Alert quality", "Visibility gaps"]),
                b("Response", ["Role clarity", "Runbook accuracy"]),
                b("Dependencies", ["Change coordination", "External assumptions"]),
                b("Validation", ["Test coverage", "Rollback readiness"]),
                n("Actions", [task("Improve detection", owner: "Operations"), task("Practice recovery", owner: "Team")]),
            ], guide: "Create action items with owners and success criteria. Focus on system conditions rather than blame.")
        ]),
        .init("process-map", "Process Map", "Operations", "Document a repeatable workflow with inputs and quality checks.", [
            s("Workflow", "Handle a customer request", .timelineHorizontalDown, "ocean", [
                b("Receive", ["Capture request", "Confirm contact"]),
                b("Triage", ["Classify need", "Set priority"]),
                b("Investigate", ["Collect context", "Reproduce issue"]),
                b("Resolve", ["Apply solution", "Verify result"]),
                b("Close", ["Confirm outcome", "Record learning"]),
            ], guide: "Add decision rules, responsibilities and expected outputs at each stage."),
            s("Standard operating procedure", "Customer request playbook", .treeTable, "academic", [
                n("Receive", [b("Input", ["Customer message", "Context"]), b("Output", ["Tracked request", "Acknowledgement"])]),
                n("Triage", [b("Input", ["Request details"]), b("Output", ["Priority", "Assigned owner"])]),
                n("Resolve", [b("Input", ["Reproduction steps"]), b("Output", ["Solution", "Validation"])]),
                n("Close", [b("Input", ["Confirmed outcome"]), b("Output", ["Record", "Follow-up action"])]),
            ], guide: "Use this hierarchical table to keep inputs and outputs visible under each activity.")
        ]),
        .init("quality-checklist", "Quality Checklist", "Operations", "Define inspection criteria and corrective actions.", [
            s("Quality controls", "Document quality review", .treeTableVertical, "forest", [
                n("Content", [b("Check", ["Complete sections", "Accurate claims"]), b("Evidence", ["Reviewed source notes", "Approved outline"])]),
                n("Presentation", [b("Check", ["Readable text", "Consistent formatting"]), b("Evidence", ["Visual inspection", "Export preview"])]),
                n("Delivery", [b("Check", ["Correct file format", "Working links"]), b("Evidence", ["Open exported file", "Confirm recipient needs"])]),
            ], guide: "Mark a check complete only when its evidence is available. Add corrective actions for failed criteria.")
        ]),
    ]

    private static let teams: [TemplateDescriptor] = [
        .init("organization-chart", "Organization Chart", "Teams", "Show responsibility and reporting lines across functions.", [
            s("Organization", "Studio leadership", .organization, "ocean", [
                n("Product", [b("Research", ["Customer insight"]), b("Design", ["Experience design"])]),
                n("Engineering", [b("Platform", ["Infrastructure"]), b("Applications", ["Native products"])]),
                n("Operations", [b("Finance", ["Budget"]), b("People", ["Hiring and support"])]),
            ], guide: "Replace role names with actual responsibilities. Avoid listing sensitive personal information.")
        ]),
        .init("stakeholder-map", "Stakeholder Map", "Teams", "Plan engagement based on interest and influence.", [
            s("Stakeholders", "New internal tool rollout", .matrixColumn, "lavender", [
                b("High influence · High interest", ["Sponsor", "Team leads"], labels: ["Manage closely"]),
                b("High influence · Low interest", ["Department head", "Budget owner"], labels: ["Keep satisfied"]),
                b("Low influence · High interest", ["Early adopters", "Support agents"], labels: ["Keep informed"]),
                b("Low influence · Low interest", ["Adjacent teams", "Occasional users"], labels: ["Monitor"]),
            ], guide: "Assess stakeholder needs, not personal worth. Update the map as priorities change.")
        ]),
        .init("team-charter", "Team Charter", "Teams", "Make purpose, working agreements and decision rights clear.", [
            s("Charter", "Cross-functional project team", .mindmap, "aurora", [
                b("Purpose", ["Deliver useful outcomes", "Share learning"]),
                b("Roles", ["Product owns priorities", "Design owns experience", "Engineering owns implementation"]),
                b("Working agreements", ["Write down decisions", "Respect focus time", "Surface blockers early"]),
                b("Decision rules", ["Seek relevant input", "Assign a clear owner", "Record rationale"]),
                b("Cadence", ["Weekly planning", "Regular review", "Monthly retrospective"]),
                b("Success", ["Customer value", "Quality", "Healthy collaboration"]),
            ], guide: "Discuss each agreement together; revisit it as the team learns.")
        ]),
        .init("raci", "Responsibility Matrix", "Teams", "Clarify who is responsible, accountable, consulted and informed.", [
            s("Responsibility matrix", "Website launch ownership", .treeTable, "academic", [
                n("Requirements", [b("Responsible", ["Product"]), b("Accountable", ["Project lead"]), b("Consulted", ["Design", "Engineering"]), b("Informed", ["Support"])]),
                n("Implementation", [b("Responsible", ["Engineering"]), b("Accountable", ["Technical lead"]), b("Consulted", ["Design"]), b("Informed", ["Product"])]),
                n("Acceptance", [b("Responsible", ["QA"]), b("Accountable", ["Project lead"]), b("Consulted", ["Product", "Engineering"]), b("Informed", ["Support"])]),
            ], guide: "Each deliverable should have one accountable owner. Adapt the roles to your organization.")
        ]),
        .init("retrospective", "Team Retrospective", "Teams", "Reflect on outcomes and choose concrete changes.", [
            s("Retrospective", "Improve our next sprint", .matrix, "candy", [
                b("Keep", ["Early feedback", "Small review batches", "Clear daily goals"]),
                b("Stop", ["Unclear handoffs", "Last-minute scope changes"]),
                b("Start", ["Shared decision log", "Earlier validation"]),
                n("Experiments", [task("Try a shorter planning meeting", owner: "Facilitator"),
                                  task("Review handoff checklist", owner: "Team lead")]),
            ], guide: "Invite each person to contribute. Pick one or two experiments and agree how to evaluate them.")
        ]),
    ]

    // Rich, mixed-structure exemplars: not merely variations on a central map.
    private static let workbookShowcases: [TemplateDescriptor] = [
        .init("mixed-launch-plan", "Mixed-Structure Launch Plan", "Projects", "Combine planning, team hierarchy, root-cause analysis and a readiness matrix in a single editable map.", [
            s("Launch dashboard", "Launch a new local-first product", .mindmap, "ocean", [
                n("Discovery", [
                    b("Audience", ["Independent professionals", "Small teams"]),
                    b("Evidence", ["Observe actual workflows", "Test a first-run prototype"]),
                    n("Success criteria", note: "Replace sample criteria with measured targets.", markers: ["priority-1"], callout: "Agree before launch")
                ], skeleton: .logic),
                n("Delivery sequence", [
                    b("01 · Design", ["Agree scope", "Review interaction"]),
                    b("02 · Build", ["Implement", "Test"]),
                    b("03 · Release", ["Package", "Verify install"])
                ], skeleton: .timelineHorizontalDown),
                n("Delivery team", [
                    b("Product lead", ["Scope", "Priorities"]),
                    b("Engineering lead", ["Implementation", "Integration"]),
                    b("Quality lead", ["Acceptance", "Regression"])
                ], skeleton: .organization),
                n("Potential launch delays", [
                    b("Process", ["Late approvals", "Unclear ownership"]),
                    b("Tools", ["Slow builds", "Missing fixtures"]),
                    b("Dependencies", ["Format ambiguity", "Packaging changes"])
                ], skeleton: .fishboneRight),
                n("Readiness matrix", [
                    n("Ready", [task("Core workflow", owner: "Product", progress: 100), n("Demo workbook", markers: ["task-done"])]),
                    n("At risk", [task("Compatibility cases", owner: "Engineering", progress: 55), n("Visual regression", markers: ["priority-1"])]),
                    n("Blocked", [task("External acceptance", owner: "QA"), n("Release decision", callout: "Do not release until resolved")])
                ], skeleton: .matrix)
            ], guide: "This editable example demonstrates genuinely mixed structures in one map. Use a logic chart for evidence, timeline for sequence, org chart for ownership, fishbone for causes and matrix for release readiness.",
               links: [link("Success criteria", "Release decision", "Gate"), link("Compatibility cases", "Missing fixtures", "Investigate")]),
            s("Acceptance playbook", "Release acceptance", .treeTableVertical, "academic", [
                n("Functionality", [b("Scenarios", ["Create a map", "Edit branches"]), b("Evidence", ["Native interaction run", "Regression results"])]),
                n("Compatibility", [b("Scenarios", ["Open real archive", "Save and reopen"]), b("Evidence", ["Fixture set", "Round-trip report"])]),
                n("Delivery", [b("Scenarios", ["Install package", "Run CLI"]), b("Evidence", ["Signed bundle", "Usage guide"])]),
            ], guide: "Use nested table groups to collect concrete acceptance scenarios and evidence.")
        ]),
        .init("zh-project-planning", "项目规划与交付", "Projects", "中文项目模板：目标、里程碑、团队职责、风险分析与交付验收。", [
            s("项目总览", "新产品研发计划", .mindmap, "aurora", [
                n("目标与范围", [b("用户价值", ["核心需求", "使用场景"]), b("验收目标", ["可用性", "稳定性"])], skeleton: .logic),
                n("研发里程碑", [b("需求确认", ["调研", "范围评审"]), b("开发迭代", ["功能实现", "接口联调"]), b("发布验收", ["真实场景测试", "交付文档"])], skeleton: .timelineHorizontal),
                n("团队职责", [b("产品与设计", ["需求梳理", "体验设计"]), b("研发与测试", ["实现优化", "质量验收"])], skeleton: .organization),
                n("延期风险", [b("需求", ["范围变化", "优先级冲突"]), b("技术", ["兼容问题", "性能瓶颈"]), b("协作", ["接口依赖", "联调反馈"])], skeleton: .fishboneLeft),
                n("待办事项", [task("完成核心功能", owner: "研发", progress: 60, schedule: -2 ... 4), task("验证真实用户场景", owner: "测试", schedule: 5 ... 8), n("发布决策", markers: ["priority-1"], callout: "必须有真实验收证据")], skeleton: .tree)
            ], guide: "将示例内容替换为真实项目数据。每个里程碑必须有可验证的输出，风险应落实到负责人和缓解措施。",
               links: [link("真实场景测试", "发布决策", "验收依据")]),
            s("复盘与改进", "项目复盘", .matrix, "morandi", [
                b("保留", ["及时沟通", "明确写入边界", "阶段验收"]),
                b("停止", ["未经验证的结论", "过度并行修改"]),
                b("开始", ["真实操作压测", "问题复现记录", "统一集成检查"]),
                n("改进任务", [task("补充验收标准", owner: "负责人"), task("优化协作流程", owner: "团队")]),
            ], guide: "复盘的目标是下一轮行动，而不是追责。选择可执行且可衡量的改进。")
        ]),
    ]

    // Each structure orientation has its own editable starter and stable ID.
    // The same workload within a family makes geometric differences apparent
    // when users compare previews. The examples contain meaningful nested data.
    private static let starters: [TemplateDescriptor] = Skeleton.allCases.map { kind in
        let theme: String
        let root: String
        let branches: [TemplateTopicSeed]
        let guide: String
        switch kind {
        case .mindmap, .clockwise, .counterclockwise, .left, .right:
            theme = "aurora"; root = "Plan a creative project"
            branches = [
                b("Explore", ["Define the question", "Collect examples"]),
                b("Design", ["Sketch alternatives", "Choose direction"]),
                b("Build", ["Create prototype", "Review details"]),
                b("Share", ["Prepare story", "Collect feedback"])
            ]
            guide = "Start with one main idea. Add related ideas as branches and extend them into specific topics."
        case .logic, .logicLeft:
            theme = "academic"; root = "Product positioning"
            branches = [
                b("Audience", ["Primary users", "Unmet need"]),
                b("Value", ["Core promise", "Evidence"]),
                b("Delivery", ["Prototype", "Validate", "Improve"])
            ]
            guide = "Use a logical hierarchy to break a conclusion into ordered supporting arguments."
        case .bracket, .bracketLeft:
            theme = "paper"; root = "Research synthesis"
            branches = [
                b("Observations", ["Interview notes", "Survey themes"]),
                b("Patterns", ["Recurring problems", "Common goals"]),
                b("Decisions", ["Opportunity", "Next experiment"])
            ]
            guide = "Use brace groups to connect a category with its constituent elements."
        case .organization, .organizationUp:
            theme = "ocean"; root = "Project team"
            branches = [
                b("Product", ["Research", "Design"]),
                b("Engineering", ["Platform", "Applications"]),
                b("Operations", ["Quality", "Support"])
            ]
            guide = "Represent reporting lines and areas of responsibility. Add roles beneath their parent group."
        case .tree, .treeLeft:
            theme = "forest"; root = "Knowledge library"
            branches = [
                b("Foundations", ["Principles", "Glossary"]),
                n("Guides", [b("Getting started", ["Install", "First project"]), n("Troubleshooting")]),
                b("Reference", ["API", "Examples"])
            ]
            guide = "Use an indented hierarchy to organize nested information such as sections and files."
        case .timelineHorizontal, .timelineHorizontalUp, .timelineHorizontalDown, .timelineVertical:
            theme = "lavender"; root = "Launch sequence"
            branches = [
                b("01 · Discover", ["Interviews", "Scope"]),
                b("02 · Design", ["Prototype", "Review"]),
                b("03 · Build", ["Implementation", "Testing"]),
                b("04 · Launch", ["Release", "Feedback"])
            ]
            guide = "Add chronological milestones with relevant details. Replace the stages and add real dates for your project."
        case .fishboneLeft, .fishboneRight:
            theme = "morandi"; root = "Delivery delays"
            branches = [
                b("People", ["Training", "Handoffs"]),
                b("Methods", ["Approvals", "Planning"]),
                b("Tools", ["Reliability", "Automation"]),
                b("Materials", ["Availability", "Quality"]),
                b("Environment", ["Interruptions", "Capacity"]),
                b("Measurement", ["Metrics", "Feedback"])
            ]
            guide = "Place the effect at the head of the fishbone. Group potential causes on ribs; validate them against evidence."
        case .matrix, .matrixColumn:
            theme = "classic"; root = "Impact and effort"
            branches = [
                b("Quick wins", ["High impact", "Low effort"]),
                b("Strategic bets", ["High impact", "High effort"]),
                b("Fill-ins", ["Low impact", "Low effort"]),
                b("Defer", ["Low impact", "High effort"])
            ]
            guide = "Use separate matrix cells for comparison groups. Keep each group's criteria consistent."
        case .treeTable, .treeTableVertical:
            theme = "academic"; root = "Operating playbook"
            branches = [
                n("Discover", [b("Input", ["Brief", "Evidence"]), b("Output", ["Scope", "Criteria"])]),
                n("Execute", [b("Tasks", ["Implement", "Review"]), b("Checks", ["Quality", "Acceptance"])]),
                n("Improve", [b("Results", ["Outcome", "Feedback"]), b("Actions", ["Retain", "Adjust"])])
            ]
            guide = "Use nested table blocks to express hierarchical whole-part relationships, not independent matrix quadrants."
        }
        return TemplateDescriptor("structure-" + kind.rawValue, kind.title, "Structures",
                                  guide, [s(kind.title, root, kind, theme, branches, guide: guide)])
    }
}
