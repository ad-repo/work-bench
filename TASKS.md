# Terminal Tabs

## Kit & dependencies
- [x] SwiftTerm dependency (pinned 1.99.3) in `Package.swift`

## App
- [x] `TerminalTab` model + `DocumentStore` terminal tabs with unified selection
- [x] `TerminalPane` with SwiftTerm `LocalProcessTerminalView`: login shell in the
      selected document's folder (or home), title streaming, restart overlay
- [x] Sessions outlive the SwiftUI view via `TerminalSessionManager`
- [x] Sidebar: terminal rows, "New Terminal" button next to Open File, context menu
- [x] ⌘T New Terminal; ⌘W, next/previous tab include terminals
- [x] Tests for terminal tab lifecycle, selection, fallbacks, cycling and sidebar terminal rows

## Verify
- [ ] `swift build`
- [ ] `swift test`
- [ ] App launches; ⌘T opens a shell in a tab, typing and closing work

# Terminal Tabs Review Follow-ups (issue #7)

- [x] Tests for `canRefreshSelected` (⌘R gate): terminal-visible and terminal-hidden cases
- [x] Tests for the title-streaming contract: `DocumentStore.session(_:)` provider routing and
      `TerminalSession.setTerminalTitle(source:title:)`
- [x] Test for the manager's session reuse and first-callback-wins title streaming
      (`TerminalSessionManager` gained an injectable session-factory seam)
- [x] `session` signatures aligned with the unlabeled-id convention
      (`DocumentStore.session(_ id:)`, `TerminalSessionManager.session(_:onTitleChange:)`)
- [x] `TerminalSession.title` tightened to `private(set)` (assignments flow through
      `setTerminalTitle`)
- [x] Verbose terminal-tab doc comments trimmed to one or two sentences, keeping the invariant
      each records
- [x] Sidebar search placeholder covers terminals ("Search files, labels, or terminals")

## Verify
- [ ] `swift build` (not run: no Swift toolchain in this sandbox — see PR)
- [ ] `swift test` (not run: no Swift toolchain in this sandbox — see PR)

# View Options

## Kit
- [x] Add `MarkdownContentWidth` (comfortable / wide / full)
- [x] `MarkdownCSS.page(for:contentWidth:fontSize:)` override style block
- [x] `MarkdownPage.html(...)` forwards width + font size
- [x] Tests for width/font-size CSS

## App
- [x] Add persisted `ViewOptions` (content width + text size)
- [x] `DocumentStore` renders with options and re-renders on change
- [x] Larger default window size
- [x] View menu: content width, text size, sidebar toggle
- [x] Toolbar view-options menu

## Verify
- [x] `swift build`
- [x] `swift test` (40 tests pass)

# Chat Sidebar

## Kit
- [x] `ChatMarkdown` — Markdown → `AttributedString` for chat replies
- [x] Tests for headings, lists, code fences, quotes, inline emphasis

## Keychain & providers
- [x] `KeychainStore` — add/read/delete generic-password items
- [x] `APIKeyStore` — key metadata + keychain secret, save/remove
- [x] `LLMClient` — streaming SSE chat requests (OpenAI-compatible wire format)
- [x] Move `LLMClient` into a `MarkdownViewerChat` target so it is testable
- [x] Tests: SSE parsing (incl. dropped blank lines), request building, stubbed streaming
- [x] Drop the hardcoded provider list; the chat is one OpenAI-compatible setup (key + base URL + model)

## Chat
- [x] `ChatSettings` — base URL/model/include-document, persisted
- [x] `ChatStore` — per-document conversations, streaming send, stop, clear
- [x] `ChatSidebarView` — full chat UI in the right vertical panel
- [x] `PromptEditor` — multi-line prompt field (Return sends, Shift+Return newline)

## Wiring
- [x] `MainView` — right vertical chat panel (HSplitView) + toolbar/menu toggle
- [x] `SettingsView` — API key section (saves to Keychain) + chat options
- [x] `App` — inject chat stores, View menu toggle

## Verify
- [x] `swift build`
- [x] `swift test` (105 tests pass)
- [x] App launches with the panel and no runtime errors

## Review follow-ups
- [x] Merge consecutive same-role turns so the history stays well-formed (`LLMClient.coalescing`, tested)
- [x] Guard stream mutations by stream identity so a replaced stream cannot corrupt its successor
- [x] Reconcile stored key metadata against the keychain on launch
- [x] Keep the model field editable while empty (empty falls back to the default only when sending)
- [x] Avoid re-parsing the whole transcript on every keystroke/streamed chunk (moved the draft to `ChatDraftStore`, made rows `Equatable`, added `ChatMarkdownCache`)
- [x] Test coverage for `ChatStore` streaming/cancellation and the app stores (inject `UserDefaults` + a `Keychain` protocol)
- [x] Show each reply's own model on the message, not the currently selected one
- [ ] Keychain reads off the main thread (a locked keychain can block the UI)
- [ ] Stop a document's stream when its tab closes; trim very long histories

# Terminal exec-failure overlay

- [x] Route exit codes 126/127 from `processTerminated` to the launch-failure
      overlay (reason + suggestion) instead of the benign "session ended",
      covering shells that pass pre-launch validation but fail at exec
- [x] Tests: an executable script with a missing `#!` interpreter (passes
      validation, fails at exec) reaches the failure state; a shell that
      starts and exits nonzero stays on the normal-exit path; the 126 branch
      is pinned by driving the termination callback directly
- [x] Only classify 126/127 as an exec failure within a short window after
      launch, so a healthy shell the user deliberately leaves via
      `exit 126`/`exit 127` keeps the normal-exit path (clock injectable for
      the tests, which pin both sides of the window)

## Verify
- [ ] `swift build` (not runnable in this sandbox: no macOS toolchain)
- [ ] `swift test` (not runnable in this sandbox: no macOS toolchain)

# PR Review Workflow (issue #4)

## App
- [x] `WorkUnit` model + `PullRequest` URL parsing (GitHub PR URLs, distinct
      invalid-URL error)
- [x] `WorkUnitStore`: git clone + worktree under a managed Application
      Support folder, selection, archive (keeps the worktree) and delete
      (removes it), JSON persistence so reviews survive relaunches
- [x] "New" button in the sidebar with the review workflow first; wizard sheet
      asking for the PR URL and an optional Jira/GitHub issue
- [x] On wizard confirm: PR checked out into a git worktree, terminal opened
      in the worktree, PR opened in the browser
- [x] Nested tab tree in the sidebar: one disclosure group per work unit with
      its terminals nested under it (structure from the reverted bfd6f04,
      without the workspace layer); archived reviews in their own section
- [x] New terminals (sidebar button, ⌘T, unit row +) open in the active work
      unit's worktree; other units' terminals are unaffected
- [x] Review overview in the detail column: PR/issue/worktree facts plus
      open-in-browser, reveal, new-terminal, archive and delete (confirmed)
      actions

## Verify
- [ ] `swift build` (not run: no Swift toolchain in this sandbox — see PR)
- [ ] `swift test` (not run: no Swift toolchain in this sandbox — see PR)

# In-App Browser Tabs (issue #17)

## App
- [x] `BrowserTab` model (url, title, workUnitID) + `BrowserSession` holding a
      JavaScript-enabled `WKWebView` (kept separate from the Markdown web view,
      which stays script-free), with title/address/history streamed into the pane
- [x] `DocumentStore` browser tabs: open/select/close, session cache behind an
      injectable factory seam, title streaming, tab cycling and ⌘W/⌘R rules
      alongside terminals
