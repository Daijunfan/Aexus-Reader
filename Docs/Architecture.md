# Architecture

This document describes the implemented module boundaries and extension contracts. Runtime measurements, visual acceptance results, and the installed build identity belong in the release validation report.

## Products and installed layout

[Package.swift](../Package.swift) separates the reusable `MarginCLI` target from its development launcher. Both the application entry point and `MarginCLILauncher` call `MarginCLIDispatcher.run()`.

The installed application uses one release executable:

| Path | Purpose |
| --- | --- |
| `/Applications/Reader.app/Contents/MacOS/AexusMarginReader` | Shared GUI and CLI executable |
| `/Applications/Reader.app/Contents/MacOS/aexus-xmind` | Standalone & Study-Set Xmind CLI executable |
| `Contents/Resources/bin/aexus-margin` inside that app | Relative symlink to `../../MacOS/AexusMarginReader` |
| `~/.local/bin/aexus-margin` & `~/.local/bin/aexus-xmind` | Symlinks to the installed app's CLI entries |
| `Contents/Resources/AppIcon.icns` | Application icon |

[MarginApplicationEntry.swift](../Sources/MarginApp/MarginApplicationEntry.swift) dispatches before constructing SwiftUI state. The invoked basename `aexus-margin` or `AEXUS_MARGIN_CLI=1` selects `MarginCLIDispatcher`. Otherwise, `AEXUS_HEADLESS_TEST=1` or `--headless` starts a prohibited `NSApplication` event loop and `MarginIPCRuntime` over the workspace store, without constructing a SwiftUI `WindowGroup`. The remaining path calls the normal application's `main()`.

A headless flag selects the IPC host, not CLI mode. Tooling should preserve the CLI symlink's invoked basename; direct calls to the shared `AexusMarginReader` executable need `AEXUS_MARGIN_CLI=1` for CLI work. A headless IPC fixture must populate its own database and open the required study/document context explicitly; this entry point does not seed demonstration data.

[package_app.sh](../Scripts/package_app.sh) builds the release application product, copies one executable, strips its symbols, creates the CLI symlink, signs and validates the staged bundle, then installs it. The separately buildable `aexus-margin` development product is not copied as a second installed engine. Current targets do not declare SwiftPM resource bundles; the package script explicitly supplies the icon and Info.plist.

## Module responsibilities

| Target | Responsibilities and dependencies |
| --- | --- |
| `MarginCore` | Models, SQLite storage, workspace repository, preferences, IPC contracts, provider protocols and neutral registries |
| `ReaderEngine` | Document rendering, annotation tools, reader caches and document-specific presentation; depends on Core |
| `MindMapEngine` | Layout, canvas, outline and card editing; depends on Core |
| `ReviewEngine` | Review scheduling, review UI and exporters; depends on Core, ReaderEngine and MindMapEngine |
| `MarginUI` | Library and study workspace composition, presentation factories and offscreen snapshots |
| `MarginCLI` | Parsing, output contracts and command orchestration over the shared engines |
| `MarginApp` | GUI composition, application lifecycle, live IPC and multicall dispatch |

Core protocols do not import engine modules. Existing view bridge registries remain composition hooks for SwiftUI hosts; they are separate from the service provider registries.

## Storage and workspace publication

[MarginWorkspaceRepository.swift](../Sources/MarginCore/MarginWorkspaceRepository.swift) defines the asynchronous `WorkspaceRepository` contract and the actor implementation `MarginWorkspaceRepository`. A load returns immutable, Sendable workspace and study-set snapshots. The database's `withReadSnapshot` boundary materializes the related tables and typed preference records in one read transaction.

[MarginWorkspaceStore.swift](../Sources/MarginCore/MarginWorkspaceStore.swift) publishes snapshots on the main actor:

