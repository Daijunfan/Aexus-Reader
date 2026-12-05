import Foundation
import MarginCore

// MARK: - Complete CLI Help & Shell Completion Catalog (`aexus-margin`)

public enum MarginCLIHelp {
    public static let version = MarginAppVersion.current

    public static func render(topic: String?, useColor: Bool) -> String {
        let fmt = MarginCLIFormatter(
            globals: MarginCLIGlobals(
                dbPath: nil,
                sockPath: nil,
                format: .table,
                formatExplicit: false,
                prettyJSON: true,
                useColor: useColor,
                showHelp: true,
                showVersion: false,
                readStdin: false
            )
        )
        guard let rawTopic = topic?.lowercased(), !rawTopic.isEmpty else {
            return rootHelp(fmt: fmt)
        }
        switch rawTopic {
        case "library", "lib", "shelf":
            return libraryHelp(fmt: fmt)
        case "doc", "docs", "document", "book", "books":
            return docHelp(fmt: fmt)
        case "reader", "reading":
            return readerHelp(fmt: fmt)
        case "folder", "folders":
            return folderHelp(fmt: fmt)
        case "category", "categories":
            return categoryHelp(fmt: fmt)
        case "study", "studyset", "studysets", "ss":
            return studySetHelp(fmt: fmt)
        case "excerpt", "excerpts", "ex":
            return excerptHelp(fmt: fmt)
        case "mindmap", "map", "node", "nodes", "card":
            return nodeHelp(fmt: fmt)
        case "frame", "frames":
            return frameHelp(fmt: fmt)
        case "link", "links":
            return linkHelp(fmt: fmt)
        case "outline", "outlines":
            return outlineHelp(fmt: fmt)
        case "review", "srs", "flashcard":
            return reviewHelp(fmt: fmt)
        case "search", "find":
            return searchHelp(fmt: fmt)
        case "export", "import":
            return exportHelp(fmt: fmt)
        case "ui", "ipc", "gui":
            return uiHelp(fmt: fmt)
        case "app", "live":
            return appHelp(fmt: fmt)
        case "backup":
            return libraryBackupHelp(fmt: fmt)
        case "versions", "version-library":
            return versionsHelp(fmt: fmt)
        case "undo", "redo", "undo-status", "history":
            return undoHelp(fmt: fmt)
        case "ui-snapshot", "snapshot", "snap":
            return uiSnapshotHelp(fmt: fmt)
        case "settings", "prefs":
            return settingsHelp(fmt: fmt)
        case "bench", "benchmark":
            return benchHelp(fmt: fmt)
        case "selftest", "diagnose", "diagnostics":
            return selftestHelp(fmt: fmt)
        default:
            return rootHelp(fmt: fmt)
        }
    }

    private static func rootHelp(fmt: MarginCLIFormatter) -> String {
        """
        \(fmt.style("aexus-margin \(version)", .bold, .brightCyan)) — Aexus MarginReader Native macOS CLI

        \(fmt.style("USAGE:", .bold, .cyan))
          aexus-margin <command> <subcommand> [arguments] [flags]

        \(fmt.style("COMMAND GROUPS:", .bold, .cyan))
          library      Browse & manage unified shelf, stats, folders, tags, trash, and documents
          doc, book    Import, inspect, cover, page-text, render-page, Vision-OCR, TOC, bookmark & smart-crop
          reader       Reader modes, progress, immersion, tools, navigator, inspector, page/history and view linkage
          folder       Create, list (hierarchical tree), rename, move, and delete folders
          category     Persist empty tag categories, organize a hierarchy, rename, move and delete categories
          study        Create, merge, clone, open, inspect, attach/detach docs, layout, theme, state, tag, move & restore StudySets
          excerpt      Create text/rect excerpts, Vision OCR, color, {{c1::...}} Cloze, comment-add, merge & jump-source
          mindmap      Full MindMap tree/list, node CRUD, reparent, merge, focus, frames, links, layout-mode & filter
          frame        Create, list, and delete MindMap group frames
          link         Create, list, and delete Bezier cross-node links
          outline      Render 1:1 synchronized outline tree, node CRUD, Tab indent, Shift-Tab outdent, fold/unfold & filter
          review       Manage decks, generate-from-study, due/next card with 4-grade FSRS v5 / SM-2 intervals, rate, stats & heatmap
          search       Millisecond SQLite FTS5 cross-book + OCR + MindMap + comment + flashcard full-text search
          export       Lossless Markdown, Obsidian, Anki (.apkg), OpenPkg (.opkg), OPML 2.0, PDF, PNG, SVG & .marginpkg
          import       Import .marginnotes (MN4), .marginpkg, .opkg, .apkg, .opml, and .md outlines
          ui           Real-time Unix Socket (/tmp/aexus-margin.sock) GUI controller (jump-pdf, focus-node, theme, split)
          app, live    Live-app real-user inspection & automation (screenshot, inspect, cursor, viewport, scroll, highlight, undo/redo, verify-linkage)
          backup       Export, inspect and restore an entire local library
          versions     Save, inspect, restore and manage local notebook versions
          undo, redo   Atomic undo/redo & history status across Pure Document & StudySet (live GUI IPC or offline CLI stack)
          ui-snapshot  Headless 2x Retina offscreen PNG snapshot & geometric bounds dump (zero foreground window)
          bench        Seed 500-page PDF + 2,000-node MindMap stress datasets and measure drawing/component timing
          selftest     Strict background scroll/click/format/performance/2x snapshot acceptance (isolated data)
          settings     Typed preferences: list/get/set/reset (alias: prefs)
          completion   Generate shell completions (zsh | bash | fish)

        \(fmt.style("GLOBAL FLAGS:", .bold, .cyan))
          --db <path>          Override SQLite database path (or env AEXUS_MARGIN_DB)
          --sock <path>        Override GUI Unix socket path (or env AEXUS_MARGIN_SOCK, default /tmp/aexus-margin.sock)
          --json, -j           Emit structured JSON output (pretty on TTY, compact in pipes)
          --jsonl              Emit newline-delimited JSON records for Unix stream composition
          --yaml               Emit clean YAML output
          --quiet, -q          Emit bare primary IDs only (ideal for xargs / command substitution)
          --stdin              Read ID or text payload from standard input
          --no-color           Disable ANSI color output
          --help, -h           Show command or subcommand help (e.g. 'aexus-margin help review')
          --version, -v        Print CLI version

        \(fmt.style("PIPELINE EXAMPLES:", .bold, .cyan))
          DOC_ID=$(aexus-margin doc import ~/Downloads/paper.pdf -q)
          SS_ID=$(aexus-margin study create --title "Deep Reading" --doc "$DOC_ID" -q)
          aexus-margin excerpt create-text --studyset "$SS_ID" --doc "$DOC_ID" --page 0 --text "Key theorem" --color 0 --auto-node --json
          aexus-margin review generate-from-study --studyset "$SS_ID" --json
          CARD_ID=$(aexus-margin review next --studyset "$SS_ID" -q)
          aexus-margin review rate "$CARD_ID" --rating good --json
          aexus-margin export opkg --studyset "$SS_ID" --out /tmp/deep_reading.opkg --json
        """
    }

    private static func appHelp(fmt: MarginCLIFormatter) -> String {
        """
        \(fmt.style("aexus-margin app / live", .bold, .brightCyan)) — Live GUI Inspection, Real-User Automation & Linkage Verification
          aexus-margin app status | ping [--json]
          aexus-margin app open [--doc <id> | --studyset <id> | --review <id>] [--page <n>] [--json]
          aexus-margin app screenshot <output.png> [--json]
          aexus-margin app list-controls [--filter <substr>] [--json]
          aexus-margin app click (--id <accessibilityID> | --x <x> --y <y>) [--json]
          aexus-margin app inspect [--json]
          aexus-margin app cursor [--json]
          aexus-margin app viewport [--json]
          aexus-margin app scroll <down|up|top|bottom> | --delta <px> | --fraction <0..1> | --page <n> | --chapter <n> [--json]
          aexus-margin app highlight --text <quote> [--doc <id>] [--page <n>] [--color <0..15>] [--rect x,y,w,h] [--auto-add true|false] [--json]
          aexus-margin app recolor <excerpt-id> <0..15> [--json]
          aexus-margin app delete-highlight <excerpt-id> [--json]
          aexus-margin app undo | redo | undo-status [--json]
          aexus-margin app verify-linkage [--studyset <id>] [--offline] [--json]

          All live commands communicate over MarginIPC (/tmp/aexus-margin.sock or --sock / AEXUS_MARGIN_SOCK).
          screenshot uses non-intrusive AppKit cacheDisplay (works in strict background/offscreen mode without popping windows).
        """
    }

    private static func libraryBackupHelp(fmt: MarginCLIFormatter) -> String {
        """
        \(fmt.style("aexus-margin backup", .bold, .brightCyan)) — Local library backups
          backup export --out <library.aexusbackup> [--mode full|study-documents|notes-only|notes-and-history]
          backup inspect <library.aexusbackup> [--json]
          backup restore <library.aexusbackup> --to <new-library-directory> [--if-package <digest>] [--json]
          backup merge <library.aexusbackup> [--if-package <digest>] [--json]
          backup replace <library.aexusbackup> [--if-package <digest>] [--json]
          backup schedule [--folder <local-directory>] [--frequency manual|hourly|6h|12h|daily|weekly] [--mode <mode>]
          backup history [--folder <backup-directory>]  List saved backups by date
          backup now | run-due
          backup session [restored-library.sqlite]  Show CLI endpoints for this library

          Full backups include notes, settings, all source documents and notebook history.
          Study-documents includes library notes and source documents used by studies.
          Notes-only includes library notes and their attachments. Notes-and-history also
          keeps notebook versions while leaving out source files. Restore opens the
          archive as an independent library at the destination. The explicit replace command
          switches the current library and returns the path of the previous database.
        """
    }