- [x] Nest context menu: New Markdown in Worktree (creates the next free
      "Untitled.md" in the worktree, opens it nested under the unit) and New
      Browser in Worktree (opens the unit's PR page, nested under the unit)
- [x] Documents gained a `workUnitID` so nested docs exist; link clicks from a
      nested doc open an in-app browser tab under the same unit, top-level from
      an unnested doc, and non-web links still go to the system handler
      (`MarkdownWebView` routes external links through an injected seam)
- [x] Sidebar: browser rows (top-level and nested under units), nested document
      rows, search matching by title or address, context menu entries
- [x] Review delete closes the unit's browsers and documents too, matching the
      terminal handling
- [x] Tests: browser lifecycle/selection/fallbacks, nesting rules for links,
      new-markdown creation and failure, cycling, session reuse and title
      streaming, sidebar row ids and search, selection-precedence coverage
- [x] Review fixes (PR #21, medium findings): the last-document fallback in
      `close(_:)`/`closeAllDocuments()` no longer displaces a visible browser
      with a terminal; `BrowserSession` publishes a `loadError` via its
      `WKNavigationDelegate` (cleared on commit, cancellations ignored) and
      `BrowserPane` shows a distinct plain-language failure message with a
      retry

## Verify
- [ ] `swift build` (not run: no Swift toolchain in this sandbox — see PR)
- [ ] `swift test` (not run: no Swift toolchain in this sandbox — see PR)

# Review finding policy (issue #18)

- [x] AGENTS.md "Review finding policy" section: fix high/medium findings in
      the first fix iteration, record low/nit findings as disagreements citing
      the policy (overridable by an explicit `/fs-fix` instruction), defer
      accumulated lows to the dormant archive issue (#16), cross-reference
      upstream fullsend-ai/agents#1141 and fullsend-ai/agents#1760

## Verify
- [ ] `swift build` (not run: no Swift toolchain in this sandbox — docs-only
      change, no source files touched, see PR)
- [ ] `swift test` (not run: no Swift toolchain in this sandbox — docs-only
      change, no source files touched, see PR)

# Review finding policy durability (issue #20)

- [x] AGENTS.md "Review finding policy": low-severity findings that are
      objective, verifiable defects in lines the PR itself introduces
      (broken references, incorrect facts, malformed syntax) are fixed in
      the first fix iteration regardless of severity; the low-deferral
      default applies to preference-dependent nitpicks and findings on
      pre-existing code
- [x] Deferral executor: when recording low findings as disagreements, the
      fix agent appends them to the dormant archive issue (#16) in the same
      iteration (short bulleted list with file:line and the finding text)
- [x] Fix the two bare issue-number shorthands (AGENTS.md and TASKS.md)
      to the upstream form fullsend-ai/agents#1760

## Verify
- [ ] `swift build` (not run: no Swift toolchain in this sandbox — docs-only
      change, no source files touched, see PR)
- [ ] `swift test` (not run: no Swift toolchain in this sandbox — docs-only
      change, no source files touched, see PR)

# macOS CI (issue #8, follow-ups in issue #13)

- [x] `.github/workflows/ci.yaml`: build-and-test job on macos-26, top-level
      `permissions: contents: read`, `persist-credentials: false` on checkout
- [x] Deterministic Xcode selection: pick the bundle reporting the highest
      toolchain version from its `version.plist` (the unversioned default
      `Xcode.app` can never win a lexicographic name sort), then assert the
      selected toolchain's Swift version covers SwiftTerm's
      swift-tools-version (6.2) so a wrong pick fails with a clear message
- [x] AGENTS.md "Verify before you finish" cites CI as the verification
      evidence when the sandbox lacks a Swift toolchain
- [x] AGENTS.md review-finding policy: a bare `/fs-fix` with no further
      instruction follows the section's defaults, not the explicit-ask
      override

## Verify
- [x] `swift build` (run in the authoring sandbox: clean build; no source
      files touched by this change)
- [x] `swift test` (run in the authoring sandbox: 156 tests, 21 suites,
      all targets green)
- [ ] CI on this PR stays green (the new Xcode-selection and version-assert
      steps run for the first time here)

# New Work: Clone or Pull Request

- [x] Define a work-origin model that parses a repository URL or a GitHub PR
      URL and carries the kind, source URL, clone URL and sidebar title
- [x] Generalize `WorkUnit` and persistence to represent both clone and PR
      units, decoding existing PR-only records without migration
- [x] Add a store creation path that clones into a managed worktree for both
      kinds (PR also fetches its head) and selects/persists the new unit
- [x] Replace the sidebar New menu's single PR entry with Clone Repository…
      and Review Pull Request… entries backed by one mode-aware sheet
- [x] Open a terminal in the new unit's worktree for both flows; keep the PR
      opening its page in the browser
- [x] Update the sidebar and overview to label clone units as repositories
      instead of pull requests
- [x] Tests: clone/PR parsing, both creation paths, invalid input, git
      failure cleanup, and legacy-record decoding
- [x] Update `TASKS.md` and run `swift build` / `swift test`

# Worktree File Browser Tabs

- [x] Add `FileBrowserTab`, `FileEntry` and a `FileBrowserSession` that owns
      directory navigation, selection, search and hidden-file state
- [x] Add file-browser lifecycle to `DocumentStore`: open/select/close,
      nested-unit lookup, session cache, and opening selected files into the
      tab's work unit
- [x] Make New open a file-browser tab beside the terminal while leaving the
      terminal focused, and add browse actions to the work-unit overview and
      context menu
- [x] Add `FileBrowserPane` with folder navigation, search, hidden-file
      toggle, double-click open/navigate and multi-file Open Selected
- [x] Wire file browsers into sidebar rows/search, detail-column precedence,
      selection coordinator, ⌘W/⌘R labels, close fallbacks and tab cycling
- [x] Tests: lifecycle/selection/nesting, directory navigation and filtering,
      nested file opening, sidebar rows/search, cycling and New workflow
- [x] Update `TASKS.md` and run `swift build` / `swift test`

# Worktree Context Menu Placement

- [x] Move Browse Worktree next to Reveal Worktree in Finder in the work-unit
      context menu
- [x] Update `TASKS.md` and run `swift build` / `swift test`

# Full Artifact Persistence

- [x] Add backward-compatible snapshot models for terminal, web-browser and
      file-browser tabs plus the visible-tab selection
- [x] Capture every nested artifact and current pane state in saved views and
      session save
- [x] Restore every artifact and the selection from saved views and session
      restore, keeping existing terminal shells running
- [x] Allow saving a view when only pane tabs are open and update the menu's
      count/gating
- [x] Tests: saved-view round-trip, nesting and selection, session round-trip,
      legacy compatibility and live-terminal preservation
- [x] Update `TASKS.md`, run `swift build` / `swift test`, and rebuild the
      `dist` app bundle

# Worktree Markdown Restore

- [x] Add regression tests that create a Markdown file in a work unit, save a
      view/session, restore, and assert the nested tab returns
- [x] Add a failing test showing a newly created Markdown tab must be written
      to the relaunch session immediately, not only on app termination
- [x] Inject the session defaults into `DocumentStore` and persist session
      state whenever documents, panes or selection change
- [x] Verify legacy views and pane-only views still restore correctly
- [x] Run `swift build` / `swift test` and rebuild the `dist` app bundle

# Markdown And Text Editing

- [x] Add working-copy/dirty state and editor mode to documents, plus store
      actions for editing, saving, reverting and dirty-safe reload
- [x] Add a source/preview toggle, editable source view, dirty header, save
      button and Cmd+S/Revert commands
- [x] Show unsaved state in sidebar rows and confirm before closing or
      reverting a dirty document
- [x] Tests: Markdown and text save round-trips, dirty tracking, live preview,
      external-change protection, save failure and dirty-close confirmation
- [x] Update `TASKS.md`, run `swift build` / `swift test`, and rebuild the
      `dist` app bundle

# Remove View Mode Label

- [x] Hide the visible View mode picker title while keeping the segmented
      control and its accessibility label
- [x] Run `swift build` / `swift test` and rebuild the `dist` app bundle

# Distinct Worktree Pane Titles

- [x] Give worktree file browsers the title “Worktree Files” and worktree
      terminals the fixed title “Worktree Console” when opened from the New
      flow, work-unit context menu, overview, or ⌘T
- [x] Preserve the fixed Console title through shell title updates and saved
      view/session restore
- [x] Add tests for the two titles and for Console title persistence
- [x] Update `TASKS.md`, run `swift build` / `swift test`, and rebuild the
      `dist` app bundle

# Nestable Group Discuss

- [x] Add document/work-unit chat scope and context models; let `ChatStore`
      keep separate conversations per scope without breaking document chats
- [x] Add bounded worktree file access: index text files and attach files a
      prompt names, alongside the open documents already used as context
- [x] Add group Discuss selection to `DocumentStore` and saved-view/session
      state, clearing it when a document or pane is selected
- [x] Add a Discuss row inside each work-unit disclosure group and wire its
      sidebar selection/visibility
- [x] Scope `ChatSidebarView` and `MainView` to the selected group while
      showing the group overview in the detail column
- [x] Tests: scope separation, worktree file access, nested row/selection and
      persistence
- [x] Persist group chat transcripts by work-unit ID across relaunch, with
      isolated storage in tests
- [x] Update `TASKS.md`, run `swift build` / `swift test`, and rebuild the
      `dist` app bundle

# Persist All Chat Conversations

- [x] Persist document conversations alongside group conversations
- [x] Restore both conversation kinds on launch
- [x] Add a document-chat relaunch/clear test
- [x] Run `swift build` / `swift test` and rebuild the signed app bundle

# Empty Group Add Actions

- [x] Add store paths for adding files to a chosen group, creating a named
      Markdown file at a chosen location, and opening a terminal in a group
- [x] Add a reusable group "add" menu with files, Markdown, browser, terminal
      and folder-browser actions
- [x] Wire the add actions into the empty-group context menu and overview
- [x] Keep a terminal added to an empty group from taking the fixed
      “Worktree Console” title
- [x] Tests: named Markdown creation, group terminal nesting, and adding files
      to a chosen group
- [x] Run `swift build` / `swift test` and rebuild the signed `dist` app bundle

# Empty Nesting Groups

- [x] Add a group work-unit kind with optional source/worktree and persisted
      label IDs, decoding existing records without migration
- [x] Add store operations to create, rename, label and delete empty groups
      without touching the filesystem
- [x] Let open documents move between groups/top level, including drops of
      file URLs onto group rows
- [x] Add a New Empty Group sheet and sidebar entry
- [x] Show group labels, label menus and drag/drop targets in the sidebar, and
      include group labels in search
- [x] Make the overview, pane actions and group chat work without a worktree;
      deleting a group unnests its documents instead of closing them
- [x] Tests: group creation/persistence, document moves, label persistence,
      sidebar identities/search and group-safe overview state
- [x] Update `TASKS.md`, run `swift build` / `swift test`, and rebuild the
      `dist` app bundle

# Scoped Console Paths

- [x] Fix the terminal path rule: a worktree URL belongs only to the nest that
      opened it; a standalone console with no URL opens in the user's home
- [x] Remove the selected-document folder fallback from plain new terminals,
      group terminals and the new-terminal help text
- [x] Update existing terminal tests and add regressions for document/worktree
      path leakage and the home default
- [x] Run `swift build` / `swift test` and rebuild the signed `dist` app bundle

# Browser URL Input

- [x] Add an editable address field with Return/Go navigation to the browser
      pane header
- [x] Normalize bare domains to https, allow only http/https and show an
      invalid-address error
- [x] Add tests for valid, bare-domain and rejected URL input
- [x] Run `swift build` / `swift test` and rebuild the signed `dist` app bundle

# Single Nest Context Menu

- [x] Replace the separate empty-group and work-unit context-menu builders
      with one menu that adapts to the nest's capabilities
- [x] Keep add, labels, worktree utilities, archive and delete actions in that
      one menu without showing worktree-only actions for empty groups
- [x] Add or update sidebar tests for the unified nest menu
- [x] Run `swift build` / `swift test` and rebuild the signed `dist` app bundle

# View Switch Recovery

- [x] Snapshot the tabs a view load replaces into an in-memory one-step
      history, reusing the saved-view snapshot format
- [x] Let every load refresh that snapshot so restore toggles between the last
      two arrangements
- [x] Route restore through the dirty-document confirmation
- [x] Add **Tabs → Restore Previous View** and a sidebar undo button that
      appears only while a restore is available
- [x] Tests: restore documents, nesting, colors, panes and visible tab;
      toggle back; no-op without history; dirty-edit confirmation

## Verify

- `swift build` — passes (one pre-existing `DocumentStore.swift:127`
  main-actor warning).
- `swift test` — 212 tests in 23 suites pass.
- Manual: open a few tabs, load a saved view, then use **Tabs → Restore
  Previous View** or the sidebar undo button; the replaced arrangement comes
  back, and the command switches back if used again.

# Sidebar Tab Colors

- [x] Add optional `colorHex` to documents, terminals, web browsers, file
      browsers and work units, with backward-compatible decoding
- [x] Persist colors through saved views, session snapshots and work-unit
      records
- [x] Add store actions to set or clear a color for each tab kind and group
- [x] Put a small clickable color circle on each tab, group and Discuss row,
      opening a palette plus the system color picker
- [x] Paint the tab row itself — background wash and icon tint — rather than
      previewing the color in the button
- [x] Make a nest's color cover every tab inside it while the nest has one;
      per-tab color controls return when the nest color is cleared
- [x] Tests: model round-trips, saved-view/session colors, group persistence,
      sidebar mapping and nest-wide color inheritance
- [x] Run `swift build` / `swift test` and rebuild the signed `dist` app bundle

## Verify

- `swift build` — passes (one pre-existing `DocumentStore.swift:127`
  main-actor warning).
- `swift test` — 208 tests in 22 suites pass.
- Manual: each document, terminal, browser, file-browser, group and Discuss
  row shows a small hollow circle; click it, pick a palette swatch or a custom
  color, and the row's background and icon tint. Applying a color to a group
  tints every row in its nest; nested tabs' individual color controls hide
  while the nest owns the color and return after **No Color**. Group colors
  survive relaunch; tab colors survive saved views and session restore.

# Group Chat URL Fetching

- [x] Drop the in-progress DOM text capture and keep only each nested browser's
      title and current URL as context metadata
- [x] Extend `LLMClient` with an OpenAI-compatible `fetch_url` tool: bounded
      HTML-to-text fetching, exact allowlist enforcement, redirect checks, and
      tool-result continuation of the streamed reply
- [x] Pass only the group's browser URLs into `LLMClient.Request` and tell the
      model which pages it may fetch; document chats get no fetch tool
- [x] Update the group Discuss context copy to describe browser URL fetching
- [x] Add tests for tool request bodies, streamed tool calls, allowlist
      rejection, fetch-and-continue replies, and nest scoping
- [x] Restore the bounded SSE fragment accumulator after the tool-call parser rewrite
- [x] Cap fetched bytes while streaming the response instead of buffering an
      unknown-length page
- [x] Ignore URL fragments when matching a tool-call URL to the allowlist
- [x] Keep reply text streaming incrementally while tool-call fragments accumulate
- [x] Run `swift build` / `swift test` and rebuild the signed `dist` app bundle

# Editable Tab and Group Titles

- [x] Add a custom display title to documents, terminals, web browsers and
      file browsers, falling back to the derived name when unset
- [x] Add store actions to rename each tab kind; blank input clears the tab
      back to its derived name, while a group rename ignores blank input
- [x] Keep shell- and page-reported titles updating underneath a custom tab
      name so clearing the name shows the latest reported title
- [x] Add a shared inline title editor to the sidebar: double-click a title,
      Return commits, Escape cancels, clicking away commits
- [x] Replace the group-only Rename alert with a **Rename…** context-menu item
      that opens the same inline editor on every renameable row
- [x] Persist custom titles through saved views, session restore and pane
      snapshots, with legacy snapshots still decoding
- [x] Tests: rename/clear on every kind, reported-title updates, routing,
      persistence, and legacy decoding
- [x] Run `swift build` / `swift test`

## Verify

- `swift build` — passes (the pre-existing `DocumentStore.swift:131`
  main-actor warning remains).
- `swift test` — 224 tests in 24 suites pass.
- Manual: double-click any document, terminal, browser, file-browser or group
  title, type a name and press Return; Escape leaves the old name. A renamed
  terminal keeps its name as the shell reports new titles, and clearing the
  name restores the reported title. Names survive a relaunch as well as a
  saved-view round trip.

# Discuss API Key Regression

- [x] Reproduce the failure in the running app: saved key is visible, but a
      group Discuss send returns OpenAI’s missing-Authorization error
- [x] Add a regression test that a saved key reaches both document and group
      Discuss requests
- [x] Instrument the app-only send path to confirm the Keychain secret is read
      and attached to `LLMClient.Request.apiKey`
- [x] Capture the outgoing request against a local endpoint; the Bearer header
      is present, so the failure came from the long-running stale app process
- [x] Rebuild and relaunch the signed `dist` app bundle; the same saved key now
      works for Discuss
- [x] Update `TASKS.md`, run `swift build` / `swift test`, rebuild the signed
      `dist` app bundle, and confirm the relaunched app uses it; the user
      confirmed Discuss works again

# Themed Chrome

- [x] `ThemeChrome` view helper: translucent washes, bar washes, hairlines and
      accent derived from the selected `ColorTheme`, falling back to stock
      system chrome when no theme is selected
- [x] `ThemedDivider` replaces plain `Divider`s in the document column, sidebar
      and chat panel so the chrome's lines match the reading pane
- [x] Sidebar column and bottom bar tinted with the theme wash/bar wash
- [x] Document header bar wash; chat panel header/transcript/composer washes
      and accent icon
- [x] Empty state tinted with the theme wash
- [x] Chrome cross-fades (0.2 s ease) when the theme cycles
- [x] Tests: stock fallback with no theme, each chrome color carrying its
      theme palette entry at the expected strength, and every catalog theme
      deriving resolvable colors
- [x] Run `swift build` / `swift test`

## Verify

- `swift build` — passes (the pre-existing `DocumentStore.swift:131`
  main-actor warning remains).
- `swift test` — 231 tests in 25 suites pass.
- Manual: cycle the theme with the floating paintbrush button — the sidebar,
  document header, chat panel and dividers pick up the theme's colors and
  cross-fade; with the theme reset to follow the system, the chrome is stock.

# Sidebar Bottom Bar Layout

- [x] The four tab actions (New, Open File…, New Terminal, Save View) sit in
      two rows of two equal-width, leading-aligned cells so the columns line up
      instead of mixing hugging and stretching buttons
- [x] The saved-view utilities (restore previous view, saved-views menu) moved
      to their own right-aligned row, shown only when either is available
- [x] Run `swift build` / `swift test`

## Verify

- `swift build` — passes (the pre-existing `DocumentStore.swift:131`
  main-actor warning remains).
- `swift test` — 231 tests in 25 suites pass.
- Manual: the bottom-left bar shows a tidy 2×2 grid of actions; the restore
  and bookmark icons sit right-aligned beneath it and disappear when no saved
  view can be restored or listed.

# Color Theme Picker in View Options

- [x] Theme selection moved from the floating paintbrush button — which only
      appeared over a document in preview mode — into the View Options menu
      next to the text-size controls, so it is reachable from every pane
- [x] The picker lists every catalog theme with an accent swatch, plus a
      "Match System" entry that returns to the system light/dark look (the
      cycle button had no way back once a theme was chosen)
- [x] Swatches are real `CGImage` circles drawn in sRGB with a hairline ring —
      menus render template icons without color, so symbol icons showed no
      color; a test checks the swatch's raw pixels against the theme accent
- [x] Removed the floating `ThemeCycleButton` and the now-unused
      `ViewOptions.nextTheme`/`cycleTheme()` cycling API
- [x] Run `swift build` / `swift test`

## Verify

- `swift build` — passes (the pre-existing `DocumentStore.swift:131`
  main-actor warning remains).
- `swift test` — 232 tests in 25 suites pass.
- Manual: open the `textformat.size` toolbar menu — Color Theme sits under the
  text-size buttons; picking a theme retints the chrome, and "Match System"
  resets it.

# Sidebar Ghost Row Fix

- [x] The sidebar bottom bar moved from a `safeAreaInset` overlay to a plain
      element below the list, with a themed divider between them. The overlay
      left stale "ghost" copies of the list's last row floating above the bar
      (a browser nested in a group rendered twice, the copy uncloseable) when
      the bar's height changed; as a normal element the list relayouts through
      the standard frame path
- [x] Run `swift build` / `swift test`

## Verify

- `swift build` — passes (the pre-existing `DocumentStore.swift:131`
  main-actor warning remains).
- `swift test` — 232 tests in 25 suites pass.
- Manual: with two expanded groups whose last item is a browser, switching
  saved views (which toggles the utilities row) no longer leaves a floating
  ghost of the browser row above the bottom bar.

# New Menu, Nested Groups, Source Editor Fix

- [x] The sidebar New menu now holds every creation action — clone repository,
      review pull request, terminal, web browser, file browser, markdown file
      and empty group — and the standalone New Terminal button is gone; Save
      View and the saved-view utilities share the second bar row
- [x] New items open at the level the highlighted sidebar row sits in: inside
      the highlighted group (or the group owning the highlighted tab), or at
      the top level with no group highlighted (`highlightedWorkUnit`)
- [x] Groups can nest inside groups: `WorkUnit.parentID` persists, the sidebar
      renders the tree recursively, New Empty Group nests inside the
      highlighted group, deleting a group moves its children and documents up
      to its parent, and a group whose parent is gone or archived falls back
      to the top level
- [x] A nest color now covers tabs in nested groups too: `nestColorHex(for:)`
      walks ancestors, and rows inside a colored ancestor cannot set their own
- [x] The tab-creation flows moved into `NewTabActions`, shared by the New
      menu and a group's Add submenu instead of two implementations
- [x] The markdown source editor is a plain `NSTextView` wrapper that replaces
      the text only when it differs from what is on screen — SwiftUI's
      `TextEditor` reset its cursor to the end on every store update mid-typing,
      which made mid-line edits impossible
- [x] Run `swift build` / `swift test`

## Verify

- `swift build` — passes (the pre-existing `DocumentStore.swift:131`
  main-actor warning remains).
- `swift test` — 237 tests in 26 suites pass.
- Manual: the bottom-left New menu lists all six items plus New Empty Group;
  there is no separate New Terminal link. Highlighting a group (or a tab in
  it) and choosing New Terminal/Markdown File nests the new tab in that group;
  with a top-level tab highlighted they open at the top level. Highlighting a
  group and creating an empty group nests it inside. In a source tab, typing
  and editing mid-line keeps the cursor where it is.

# Group Context Menu Uses the New Menu

- [x] An empty group's right-click menu offers the same items as the
      bottom-left New menu — clone repository, review pull request, terminal,
      web browser, file browser, markdown file and new empty group — replacing
      the old "Add to Group" submenu; every item opens inside that group
- [x] The menu contents live in one shared `NewMenuItems` view used by both
      the New button and the group context menu, with the sheet presentations
      passed in as closures from the sidebar
- [x] Clone and review units can now nest inside a group
      (`createReview`/`createClone`/`createUnit` take a `parentID`), so the
      wizard's caption says where the unit will land; the bottom-bar New menu
      passes the highlighted group the same way
- [x] Run `swift build` / `swift test`

## Verify

- `swift build` — passes (the pre-existing `DocumentStore.swift:131`
  main-actor warning remains).
- `swift test` — 239 tests in 26 suites pass.
- Manual: right-click an empty group — the menu shows the same items as the
  New button; Clone Repository… from there nests the new work unit inside the
  group, and New Empty Group… nests a group inside it.

# Whole-UI Color Theme

- [x] A selected theme now paints the whole UI with its coordinated palette
      instead of translucent washes over grey system chrome:
      `ThemeChrome` derives opaque surfaces (theme background for panels,
      theme surface for bars and field fills, theme border for dividers) and
      a chrome text color (theme foreground) alongside the existing accent
- [x] `.themedChrome()` applies the theme's text color across a chrome
      container, so labels and derived secondary/tertiary styles follow the
      palette; grey `Color.secondary` icon fallbacks switched to the
      hierarchical `.secondary` style so they derive too
- [x] Applied to every chrome surface: sidebar (list material hidden while
      themed), chat panel (header, transcript, composer), document header and
      empty state, review overview, file browser (list fill hidden while
      themed), terminal and browser header bars
- [x] The source editor's `NSTextView` paints its background, text, insertion
      point and selection in theme colors; the window's color scheme follows
      the theme's lightness so native controls (menus, pickers, fields,
      scrollbars) harmonize
- [x] Sheets reset the foreground style — they render on stock backgrounds
- [x] The picker's no-theme entry is labeled "Default (No Color)" and remains
      the stock, grey-free-of-theme default
- [x] `ThemeChromeTests` updated for the opaque palette (surface, bar surface,
      hairline, accent, text, field fill; new tests for text and field fill)

## Verify

- `swift build` — passes (the pre-existing `DocumentStore.swift:131`
  main-actor warning remains).
- `swift test` — 241 tests in 26 suites pass.
- Manual: pick a dark theme (e.g. Miami Vice) and a light one (e.g. Sky
  Blue) — sidebar, chat panel, headers, detail panes and the source editor
  all take the theme's colors with no grey chrome left; "Default (No
  Color)" restores the stock system look, and sheets stay readable in both.

# Muted Theme Catalog

- [x] Replaced the dark, saturated neon/candy catalog with 10 muted,
      low-saturation palettes: 8 soft light tints (Sand, Sage, Mist,
      Rosewater, Lilac, Clay, Sea Glass, Oat) and 2 gentle dark themes for
      night work (Dusk, Espresso) — light themes first in the menu
- [x] Each palette keeps the coordinated six-color structure (background,
      foreground, muted foreground, surface, border, accent) so the whole-UI
      theming picks up soft, matching colors
- [x] A persisted theme index outside the new catalog falls back to
      "Default (No Color)" (`ViewOptions.loadThemeIndex` already drops it)
- [x] Catalog tests updated for the new size, ids and palettes

## Verify

- `swift build` — passes (the pre-existing `DocumentStore.swift:131`
  main-actor warning remains).
- `swift test` — 241 tests in 26 suites pass.
- Manual: the theme menu lists the light muted themes first; picking one
  gives the whole UI a soft tinted look, and Dusk/Espresso give a muted
  dark alternative. A previously selected out-of-range theme (e.g. the old
  index 21) starts the app back at Default (No Color).

# Rename to work-bench

- [x] SwiftPM executable target `MarkdownViewer` → `WorkBench` (package
      name, product, `Sources/WorkBench/`, `Tests/WorkBenchAppTests/` and
      its `@testable import WorkBench`); `MarkdownViewerKit` and
      `MarkdownViewerChat` keep their names
- [x] `@main` struct → `WorkBenchApp`; window title → "work-bench"
- [x] `Resources/Info.plist`: CFBundleName/DisplayName "work-bench",
      CFBundleExecutable "WorkBench", bundle id `com.mdtabs.work-bench`
- [x] `scripts/make-app.sh` / `make-dmg.sh` build `work-bench.app` from the
      `WorkBench` product; AGENTS.md target names updated
- [x] Stale `.build/out/Products/Debug/MarkdownViewer` removed; dev runs now
      use `.build/out/Products/Debug/WorkBench`

## Verify

- `swift build` — passes (the pre-existing `DocumentStore.swift:131`
  main-actor warning remains).
- `swift test` — all three bundles pass (241 app + 62 kit + 27 chat tests).
- Manual: the app launches from `.build/out/Products/Debug/WorkBench` with
  the window titled "work-bench"; `scripts/make-app.sh` produces
  `dist/work-bench.app`. Note the renamed bundle id and executable mean
  previously saved preferences under the old names are not picked up.

# Post-Union MainView Structure and Alert-Cancel Coverage Restore

- [x] Restore the broken-up `MainView.body` structure from #32
      (navigationRoot / toolbarContent / terminalAlerts /
      documentAlerts / savedViewAlert): #34's rename landed the union's
      single-chain MainView, which re-triggered the issue #30
      type-check timeout and left main's CI red
- [x] Restore the alert-cancel regression test (close, revert, reload,
      saved view) that #34's tree dropped from DocumentEditingTests
- [x] Restore the "keep SwiftUI body expressions small" AGENTS.md rule
      that #34's AGENTS.md edit dropped
- [x] Run `swift build` / `swift test`

## Verify

- `swift build` — passes.
- `swift test` — 331 tests pass across all three targets
  (242 app / 26 suites, 62 kit / 6, 27 chat / 5).
- CI `build-and-test` on this branch is green where main is red.

# Group Archives

Archive a group and everything nested in it into one compressed file, browse
the archives, and restore one back into the sidebar.

Decisions: replaces the old soft "Archive Review" (one meaning of archive);
documents outside the worktree are bundled as copies and written back on
restore only when the original is missing; git groups archive their whole
unit folder (clone + worktree) for an exact restore.

## Models
- [x] `GroupArchive` manifest: the group subtree's `WorkUnit` records, a
      `SavedView` of their tabs (documents, terminals, browsers, file
      browsers), their Discuss conversations, and size/date metadata
- [x] `ArchiveStore` (Models/): owns `Archives/` — `<id>.tar.gz` payload
      (worktree folders + manifest) beside a `<id>.json` sidecar the browser
      lists without unpacking; tar runs off the main actor through an
      injectable runner (like `GitRunner`)
- [x] `WorkUnitStore`: subtree lookup, remove a subtree's records and
      managed folders, re-add restored records (top level if the old parent
      is gone)
- [x] `DocumentStore`: snapshot the tabs in a set of groups, close them,
      and add them back from a snapshot (reusing the saved-view restore
      helpers)
- [x] `ChatStore`: export / remove / import conversations by key
- [x] Archive every discussion in the subtree: each group's Discuss thread
      and each nested document's (keyed by path); the browser lists both
- [x] Archiving refuses while a document in the group has unsaved edits
- [x] Restore extracts to staging first, refuses if a target folder already
      exists, and only deletes the archive after everything is back

- [x] Remove the soft archive (`archivedAt`, archive/unarchive, the
      "Archived Work Units" section); old records decode as active groups
- [x] Bundle copies of documents outside the subtree's worktrees; restore
      writes one back only when its path is missing

## Views
- [x] "Archive Group…" in the group context menu, with a confirmation that
      says shells end and worktrees leave the disk
- [x] Archives browser (window from the menu bar + sidebar entry): list with
      title, date, size and counts; contents tree of the selected archive;
      Restore, Reveal in Finder, Delete… (confirmed)
- [x] Busy state while compressing/extracting; failures shown with git/tar's
      reason

## Tests
- [x] Round trip with real tar: records, worktree files, tabs and chats come
      back; the archive is removed
- [x] Unsaved documents block archiving
- [x] Restore conflict keeps the archive and changes nothing
- [x] Restored group whose parent is gone lands at the top level
- [x] Archives listed from sidecars on init; delete removes both files

## Verify
- [x] `swift build` (only the pre-existing `DocumentStore.swift:131` warning)
- [x] `swift test` — 339 tests pass (250 app / 27 suites, 62 kit, 27 chat)
- [x] A real clone + worktree with an uncommitted change survives the
      tar round trip (`git status` and `git worktree list` intact)
- [ ] Manual: archive a group, browse it, restore it (not run: the dev
      build shares the real Application Support data)

# Untitled Items: Group Base Folders, Issue Links, Discuss Tool Fallback

The four items in `Untitled.md`. Item 1 is already shipped: archiving a group
removes it and its nested tabs from the sidebar, and the Archives window is
reachable from the Window menu (⇧⌘A) and the sidebar's archive button. No
change needed; the rest are implemented here.

## Group base folders and issue links
- [x] `WorkUnit`: optional `baseFolderPath` + issue link on empty groups,
      backward-compatible decoding, and a `browsingRootURL` that prefers an
      existing base folder, then the worktree
- [x] `WorkUnitStore`: `createGroup` records the issue link and base folder;
      `setBaseFolder` changes or clears one and persists
- [x] New Empty Group sheet: optional Jira/GitHub issue field, base folder
      chooser, and a "create a folder for this group" option that makes a
      managed folder under Reviews like a clone's worktree
- [x] `WorkUnitStore.createGroupFolder` makes that managed folder and returns
      its path; deleting the group leaves the folder on disk
- [x] New tabs opened with a group start in its base folder: terminal, file
      browser, new Markdown, and the Open Files panel (`NewTabActions`, ⌘T and
      the group Add menu)
- [x] Sidebar nest menu and group overview: set/clear the base folder, reveal
      it, and show the issue link and base folder on the overview
- [x] Tests: decoding, create/change/clear, managed folder creation, browsing
      root precedence, and the group tab actions using the base folder

## Group archives
- [x] Archived groups stay out of the tab list; the Archives window (Window
      menu, ⇧⌘A, sidebar archive button) is the only place to browse them
- [x] Added an explicit **Unarchive** action to the Archives window: the
      detail button and each row's context menu restore the group, its tabs
      and its transcripts

## Group Discuss without tool-call support
- [x] `ChatSettings.groupPageFetching` (default on) and a Settings toggle, so
      models that reject tools can be used with group Discuss
- [x] Group requests only advertise `fetch_url` when page fetching is enabled;
      the prompt only tells the model to call it when the tool is sent
- [x] `LLMClient` retries once without tools when the endpoint rejects them and
      reports the rejection, so the first group message still succeeds and
      later messages skip the tool
- [x] Tests: enabled/disabled request shape and prompt copy, the retry without
      tools, and the rejection callback

## Verify
- [x] `swift build` — passes (only the pre-existing `DocumentStore.swift:131`
      main-actor warning)
- [x] `swift test` — 352 tests pass (261 app / 28 suites, 62 kit, 29 chat)
- [ ] Manual: create a group with an issue link and a created folder, add a
      terminal/file browser/Markdown tab and confirm they open there; change
      and clear the folder from the sidebar menu and overview; unarchive a
      group from the Archives window; send a group Discuss message against a
      model that rejects tools and confirm it answers without the fetch tool
      (not run: the dev build shares the real Application Support data)
# Archive relocation

Restore an archive made anywhere — another machine, or this one after its
reviews folder moved — so everything lands under the local folders instead
of staying pointed at the absolute paths the archive recorded.

## Model
- [x] `GroupArchive.relocated(toReviewsFolder:)`: pin down the archived
      reviews folder from a unit's absolute worktree path plus its stored
      relative folder, then re-base unit worktrees, tab paths (documents,
      terminals, file browsers, the saved selection), document conversation
      keys and bundled-file targets onto the local one
- [x] Documents kept outside the reviews tree re-base onto the current home
      folder when the archived reviews folder sits under `/Users/<name>` or
      `/home/<name>`; other outside paths keep their recorded location.
      Ids (`workunit:` keys, tab work-unit ids) are never rewritten
- [x] A unit's base folder (PR #3's `baseFolderPath`) is carried through a
      re-based restore and moves with the same prefix rules
- [x] Restore re-bases in memory only; the archive on disk keeps the paths
      it was made with, so it stays restorable anywhere
- [x] `git worktree repair <new path>` after each restored folder
      best-effort, so a relocated worktree's git keeps working. Plain
      `git worktree repair` with no path finds nothing — the old
      registered location is gone — so the new path must be passed

## Tests
- [x] Restore into a store whose reviews folder has a different absolute
      path: worktree, tab and transcript keys re-based; the outside
      document without a derivable home keeps its recorded path; repair
      runs with the worktree's new path; nothing lands at the old location
- [x] Pure re-basing of a hand-built `/Users/sam` archive onto the current
      home, including untouched `/opt` paths and `workunit:` keys
- [x] An archive already matching the local reviews folder — and one of
      empty groups only — is returned unchanged

## Verify
- [x] `swift build` (only the pre-existing `DocumentStore.swift:131` warning)
- [x] `swift test` — 342 tests pass (253 app, 62 kit, 27 chat)
- [x] A real clone + worktree, tar-moved to a different reviews folder and
      repaired, works at its new location (`git status` inside the moved
      worktree; `git worktree list` names the new path)

# OpenCode handoff

Carry the OpenCode sessions that ran in a group's worktrees into its archive,
as files a later agent reads — never as rows written back into a live
database.

## Model
- [x] `OpenCodeHandoff`: read-only SQLite over `session_v2` +
      `session_message`, probing both data folders (`~/.local/share/opencode`
      and the `-enmaas` overlay); only those two tables are read —
      credentials and blobs are never touched
- [x] A session matches an archived unit when its directory is the unit's
      folder or below it (the unit folder houses the worktree, so sessions
      in the worktree or the repository both match)
- [x] Written into each worktree before compression, so the tarball carries
      them: `handoff/opencode-transcripts/<slug>-<id>.md` (one per session:
      user and assistant text, each tool run as a quoted one-liner; reasoning
      traces and housekeeping records omitted), `handoff/handoff.md`
      (regenerated overview), and a one-time "Prior work" pointer in
      `AGENTS.md`, created when absent
- [x] `GroupArchive.openCodeSessions` (optional, so archives made before
      this existed still decode) records what was written; the Archives
      window names the count, the archive confirmation says sessions are
      exported
- [x] Best-effort throughout: missing database, unreadable message or
      unwritable worktree contributes nothing and never fails the archive;
      repeated exports overwrite in place and never duplicate the pointer

## Tests
- [x] A matching session exports a transcript (with the session metadata,
      user/assistant text and the tool line, without reasoning or
      compaction), an overview, and the `AGENTS.md` pointer; a session
      elsewhere is ignored
- [x] Sessions in directories below the unit folder match too
- [x] Exporting twice appends the pointer once and keeps existing
      `AGENTS.md` content
- [x] No worktree, no session, or no database exports nothing
- [x] An archive saved before OpenCode sessions existed decodes with none
- [x] End to end: archiving with a matching session counts it in the
      manifest, and restoring brings the handoff files back with the
      worktree

## Verify
- [x] `swift build` (only the pre-existing `DocumentStore.swift:131` warning)
- [x] `swift test` — 361 tests pass (270 app / 29 suites, 62 kit, 29 chat)
- [ ] Manual: archive a group whose worktree has real OpenCode sessions and
      check the generated transcript reads well (not run: the dev build
      shares the real Application Support data)

# Terminal file drops

Dropping a picture onto a group's console was intercepted by the window-level
drop-to-open handler, so the image opened as a top-level document instead of
reaching the shell. The terminal is now the drop target for its own pane, and
binary files are no longer decoded as text.

- [x] `TerminalDropContainer` wraps the terminal view, registers for file URLs
      and sends shell-quoted paths to the running shell; as the deepest
      registered drop target it keeps the window handler from stealing the drop
- [x] `TerminalDropText` single-quotes paths (spaces and embedded quotes
      survive), joins multiple drops with spaces and trails a space
- [x] `DocumentStore.readMarkdown` rejects data containing a NUL byte, so a
      dropped picture no longer opens as a screen of mojibake anywhere
- [x] Tests: dropped text formatting (single/multiple paths, spaces, embedded
      quotes, empty), a binary file is not opened, and legacy Latin-1 text
      still opens
- [x] `swift build` / `swift test` — 368 tests pass (277 app / 30 suites,
      62 kit, 29 chat)
- [ ] Manual: drag a picture onto a group's terminal and confirm the path is
      inserted rather than a document opening (not run: drag-and-drop needs a
      live window)

# Group expansion state

The sidebar opened every review's nested contents on launch and forgot each
group's disclosure state when the app quit. Expansion is now recorded per
group, and records saved before this state existed reopen collapsed.

- [x] `WorkUnit.isExpanded` saves with the record (missing in older records
      decodes as collapsed); newly created units start expanded so their
      contents are visible
- [x] `WorkUnitStore.setExpanded(_:for:)` updates and persists one group's
      display state; archiving carries it with the unit
- [x] Sidebar's disclosure binding reads and writes the store instead of a
      view-local collapsed set
- [x] Tests: legacy records open collapsed, and expansion survives a new
      store reading the same folder (both collapsed and expanded)
- [x] `swift build` / `swift test` — 369 tests pass (278 app / 30 suites,
      62 kit, 29 chat)
- [ ] Manual: expand one group, quit, relaunch, and confirm only that group
      reopens expanded

# Group workspaces

Every group now owns a managed workspace folder under the reviews folder —
the way a clone gets its worktree — so a group's terminals, Markdown files
and file browsers have a place to live, and archiving the group carries that
place (including its `.opencode/opencode.jsonc` starter) to another machine.

- [x] `WorkUnitStore.createGroup` makes the workspace (`group-<slug>-<uuid8>`)
      unless the user chose an existing folder; every new-tab flow
      (⌘T terminal, New Terminal/Markdown/File Browser menu items, Files…
      panel) opens in it
- [x] `WorkUnitStore.ensureWorkspace(for:)` migrates groups created before
      workspaces existed the first time a tab needs one, and keeps a
      user-chosen base folder untouched
- [x] Starter `.opencode/opencode.jsonc` written into each workspace, so a
      group's MCP servers ride along in archives; secrets stay out by
      pointing at `{env:NAME}` substitution
- [x] Archiving carries the workspace in the payload (documents inside it
      are not also bundled), restore puts it back under the reviews folder,
      and relocation re-bases it onto the restoring machine's folders
- [x] Deleting a group removes its generated workspace; a chosen folder
      survives, and both delete confirmations say which happens
- [x] `OpenCodeHandoff` exports sessions that ran in group workspaces too
- [x] Tests: workspace creation, lazy migration, archive round-trip with
      payload/bundled split, delete semantics, relocation of a
      group-workspace archive, and generated-name recognition
      (`GroupWorkspaceTests.swift`, plus updates across the group suites)
- [x] `swift build` / `swift test` — 376 tests pass (285 app / 31 suites,
      62 kit, 29 chat)
- [ ] Manual: create a group, open a terminal in it, archive it on one
      machine and restore on another (not run: needs a live app and a second
      reviews folder)

# Copy files between groups

Dragging an open document onto a group row did nothing: sidebar rows drag
their URL as `public.url`, but the group rows (and the window-level
fallback) only accepted `public.file-url`, so the drag never targeted
anything. Every drop site now accepts both types, and Option-dragging onto
a group row copies the file into that group's workspace as a fresh tab.

- [x] Drop-typing fix: group rows and the window-level handler declare
      `[.fileURL, .url]`; `moveDroppedFiles` and `handleDrop` accept
      `public.url` providers and skip non-file URLs. Plain drag keeps
      today's move-into-the-group behavior
- [x] `DocumentStore.copyDocument(at:to:workUnits:)` copies into a group's
      workspace or a git unit's worktree, resolving collisions with the
      app's naming pattern (`notes.md` → `notes 2.md`; `Makefile` →
      `Makefile 2`), then opens the copy nested under the target — a new
      identity with its own path and Discuss conversation
