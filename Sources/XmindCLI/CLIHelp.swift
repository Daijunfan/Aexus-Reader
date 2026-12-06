extension CLI {
    static let help = """
    Aexus Xmind — native local-first mind-map CLI

      aexus-xmind study STUDY-ID [--db PATH] status [--json]
      aexus-xmind study STUDY-ID [--db PATH] [--if-revision N] exec COMMAND [ARGS...]
        Edits the study workbook through the offline commands below. @study is its file alias.
    Usage: aexus-xmind COMMAND [ARGUMENTS] [OPTIONS]

      help [--json] [--quiet]                show command reference
      version [--json] [--quiet]             report release version and build
      new FILE [--title TEXT] [--sheet NAME] [--skeleton KIND] [--force]
      templates [--category NAME] [--query TEXT] [--skeleton KIND] [--recent] [--json]
      template show ID [--json]
      template create ID FILE [--force] [--json]
      showcase FILE [--force] [--json]    all structures in an editable workbook
      info FILE [--json]                    workbook summary
      list FILE [--sheet SELECTOR] [--all] [--json]
      search FILE --query TEXT [--all] [--case-sensitive] [--json]
      show FILE --id TOPIC [--json]         full topic details
      add FILE --title TEXT [--parent TOPIC] [--index N] [--detached]
      update FILE --id TOPIC [--title TEXT] [--notes TEXT] [--labels CSV] [STYLE...]
      rename FILE --id TOPIC --title TEXT
      remove FILE --id TOPIC               delete subtree and dangling references
      move FILE --id TOPIC --parent TOPIC|floating [--index N] [--position X,Y]
      duplicate FILE --id TOPIC [--parent TOPIC] [--title TEXT]
      collapse|expand FILE --id TOPIC
      replace FILE --query TEXT --replacement TEXT [--case-sensitive]
      sheet list|add|rename|update|remove|duplicate|move FILE [OPTIONS]
      relationship list|add|update|remove FILE [--source TOPIC --target TOPIC --title TEXT]
      boundary|summary list|add|update|remove FILE [--topics TOPIC,TOPIC --title TEXT]
      layout FILE [--sheet SELECTOR] [--geometry] [--json]
      geometry FILE [--sheet SELECTOR] [--json]
      structure list FILE [--sheet SELECTOR] [--json]
      structure set FILE --id TOPIC --skeleton KIND|inherit
      export FILE --format xmind|svg|pdf|png|jpg|markdown|txt|html|opml|freemind|csv|mermaid|json --output FILE [--sheet SELECTOR] [--branch TOPIC]
      render INPUT|- [--output FILE] [--format png|svg|pdf|jpg|xmind|md|mmd|json]
          [--lang markdown|mermaid] [--theme NAME] [--skeleton KIND] [--scale 1|2|3]
          [--transparent] [--copy] [--stdin] [--force] [--json]
      batch FILE --script JSON|- [--dry-run]   atomic in-memory batch of edit commands
      dump FILE                            complete native model JSON
      import INPUT --output FILE [--format xmind|json|markdown|mermaid|opml|txt|freemind] [--force]
      validate FILE [--geometry] [--strict]    verify IDs, references and optional layout
      open FILE [--app NAME] [--reveal]    open in native app (or Finder)
      skeletons [--details] [--json]
      themes|styles [--json]               discover available palettes and styles
      tasks|markers FILE [--sheet SELECTOR|--all] [--json]
      add-parent|add-sibling FILE --id TOPIC [--title TEXT] [--json]
      marker catalog [--json]              discover native picker groups and IDs
      marker add|remove FILE --id TOPIC --markers CSV [--json]
      sheet template FILE --id TEMPLATE [--index N] [--json]
      ui-snapshot [FILE] --scene SCENE --output PNG [--appearance light|dark]
          [--geometry JSON] [--width 1440 --height 900 --scale 2] [--json]
          [--sheet N] [--template ID] [--select REF] [--focus REF] [--zoom FACTOR] [--minimap]
          [--actions-file JSON] [--workspace-actions-file JSON] [--document-actions-file JSON] [--native-chrome]
          [--benchmark-frames N] [--benchmark-render N] [--benchmark-layout N] [--idle-seconds SECONDS]
      live COMMAND [ARGS]                  interact with the running native app; live --help lists routes
      live exec COMMAND [ARGS] [OPTIONS]   apply offline CLI operation to active map
          @live is an input/output file alias; titles, notes and queries keep the literal text
      history undo|redo [--json]           undo/redo in the active live session
      mode set-view map|outline|pitch|zen|tasks [--json]
      mode focus-branch TOPIC [--json]     focus a branch in the active live session
      mode zoom SCALE [--json]             set live zoom (1 = 100%)
      mode fit|status [--json]             fit or inspect the active view
      headless-session [FILE] [--json] [--quiet]
          isolated IPC; set AEXUS_XMIND_SOCKET to a fresh absolute socket
          --file PATH and --input PATH are aliases for FILE; --help lists session options

    Offscreen snapshots:
      Scenes: home, documents, gallery, welcome, map, style, skeleton, theme, insert, marker, outline,
          code, code-mermaid, pitch, pitch-notes, zen, search, mixed, tasks, notes, details, image,
          media, equation, links, task, task-details. --view is an alias for --scene.
      --sheet N selects a 1-based sheet; --template ID supplies a workbook when FILE is omitted.
      --select REF selects a topic; --focus REF fits a branch. REF accepts root,
          a unique exact title, UUID or foreign topic ID.
      --zoom FACTOR sets camera scale after fitting (0.002...4); --minimap shows the canvas minimap.
      --actions-file JSON replays native responder events with state assertions.
      --workspace-actions-file JSON replays shared workspace action routes.
      --document-actions-file JSON replays the production Home/document shell (home/documents scenes).
      --native-chrome captures the actual hidden macOS titlebar and writes an additional .chrome.png.
      --benchmark-frames N measures whole-host bitmap capture; --benchmark-render N
          measures canvas drawing; --benchmark-layout N measures layout and structural geometry.
          Each benchmark accepts 1...240 samples; render requires a canvas scene.
      --idle-seconds SECONDS observes hidden-window run-loop CPU time (0...10).
          Benchmarks report offscreen CPU timings; display refresh requires separate measurement.
      --geometry defaults to a JSON file beside the PNG. Scale is 1...3; default capture is 2x.

    Grouped command aliases (same options as their ungrouped commands):
      workbook new|open|info|validate|list FILE
      workbook template-list [--category NAME] [--query TEXT] [--recent] [--json]
      workbook create-from-template ID FILE [--force] [--json]
      sheet reorder FILE --id SHEET --index N     zero-based target index
      sheet delete FILE --id SHEET
      sheet theme FILE --sheet SELECTOR --theme NAME
      topic edit|delete FILE --id TOPIC [OPTIONS]
      topic reparent|reorder FILE --id TOPIC --parent TOPIC|floating [--index N]
      topic detach-floating FILE --id TOPIC [--position X,Y]
      topic fold FILE --id TOPIC [--collapsed true|false]
      topic style FILE --id TOPIC [STYLE...]
      topic structure FILE --id TOPIC --skeleton KIND|inherit
      topic note|label|marker|task|link|image|equation|callout FILE --id TOPIC [FIELD...]
          use the corresponding node attributes below; marker replaces the list
      topic filter FILE --query TEXT [--all]
      relation list|add|update|remove FILE [OPTIONS]
      outline export-outline FILE --format opml|markdown --output FILE

    Global: --file PATH (instead of FILE), --sheet UUID|NAME|1-based index,
            --json, --quiet, --output PATH (save mutations as a new file), --force.
    TOPIC accepts UUID, unique ID prefix, unique exact title, or root.
    Node attributes: --skeleton KIND|inherit --notes TEXT --labels CSV --markers CSV
        --link URL|none --image PATH|none --equation TEXT|none --callout TEXT|none
        --shape NAME --fill COLOR|none --border COLOR|none --text-color COLOR|none
        --font-size N|none --font-name NAME|none --line-width N --line-style NAME
        --fill-opacity 0..1|none --border-width 0..12|none --border-dash solid|dashed|dotted|none
        --bold true|false|none --italic true|false|none --underline true|false|none
        --strikethrough true|false|none --text-alignment left|center|right|none
        --tapered true|false --hand-drawn true|false --collapsed true|false
        --progress 0..100 --start DATE|none --due DATE|none --assignee NAME --task none
        Parent progress edits cascade to tracked subtasks; schedules and assignees stay intact.
    Sheet attributes: --title TEXT --theme NAME --skeleton KIND --background COLOR|none
        --rainbow BOOL --auto-balance BOOL --free-position BOOL --compact BOOL --numbering BOOL
    Examples:
      aexus-xmind new plan.xmind --title 'Roadmap'
      aexus-xmind add plan.xmind --parent root --title 'Phase 1' --json
      aexus-xmind export plan.xmind --format svg --output plan.svg
      aexus-xmind batch plan.xmind --script operations.json
    Batch JSON is an array of argument arrays without FILE, e.g.
      [["add", "--title", "A"], ["add", "--parent", "A", "--title", "B"]]
    Or an object with result aliases:
      {"operations":[{"args":["add","--title","A"],"as":"a"},
                     {"args":["add","--parent","$a.id","--title","B"]}]}
    --dry-run validates without writing; --strict checks shared geometry too.
    Batch defaults keep the starting sheet identity across sheet insertion/reordering;
    each operation may override --sheet. Removing the inherited target makes later
    implicit operations fail atomically instead of editing a different sheet.
    """
}