- External database-change reloads use `reloadAllInBackground()` and the repository actor.
- A completed load is applied only if its generation, content-mutation revision, active study and active document still match. A stale navigation/edit result triggers a fresh load instead of replacing newer state.
- `reloadAll()` remains synchronous for existing mutation, IPC and headless callers that require immediate completion. It cancels an older background reload before applying its own snapshot.
- Snapshot application avoids writing the same preferences back through property observers. Changed typed preferences are tracked independently so unrelated database notifications do not reset transient reader controls.

These compatibility paths are intentional. An asynchronous repository does not imply that all application database access is off the main thread.

`MarginPreferenceCatalog` validates typed settings and maps public keys to existing storage keys. [MarginWorkspacePreferenceBridge.swift](../Sources/MarginCore/MarginWorkspacePreferenceBridge.swift) coalesces queued reader/map zoom gestures and legacy preference changes through a shared worker. Its typed compare-and-set operation checks the captured stored value and revision, so a newer CLI write is not overwritten by an older GUI baseline. Direct compatibility mutations may still perform synchronous I/O.

`MarginPreferencePersistencePolicy.background` remains the default for live and ordinary injected stores. The explicit `.synchronous` policy performs queued preference persistence inline through the same typed contract for disposable snapshot lifetimes. Legacy UserDefaults mirroring is enabled only for the live default store outside headless mode; injected and headless stores do not write process-global preferences. The review view refreshes retention with a background typed read and rejects cancelled, stale-revision or stale-local-edit results.

### Disposable import and snapshot lifetimes

[MarginDocumentIndexingScope.swift](../Sources/MarginCore/MarginDocumentIndexingScope.swift) owns admitted imports and PDF indexing workers. Its default `.deferred` execution policy retains background indexing. `cancelAll()` requests cancellation but is not a barrier. An asynchronous disposable fixture must call `await scope.closeAndJoin(cancelPending: true)` before deleting its database; the join closes new admissions and waits for admitted work to end. Completion proves quiescence, not successful or full-document indexing.

All temporary stores constructed by `HeadlessUISnapshotEngine`, including the empty-library fixture, explicitly use both synchronous lifetime policies before seeding or rendering:

```swift
MarginWorkspaceStore(
    database: fixtureDatabase,
    indexingScope: MarginDocumentIndexingScope(executionPolicy: .synchronous),
    preferencePersistencePolicy: .synchronous
)
```

These are per-store choices. They avoid deferred indexing or queued preference writes outliving the temporary snapshot database without changing normal GUI defaults through a process-wide switch.

## Provider registries

[MarginProviderProtocols.swift](../Sources/MarginCore/MarginProviderProtocols.swift) contains the public contracts. `MarginProviderRegistry<Provider>` protects registration changes with a lock and releases that lock before executing provider code. Re-registering an identifier replaces its value and moves it to the front. Registration, replacement and successful removal advance a monotonic revision and publish `marginProviderRegistryDidChange` after releasing the lock. Named lookup and newest-first selection are distinct policies.

| Capability | Registry | Selection and built-in path |
| --- | --- | --- |
| Document inspection | `MarginProviders.documentFormats` | Newest provider whose `supports(URL)` returns true; Core pre-registers its built-in inspector |
| Review scheduling | `MarginProviders.reviewSchedulers` | Algorithm raw value, then `"default"`, then canonical built-in scheduling |
| Mind-map layout | `MarginProviders.mindMapLayouts` | CLI facade and GUI snapshot construction select the newest provider; no override or the explicit default adapter preserves the builtin path |
| Export | `ExportCoordinator.providers` | Format raw value, then `"default"`, then `"builtin"`, with an immutable built-in fallback |

### Document inspection

`DocumentFormatProvider` receives the file URL, document ID, media directory and page-text extraction limit, and returns typed `DocumentImportMetadata`. `MarginDocumentImportService` uses this contract while retaining persistence and generated-cover cleanup responsibility.