- [x] Modifier scheme (per plan recommendation, macOS convention):
      Option-drag = copy, plain drag = move. Decided during implementation;
      flipping the default would only touch the group row's drop handler
- [x] Unsaved-edits guard blocks the copy with a plain-language message
      (`copyFailure` + alert in the root view) instead of copying stale
      disk content; a file already in the destination is not copied onto
      itself
- [x] File-browser rows are now `.draggable(entry.url)`, so a selection
      dragged onto a group row reuses the same drop path
- [x] Tests (`CopyToGroupTests.swift`): copy lands nested with the original
      untouched, collision naming with and without extensions, same-folder
      no-op, dirty block, workspace ↔ worktree both ways, and
      `public.url`-only providers (the sidebar drag shape) reaching move,
      copy and window-level open
- [x] `swift build` / `swift test` — 383 tests pass (292 app / 32 suites,
      62 kit, 29 chat)
- [ ] Manual: drag an open document onto a group row (plain and with
      Option), from Finder, and out of a file browser; confirm the group
      row highlights on hover and the drop lands (not run: needs a live
      window — the UTI widening is verified at the store level only)

# Container-backed terminals

A unit can run its terminals inside a Podman container while everything
else — browser panes, file browsers, Markdown editing, chat — stays
host-side exactly as before. `WorkUnit` gains an optional `ContainerSpec`
(image, shell, network and host-file restrictions); the container is
created lazily the first time a terminal opens in the unit, and removed
with the unit.