    private static func versionsHelp(fmt: MarginCLIFormatter) -> String {
        """
        \(fmt.style("aexus-margin versions", .bold, .brightCyan)) — Local notebook version library
          versions list [--studyset <id> | --doc <id>] [--json]
          versions save --studyset <id> | --doc <id> [--label <name>] [-q]
          versions preview <version-id> [--json]
          versions restore <version-id> [--if-current <digest>] [--json]
          versions delete <id> [<id> ...] | --all [--studyset <id> | --doc <id>]
          versions storage [--studyset <id> | --doc <id>]
          versions compact [--json]   Release reusable database pages to disk
          versions auto [on|off]

          Preview compares current notebook content with the selected version. Restore accepts
          its currentDigest to check that the live notebook still matches your preview.
          Full local packages include the owner's version history when source documents are included.
        """
    }

    private static func undoHelp(fmt: MarginCLIFormatter) -> String {
        """
        \(fmt.style("aexus-margin undo / redo / undo-status", .bold, .brightCyan)) — Scoped Undo & Redo (Live GUI & Offline CLI)
          aexus-margin undo [--offline] [--json]
          aexus-margin redo [--offline] [--json]
          aexus-margin undo-status [--offline] [--json]   (alias: history)

          When the GUI socket is live, undo/redo drives MarginUndoManager.shared directly in BOTH Pure Document and Study Set modes.
          When offline (or with --offline), undo/redo operates on the persisted CLI transaction stack in SQLite app_settings.
        """
    }

    private static func libraryHelp(fmt: MarginCLIFormatter) -> String {
        """
        \(fmt.style("aexus-margin library", .bold, .brightCyan)) — Document & StudySet Shelf Management
          aexus-margin library list [--folder <id>] [--tag <tag>] [--trash] [--search <q>] [--json]
          aexus-margin library stats [--json]
          aexus-margin library studysets [--folder <id>] [--trash] [--json]
          aexus-margin library folders [--tree] [--json]
          aexus-margin library tags [--json]
          aexus-margin library trash [--json]
          aexus-margin library empty-trash [--json]
          aexus-margin library restore-trash [--json]
          aexus-margin library search <query> [--json]
        """
    }

    private static func docHelp(fmt: MarginCLIFormatter) -> String {
        """
        \(fmt.style("aexus-margin doc", .bold, .brightCyan)) — Native/Converted Document Library, Local PDF Conversion & Apple Vision OCR
          aexus-margin doc import <path...> [--folder <id>] [--studyset <id>] [--ocr] [--tags a,b] [--json|-q]
          aexus-margin doc formats [--json]
          aexus-margin doc convert <source> --out <reading.pdf> [--json]
            Office/rich/web imports preserve originals and use a local PDF reading cache; fidelity notes are explicit.
            RTFD/Pages/Keynote/Numbers directory packages import as one document.
          aexus-margin doc list [--folder <id>] [--tag <tag>] [--trash] [--search <q>] [--json]
          aexus-margin doc info <doc-id> [--json]
          aexus-margin doc cover <doc-id> [--out <cover.png>] [--json]
          aexus-margin doc page-text <doc-id> [--page <0-indexed>] [--json]
          aexus-margin doc render-page <doc-id> --page <0-indexed> --out <page.png> [--scale 2.0] [--json]
          aexus-margin doc ocr <doc-id> [--pages 0-4|all] [--lang zh-Hans,en-US] [--json]
          aexus-margin doc notebook --title <name> [--folder <id>] [--tags a,b] [--paper blank|dotted|grid|ruled] [--pages 1...500] [--json]
            Creates vector PDF pages with the chosen paper (default blank) and count (default 1); JSON retains native metadata-finalization warnings.
          aexus-margin doc toc <doc-id> [--import-to-mindmap] [--studyset <id>] [--json]
          aexus-margin doc toc-add <doc-id> --title <title> --page <zero-based-index> [--parent <item-id>] [--json]
          aexus-margin doc toc-rename <doc-id> <item-id> --title <title> [--json]
          aexus-margin doc toc-delete <doc-id> <item-id> [--json]
          aexus-margin doc toc-indent <doc-id> <item-id> [--json]
          aexus-margin doc toc-outdent <doc-id> <item-id> [--json]
          aexus-margin doc toc-reset <doc-id> [--json]
            TOC reads/imports use the effective tree, including saved edits. PDF edits preserve source-file bytes.
            Use --item instead of a positional item ID. Delete removes a subtree; reset restores only the native outline.
            Indent places an item under its previous sibling; outdent moves it after its parent. Empty native reset remains empty.
          aexus-margin doc bookmarks <doc-id> [--json]
          aexus-margin doc annotation list <pdf> [--page <zero-based>] [--kind <kind>] [--layer <id|name>]
          aexus-margin doc annotation add <pdf> --page <zero-based> --kind inkPen|highlighterStroke|line|arrow --points "x,y x,y" [--studyset <id>]
          aexus-margin doc annotation add <pdf> --page <zero-based> --kind rect|ellipse|textbox --rect x,y,width,height [--text <text>]
          aexus-margin doc annotation get|update|remove <pdf> <annotation-id> [--studyset <id>]
            Coordinates can use --normalized true|false. Ink accepts --width, --opacity, --color and --layer active|default|<id>.
            A textbox also accepts --layer shared and text supplied with --text-file or --stdin.
          aexus-margin doc reorg create [--title <name>] --from <source> [--pages 3,1-2,3] [--studyset <id>]
          aexus-margin doc reorg append <target> --from <source> [--chapter <toc-id|unique-title> ...] [--studyset <id>]
          aexus-margin doc reorg create|append [<target>] --from <source> --pages <n> --kind selection --rect x,y,width,height
          aexus-margin doc reorg create|append [<target>] --from <source> --excerpt <id,...> [--studyset <id>]
          aexus-margin doc reorg create|append [<target>] --selections-file <ordered-selections.json> | --stdin [--studyset <id>]
          aexus-margin doc reorg list|refresh <target>
          aexus-margin doc reorg source <target> --page <zero-based-index> | --occurrence <UUID>
          aexus-margin doc reorg reorder <target> --order <all-occurrence-UUIDs-or-page-numbers> [--if-order <UUID,...>]
          aexus-margin doc reorg inherit <legacy-target> --pages <range,...> [--kind contents|selection] [--rect x,y,w,h] [--studyset <id>]
          aexus-margin doc reorg remove <target> --occurrences <UUID,...> | --pages <range,...> [--if-order <UUID,...>]
            --page is zero-based. --pages and numeric --order entries are one-based. Selections retain their order and repeated pages.
            --rect uses normalized coordinates from the unrotated source media box's bottom-left. A selections file is an array of VirtualPDFSelection objects using zero-based firstPage and lastPage.
          aexus-margin doc note add <doc> --page <zero-based> [--x <0..1>] [--y <0..1>] [--text <text>] [--mode embedded|margin|collapsed] [--studyset <id>]
          aexus-margin doc note from-excerpt <doc> <excerpt-id> [--studyset <id>] [--mode embedded|margin|collapsed] [--text <initial-note>] [--if-revision <n>]
            Reopens the same paper for an existing excerpt; mode and text initialize a new paper.
          aexus-margin doc note list <doc> [--page <zero-based>] [--studyset <id>]
          aexus-margin doc note get|update|remove <doc> <note-id> [--mode <mode>] [--height <points>] [--if-revision <n>]
          aexus-margin doc note block-add <doc> <note-id> --kind text|markdown|latex|image [--text <text>|--image <path>]
          aexus-margin doc note block-update|block-remove <doc> <note-id> <block-id> [--text <text>|--image <path>]
          aexus-margin doc note stroke-add <doc> <note-id> --points "12,16 24,20 32,18" [--width <points>] [--color <swatch>]
          aexus-margin doc note stroke-remove <doc> <note-id> <stroke-id>
          aexus-margin doc note export <doc> --out <file.pdf|file.png> [--studyset <id>] [--scale <factor>]
            settings set reader.extended-note-mode margin|embedded changes the default on all PDFs.
            settings set reader.extended-note-margin-width <PDF-points> adjusts the right gutter (0 restores automatic width).
            Anchors are normalized from the original PDF media box's lower-left corner. Ink points start at the paper's upper left.
            Supply the same --studyset for subsequent operations on a study-owned note.
          aexus-margin doc fold list <doc-id> [--json]
          aexus-margin doc fold add <doc-id> --pages <first[-last]> [--from <0..1>] [--to <0..1>] [--title <label>] [--json]
          aexus-margin doc fold update <doc-id> <fold-uuid> --pages <first[-last]> [--from <0..1>] [--to <0..1>] [--title <label>] [--json]
          aexus-margin doc fold remove <doc-id> <fold-uuid> [--json]
          aexus-margin doc fold export <doc-id> [<fold-uuid>] --out <file.pdf|file.png> [--studyset <id>] [--scale <factor>] [--json]
            Exports the visible document or just the named fold. Notes use the selected study or the standalone reader.
            Fold page numbers start at one. The from/to fractions are measured downward from the top of each boundary page.
          aexus-margin doc bookmark <doc-id> [--page <0-indexed>] [--remove] [--json]
          aexus-margin doc pin | unpin <doc-id> [--json]
          aexus-margin doc smart-crop <doc-id> [--enable true|false] [--json]
          aexus-margin doc rename <doc-id> --title <new-title> [--json]
          aexus-margin doc move <doc-id> --to <folder-id|root> [--json]
          aexus-margin doc tag <doc-id> --tags <t1,t2> [--json]
          aexus-margin doc search <query> [--doc <doc-id>] [--json]
          aexus-margin doc delete <doc-id> [--permanent|--direct] [--json]
            Default moves to Trash; --permanent / --direct removes DB records and only the app's managed copy (preserving the original local file).
          aexus-margin doc restore <doc-id> [--json]

          TOC mind map import requires an explicit --studyset <id>. Ordinary document operations create no study set.
        """
    }