Engine-specific readers can add richer inspection without introducing a Core-to-ReaderEngine dependency. Register such adapters in the appropriate composition root. A successful generic import does not by itself establish richer EPUB pagination, OCR or cover parity across callers.

### Review scheduling

[FSRSv5Scheduler.swift](../Sources/ReviewEngine/Scheduler/FSRSv5Scheduler.swift) owns the existing FSRS and SM-2 implementations. Public `schedule()` is the shared dispatch point used by GUI grading, GUI/CLI four-grade previews, and the CLI facade:

- `applyReview()` schedules, persists the updated card and review log in one transaction, and returns an undo snapshot.
- `previewAllRatings()` calls the same schedule entry for each rating.
- `ReviewEngineServices.scheduleReview()` calls that scheduler and retains its historical minimum-minute `scheduledDays` conversion at the facade boundary.
- `scheduleBuiltin()` bypasses provider lookup. `BuiltinReviewSchedulerProvider` uses this entry so a registered built-in adapter cannot redispatch to itself.

Without a registered override, the scheduler retains its full FSRS/SM-2 configuration. The Core provider contract exposes card, rating, algorithm, time and desired retention; it does not transport every engine-specific parameter. A custom provider owns its scheduling policy, while the engine preserves the caller's duration and derives display metadata from its result.

Example registration using a verified public adapter:

```swift
import MarginCore
import ReviewEngine

MarginProviders.reviewSchedulers.register(
    BuiltinReviewSchedulerProvider(),
    for: ReviewAlgorithm.fsrs.rawValue
)

// Remove only the registration owned by this integration.
MarginProviders.reviewSchedulers.unregister(
    identifier: ReviewAlgorithm.fsrs.rawValue
)
```

An override that needs a built-in fallback must call `scheduleBuiltin()`, not `schedule()`. Shared-registry tests must restore previous registrations.

### Export

[ExportCoordinator.swift](../Sources/ReviewEngine/Exporters/ExportCoordinator.swift) owns a registry of:

```swift
AnyExporterProvider<ExportRequestOptions, ExportExecutionReport>
```

The GUI export action, CLI rich export command and older four-parameter export bridge reach `exportWithReport()`. It forwards the complete `ExportRequestOptions` value to the selected provider, including Markdown, Anki, OPML, PDF, image and package option structures.

`BuiltinExporterProvider` delegates to `exportBuiltinWithReport()`. That entry contains the existing export implementation and does not redispatch through the registry. This preserves typed options and prevents adapter/facade recursion.

```swift
ExportCoordinator.providers.register(
    ExportCoordinator.Provider(BuiltinExporterProvider()),
    for: ExportFormatKind.markdown.rawValue
)
```

This dispatcher resolves named format/default slots; an arbitrary unrelated identifier is not selected. Treat an overridden slot as owned for its registration lifetime, and restore any displaced provider after temporary changes.

### Mind-map layout

`MindMapLayoutStrategy` receives style, nodes and an explicit origin. `MindMapEngineServices.computeLayout` forwards the batch contract for CLI callers. The production GUI `AdvancedMindMapLayoutEngine.buildSnapshot` selects the same registered strategy, supplies a value copy of the visible tree with measured card geometry, and accepts valid returned origins for known IDs. It preserves stored content and measured sizes, retains builtin positions for missing/invalid coordinates, and gives explicit drag overrides precedence. The GUI adaptation to visible child-map/focused scope is deliberate; plugin output is not persisted as a model edit.

`computeBuiltinLayout` and `buildSnapshot(..., useRegisteredLayoutStrategies: false)` bypass registry dispatch. `DefaultMindMapLayoutStrategy` uses this path to avoid recursion. `MindMapInfiniteCanvasNSView` observes layout-registry changes, schedules a weak main-actor refresh and includes the registry revision in its structural digest. This invalidates the next actual snapshot after replacement or removal without requiring an unrelated store edit or a polling timer. It does not turn these checks into a display-frame-rate measurement.

