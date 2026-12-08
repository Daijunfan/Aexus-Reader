import Foundation
import AexusCore

/// Persistent library categories, shared with the native sidebar and assignment sheet.
public enum AexusCLICategoryCommand {
    public static func run(cmd: AexusCLIParsedCommand, db: AexusDatabase, fmt: AexusCLIFormatter) throws {
        let operation = (cmd.positional(1) ?? "list").lowercased()
        try validateOptions(cmd, operation: operation)
        do {
            if operation == "list" {
                guard cmd.positionals.count <= 2 else { throw AexusCLIError.usage("category list accepts no positional arguments.") }
                let categories = try AexusLibraryCategoryCatalog.list(in: db)
                let outline = AexusLibraryCategoryCatalog.outline(categories)
                try fmt.emitList(
                    outline.map(\.category), quietIds: outline.map { $0.category.name },
                    headers: ["CATEGORY", "PARENT"],
                    rows: outline.map { [String(repeating: "  ", count: $0.depth) + $0.category.name, $0.category.parentName ?? "—"] },
                    emptyMessage: "No categories. Create one with: aexus-reader category create <name>"
                )
                return
            }

            guard cmd.positionals.count == 3, let rawName = cmd.positional(2) else {
                throw AexusCLIError.usage("category \(operation) requires exactly one category name.")
            }
            var category: LibraryCategory?
            var deletedNames: [String] = []
            switch operation {
            case "create":
                category = try AexusLibraryCategoryCatalog.create(name: rawName, parent: cmd.flag("parent"), in: db)
            case "rename":
                guard let newName = cmd.flag("name") else { throw AexusCLIError.usage("category rename <name> requires --name <new-name>.") }
                category = try AexusLibraryCategoryCatalog.rename(rawName, to: newName, in: db)
            case "move":
                let parent = cmd.flag("parent")
                let root = cmd.boolValue("root") ?? false
                guard (parent != nil) != root else { throw AexusCLIError.usage("category move requires exactly one of --parent <name> or --root.") }
                category = try AexusLibraryCategoryCatalog.move(rawName, toParent: parent, in: db)
            case "delete":
                deletedNames = try AexusLibraryCategoryCatalog.delete(
                    rawName, includingChildren: cmd.boolValue("recursive") ?? false, in: db
                ).sorted()
            default:
                throw AexusCLIError.usage("Unknown category operation '\(operation)'.")
            }
            let notified = AexusCLISyncBridge.notifyReload(db: db, cmd: cmd)
            struct Result: Encodable {
                let operation: String
                let category: LibraryCategory?
                let deletedNames: [String]
                let liveWorkspaceNotified: Bool
            }
            let result = Result(operation: operation, category: category, deletedNames: deletedNames, liveWorkspaceNotified: notified)
            try fmt.emitObject(
                result, quietId: category?.name ?? AexusLibraryCategoryCatalog.normalize(rawName),
                title: "Library Category Saved",
                fields: [("Operation", operation), ("Category", category?.name ?? rawName),
                         ("Parent", category?.parentName ?? "—"), ("Removed Categories", deletedNames.joined(separator: ", ")),
                         ("Documents / Study Sets", "Preserved")]
            )
        } catch let error as LibraryCategoryError {
            switch error {
            case .missing:
                throw AexusCLIError.notFound(error.localizedDescription)
            case .persistenceFailed, .invalidCatalog:
                throw AexusCLIError.executionFailed(error.localizedDescription)
            default:
                throw AexusCLIError.invalidInput(error.localizedDescription)
            }
        }
    }

    private static func validateOptions(_ cmd: AexusCLIParsedCommand, operation: String) throws {
        let globalValues: Set<String> = ["db", "database", "sock", "socket", "format"]
        let globalBooleans: Set<String> = ["json", "jsonl", "yaml", "table", "quiet", "pretty", "compact", "no-color", "ansi", "force-color", "help", "version"]
        var values = globalValues
        var booleans = globalBooleans
        switch operation {
        case "list": break
        case "create": values.insert("parent")
        case "rename": values.insert("name")
        case "move": values.insert("parent"); booleans.insert("root")
        case "delete": booleans.insert("recursive")
        default: throw AexusCLIError.usage("Usage: aexus-reader category list|create|rename|move|delete. See 'aexus-reader help category'.")
        }
        for key in Set(cmd.flags.keys).union(cmd.boolFlags) {
            let base = key.hasPrefix("no-") ? String(key.dropFirst(3)) : key
            guard values.contains(key) || booleans.contains(key) || booleans.contains(base) else {
                throw AexusCLIError.usage("Unknown category \(operation) option --\(key).")
            }
            if values.contains(key) {
                guard !cmd.boolFlags.contains(key), let supplied = cmd.flags[key], supplied.count == 1 else {
                    throw AexusCLIError.usage("--\(key) requires exactly one value.")
                }
            } else if !globalBooleans.contains(key), !globalBooleans.contains(base) {
                let forms = [base, "no-" + base]
                let count = forms.reduce(0) { total, form in
                    total + (cmd.flags[form]?.count ?? 0) + (cmd.boolFlags.contains(form) ? 1 : 0)
                }
                guard count <= 1, cmd.boolValue(base) != nil else {
                    throw AexusCLIError.usage("--\(key) requires a boolean value, and may be supplied only once.")
                }
            }
        }
    }
}