    private static func readerHelp(fmt: MarginCLIFormatter) -> String {
        """
        \(fmt.style("aexus-margin reader", .bold, .brightCyan)) — Native Reader State, Controls & Saved Preferences
          aexus-margin reader status [--persisted] [--json]
          aexus-margin reader settings [--json]
          aexus-margin reader mode <continuous|vertical|singlePage|horizontal|twoPage> [--persisted] [--json]
          aexus-margin reader progress <show|hide|toggle> [--persisted] [--json]
          aexus-margin reader immersive <on|off|toggle> [--persisted] [--json]
          aexus-margin reader annotations <show|hide|toggle> [--persisted] [--json]
          aexus-margin reader brightness <0.25..1.0|25%..100%> [--persisted] [--json]
          aexus-margin reader zoom <0.25..5.0|25%..500%|reset> [--persisted] [--json]
          aexus-margin reader epub-font <system|serif|sans|rounded|monospaced> [--persisted] [--json]
          aexus-margin reader epub-font-size <10..40> [--persisted] [--json]
          aexus-margin reader epub-line-spacing <1.0..2.4> [--persisted] [--json]
          aexus-margin reader epub-paragraph-spacing <0..2> [--persisted] [--json]
          aexus-margin reader epub-margin <16..100> [--persisted] [--json]
          aexus-margin reader epub-justified <on|off|toggle> [--persisted] [--json]
          aexus-margin reader tool <selectText|extendNote|rectExcerpt|lassoExcerpt|ocrBox|pen|highlighter|eraser|shapeRect|shapeArrow|textbox|hand> [--persisted] [--json]
          aexus-margin reader sidebar <show|hide|toggle|toc|thumbnails|bookmarks|excerpts|annotations> [--persisted] [--json]
          aexus-margin reader inspector <show|hide|toggle> [--persisted] [--json]
          aexus-margin reader library <show|hide|toggle> [--persisted] [--json]
          aexus-margin reader tabs <show|hide|toggle> [--persisted] [--json]
          aexus-margin reader link-mode <both|documentToMap|mapToDocument|none> [--persisted] [--json]
          aexus-margin reader page <zero-based-index|next|previous|first|last> [--json]
          aexus-margin reader seek <0..1|0%..100%> [--json]
          aexus-margin reader scroll <down|up|top|bottom> | --delta <px> | --fraction <0..1> | --page <n> | --chapter <n> [--json]
          aexus-margin reader viewport [--json]
          aexus-margin reader crop [on|off|toggle] [--doc <doc-id>] [--json]
          aexus-margin reader tabs-reorder <doc-id> [--before <id> | --after <id> | --index <n>] [--json]
          aexus-margin reader history <back|forward> [--json]
          aexus-margin reader research "<selected text or query>" [--json]
          aexus-margin reader browser search "<query>" [--wait <0..10-seconds>] [--json]
          aexus-margin reader browser <back|forward|reload|stop> [--wait <0..10-seconds>] [--json]
          aexus-margin reader browser save-pdf --out <absolute-pdf-path> [--wait <0..10-seconds>] [--json]
          aexus-margin settings list --category research [--json]

          Mode aliases: vertical = continuous scrolling; horizontal = single-page paging.
          Page navigation and view history are separate. History follows the bottom bar's previous/next-view arrows.
          Page/history/seek commands act on the live reader; open a document with ui open-doc <id> first.
          EPUB numeric page indices identify stable chapters; next/previous move one measured viewport (one spread in two-page mode).
          Seek uses whole-book content-weighted EPUB progress or PDF page progress. It requires the mounted native layout.
          readerState.viewport reports the observed PDF point/zoom or EPUB chapter fraction when available.
          research hands full selected text to the live research drawer; it does not claim that a remote search loaded.
          browser dispatches a typed native-browser request. status/queued/executed and requestID identify its actual delivery state.
          Without a browser consumer it stays queued; only a native completion marks executed. Save-PDF needs an explicit absolute path.
          Optional --wait polls the matching result, never replays navigation. Research provider, lock and templates use research.browser.* settings.
          A live command returns IPC readerState. Offline preference output has live:false and does not assert GUI visibility.
          --persisted edits or reports saved preferences without querying a GUI; invalid/out-of-range inputs fail before mutation.
          A sidebar tab selection also opens the navigator. Immersion hides reader chrome while retaining saved visibility preferences.
          UI aliases (ui reader-mode, ui reader-sidebar, ui reader-history, etc.) require live acknowledgement and never fall back offline.
          Boolean controls also accept true/false. Each value can be supplied as --value <value>.
          An unacknowledged toggle is never replayed; offline toggles require explicit --persisted.
        """
    }

    private static func categoryHelp(fmt: MarginCLIFormatter) -> String {
        """
        \(fmt.style("aexus-margin category", .bold, .brightCyan)) — Persistent Library Category Hierarchy
          aexus-margin category list [--json]
          aexus-margin category create <name> [--parent <name>] [--json]
          aexus-margin category rename <name> --name <new-name> [--json]
          aexus-margin category move <name> (--parent <name>|--root) [--json]
          aexus-margin category delete <name> [--recursive] [--json]
          Empty categories survive reload. Category names are tags; document folders remain independent.
          Deletion promotes children by default; --recursive removes the category branch and its tags, preserving content.
        """
    }

    private static func folderHelp(fmt: MarginCLIFormatter) -> String {
        """
        \(fmt.style("aexus-margin folder", .bold, .brightCyan)) — Multi-Level Category Folders
          aexus-margin folder create --name <name> [--parent <folder-id>] [--icon <sf-symbol>] [--json|-q]
          aexus-margin folder list [--tree] [--json]
          aexus-margin folder rename <folder-id> --name <new-name> [--json]
          aexus-margin folder move <item-id> [--to <folder-id>|root] [--type auto|doc|studyset|folder] [--json]
          aexus-margin folder delete <folder-id> [--json]
        """
    }

    private static func studySetHelp(fmt: MarginCLIFormatter) -> String {
        """
        \(fmt.style("aexus-margin study / studyset", .bold, .brightCyan)) — Multi-Document StudySets & Workspace Configuration
          aexus-margin study create --title <title> [--doc <id1,id2>] [--folder <id>] [--layout treeRight|framework|treeDown|radial|freeform] [--json|-q]
          aexus-margin study merge <studyset-id> <studyset-id>... [--title <name>] [--json|-q]
          aexus-margin study clone <studyset-id> [--title <name>] [--json|-q]
            Both create a new independent StudySet, remap record IDs, preserve review scheduling/logs, and leave sources unchanged.
            Document/media files remain shared; the result reports any omitted stale references.
          aexus-margin study list [--folder <id>] [--trash] [--json]
          aexus-margin study info <studyset-id> [--json]
          aexus-margin study open <studyset-id> [--json]
          aexus-margin study attach-doc <studyset-id> --doc <id1,id2> [--active <doc-id>] [--json]
          aexus-margin study detach-doc <studyset-id> --doc <doc-id> [--json]
          aexus-margin study layout <studyset-id> [--style treeRight|framework|treeDown|radial|freeform] [--mode <study-view-mode>] [--orientation <splitOri>] [--ratio 0.5] [--json]
          aexus-margin study theme <lightWhite|darkBlack|softGray|warmParchment|eyeCareGreen> [--json]
          aexus-margin study state [<studyset-id>] [--json]
          aexus-margin study auto-add [studyset-id] [on|off|toggle] [--studyset <id>] [--json]
          aexus-margin study verify-linkage [--studyset <id>] [--offline] [--json]
          aexus-margin study rename <studyset-id> --title <new-title> [--json]
          aexus-margin study tag <studyset-id> --tags <t1,t2> [--json]
          aexus-margin study move <studyset-id> --to <folder-id|root> [--json]
          aexus-margin study delete <studyset-id> [--permanent|--direct] [--json]
            Default moves to Trash; --permanent / --direct removes the StudySet directly without touching external local files.
          aexus-margin study restore <studyset-id> [--json]
        """
    }

    private static func excerptHelp(fmt: MarginCLIFormatter) -> String {
        """
        \(fmt.style("aexus-margin excerpt", .bold, .brightCyan)) — Excerpts, Cloze Spans & Rect Vision OCR
          aexus-margin excerpt list [--studyset <id>] [--doc <id>] [--all-scopes] [--page <n>] [--color 0..15] [--json]
          aexus-margin excerpt create-text --doc <doc-id> [--studyset <id>] --page <0-indexed> --text <str> [--color 0..15] [--auto-node] [--json|-q]
          aexus-margin excerpt create-rect --doc <doc-id> [--studyset <id>] --page <0-indexed> --rect x,y,w,h [--color 0..15] [--auto-node] [--json|-q]
          aexus-margin excerpt create --doc <doc-id> [--studyset <id>] --page <0-indexed> [--rect x,y,w,h] [--text <str>] [--color 0..15] [--auto-node] [--json|-q]
          aexus-margin excerpt create-clip --doc <id> --start-ms <ms> --end-ms <ms> [--studyset <id>] [--text <str>]
          aexus-margin excerpt export-clip <id> --out <path.m4a|path.mp4|path.mov> [--json]
          aexus-margin excerpt ocr --doc <doc-id> --page <0-indexed> --rect x,y,w,h [--studyset <id>] [--create-excerpt] [--json]
          aexus-margin excerpt color <excerpt-id> --color <0..15> [--json]
          aexus-margin excerpt cloze <excerpt-id> [--target <substr> | --range loc,len] [--index 1] [--hint <str>] [--json]
          aexus-margin excerpt comment-add <excerpt-id> --text <content> [--kind plainText|markdown|latex] [--json]
          aexus-margin excerpt merge <target-excerpt-id> --from <id1,id2> [--json]
          aexus-margin excerpt jump-source <excerpt-id> [--json]
          aexus-margin excerpt delete <excerpt-id> [--json]

          With --doc and no --studyset, create/rect/OCR records belong to the document and create no map node.
          --studyset explicitly selects an existing study set; --auto-node controls node insertion there.
          list --doc shows document-local excerpts; --all-scopes also includes its study-owned excerpts.
          --comment and comment-add store document notes without changing the source excerpt text or creating a node.
          Document notes preserve text/Markdown/LaTeX source; image/drawing comment blocks require a study card.
          Merge into a mind map card requires study-owned excerpts.
        """
    }