- [x] `ContainerSpec` on `WorkUnit`, backward-compatible: records and
      archives without it decode as local; every field but the image has
      a default, and relocation carries the spec through unchanged
- [x] `WorkUnitStore` gains a `PodmanRunner` seam (mirrors `GitRunner`)
      plus an injectable podman-path resolver; container name derives
      from the unit id (`workbench-<uuid8>`), never stored
- [x] Lazy lifecycle: `terminalLaunch(forWorkUnitID:)` creates the
      container on first terminal open —
      `podman run -d --name … [-v <workspace>:/workspace:rw|ro] [--network none] <image> sleep infinity` —
      starts it when it already exists, and returns the
      `podman exec -it -w /workspace <name> <shell>` launch
- [x] `TerminalSession`'s launch seam generalizes to a
      `TerminalLaunch` (executable + arguments + failure suggestion);
      pre-launch validation checks the podman binary, and podman exec
      failures land in the existing 126/127 launch-failure overlay with
      a podman-specific next step
- [x] `DocumentStore` gains an injectable `TerminalLaunchResolver`;
      `DocumentStore.shared` wires it to `WorkUnitStore.shared`, so the
      launch is derived at session time (a restored terminal tab needs
      nothing persisted)
- [x] Graceful fallback: podman missing or the container failing to
      start → the terminal runs as a local shell in the unit's folder
      and `containerFallbackNote` (an alert in the root view) says why,
      once per unit per app run
