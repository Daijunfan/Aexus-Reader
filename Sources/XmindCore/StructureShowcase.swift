import Foundation

public extension Skeleton {
    /// A concise human-facing explanation, used by the structure chooser and docs.
    var explanation: String {
        switch self {
        case .mindmap: "Balanced branches radiate from a central idea."
        case .clockwise: "Ideas follow a clockwise sequence around the center."
        case .counterclockwise: "Ideas follow a counterclockwise sequence around the center."
        case .left: "All branches extend to the left."
        case .right: "All branches extend to the right."
        case .logic,.logicLeft: "Ordered horizontal hierarchy with logical connectors."
        case .bracket,.bracketLeft: "Group related items using bracket connectors."
        case .organization: "Top-down hierarchy with shared reporting lines."
        case .organizationUp: "Bottom-up hierarchy with shared reporting lines."
        case .tree,.treeLeft: "A compact indented tree for nested information."
        case .timelineHorizontal,.timelineHorizontalUp,.timelineHorizontalDown: "Milestones arranged along a horizontal axis."
        case .timelineVertical: "Milestones arranged along a vertical axis."
        case .fishboneLeft: "Cause-and-effect diagram with the outcome on the left."
        case .fishboneRight: "Cause-and-effect diagram with the outcome on the right."
        case .matrix,.matrixColumn: "Compare related topics in rows and columns."
        case .treeTable,.treeTableVertical: "Show whole-part relationships in nested table cells."
        }
    }
    var family: String {
        switch self {
        case .mindmap,.clockwise,.counterclockwise,.left,.right: "Mind Maps"
        case .logic,.logicLeft,.bracket,.bracketLeft,.organization,.organizationUp,.tree,.treeLeft: "Hierarchy"
        case .timelineHorizontal,.timelineHorizontalUp,.timelineHorizontalDown,.timelineVertical: "Timelines"
        case .fishboneLeft,.fishboneRight: "Cause & Effect"
        case .matrix,.matrixColumn,.treeTable,.treeTableVertical: "Tables"
        }
    }
    var systemImage: String {
        switch self {
        case .mindmap,.clockwise,.counterclockwise: "point.3.connected.trianglepath.dotted"
        case .left,.logicLeft: "arrow.left"
        case .right,.logic: "arrow.right"
        case .bracket,.bracketLeft: "curlybraces"
        case .organization,.organizationUp: "chart.bar.xaxis"
        case .tree,.treeLeft: "list.bullet.indent"
        case .timelineHorizontal,.timelineHorizontalUp,.timelineHorizontalDown: "line.3.horizontal.decrease"
        case .timelineVertical: "list.number"
        case .fishboneLeft,.fishboneRight: "arrow.triangle.branch"
        case .matrix,.matrixColumn,.treeTable,.treeTableVertical: "square.grid.3x3"
        }
    }
}

public extension Workbook {
    /// An editable reference workbook demonstrating every structure. Each invocation
    /// creates a fresh forest of IDs, with real topics rather than static preview artwork.
    static func structureShowcase() -> Workbook {
        func branch(_ title:String,_ leaves:[String]) -> Topic {
            Topic(title:title,children:leaves.map{Topic(title:$0)})
        }
        func sheet(_ kind:Skeleton,root:Topic,theme:String)->Sheet {
            var s=Sheet(title:kind.title,root:root);s.skeleton=kind;s.theme=theme;return s
        }
        let sheets = Skeleton.allCases.map { kind -> Sheet in
            let root:Topic
            let theme:String
            switch kind {
            case .mindmap,.clockwise,.counterclockwise,.left,.right:
                root=Topic(title:"Design a better day",children:[
                    branch("Focus",["Deep work","Prioritize"]),branch("Energy",["Exercise","Rest"]),
                    branch("Learning",["Read","Practice"]),branch("Connect",["Team","Friends"])])
                theme = kind == .clockwise ? "sunset" : "aurora"
            case .logic,.logicLeft:
                root=Topic(title:"Product strategy",children:[branch("Why",["Customer problem","Evidence"]),branch("What",["Core value","Differentiation"]),branch("How",["Prototype","Validate","Launch"])])
                theme="academic"
            case .bracket,.bracketLeft:
                root=Topic(title:"Research synthesis",children:[branch("Observations",["Interviews","Survey results"]),branch("Patterns",["Recurring needs","Friction"]),branch("Decisions",["Opportunity","Next experiment"])])
                theme="paper"
            case .organization,.organizationUp:
                root=Topic(title:"Leadership",children:[branch("Engineering",["Platform","Applications"]),branch("Product",["Design","Research"]),branch("Operations",["Finance","People"])])
                theme="ocean"
            case .tree,.treeLeft:
                root=Topic(title:"Knowledge base",children:[branch("Foundations",["Principles","Glossary"]),branch("Guides",["Getting started","Troubleshooting"]),branch("Reference",["API","Examples"])])
                theme="forest"
            case .timelineHorizontal,.timelineHorizontalUp,.timelineHorizontalDown,.timelineVertical:
                root=Topic(title:"Release roadmap",children:[branch("01 / Discover",["Interviews","Scope"]),branch("02 / Design",["Prototype","Review"]),branch("03 / Build",["Implementation","Testing"]),branch("04 / Launch",["Release","Feedback"])])
                theme="lavender"
            case .fishboneLeft,.fishboneRight:
                root=Topic(title:"Delivery delays",children:[branch("People",["Skills","Handoffs"]),branch("Process",["Approval","Planning"]),branch("Tools",["Reliability","Automation"]),branch("Materials",["Availability","Quality"]),branch("Environment",["Interruptions","Capacity"]),branch("Measurement",["Metrics","Feedback"])])
                theme="morandi"
            case .matrix,.matrixColumn:
                root=Topic(title:"Priority matrix",children:[branch("High impact",["Quick wins","Strategic bets"]),branch("Low impact",["Fill-ins","Avoid"]),branch("Follow-up",["Owner","Review date"])])
                theme="classic"
            case .treeTable,.treeTableVertical:
                root=Topic(title:"Operating playbook",children:[branch("Discover",["Input","Owner","Deliverable"]),branch("Execute",["Tasks","Checks","Evidence"]),branch("Review",["Results","Lessons","Next action"])])
                theme="academic"
            }
            return sheet(kind,root:root,theme:theme)
        }
        var planning=branch("Discovery",["Interview users","Map pain points","Prioritize evidence"]);planning.skeleton = .logic
        var roadmap=branch("Roadmap",["Research","Prototype","Pilot","Release"]);roadmap.skeleton = .timelineHorizontal
        var risks=Topic(title:"Risk analysis",children:[branch("People",["Handoffs"]),branch("Process",["Dependencies"]),branch("Tools",["Reliability"]),branch("Quality",["Validation"])]);risks.skeleton = .fishboneRight
        var team=Topic(title:"Team",children:[branch("Engineering",["Platform","Apps"]),branch("Design",["Research","UI"])]);team.skeleton = .organization
        var mixed=Sheet(title:"Mixed structures",root:Topic(title:"Launch plan",children:[planning,roadmap,risks,team]));mixed.theme="ocean"
        return Workbook(sheets:sheets+[mixed])
    }
}