    private static func nodeHelp(fmt: MarginCLIFormatter) -> String {
        """
        \(fmt.style("aexus-margin mindmap / node", .bold, .brightCyan)) — MindMap Nodes, Merge, Comments, Tags, Frames & Links
          aexus-margin mindmap tree --studyset <id> [--root <id>] [--json]
          aexus-margin mindmap list --studyset <id> [--parent <id>] [--color 0..15] [--tag <tag>] [--doc <id>] [--json]
          aexus-margin mindmap node-get <node-id> [--json]
          aexus-margin mindmap node-create --studyset <id> --title <title> [--text <body>] [--parent <id>] [--color 0..15] [--x <f> --y <f>] [--tags a,b] [--json|-q]
          aexus-margin mindmap node-edit <node-id> [--title <t>] [--text <b>] [--color 0..15] [--x <f> --y <f>] [--collapsed true|false] [--child-mindmap true|false] [--json]
          aexus-margin mindmap node-reparent <node-id> [--parent <id> | --root] [--order <int>] [--json]
          aexus-margin mindmap node-merge <target-node-id> --from <id1,id2> [--keep-sources] [--json]
          aexus-margin mindmap node-focus <node-id> [--json]
          aexus-margin mindmap comment-add <node-id> --text <content> [--kind plainText|markdown|latex|image] [--image <path>] [--json]
          aexus-margin mindmap tag-add <node-id> --tag <t1,t2> [--json]
          aexus-margin mindmap frame-create --studyset <id> --title <title> [--nodes <id1,id2>] [--rect x,y,w,h] [--color 0..15] [--json|-q]
          aexus-margin mindmap frame-list --studyset <id> [--json]
          aexus-margin mindmap frame-delete <frame-id> [--json]
          aexus-margin mindmap link-create --studyset <id> --from <node-id> --to <node-id> [--label <str>] [--style curvedArrow|bidirectional|dashed] [--color 0..15] [--json|-q]
          aexus-margin mindmap link-list --studyset <id> [--json]
          aexus-margin mindmap link-delete <link-id> [--json]
          aexus-margin mindmap layout-mode --studyset <id> --style <treeRight|framework|treeDown|radial|freeform> [--json]
          aexus-margin mindmap filter --studyset <id> [--query <q>] [--color 0..15] [--tag <t>] [--only-cloze] [--json]
          aexus-margin mindmap stats --studyset <id> [--json]
          aexus-margin mindmap child-map <node-id> [--json]
          aexus-margin mindmap collapse <node-id> [--studyset <id>] [--json]
          aexus-margin mindmap expand <node-id> [--studyset <id>] [--json]
          aexus-margin mindmap verify-linkage [--studyset <id>] [--offline] [--json]
          aexus-margin mindmap clone <node-id> [--parent <id>] [--json|-q]
          aexus-margin mindmap delete <node-id> [--cascade] [--json]
        """
    }

    private static func frameHelp(fmt: MarginCLIFormatter) -> String {
        """
        \(fmt.style("aexus-margin frame", .bold, .brightCyan)) — MindMap Group Frames
          aexus-margin frame create --studyset <id> --title <title> [--nodes <id1,id2>] [--rect x,y,w,h] [--color 0..15] [--json|-q]
          aexus-margin frame list --studyset <id> [--json]
          aexus-margin frame delete <frame-id> [--json]
        """
    }

    private static func linkHelp(fmt: MarginCLIFormatter) -> String {
        """
        \(fmt.style("aexus-margin link", .bold, .brightCyan)) — Cross-Node Bezier Links
          aexus-margin link create --studyset <id> --from <node-id> --to <node-id> [--label <str>] [--style curvedArrow|bidirectional|dashed] [--color 0..15] [--json|-q]
          aexus-margin link list --studyset <id> [--json]
          aexus-margin link delete <link-id> [--json]
        """
    }

    private static func outlineHelp(fmt: MarginCLIFormatter) -> String {
        """
        \(fmt.style("aexus-margin outline", .bold, .brightCyan)) — 1:1 Synchronized Outline Operations
          aexus-margin outline tree --studyset <id> [--root <node-id>] [--max-depth <n>] [--json]
          aexus-margin outline indent <node-id> [--json]
          aexus-margin outline outdent <node-id> [--json]
          aexus-margin outline fold <node-id> [--state toggle|fold|unfold] [--json]
          aexus-margin outline unfold <node-id> [--json]
          aexus-margin outline filter --studyset <id> [--query <q>] [--color 0..15] [--tag <t>] [--json]
          aexus-margin outline stats --studyset <id> [--json]
        """
    }

    private static func reviewHelp(fmt: MarginCLIFormatter) -> String {
        """
        \(fmt.style("aexus-margin review", .bold, .brightCyan)) — FSRS v5 + SM-2 Spaced Repetition Flashcards
          aexus-margin review decks [--studyset <id>] [--include-empty] [--json|-q]
          aexus-margin review open <deck-id> [--json]
          aexus-margin review generate-from-study --studyset <id> [--branch <node-id>] [--mode cloze|titleToContent|excerptToComment|frontBack] [--deck <name>] [--from-cloze] [--split-cloze] [--color 0..15] [--tag t1,t2] [--json|-q]
          aexus-margin review due [--studyset <id>] [--deck <name>] [--state new|learning|review|relearning] [--color 0..15] [--tag <t>] [--all] [--limit <n>] [--json|-q]
          aexus-margin review next [--studyset <id>] [--deck <name>] [--all] [--algorithm fsrs|sm2] [--strict] [--json|-q]
          aexus-margin review rate <card-id|next> --rating <again|hard|good|easy|1|2|3|4> [--algorithm fsrs|sm2] [--retention 0.90] [--duration-ms <n>] [--json|-q]
          aexus-margin review get <card-id> [--algorithm fsrs|sm2] [--json]
          aexus-margin review logs [--studyset <id>] [--card <card-id>] [--limit 50] [--json]
          aexus-margin review cloze-list [--studyset <id>] [--doc <id>] [--json]
          aexus-margin review stats [--studyset <id>] [--deck <name>] [--json]
          aexus-margin review heatmap [--studyset <id>] [--deck <name>] [--days 365] [--json]
          aexus-margin review reset-deck [--studyset <id>] [--deck <name>] [--card <card-id>] [--json]
          aexus-margin review refresh [--studyset <id>] [--deck <name>] [--card <id> | --cards id1,id2] [--json]
          aexus-margin review refresh --all [--json]
            Refreshes source content on existing identities; preserves schedules/logs and reports updated/unchanged/skipped counts.
          aexus-margin review delete <card-id> [--json]
          aexus-margin review ui [--studyset <id>] [--tab decks|dueQueue|practiceAll|incorrect|browser|analytics]
            [--card <id>] [--deck <name|all>] [--flip|--front] [--drawer sourceCard|originalBookPDF|mindMapPosition|dualSplit|none]
            [--queue-sidebar true|false] [--due-only true|false] [--rating again|hard|good|easy|all]
            [--doc <id|all>] [--tag <tag|all>] [--color <0..15|all>] [--starred-only true|false]
            [--sort addedDateDescending|dueDateAscending|sourcePageOrder|titleAlphabetical|randomShuffle|difficultyDescending]
            [--single-line true|false] [--multi-select true|false] [--selected-cards id1,id2]
            [--search <query>] [--persisted] [--json]
          Review filters intersect. all clears a document/tag/color/rating filter; --search "" clears search.
          --single-line controls native compact rows; --compact controls output formatting.
          --selected-cards "" clears selection; nonempty IDs must resolve inside one review study workspace.
          Drawer aliases card/document/mindmap/context are accepted. Source-document filters use existing scoped cards.
          JSON delivery.applied is true only after a matching native-view acknowledgement; otherwise the request is explicitly queued.
          --persisted saves the request without querying the live GUI.
        """
    }

    private static func searchHelp(fmt: MarginCLIFormatter) -> String {
        """
        \(fmt.style("aexus-margin search", .bold, .brightCyan)) — SQLite FTS5 Cross-Book + OCR + MindMap + Flashcard Search
          aexus-margin search query <query-text> [--studyset <id>] [--doc <id>] [--names | --scope all|doc|ocr|excerpt|node|card] [--limit 50] [--json]

          aexus-margin search --names [<literal-name>] [--studyset <id>] [--doc <id>] [--limit 50]
          --names matches a literal title or original/local basename without using the content index.
          Omitting the name lists scoped documents in native recent-use order.
          Names match case/diacritic-insensitively; --studyset and --doc restrict candidates before --limit.
          Name results return documentID, title, fileName, zero-based resume pageIndex, pageCount, tags and matchedFields.
          Full-text syntax is shared with native search: uppercase AND/OR/NOT/NEAR, NEAR/n,
          parentheses, quoted phrases and file:<name>. Malformed expressions return an error.
          Bare uppercase words match whole tokens; other bare words match token prefixes.
          NEAR defaults to 10 tokens; NEAR/n accepts nonnegative distances.
          Precedence: NEAR, adjacent terms, NOT, AND, OR. Parentheses override it.
          file: clauses must be outer AND conditions; unsupported scope placement is rejected.
        """
    }