- [x] Container removed with the unit on delete and archive,
      best-effort — a missing podman never blocks either
- [x] Group overview gains a Container row (no new windows): image +
      shell fields, "Run Terminals Locally" to clear; git units mount
      their worktree the same way groups mount workspaces
- [x] Tests (`ContainerTerminalTests.swift`): spec decoding across
      record generations, launch resolution and podman command sequence
      with a recording fake, restriction flags shaping the run,
      fallback notes, delete removing the container, session validation
      of the podman binary, and the store's launch resolver wiring
- [x] `swift build` / `swift test` — 391 tests pass (300 app / 33 suites,
      62 kit, 29 chat)
- [ ] Manual: configure an image on a group, open a terminal, confirm it
      lands in the container (`uname -a` shows Linux); quit podman's
      machine and confirm the fallback note + local shell (not run:
      needs podman and a live app)
- [ ] Known trade-off: container creation happens synchronously at
      session creation, so a first-open image pull can beachball the UI
      briefly; later opens are instant because the container exists

# Portable archives with container images

Archiving a container-backed group now commits its container
(`podman commit` + `podman save`) into the tarball as `image.tar`, so a
worker on any Mac or Linux machine restores the group with its
installed packages and environment intact. The group overview surfaces
the container's independent restrictions.

- [x] `GroupArchive.imageFile` — optional, so archives from before
      containers existed decode unchanged (nil also covers no container,
      or a skipped image)