## Production presentation and IPC

`MarginUIPresentationSurface` enumerates the requestable surfaces. `MarginUIPresentationRequest` carries a unique request ID, desired presentation state and optional study/document/node/folder context. Core validates and establishes context; the view owner changes its existing presentation state.

For example, the review root consumes review settings, statistics and export requests by setting its production popover/sheet bindings. Dismiss requests set those same bindings to false. Statistics presentation uses the existing deck-toolbar anchor. IPC handlers do not need to activate an application window.

A queued presentation request is not a rendering acknowledgement. Native view attachment and the owning context still determine whether the surface has appeared.

## Offscreen snapshot architecture

[HeadlessSnapshotModels.swift](../Sources/MarginUI/Polish/HeadlessSnapshotModels.swift) defines renderable scenes. [HeadlessSnapshotSurfaces.swift](../Sources/MarginUI/Polish/HeadlessSnapshotSurfaces.swift) combines production factory metadata with [HeadlessSnapshotNativeCatalog.swift](../Sources/MarginUI/Polish/HeadlessSnapshotNativeCatalog.swift), including availability, production source, presentation sites and limitations.

The V10 source inventory contains 108 renderable main-view/panel/state scenes and 49 unsupported native-presentation families mapped to 74 listed call sites. Families, call sites and rendered scenes count different things. They do not establish a visual acceptance percentage, and catalog registration is not a successful capture.

The renderer uses prohibited application activation and offscreen production content. Surface factories mount the same state-owning library sheets, reader tools, review popovers, export configuration, workspace controls and editors used by the application. For review, `ReviewSnapshotSurface` selects the shared content directly; it bypasses the production root's presentation subscriber and avoids opening native popover windows. The export deck-picker factory requires more than one real deck name, matching the live Anki branch.

`--demo` permits explicit rich-fixture seeding. Ordinary database captures clone the requested data and require the real context needed by the selected surface; missing context is reported as an error instead of inventing records or substituting a placeholder panel.

Inspect the current catalog rather than treating a historical scene count as a contract:

```sh
aexus-margin ui-snapshot --list-scenes --json
aexus-margin ui-snapshot --demo --all-scenes --all-themes --scale 2 --out /tmp/aexus-snapshots --json
```

Reports distinguish point dimensions from pixel dimensions and include per-image geometry, sampled colors and issues. Bounds coordinates are logical view coordinates. Check the emitted image and report together; catalog availability does not mean a scene has passed visual acceptance.

The native inventory includes SwiftUI context-menu families, AppKit menu routes, native `Menu` controls and NSOpenPanel/NSSavePanel paths. Their opened native presentations remain unsupported, are excluded from the renderable sweep and do not produce fabricated screenshots or bounds. Rendering a SwiftUI panel containing a closed native menu does not capture that menu's opened presentation. Export configuration content is likewise distinct from the operating system's save dialog.

Offscreen capture does not establish frontmost-window behavior, hover interaction, drag interaction, operating-system menu appearance, display refresh rate or pixel equivalence with another application. Review's immersive stage intentionally uses fixed dark stage/toolbar tokens across themes; its card surfaces still use the theme palette.

## Validation boundaries

The test suite contains functional workflow, storage, scheduling, exporter, IPC and visual-geometry coverage. `V10ReviewProviderTests` exercises actual shared scheduling dispatch with a marker provider and checks built-in fallback without recursion. `V10LayoutProviderTests` checks the real offscreen NSView snapshot and CLI facade through registration, replacement and removal, including notification-driven refresh without a forced store edit. Run shared-registry checks without parallel mutation and restore registrations.

Keep benchmark scope explicit: layout calculation, viewport queries, production drawing, full-frame work, cold startup and resident memory are different measurements. A component CPU duration or offscreen raster time is not a measured display frame rate. Record final measured results and unresolved limits in the release validation report rather than deriving them from architecture or scene coverage.