    private static func exportHelp(fmt: MarginCLIFormatter) -> String {
        """
        \(fmt.style("aexus-margin export / import", .bold, .brightCyan)) — Open Format Exporters & Lossless Package Backup
          aexus-margin export markdown --studyset <id> --out <file.md> [--doc <id>] [--root <id>] [--selected id1,id2] [--json]
          aexus-margin export obsidian --studyset <id> --out <vault_note.md> [--doc <id>] [--root <id>] [--selected id1,id2] [--json]
          aexus-margin export anki [--studyset <id> | --stdin] --out <deck.apkg> [--deck <name>] [--filter-deck <name>] [--root <id>] [--json]
            [--include-scheduling-progress|--no-include-scheduling-progress]
            [--include-review-history|--no-include-review-history]
            [--include-media-images|--no-include-media-images]
          aexus-margin export opkg --studyset <id> --out <bundle.opkg> [--deck <name>] [--include-docs] [--root <id>] [--json]
          aexus-margin export opml --studyset <id> --out <outline.opml> [--root <id>] [--selected id1,id2] [--json]
          aexus-margin export pdf [--doc <doc-id>] [--studyset <id>] [--pdf-mode flattened|editable|source]
            [--margin-column|--no-margin-column] [--pages <1-3,5|annotated|all>] --out <annotated.pdf> [--json]
          PDF default flattened burns annotations into page content; editable retains annotation objects; source preserves source pages.
          --page-range and --pdf-range alias --pages. Malformed/out-of-range selections fail; no fallback exports all pages.
          aexus-margin export png --studyset <id> --out <mindmap.png> [--scale 2.0] [--root <topic>] [--selected id1,id2] [--json]
          aexus-margin export svg --studyset <id> --out <mindmap.svg> [--root <topic>] [--selected id1,id2] [--json]
            Saved Xmind workbooks use their own visual styles. A topic selector accepts a native or migrated ID, a unique prefix, or an exact title.
          aexus-margin export pkg --studyset <id> | --doc <id> --out <backup.marginpkg> [--include-docs] [--include-history|--no-include-history] [--json]
          aexus-margin export import-opkg <bundle.opkg> [--folder <id>] [--title <str>] [--json]
          aexus-margin export import-anki <deck.apkg> [--folder <id>] [--title <str>] [--json]
          aexus-margin export import-pkg <backup.marginpkg | bundle.opkg | deck.apkg | notebook.marginnotes> [--folder <id>] [--title <str>] [--json]
          aexus-margin export import-mn4 <notebook.marginnotes> [--folder <id>] [--json]
          aexus-margin export import-opml <outline.opml> [--title <str>] [--json]
          aexus-margin export verify <package.opkg | deck.apkg | backup.marginpkg> [--json]

          Anki options default to true and also apply to the Anki payload in OPKG.
          Use --flag=false (or --flag false) to disable; the last positive/negative form wins.
          GUI "include progress" corresponds to both scheduling progress and review history.
          --stdin reads one StudySet ID (plain text or one JSON/JSONL record); explicit target flags take precedence.
          --include-snapshots false omits topic images from Markdown.
        """
    }

    private static func uiHelp(fmt: MarginCLIFormatter) -> String {
        """
        \(fmt.style("aexus-margin ui", .bold, .brightCyan)) — Live GUI Unix Socket (/tmp/aexus-margin.sock) Controller
          aexus-margin ui status [--json]
          aexus-margin ui reader-status [--json]
          aexus-margin ui reader-mode <continuous|singlePage|twoPage> [--json]
          aexus-margin ui reader-sidebar <show|hide|toc|thumbnails|bookmarks|excerpts|annotations> [--json]
          aexus-margin ui reader-inspector <show|hide|toggle> [--json]
          aexus-margin ui reader-progress <show|hide|toggle> [--json]
          aexus-margin ui reader-immersive <on|off|toggle> [--json]
          aexus-margin ui reader-page <zero-based-index|next|previous|first|last> [--json]
          aexus-margin ui reader-seek <0..1|0%..100%> [--json]
          aexus-margin ui reader-history <back|forward> [--json]
          More reader aliases: reader-tool, reader-zoom, reader-brightness, reader-annotations, reader-link-mode, reader-research, reader-library, reader-tabs-visible, reader-browser.
          EPUB aliases: reader-epub-font, reader-epub-font-size, reader-epub-line-spacing, reader-epub-paragraph-spacing, reader-epub-margin, reader-epub-justified.
          aexus-margin ui route [--json]
          aexus-margin ui route <library|document-reader|study-set|review-deck> <section-or-id> [--json]
          aexus-margin ui library [documents|studySets|review] [--json]
          aexus-margin ui open-studyset <studyset-id> [--json]
          aexus-margin ui open-doc <doc-id> [--page <0-indexed>] [--json]
          aexus-margin ui open-review <deck-id> [--json]
          aexus-margin ui reader-tabs [--json]
          aexus-margin ui select-reader-doc <doc-id> [--json]
          aexus-margin ui close-reader-doc <doc-id> [--json]
          aexus-margin ui goto [--doc <doc-id>] [--page <0-indexed>] [--excerpt <id>] [--node <id>] [--rect x,y,w,h] [--pulse] [--json]
          aexus-margin ui jump-pdf [--doc <doc-id>] [--page <0-indexed>] [--rect x,y,w,h] [--excerpt <id>] [--node <id>] [--pulse] [--json]
          aexus-margin ui focus-node <node-id> [--studyset <id>] [--pulse] [--json]
          aexus-margin ui mode <splitDocAndMindMap|docOnly|mindMapOnly|splitDocAndOutline|outlineOnly|reviewMode> [--studyset <id>] [--json]
          aexus-margin ui set-theme <lightWhite|darkBlack|softGray|warmParchment|eyeCareGreen> [--json]
          aexus-margin ui split [--mode <viewMode>] [--orientation leftDocRightMap|leftMapRightDoc|topDocBottomMap|topMapBottomDoc] [--ratio 0.5] [--json]
          aexus-margin ui search <query> [--json]
          aexus-margin ui screenshot <output.png> [--json]
          aexus-margin ui list-controls [--filter <substr>] [--json]
          aexus-margin ui click (--id <accessibilityID> | --x <x> --y <y>) [--json]
          aexus-margin ui highlight --text <quote> [--doc <id>] [--page <n>] [--color <0..15>] [--json]
          aexus-margin ui inspect | cursor | viewport | scroll | undo | redo | undo-status | verify-linkage [--json]
          aexus-margin ui reload [--json]

          open-doc enters the standalone reader without creating a study set or mind map.
          Deck IDs are study set IDs. open-review enters the independent review workspace.
          Navigation and tab operations require a live GUI acknowledgement; they are never queued offline.
          ui route reports the live four-state route; offline ui status reports persisted theme only.
          ui mode reviewMode is a compatibility alias for the independent review route.
          goto --doc opens the standalone reader; add --studyset only for an explicit study context.
        """
    }

    private static func uiSnapshotHelp(fmt: MarginCLIFormatter) -> String {
        """
        \(fmt.style("aexus-margin ui-snapshot", .bold, .brightCyan)) — Pure Background Headless 2x Retina Offscreen Renderer
          aexus-margin ui-snapshot --scene <scene-id|all> [--theme lightWhite|darkBlack|softGray|warmParchment|eyeCareGreen|all] [--size 1320x840] [--scale 2] [--demo] --out <snapshot.png|dir> [--bounds-out <bounds.json>] [--json]
          aexus-margin ui-snapshot --list-scenes [--json]
          aexus-margin ui-snapshot --scene-catalog [--json]
          Reader examples: document-reader, document-reader-epub, document-reader-epub-paged, document-reader-epub-two-page,
            document-reader-progress-preview, document-reader-epub-progress-preview, document-reader-epub-appearance,
            document-reader-immersive, document-reader-epub-immersive. The live catalog lists every supported scene.
        """
    }

    private static func settingsHelp(fmt: MarginCLIFormatter) -> String {
        """
        aexus-margin settings (alias: prefs) — Typed shared application preferences
          settings list [--category theme|reader|excerpt|map|review|study|research|history]
          settings get <key>
          settings set <key> <value> | --value <value> | --stdin
          settings reset <key> | --all
        Use --json / --jsonl for typed records, --quiet for keys or get scalar values.
        Unknown keys and invalid/out-of-range values fail without changing preferences.
        """
    }

    private static func benchHelp(fmt: MarginCLIFormatter) -> String {
        """
        \(fmt.style("aexus-margin bench", .bold, .brightCyan)) — 500p PDF + 2,000-Node Stress Fixtures & Component Timing Telemetry
          aexus-margin bench seed-stress [--pages 500] [--nodes 2000] [--out-pdf <path>] [--title <str>] [--json]
          aexus-margin bench run [--nodes 2000] [--queries 50] [--json]
          aexus-margin bench render --db <path> --studyset <id> [--samples 60] [--warmup 8] [--width 1320] [--height 840] [--zoom 0.75] [--motion] [--json]
            Measures production Canvas offscreen drawing, raster work and sampled RSS; display refresh and compositor timing are excluded.
        """
    }