- [x] Archive: `podman commit workbench-<id8> workbench-handoff-<id8>` +
      `podman save` into the staging folder; the tarball carries
      manifest + files/ + image.tar + the workspace. Best-effort: a
      missing podman or a container that never existed skips the image
      and `ArchiveStore.note` (a new alert, distinct from failures) says
      what was skipped — the workspace, records and transcripts always
      ride along
- [x] Restore: `podman load` the image and re-point the restored unit's
      spec at the `workbench-handoff-<id8>` tag, so the recreated
      container keeps its installed state. A load that fails (no podman
      on the target machine) still restores everything; the container is
      recreated from the base image on the next terminal open, and the
      note says which happened
- [x] Restriction toggles in the group overview's Container row (same
      alert — no new windows): network checkbox and workspace mount
      (read-write / read-only / sealed); the sealed mode's divergence —
      app panes still show the host folder the container cannot see — is
      spelled out in the alert and the Restrictions row
- [x] A Linux worker without the app: the payload carries `image.tar`
      and the workspace side by side, so `podman load` + `podman run -v`
      continues the work (the workspace is mounted, not baked into the
      image — noted as a divergence from the plan's wording)
- [x] Tests: archive carries the image with the right commit/save/load
      command sequence (recording fake podman + real tar), restored spec
      points at the handoff tag, podman-less archive and restore degrade
      with notes, legacy manifest decodes without imageFile
- [x] `swift build` / `swift test` — 395 tests pass (304 app / 33 suites,
      62 kit, 29 chat)
- [ ] Manual: archive a container group with installed packages, restore
      on another machine (or the same), open a terminal and confirm the
      packages are still there (not run: needs podman and a live app)

# Per-workspace `.opencode` configuration

Each group's workspace carries its own `.opencode/opencode.jsonc`
(written at creation, Phase 1), so a restoring worker's OpenCode picks
up the group's MCP servers and agent setup automatically; optional
`.opencode/agents|commands|skills/` folders the user adds ride along
the same way, since they live in the folder the tarball carries.

- [x] Starter template: `$schema` field, empty `mcp.servers`, and the
      two conventions stated in the file itself — secrets as
      `{env:NAME}` substitution (never literals, so passing an archive
      never passes credentials; OAuth sign-in stays per-machine via
      `/mcps`), and local stdio servers needing their runtime binary
      (`node`/`npx`) in the group's container image
- [x] Rides along in archives for free — it lives in the workspace the
      tarball already carries
- [x] Tests: the starter's content (schema, empty servers, env
      substitution note) and a filled-in `.opencode/opencode.jsonc`
      surviving an archive → restore round-trip, dot-directory and all
