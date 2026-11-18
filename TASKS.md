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