    private static func selftestHelp(fmt: MarginCLIFormatter) -> String {
        """
        \(fmt.style("aexus-margin selftest", .bold, .brightCyan)) — Isolated Background Acceptance (alias: diagnose)
          aexus-margin selftest interaction [--pages 500] [--json]
          aexus-margin selftest scroll [--pages 500] [--json]
          aexus-margin selftest click [--json]
          aexus-margin selftest formats --fixture-dir <path> [--require-ext pdf,epub,md,txt,rtf,html,docx,csv,png] [--json]
          aexus-margin selftest perf [--pages 500] [--nodes 2000] [--samples 120] [--warmup 120] [--zoom 0.5] [--min-visible 16] [--no-motion] [--budget-ms 8.33] [--max-rss-mib 300] [--json]
          aexus-margin selftest snapshots --snapshot-dir <path> [--scene all] [--theme all] [--json]
          aexus-margin selftest all --fixture-dir <path> --snapshot-dir <path> [--out report.json] [--json]

          All commands use prohibited AppKit activation and temporary workspaces; they never open the default library or GUI socket.
          Failed checks emit their evidence then exit nonzero. Missing required format fixtures or scene/theme captures fail acceptance.
          Format checks reopen real documents, extract text (Vision OCR for scans), render at 2x, and persist excerpts, linked nodes and review cards.
          Snapshot checks validate existing production PNG/bounds files and requested scene × theme coverage; native system chrome stays explicitly uncaptured.
          Performance selects a dense production-tree viewport and enforces actual visible-card coverage.
          Performance values measure offscreen CPU drawing and sampled RSS, not compositor or physical display refresh.
          Click evidence states whether it covers action dispatch or synthesized native events; it does not substitute for unmeasured gesture routes.
        """
    }