- [x] `swift build` / `swift test` — 397 tests pass (306 app / 33 suites,
      62 kit, 29 chat)
- [ ] Manual: configure an MCP server in a group's template, archive,
      restore, and confirm the restoring OpenCode sees it (not run:
      needs a live app and a second reviews folder)


# Review findings on group workspaces (PR #8)

All eleven CodeRabbit findings on the container/group-workspace PR,
verified against the code and fixed.

- [x] Stale container policy: `setContainer` and `setBaseFolder` now
      drop the live container on every change (mount and network policy
      are fixed at `podman run`), and `removeContainer` goes by the
      stable name without the spec guard, so a "Run Terminals Locally"
      detour can no longer orphan a container
- [x] Sealed containers (`hostFileAccess: "none"`) exec without
      `-w /workspace` — the mount does not exist there
- [x] Copying a folder that contains the destination is refused with a
      copy failure instead of recursing into its own subtree forever
- [x] Workspace ownership is explicit: `WorkUnit.ownsBaseFolder`
      (legacy records fall back to the generated-name shape), set true
      only for store-generated folders — delete/archive can never remove
      another unit's workspace a group was pointed at
- [x] Archiving stops the subtree's containers before tar reads their
      mounted workspaces and restarts them when the archive fails
- [x] `GroupArchive.relocated` re-bases payload-less groups' chosen
      folder paths too