    public static func renderShellCompletion(shell: String) -> String {
        let lower = shell.lowercased()
        if lower == "bash" {
            return """
            _aexus_margin_completions() {
              local cur prev cmd
              cur="${COMP_WORDS[COMP_CWORD]}"
              prev="${COMP_WORDS[COMP_CWORD-1]}"
              cmd="${COMP_WORDS[1]}"
              local cmds="library doc reader folder category study studyset excerpt mindmap node frame link outline review search export import ui app undo redo undo-status versions backup ui-snapshot settings prefs bench selftest completion version help"
              local gflags="--db --sock --json -j --jsonl --yaml --quiet -q --stdin --no-color --help -h --version -v"

              if [ "$COMP_CWORD" -eq 1 ]; then
                COMPREPLY=( $(compgen -W "$cmds $gflags" -- "$cur") )
                return 0
              fi

              if [[ "$cmd" = doc || "$cmd" = docs || "$cmd" = book || "$cmd" = books ]] && [[ "${COMP_WORDS[2]}" = annotation ]] && (( COMP_CWORD >= 3 )); then
                COMPREPLY=( $(compgen -W "list get add update remove --studyset --page --kind --points --rect --width --color --opacity --normalized --layer --text --text-file $gflags" -- "$cur") )
                return 0
              fi

              if [[ "$cmd" = doc || "$cmd" = docs || "$cmd" = book || "$cmd" = books ]] && [[ "${COMP_WORDS[2]}" = reorg || "${COMP_WORDS[2]}" = virtual ]] && (( COMP_CWORD >= 3 )); then
                COMPREPLY=( $(compgen -W "create append list source reorder remove inherit refresh --from --page --pages --kind --chapter --rect --excerpt --studyset --title --folder --selections-file --occurrence --occurrences --order --if-order $gflags" -- "$cur") )
                return 0
              fi

              if [[ "$cmd" = doc || "$cmd" = docs || "$cmd" = book || "$cmd" = books ]] && [[ "${COMP_WORDS[2]}" = note || "${COMP_WORDS[2]}" = extended-note ]] && (( COMP_CWORD >= 3 )); then
                COMPREPLY=( $(compgen -W "list get add update remove block-add block-update block-remove stroke-add stroke-remove export --studyset --page --x --y --mode --height --kind --image --text --points --width --color --if-revision --out $gflags" -- "$cur") )
                return 0
              fi

              case "$cmd" in
                backup)
                  COMPREPLY=( $(compgen -W "export inspect restore merge replace history session schedule now run-due --out --to --if-package --mode --frequency --folder full study-documents notes-only notes-and-history $gflags" -- "$cur") ) ;;
                versions|version-library)
                  COMPREPLY=( $(compgen -W "list save preview restore delete storage compact auto --doc --studyset --if-current --all --label $gflags" -- "$cur") ) ;;
                library|lib)
                  COMPREPLY=( $(compgen -W "list stats studysets folders tags trash empty-trash restore-trash search $gflags" -- "$cur") ) ;;
                doc|docs|book|books)
                  COMPREPLY=( $(compgen -W "import formats convert notebook note fold reorg annotation --paper --pages list info cover page-text render-page ocr toc toc-add toc-rename toc-delete toc-indent toc-outdent toc-reset bookmarks bookmark smart-crop rename move tag search delete restore --permanent --direct $gflags" -- "$cur") ) ;;
                reader|reading)
                  COMPREPLY=( $(compgen -W "status settings mode progress immersive annotations brightness zoom tool sidebar inspector library tabs tabs-reorder crop viewport scroll page seek history link-mode research browser epub-font epub-font-size epub-line-spacing epub-paragraph-spacing epub-margin epub-justified --persisted --value $gflags" -- "$cur") ) ;;
                folder|folders)
                  COMPREPLY=( $(compgen -W "create list rename move delete $gflags" -- "$cur") ) ;;
                category|categories)
                  COMPREPLY=( $(compgen -W "list create rename move delete --name --parent --root --recursive $gflags" -- "$cur") ) ;;
                study|studyset|studysets|ss)
                  COMPREPLY=( $(compgen -W "create merge clone list info open attach-doc detach-doc layout theme state auto-add verify-linkage rename tag move delete restore --permanent --direct $gflags" -- "$cur") ) ;;
                excerpt|excerpts|ex)
                  COMPREPLY=( $(compgen -W "list create-text create-rect create-clip export-clip create ocr color cloze comment-add merge jump-source delete $gflags" -- "$cur") ) ;;
                mindmap|map|node|nodes|card)
                  COMPREPLY=( $(compgen -W "tree list node-get node-create node-edit node-reparent node-merge node-focus frame-create frame-list frame-delete link-create link-list link-delete layout-mode filter stats comment-add tag-add child-map collapse expand verify-linkage clone delete $gflags" -- "$cur") ) ;;
                frame|frames)
                  COMPREPLY=( $(compgen -W "create list delete $gflags" -- "$cur") ) ;;
                link|links)
                  COMPREPLY=( $(compgen -W "create list delete $gflags" -- "$cur") ) ;;
                outline|outlines)
                  COMPREPLY=( $(compgen -W "tree node-get node-create node-edit node-reparent node-merge node-focus indent outdent fold unfold filter stats delete $gflags" -- "$cur") ) ;;
                review|srs|flashcard)
                  COMPREPLY=( $(compgen -W "decks open generate-from-study generate due next rate get logs cloze-list stats heatmap reset-deck refresh delete ui --single-line --multi-select --selected-cards $gflags" -- "$cur") ) ;;
                search|find)
                  COMPREPLY=( $(compgen -W "query --names --studyset --doc --scope --limit $gflags" -- "$cur") ) ;;
                export)
                  COMPREPLY=( $(compgen -W "markdown obsidian anki opkg opml pdf png svg pkg import-opkg import-anki import-pkg import-mn4 import-opml verify --include-scheduling-progress --no-include-scheduling-progress --include-review-history --no-include-review-history --include-media-images --no-include-media-images $gflags" -- "$cur") ) ;;
                import)
                  COMPREPLY=( $(compgen -W "opkg anki apkg pkg mn4 opml md $gflags" -- "$cur") ) ;;
                ui|ipc|gui)
                  COMPREPLY=( $(compgen -W "status reader-status reader-mode reader-progress reader-immersive reader-annotations reader-brightness reader-zoom reader-tool reader-sidebar reader-inspector reader-page reader-seek reader-history reader-link-mode reader-research reader-library reader-tabs-visible reader-browser reader-epub-font reader-epub-font-size reader-epub-line-spacing reader-epub-paragraph-spacing reader-epub-margin reader-epub-justified route library open-studyset open-doc open-review reader-tabs select-reader-doc close-reader-doc goto jump-pdf focus-node mode set-theme split search screenshot list-controls click highlight recolor delete-highlight inspect cursor viewport scroll undo redo undo-status verify-linkage reload presentations present dismiss $gflags" -- "$cur") ) ;;
                app|live)
                  COMPREPLY=( $(compgen -W "status ping open screenshot list-controls click inspect cursor viewport scroll highlight recolor delete-highlight undo redo undo-status verify-linkage $gflags" -- "$cur") ) ;;
                undo|redo|undo-status|history)
                  COMPREPLY=( $(compgen -W "--offline $gflags" -- "$cur") ) ;;
                ui-snapshot|snapshot)
                  COMPREPLY=( $(compgen -W "--list-scenes --scene --theme --all-themes --size --scale --demo --out --bounds-out $gflags" -- "$cur") ) ;;
                settings|prefs)
                  COMPREPLY=( $(compgen -W "list get set reset --category --value --all $gflags" -- "$cur") ) ;;
                bench|benchmark)
                  COMPREPLY=( $(compgen -W "seed-stress run render $gflags" -- "$cur") ) ;;
                selftest|diagnose|diagnostics)
                  COMPREPLY=( $(compgen -W "interaction scroll click formats perf snapshots all --fixture-dir --snapshot-dir --require-ext --pages --nodes --samples --warmup --zoom --min-visible --budget-ms --max-rss-mib --out $gflags" -- "$cur") ) ;;
                completion|completions)
                  COMPREPLY=( $(compgen -W "zsh bash fish" -- "$cur") ) ;;
                help)
                  COMPREPLY=( $(compgen -W "$cmds" -- "$cur") ) ;;
                *)
                  COMPREPLY=( $(compgen -W "$gflags" -- "$cur") ) ;;
              esac
            }
            complete -F _aexus_margin_completions aexus-margin
            """
        }

        if lower == "fish" {
            return """
            complete -c aexus-margin -f
            complete -c aexus-margin -l db -d 'Override SQLite database path'
            complete -c aexus-margin -l sock -d 'Override GUI Unix socket path'
            complete -c aexus-margin -s j -l json -d 'Structured JSON output'
            complete -c aexus-margin -l jsonl -d 'Newline-delimited JSON'
            complete -c aexus-margin -l yaml -d 'YAML output'
            complete -c aexus-margin -s q -l quiet -d 'Bare primary IDs only'
            complete -c aexus-margin -s h -l help -d 'Show help'
            complete -c aexus-margin -s v -l version -d 'Show version'
            complete -c aexus-margin -n '__fish_use_subcommand' -a 'library doc reader folder category study studyset excerpt mindmap node frame link outline review search export import ui app undo redo undo-status versions backup ui-snapshot settings prefs bench selftest completion help version'
            complete -c aexus-margin -n '__fish_seen_subcommand_from reader reading' -a 'status settings mode progress immersive annotations brightness zoom tool sidebar inspector library tabs tabs-reorder crop viewport scroll page seek history link-mode research browser epub-font epub-font-size epub-line-spacing epub-paragraph-spacing epub-margin epub-justified'
            complete -c aexus-margin -n '__fish_seen_subcommand_from reader reading' -l persisted -d 'Use saved preferences without querying the GUI'
            complete -c aexus-margin -n '__fish_seen_subcommand_from backup' -a 'export inspect restore merge replace history session schedule now run-due'
            complete -c aexus-margin -n '__fish_seen_subcommand_from versions version-library' -a 'list save preview restore delete storage compact auto'
            complete -c aexus-margin -n '__fish_seen_subcommand_from category categories' -a 'list create rename move delete'
            complete -c aexus-margin -n '__fish_seen_subcommand_from category categories' -l name -r -d 'New category name'
            complete -c aexus-margin -n '__fish_seen_subcommand_from category categories' -l parent -r -d 'Parent category name'
            complete -c aexus-margin -n '__fish_seen_subcommand_from category categories' -l root -d 'Move category to root'
            complete -c aexus-margin -n '__fish_seen_subcommand_from category categories' -l recursive -d 'Remove the category branch, preserving content'
            complete -c aexus-margin -n '__fish_seen_subcommand_from settings prefs' -a 'list get set reset'
            complete -c aexus-margin -n '__fish_seen_subcommand_from selftest diagnose diagnostics' -a 'interaction scroll click formats perf snapshots all'
            complete -c aexus-margin -n '__fish_seen_subcommand_from doc docs book books; and __fish_seen_subcommand_from annotation' -a 'list get add update remove'
            complete -c aexus-margin -n '__fish_seen_subcommand_from doc docs book books; and __fish_seen_subcommand_from reorg reorganize virtual' -a 'create append list source reorder remove inherit refresh'
            complete -c aexus-margin -n '__fish_seen_subcommand_from doc docs book books; and __fish_seen_subcommand_from reorg reorganize virtual' -l kind -r -a 'pages contents selection'
            complete -c aexus-margin -n '__fish_seen_subcommand_from doc docs book books; and __fish_seen_subcommand_from annotation' -l kind -r -a 'inkPen highlighterStroke line arrow rect ellipse textbox'
            complete -c aexus-margin -n '__fish_seen_subcommand_from doc docs book books; and __fish_seen_subcommand_from note extended-note' -a 'list get add update remove block-add block-update block-remove stroke-add stroke-remove export'
            complete -c aexus-margin -n '__fish_seen_subcommand_from doc docs book books; and __fish_seen_subcommand_from note extended-note' -l mode -r -a 'embedded margin collapsed'
            complete -c aexus-margin -n '__fish_seen_subcommand_from doc docs book books' -a 'formats convert import notebook note fold reorg annotation list info cover page-text render-page ocr toc toc-add toc-rename toc-delete toc-indent toc-outdent toc-reset bookmarks bookmark smart-crop rename move tag search delete restore'
            complete -c aexus-margin -n '__fish_seen_subcommand_from doc docs book books study studyset studysets ss' -l permanent -d 'Directly and permanently delete without moving to Trash (preserves original local file)'
            complete -c aexus-margin -n '__fish_seen_subcommand_from doc docs book books study studyset studysets ss' -l direct -d 'Alias for --permanent: directly and permanently delete'
            complete -c aexus-margin -n '__fish_seen_subcommand_from search find doc docs library lib' -l names -d 'Search literal document titles and file names'
            complete -c aexus-margin -n '__fish_seen_subcommand_from notebook create-notebook notebook-create' -l paper -r -a 'blank dotted grid ruled'
            complete -c aexus-margin -n '__fish_seen_subcommand_from notebook create-notebook notebook-create' -l pages -r -d 'Initial notebook page count (1–500)'
            complete -c aexus-margin -n '__fish_seen_subcommand_from study studyset studysets ss' -a 'create merge clone list info open attach-doc detach-doc layout theme state auto-add verify-linkage rename tag move delete restore'
            complete -c aexus-margin -n '__fish_seen_subcommand_from excerpt excerpts ex' -a 'list create-text create-rect create-clip export-clip create ocr color cloze comment-add merge jump-source delete'
            complete -c aexus-margin -n '__fish_seen_subcommand_from mindmap map node nodes card' -a 'tree list node-get node-create node-edit node-reparent node-merge node-focus frame-create frame-list frame-delete link-create link-list link-delete layout-mode filter stats comment-add tag-add child-map collapse expand verify-linkage clone delete'
            complete -c aexus-margin -n '__fish_seen_subcommand_from review' -a 'decks open generate-from-study generate due next rate get logs cloze-list stats heatmap reset-deck refresh delete ui'
            complete -c aexus-margin -n '__fish_seen_subcommand_from review' -l single-line -d 'Compact native review rows'
            complete -c aexus-margin -n '__fish_seen_subcommand_from review' -l multi-select -d 'Native review multiple selection'
            complete -c aexus-margin -n '__fish_seen_subcommand_from review' -l selected-cards -r -d 'Comma-separated existing review card IDs'
            complete -c aexus-margin -n '__fish_seen_subcommand_from export' -a 'markdown obsidian anki opkg opml pdf png svg pkg import-opkg import-anki import-pkg import-mn4 import-opml verify'
            complete -c aexus-margin -n '__fish_seen_subcommand_from export' -l include-scheduling-progress -d 'Preserve Anki scheduling progress (default true)'
            complete -c aexus-margin -n '__fish_seen_subcommand_from export' -l no-include-scheduling-progress -d 'Reset Anki scheduling progress'
            complete -c aexus-margin -n '__fish_seen_subcommand_from export' -l include-review-history -d 'Include Anki review history (default true)'
            complete -c aexus-margin -n '__fish_seen_subcommand_from export' -l no-include-review-history -d 'Omit Anki review history'
            complete -c aexus-margin -n '__fish_seen_subcommand_from export' -l include-media-images -d 'Include Anki image media (default true)'
            complete -c aexus-margin -n '__fish_seen_subcommand_from export' -l no-include-media-images -d 'Omit Anki image media'
            complete -c aexus-margin -n '__fish_seen_subcommand_from ui' -a 'status reader-status reader-mode reader-progress reader-immersive reader-annotations reader-brightness reader-zoom reader-tool reader-sidebar reader-inspector reader-page reader-seek reader-history reader-link-mode reader-research reader-library reader-tabs-visible reader-browser reader-epub-font reader-epub-font-size reader-epub-line-spacing reader-epub-paragraph-spacing reader-epub-margin reader-epub-justified route library open-studyset open-doc open-review reader-tabs select-reader-doc close-reader-doc goto jump-pdf focus-node mode set-theme split search screenshot list-controls click highlight recolor delete-highlight inspect cursor viewport scroll undo redo undo-status verify-linkage reload presentations present dismiss'
            complete -c aexus-margin -n '__fish_seen_subcommand_from app live' -a 'status ping open screenshot list-controls click inspect cursor viewport scroll highlight recolor delete-highlight undo redo undo-status verify-linkage'
            complete -c aexus-margin -n '__fish_seen_subcommand_from undo redo undo-status history' -l offline -d 'Use persisted offline CLI undo stack'
            """
        }

        return """
        #compdef aexus-margin
        _aexus_margin() {
          local -a commands subcommands
          commands=(
            'library:Browse and manage document shelf, folders, tags, stats, and trash'
            'doc:Import and convert native/office/web/rich documents, pages, TOC and Vision OCR'
            'reader:Control reader modes, progress, navigation, tools, sidebars and immersion'
            'folder:Manage hierarchical document folders'
            'category:Manage persistent empty categories and tag hierarchy'
            'versions:Local notebook version library'
            'backup:Manage local whole-library backups'
            'study:Manage StudySets, view modes, layouts, and themes'
            'studyset:Manage multi-document StudySets'
            'excerpt:Create excerpts, Cloze spans, and rect Vision OCR'
            'mindmap:Manage MindMap nodes, merge, comments, tags, frames & links'
            'node:Manage MindMap nodes, comments, tags, merge & layouts'
            'frame:Manage MindMap group frames'
            'link:Manage cross-node Bezier links'
            'outline:Synchronized outline tree, indent, outdent & fold'
            'review:FSRS v5 / SM-2 decks, due, next, rate, stats & 365d heatmap'
            'search:SQLite FTS5 cross-book, OCR, MindMap & flashcard search'
            'export:Export Markdown, Obsidian, Anki .apkg, .opkg, OPML, PDF, PNG, SVG & .marginpkg'
            'import:Import .marginnotes, .marginpkg, .opkg, .apkg, .opml & .md'
            'settings:Read and update typed shared preferences'
            'prefs:Alias for settings'
            'ui:Control live Aexus MarginReader GUI via Unix socket'
            'app:Live-app telemetry, screenshot, scroll, cursor, highlight & linkage automation'
            'undo:Undo last live GUI or offline CLI mutation'
            'redo:Redo last undone live GUI or offline CLI mutation'
            'undo-status:Inspect live GUI or offline CLI undo/redo stacks'
            'ui-snapshot:Render headless 2x Retina offscreen PNG & bounds JSON'
            'bench:Seed 500p/2000n stress fixtures and benchmark component performance'
            'selftest:Strict background scroll/click/format/performance/snapshot acceptance'
            'completion:Generate shell completion script (zsh | bash | fish)'
            'help:Show detailed command help'
            'version:Print CLI version'
          )

          if (( CURRENT == 2 )); then
            _describe 'command' commands
            return
          fi

          if [[ "${words[2]}" = (doc|docs|book|books) && "${words[3]}" = annotation && CURRENT -ge 4 ]]; then
            subcommands=(list get add update remove --studyset --page --kind --points --rect --width --color --opacity --normalized --layer --text)
            _describe 'PDF annotation' subcommands
            return
          fi

          if [[ "${words[2]}" = (doc|docs|book|books) && "${words[3]}" = (reorg|reorganize|virtual) && CURRENT -ge 4 ]]; then
            subcommands=(create append list source reorder remove inherit refresh --from --page --pages --kind --chapter --rect --excerpt --studyset --title --folder --selections-file --occurrence --occurrences --order --if-order)
            _describe 'page reorganization' subcommands
            return
          fi

          if [[ "${words[2]}" = (doc|docs|book|books) && "${words[3]}" = (note|extended-note) && CURRENT -ge 4 ]]; then
            subcommands=(list get add update remove block-add block-update block-remove stroke-add stroke-remove export --studyset --page --mode --height --points --if-revision --out)
            _describe 'extended note' subcommands
            return
          fi

          case "${words[2]}" in
            backup)
              subcommands=('export' 'inspect' 'restore' 'merge' 'replace' 'history' 'session' 'schedule' 'now' 'run-due' '--out' '--to' '--if-package' '--mode' '--frequency' '--folder' 'full' 'study-documents' 'notes-only' 'notes-and-history')
              _describe 'local library backups' subcommands ;;
            versions|version-library)
              subcommands=('list' 'save' 'preview' 'restore' 'delete' 'storage' 'compact' 'auto' '--doc' '--studyset' '--if-current' '--label' '--all')
              _describe 'local versions' subcommands ;;
            library|lib)
              subcommands=('list' 'stats' 'studysets' 'folders' 'tags' 'trash' 'empty-trash' 'restore-trash' 'search')
              _describe 'subcommand' subcommands ;;
            doc|docs|book|books)
              subcommands=('import' 'formats' 'convert' 'notebook' 'note' 'fold' 'reorg' 'annotation' '--paper' '--pages' 'list' 'info' 'cover' 'page-text' 'render-page' 'ocr' 'toc' 'toc-add' 'toc-rename' 'toc-delete' 'toc-indent' 'toc-outdent' 'toc-reset' 'bookmarks' 'bookmark' 'smart-crop' 'rename' 'move' 'tag' 'search' 'delete' 'restore' '--permanent' '--direct')
              _describe 'subcommand' subcommands ;;
            reader|reading)
              subcommands=('status' 'settings' 'mode' 'progress' 'immersive' 'annotations' 'brightness' 'zoom' 'tool' 'sidebar' 'inspector' 'library' 'tabs' 'tabs-reorder' 'crop' 'viewport' 'scroll' 'page' 'seek' 'history' 'link-mode' 'research' 'browser' 'epub-font' 'epub-font-size' 'epub-line-spacing' 'epub-paragraph-spacing' 'epub-margin' 'epub-justified' '--persisted' '--value')
              _describe 'reader command' subcommands ;;
            folder|folders)
              subcommands=('create' 'list' 'rename' 'move' 'delete')
              _describe 'subcommand' subcommands ;;
            category|categories)
              subcommands=('list' 'create' 'rename' 'move' 'delete' '--name' '--parent' '--root' '--recursive')
              _describe 'category command' subcommands ;;
            study|studyset|studysets|ss)
              subcommands=('create' 'merge' 'clone' 'list' 'info' 'open' 'attach-doc' 'detach-doc' 'layout' 'theme' 'state' 'auto-add' 'verify-linkage' 'rename' 'tag' 'move' 'delete' 'restore' '--permanent' '--direct')
              _describe 'subcommand' subcommands ;;
            excerpt|excerpts|ex)
              subcommands=('list' 'create-text' 'create-rect' 'create-clip' 'export-clip' 'create' 'ocr' 'color' 'cloze' 'comment-add' 'merge' 'jump-source' 'delete')
              _describe 'subcommand' subcommands ;;
            mindmap|map|node|nodes|card)
              subcommands=('tree' 'list' 'node-get' 'node-create' 'node-edit' 'node-reparent' 'node-merge' 'node-focus' 'frame-create' 'frame-list' 'frame-delete' 'link-create' 'link-list' 'link-delete' 'layout-mode' 'filter' 'stats' 'comment-add' 'tag-add' 'child-map' 'collapse' 'expand' 'verify-linkage' 'clone' 'delete')
              _describe 'subcommand' subcommands ;;
            frame|frames)
              subcommands=('create' 'list' 'delete')
              _describe 'subcommand' subcommands ;;
            link|links)
              subcommands=('create' 'list' 'delete')
              _describe 'subcommand' subcommands ;;
            outline|outlines)
              subcommands=('tree' 'node-get' 'node-create' 'node-edit' 'node-reparent' 'node-merge' 'node-focus' 'indent' 'outdent' 'fold' 'unfold' 'filter' 'stats' 'delete')
              _describe 'subcommand' subcommands ;;
            review|srs|flashcard)
              subcommands=('decks' 'open' 'generate-from-study' 'generate' 'due' 'next' 'rate' 'get' 'logs' 'cloze-list' 'stats' 'heatmap' 'reset-deck' 'refresh' 'delete' 'ui' '--single-line' '--multi-select' '--selected-cards')
              _describe 'subcommand' subcommands ;;
            search|find)
              subcommands=('query' '--names' '--studyset' '--doc' '--scope' '--limit')
              _describe 'subcommand' subcommands ;;
            export)
              subcommands=('markdown' 'obsidian' 'anki' 'opkg' 'opml' 'pdf' 'png' 'svg' 'pkg' 'import-opkg' 'import-anki' 'import-pkg' 'import-mn4' 'import-opml' 'verify' '--include-scheduling-progress:Preserve Anki scheduling progress' '--no-include-scheduling-progress:Reset Anki scheduling progress' '--include-review-history:Include Anki review history' '--no-include-review-history:Omit Anki review history' '--include-media-images:Include Anki image media' '--no-include-media-images:Omit Anki image media')
              _describe 'subcommand' subcommands ;;
            import)
              subcommands=('opkg' 'anki' 'apkg' 'pkg' 'mn4' 'opml' 'md')
              _describe 'subcommand' subcommands ;;
            ui|ipc|gui)
              subcommands=('status' 'reader-status' 'reader-mode' 'reader-progress' 'reader-immersive' 'reader-annotations' 'reader-brightness' 'reader-zoom' 'reader-tool' 'reader-sidebar' 'reader-inspector' 'reader-page' 'reader-seek' 'reader-history' 'reader-link-mode' 'reader-research' 'reader-library' 'reader-tabs-visible' 'reader-browser' 'reader-epub-font' 'reader-epub-font-size' 'reader-epub-line-spacing' 'reader-epub-paragraph-spacing' 'reader-epub-margin' 'reader-epub-justified' 'route' 'library' 'open-studyset' 'open-doc' 'open-review' 'reader-tabs' 'select-reader-doc' 'close-reader-doc' 'goto' 'jump-pdf' 'focus-node' 'mode' 'set-theme' 'split' 'search' 'screenshot' 'list-controls' 'click' 'highlight' 'recolor' 'delete-highlight' 'inspect' 'cursor' 'viewport' 'scroll' 'undo' 'redo' 'undo-status' 'verify-linkage' 'reload' 'presentations' 'present' 'dismiss')
              _describe 'subcommand' subcommands ;;
            app|live)
              subcommands=('status' 'ping' 'open' 'screenshot' 'list-controls' 'click' 'inspect' 'cursor' 'viewport' 'scroll' 'highlight' 'recolor' 'delete-highlight' 'undo' 'redo' 'undo-status' 'verify-linkage')
              _describe 'app command' subcommands ;;
            undo|redo|undo-status|history)
              subcommands=('--offline')
              _describe 'undo option' subcommands ;;
            settings|prefs)
              subcommands=('list' 'get' 'set' 'reset')
              _describe 'subcommand' subcommands ;;
            bench|benchmark)
              subcommands=('seed-stress' 'run' 'render')
              _describe 'subcommand' subcommands ;;
            selftest|diagnose|diagnostics)
              subcommands=('interaction' 'scroll' 'click' 'formats' 'perf' 'snapshots' 'all')
              _describe 'subcommand' subcommands ;;
            completion|completions)
              subcommands=('zsh' 'bash' 'fish')
              _describe 'shell' subcommands ;;
          esac
        }
        _aexus_margin "$@"
        """
    }
}