- [x] Restore remembers the base image (`ContainerSpec.baseImage`)
      before the handoff tag takes over; a re-archive that cannot carry
      its image rewrites the manifest's spec back so the recipient never
      sees a tag it lacks; the configuration sheet keeps the memory only
      while the image is untouched
- [x] Launch resolution is lazy: `TerminalSessionManager`/`DocumentStore`
      take a `() -> TerminalLaunch?` closure, so a cached session never
      runs podman on every pane appearance
- [x] `ensureWorkspace` requires a real directory (a file where the
      folder was does not qualify) and preserves an unavailable chosen
      folder's path instead of silently replacing it
- [x] Container configuration sheet warns that saving replaces the
      container, discarding in-container state
- [x] Tests: container lifecycle (clear/change spec, changed base
      folder), sealed exec shape, stop/start around failed archives,
      base-image round-trip and fallback, ownership on
      delete/archive/ensure, subtree-refused copy, lazy launch
- [x] `swift build` / `swift test` — 408 tests pass (317 app / 33 suites,
      62 kit, 29 chat)

# New Menu Creates Only Top-Level Objects

- [x] The bottom-left New menu no longer nests what it creates inside the
      highlighted group (or the group owning the highlighted tab): every item
      — clone, review, terminal, web browser, file browser, markdown file,
      empty group — now always lands at the top level
- [x] Nested creation stays available where it belongs: a group's
      right-click menu still opens the same `NewMenuItems` with its own unit,
      so items chosen there nest inside that group
- [x] `highlightedWorkUnit` is deleted along with its test; the remaining
      `NewTabActions` tests were reworded to cover the group-menu path they
      actually exercise

## Verify

- `swift build` / `swift test` — both pass.
- Manual: highlight a group (or a tab inside one) and use the bottom-left
  New menu — the new tab/unit appears at the top level, not nested;
  right-clicking the group and choosing the same item still nests it inside.
