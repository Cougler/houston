# Houston — Claude Handoff

> Last updated: 2026-08-11

## What This Is
Houston is a native macOS app for running CLI coding agents. A sidebar lists
your projects, servers, and running agents; selecting a project opens a real
terminal in that directory, hosted inside Houston. A menubar item toggles the
window.

Swift / SwiftUI + AppKit, single SwiftPM executable. **~2,700 lines** — it was
~6,200 until the Electron-era popover UI, onboarding flow, and AppleScript spawn
path were deleted; see *History* below so nobody re-adds them.

## Stack
- Swift 6 / SwiftUI, macOS 14+
- SwiftPM (`Package.swift`): the `Houston` executable on three LIBRARIES
  any Mac app can add (see *Packages*)
- **`libghostty-spm`** (MIT, macOS 13+) — prebuilt libghostty XCFramework, **no
  Zig toolchain**. Pinned by REVISION (1.3.2 as Houston has always built it):
  the 1.3.2 tag moved upstream, and 1.6 drops `sendText`, which a fresh
  client resolving `from: "1.3.2"` got.
- Bundle resources at `Sources/Houston/Resources/icons` (app art) and
  `Sources/HoustonChatUI/Resources/icons/lucide` (the UI kit's icons)

## Packages (2026-12-21)
The chat and the terminal are libraries; Houston is their first client.
Each builds alone (`swift build --target <name>`), and an outside package
depending on `.package(path: "~/Apps/houston")` links all three
(verified with a throwaway demo app building a `ChatPanel` + terminal).
- **`HoustonChatEngine`** (Foundation only): `ChatAgentSession` /
  `ChatSessionHub` / `AgentTransport`, `ChatArchive`, `ToolCall`,
  `ChatModelChoice`, providers, local models, `ModelCatalog`,
  `ClaudeAuthStore`, `ClaudeUsage`, `SkillsCatalog`. Model-agnostic by
  harness: Claude Code, Codex (OpenAI + local MLX + key providers), and the
  ACP riders (Gemini, Grok, Pi). The host plugs in through `ChatEngine`
  (`Sources/HoustonChatEngine/ChatEngine.swift`): system prompt, an
  in-process `ChatToolServer`, Chrome flag, on-screen chat, sign-in /
  run-in-terminal, project defaults, hidden sessions, `supportDirectory`.
  The engine never imports the app; anything new it needs from Houston is
  a hook there, set in `HoustonChatSetup.install()` (`HoustonMCP.swift`,
  run from `main.swift` before any chat or self-test).
- **`HoustonChatUI`** (on the engine): `Theme`, `Components`, `MessageView`
  / `MarkdownBlockView` / `LiveTurnView` / approval, question and plan
  cards / tool cards (`ChatMessages.swift`, `ChatParts.swift`,
  `ToolCallViews.swift`), threads model, completions, and **`ChatPanel`**:
  a whole chat in one view (transcript, live turn, approvals, a plain
  composer) for other apps. Hooks: `ChatUI.openFile`, `loadStyle` /
  `saveStyle`; `SVGIcon.resourceRoots` (the kit's bundle first, Houston
  appends its own for provider logos and brand art).
- **`HoustonTerminal`**: `HoustonTerminalView`, `TerminalPane`,
  `TerminalEnvironment`, and `TerminalKit` (controller + theme setup,
  `onClick` / `onSurfaceAttached` / `onTeardown` /
  `presentContextMenu` hooks) plus
  `TerminalSurfaceView` for one pane in SwiftUI. Houston's tab/split model
  (`TerminalSessionManager`, `TerminalHostView`) stays in the app.
- **Houston's chat PAGE stays in the app** (`ChatView.swift`:
  `ChatBrowserView`, the composer, drops, capsules, git cards).
- Everything a library exposes is `public`, with explicit public
  memberwise inits (a public struct's synthesized one is internal) and
  explicit `Sendable` (public types don't infer it). A new type used
  across the boundary needs both.
- `scripts/package.sh` copies EVERY `Houston_*.bundle` into the app; with
  only the app's bundle, a packaged build would ship without icons.

## Key Locations
- **Project**: `~/Apps/houston/`
- **Run**: `cd ~/Apps/houston && swift run`. Restart cleanly:
  `pkill -f '.build/debug/Houston'; swift build && nohup .build/debug/Houston > /tmp/houston.log 2>&1 &`
- **Dev hook**: `HOUSTON_TEST_PANE=<path>` preselects a project at launch, so the
  pane path can be exercised without driving the sidebar by hand.
- **Package**: `scripts/package.sh [version]` → `dist/Houston.dmg` — universal
  release build, resource bundle into `Contents/Resources`, icns from
  `AppIcon.png`, ad-hoc signed unless `SIGN_ID` is set. `dist/` is build
  output, never committed.

## Layout
```
main.swift → AppDelegate (menubar item) → MainWindowController → MainWindowView
                                                                  ├── sidebar (SidebarTable)
                                                                  └── detail
                                                                       ├── topPanel
                                                                       ├── TerminalHostView
                                                                       └── bottomPanel
```

- `main.swift` — `.regular` activation policy + `MainMenu.install`.
- `MainMenu.swift` — a SwiftPM executable gets **no main menu for free**, and
  without an Edit menu ⌘C/⌘V are never dispatched, so copy/paste inside the
  terminal silently does nothing. Not boilerplate; don't delete.
- `AppDelegate.swift` — menubar status item only. Left click opens the window,
  right click gives Open/Quit.
- `MainWindowController.swift` — one window: `.fullSizeContentView`,
  `titlebarAppearsTransparent`, `titleVisibility = .hidden`. The traffic
  lights are placed by Houston (`TrafficLights`, 2026-12-21): on the
  titlebar strip's centre line and centred between the window edge and
  the collapse icon, from the one `TitlebarStrip` geometry the notch and
  its two buttons also read. AppKit resets them on every titlebar layout,
  so placement re-runs on each button's frame change. Sizes are read off
  the buttons (this build: 14x16 at a 20pt pitch in a 28pt bar; a newer
  SDK draws them differently).
- `MainWindowView.swift` — `HStack` + owned `splitDivider`; sidebar left, detail right. Detail is
  top panel → terminal → bottom status strip.
- `SidebarTable.swift` — `NSTableView` wrapped in `NSViewRepresentable` with
  SwiftUI rows in `NSHostingView`.
- `TerminalSessionManager` / `TerminalPaneView` — panes and the libghostty
  surfaces. A project owns a list of `TerminalTab`s (`tabs[path]`): the
  first is its main terminal, extras appear as nested "name · N" sidebar
  rows (`SidebarSelection.shell`), each tab owning its own view tree.
  Within a tab, ⌘D / ⇧⌘D wrap the focused pane's view in an `NSSplitView`,
  ⇧⌘W unwraps (a tab's last pane closing closes the tab). Trees are frames
  + autoresizing (no constraints), so re-parenting on selection change
  stays a no-op for the PTYs. Split commands resolve their target via
  first responder, then the displayed tab (`activeTabID`); right-click
  focuses the clicked pane first (`HoustonTerminalView`), which is what
  makes the terminal context menu act on the pane under the cursor.
  Ghostty's view never consults `NSView.menu` — the context menu needs
  that subclass.
- `ChatArchive` / `ChatSessionHub` / `ChatAgentSession` / `ChatBrowserView` —
  the chat feature. `ChatArchive` parses both CLIs' session stores into
  transcripts (and transplants chats across harnesses via handoff brief +
  tail). Sends run through `ChatSessionHub`: ONE persistent agent process
  per open chat — Claude Code via its `--input-format stream-json
  --output-format stream-json` protocol (user messages on stdin; streaming
  deltas, `control_request` permissions, and interrupts verified against
  the live CLI), Codex via `codex app-server` JSON-RPC v2
  (`thread/start|resume`, `turn/start`, `item/*` notifications, approval
  server-requests; shapes from `codex app-server generate-json-schema`).
  Never rebuild this on one-shot `claude -p`/`codex exec` per message +
  transcript polling — that was tried and it pinwheeled: full CLI boot per
  send, whole-file re-parse every 1.2s, no permissions, no cancel. The
  transcript file is re-read exactly once per finished turn; the live turn
  renders from the stream (`LiveTurnView`, approval cards, Stop).
- **Chat lanes + warmth (2026-09-13).** Chat processes are WARM:
  `ChatSessionHub` keeps them alive under a 15-min TTL sweep (4 idle max,
  the on-screen chat exempt) and `prewarm` boots the CLI on chat *open*,
  so the first send skips cold start + `--resume` load — the reason chat
  used to feel slower than a terminal pane. Turn-end absorption is
  LEVEL-triggered (`ChatAgentSession.phase`: working / settling / idle,
  `hasUnabsorbedTurn`), never a bare `.onChange(of: completedTurns)` — an
  edge fired while the observer is unmounted is lost, and the reply
  didn't render until the user navigated away and back. Context rollover:
  past 80% of the window (Claude-only; codex publishes no usage) the chat
  seals into a capsule and continues in a fresh session seeded with an
  on-device handoff brief + verbatim tail + the sealed transcript's path
  (hidden in the UI by the handoff prefix-collapse, kept for the model);
  `.houstonChatRekeyed` retargets `chatTarget` so the sidebar follows.
  **Chats are FOREVER in the sidebar (2026-09-14)** — the ChatGPT mental
  model won; do not resurface "capsules" as user-facing objects. The
  engine work (warmth, rollover, chains) is invisible: a rollover chain
  presents as ONE chat (head listed, superseded segments hidden via
  `ChatMetaStore.continuations`, walked back per-click by "Show earlier
  conversation" with the seam deduped); the only things hidden from the
  list are negligible sessions (`ChatArchive.isNegligible` — husks and
  sub-1k single exchanges, dismissed by `CapsuleStore.autoDismissSweep`,
  reversible if the file grows back) and superseded segments. ✕ archives
  (never "seals"); any chat row drags into a composer as a context chip
  (transient `ChatCapsule.referenceText` — the capsule TYPE survives as
  plumbing for chips/markers, not as a shelf). Sidebar chat rows wear
  the phase (filled accent bubble while busy), driven by
  `ChatSessionHub.activityTick`; the busy flag rides in the row's
  `contentKey`.
- `ProviderAuth` — third-party cloud models (Grok/xAI, DeepSeek, Gemini)
  in the chat's model menu, riding codex's custom-provider rail exactly
  like MLX: `model_providers.<id>.*` overrides + `modelProvider` on the
  thread, API key delivered as an env var on the spawn (`env_key`), never
  written to config. Keys live 0600 in `Application Support/Houston/
  provider-keys.json`; sign-in opens the provider's key console in the
  browser and the key pastes back (Claude signs in via `claude /login`
  in a home terminal pane; OpenAI via `codex login`, which round-trips
  the browser itself). **codex only speaks `wire_api=responses`** —
  `"chat"` is a load-time error since 0.14x — so a provider needs an
  OpenAI-compat `/responses` endpoint: xAI has one (probed: 422 ≠ 404),
  Gemini does not (its models sit disabled behind `compatible: false`),
  DeepSeek is wired optimistically (catch-all 401, unprovable keyless).
  Both codex provider configs verified to load (initialize answers with
  a dummy key — the MLX config bug was a load-time error, so this
  catches typos). **Gemini's real path is the gemini CLI's ACP surface**
  (`gemini --acp`, installed via brew): JSON-RPC over stdio, handshake
  verified live — `authenticate {methodId: "oauth-personal"}` drives
  Google's browser OAuth and answers when the user finishes
  (`ProviderAuthStore.signInGemini`), creds cached by the CLI in
  `~/.gemini`. Sessions land at `~/.gemini/tmp/<dir>/chats/*.jsonl` as
  an op-log (`$set` patches with typed messages). The full `.gemini`
  chat harness (ACP session/prompt streaming) is NOT built yet — the
  assistant/tool stream shapes are only observable in an AUTHED session,
  and chat plumbing here is never built blind (see the stream-json
  lesson above).
- **Gemini chat harness — ACP driver (`ChatHarness.gemini`), 2026-09-14.**
  The third harness: `gemini --acp` over JSON-RPC/stdio, driven in
  `ChatAgentSession` alongside claude/codex. Handshake: `initialize` →
  `session/new` (or `session/load` on resume) → `session/prompt`;
  streamed via `session/update` notifications (`agent_message_chunk`
  content → text, `tool_call` → chips, `usage_update` → a REAL context
  meter, `used`/`size` — unlike codex which publishes none); permissions
  via the `session/request_permission` server-request (respond
  `{outcome:{outcome:"selected",optionId}}`); cancel via `session/cancel`.
  Model is pinned on the spawn (`-m <arg>`); a change respawns like
  claude. **All message shapes were extracted from the CLI's bundled zod
  schema** (`.../@google/gemini-cli/bundle/gemini-*.js`) — the
  authoritative source, so NOT built blind; the wire framing (initialize
  + session/new id-matching, the unauthed "API key missing" error path)
  was verified live. **Persistence is Houston-owned**, NOT Gemini's
  op-log: turns are written from the live stream to `Application Support/
  Houston/gemini-chats/<munged-cwd>/<acpSessionId>.jsonl` in a trivial
  one-message-per-line native format (`ChatArchive.geminiTranscript` /
  `appendGeminiTurn` / `exportToGemini`), parsed by verified code — so no
  unverifiable op-log parser. Login is Google OAuth through the ACP
  `authenticate` surface (`ProviderAuthStore.signInGemini`), NOT a
  terminal command (PromptDelivery.login special-cases it). **Not yet
  smoke-tested end-to-end** — a real streaming turn needs a signed-in
  Google account (shapes are schema-derived; the authed round trip is
  unrun here).
- **Grok chat harness — same ACP driver (`ChatHarness.grok`), 2026-09-14.**
  xAI open-sourced **Grok Build** (`xai-org/grok-build`, binary `grok`),
  an official coding agent that speaks ACP — so it rides the EXACT driver
  Gemini uses. The `.gemini`/`.grok` paths are unified: `ChatHarness.isACP`
  gates a shared `sendACP`/`ensureACPTransport`/`handleACP` in
  `ChatAgentSession` and a shared `acpChatsDir`/`acpTranscript`/
  `appendACPTurn`/`exportToACP` store (per-harness subdir under
  `Application Support/Houston/<harness>-chats/`). Only the spawn differs:
  Gemini `gemini --acp -m <model>`, Grok `grok --model <model> agent
  stdio` (global flags lead the subcommand). Install: `curl -fsSL
  https://x.ai/cli/install.sh | bash` → `~/.grok/bin/grok`. Grok Build
  owns its OWN sandbox + tool loop + auth (so none of the hand-rolled-
  harness guardrail concerns apply); login is browser OAuth via `grok
  login --oauth` in a terminal pane (`PromptDelivery.login` case),
  detected by `~/.grok/auth.json`. The `grok --model … agent stdio`
  spawn + ACP `initialize` handshake were verified live; a full streaming
  turn still needs a signed-in xAI account. **The lesson: standardizing
  the SECOND ACP agent (Grok) onto Gemini's driver was nearly free — new
  providers that speak ACP are a spawn command + a provider entry, not a
  new harness.** codex-rail providers (raw `model_providers.*` +
  Responses wire) stay for OpenAI-compatible key-only providers; codex
  itself still 422s xAI's Responses tools, which is why Grok goes through
  Grok Build's ACP agent, not the codex rail.
- **Pi chat harness — third ACP rider (`ChatHarness.pi`), 2026-09-16.**
  Pi (`@earendil-works/pi-coding-agent`, binary `pi`) is provider-AGNOSTIC
  — one harness, every provider it holds credentials for — driven through
  the `pi-acp` adapter (npm `pi-acp`, spawns `pi --mode rpc` underneath;
  pi itself doesn't speak ACP). Same shared driver as Gemini/Grok; the
  ONE structural difference: pi's model is NOT a spawn flag. It's set
  after session open via `session/set_config_option {configId:"model",
  value:"provider/model-id"}` (`session/set_model` is unregistered —
  probed), and `acpSessionReady` is deferred until that request answers
  so the first prompt can't race onto pi's default model. Verified live
  2026-09-16: initialize (protocol 1, loadSession true), session/new
  (auth = presence of a provider env key or pi's own `~/.pi` creds),
  set_config_option round trip, and the full model catalog dump. Model
  mapping lives in `ChatModelChoice.piModelIDs` — Houston model → pi
  catalog id, VERIFIED ids only (all Claude + all OpenAI models map;
  Gemini 2.5 yes, 3-pro-preview no; Houston's Grok/DeepSeek generation
  isn't in pi's catalog, so those show Pi grayed). The harness chip menu
  is now a real switch: `convert(_:to:)` hops a mapped model → Pi and a
  Pi chat back to its native CLI via `nativeEquivalent`. Auth: any keys
  in `ProviderAuthStore` ride the spawn env (never the "oauth" markers);
  "Set up Pi…" runs `pi`'s TUI in a terminal pane for the rest. A real
  authed streaming turn is still unrun here (no pi credentials on this
  machine) — stream shapes are the same session/update chunks the driver
  already handles, and pi-acp's bundle emits no `usage_update`, so no
  context meter (codex-style).
- **Inline chat threads (2026-09-19).** Ask about ONE paragraph of a reply
  without losing your place: hover a reply paragraph → "ask about this" →
  a thread panel in the right sheet (`RightPanel.chatThread`,
  `ChatThreadPanel.swift`). A thread turn is a normal turn into the SAME
  session prefixed `[Re: "<anchor>"] question` (`ChatThread.compose`) —
  the model sees the reference, the transcript keeps the exchange on disk
  (no sidecar), and the UI routes marker-prefixed exchanges into the
  panel: `ChatThread.strippingExchanges` filters them from the main flow
  (transcript, carried turns, live stream — `LiveTurnView.threadTurn`),
  `ChatThread.exchanges(in:anchor:)` collects one anchor's pairs, and
  reply-count chips ride the anchored paragraphs (`ThreadableBlock`).
  Anchors can be ANY selected text, not just whole paragraphs:
  right-click a reply paragraph → "Ask About Selected Text" (falls back
  to the whole paragraph when no selection captures — the item never
  dead-ends), or Edit ▸ Ask About Selection (⇧⌘A). Right-clicks over
  SELECTED text never reach SwiftUI's .contextMenu — the selection's
  AppKit layer shows the system text menu instead — so a rightMouseDown
  monitor steps in front: valid selection → Houston's own NSMenu (Ask
  About "…" + Copy), event swallowed; otherwise pass-through. The
  paragraph .contextMenu still REPLACES the system menu on unselected
  text, so it carries its own Copy. A drag-detection pill was tried
  first and REMOVED — gesture-sniffing selection was unreliable; don't
  re-add it. Capture reads the first responder NSTextView's selected
  range directly (the selection layer IS one), falling back to
  `ChatThread.capturedSelection()` — a responder-chain copy: with the
  pasteboard deep-copied and restored around it, because SwiftUI's
  selectable Text exposes no selected-range API — validates the quote
  lives inside ONE assistant paragraph, and threads it. Chips hang off
  whichever paragraph CONTAINS each quote (`blockThreads`, containment
  over normalized text; several on one paragraph each lead with a
  sliver of their quote). Anchor key = the quote's first 90 chars,
  quotes flattened to singles so the marker's `"]` terminator parses
  unambiguously. Same
  hide-from-view-keep-for-model contract as the handoff prefix-collapse.
  One session = one turn at a time: a thread question mid-turn queues
  like any held message; the tangent stays in the model's context by
  design.
- **Terminal threads (2026-10-14): highlight in a pane → "Ask About
  Selection" → a thread answered by a FORK of the pane's Claude session.**
  The right-click menu item (and Edit ▸ Ask About Selection, ⇧⌘A, when a
  terminal is focused) reads the selection and opens `RightPanel.chatThread`
  with `ChatThreadTarget.forkOf` set; the panel's session spawns `claude -p
  --resume <pane session> --fork-session --session-id <ours>` — the CLI's
  own `/btw` mechanism, hosted so the answer lands in the sheet instead of
  the TUI. Verified live (2.1.299, json AND stream-json): the forked
  transcript lands at the chosen id, so its path is known before the
  process exists and the panel keys/re-reads by it like any chat thread.
  Pieces: `TerminalThreadStore` (fork registry under `Application
  Support/Houston/terminal-threads.json` — re-selecting an anchor reopens
  its fork; `ChatArchive.sessions` hides fork files from the chat list;
  `source(...)` resolves the pane's session from the statusline snapshot
  (`session_id`, exact per pane) or the active-session scan by cwd),
  `ChatAgentSession.forkFromID/forkFile` (fork flags only while the fork
  file doesn't exist; afterwards plain `--resume`), `ChatSessionHub.
  session(for:project:forkOf:)`. **libghostty's selection API is internal
  to the package**, so `HoustonTerminalView.selectedText()` drives the
  public `copySelectedTextToPasteboard()` (synchronous NSPasteboard write)
  with the pasteboard deep-copied and restored — same trick as
  `ChatThread.capturedSelection`. Terminal anchors KEEP line breaks (code
  and log output are meaningless flattened; the marker's `"]` terminator
  only needs double quotes flattened) and cap at 4000 chars. A fork is a
  snapshot: follow-ups see the terminal's history up to the fork, not
  after. The thread panel renders `ApprovalCard` for fork sessions (no
  main view to answer permissions in). Without a claude running in the
  pane, an alert says so.
- **Git is the Branches workspace module, not a sheet (2026-09-29).** The
  right sheet's Git panel (and its commit-detail / diff pages) is GONE;
  `BranchesModuleRows` renders the same in both of `WorkspaceItem.branches`'
  homes (bar dropdown, side-panel card): the current branch (click → one
  NSMenu: switch, New Branch/Worktree, worktree merge-back, the git
  command catalog as submenus, all typed into the project's terminal — a
  fresh tab when an agent owns the pane), a status line, then the repo's
  other checkouts. No "+" (New Worktree is in the branch menu and the
  project row's right-click). **Worktrees** (`GitWorktrees`)
  are siblings, `<project>-<branch>`, nested under their project in the
  sidebar as `.folder` rows (indent + branch glyph) — a worktree is just a
  path, so chats/terminals/servers all work there unchanged. Listing is
  spawn-free (`.git/worktrees/*/gitdir` + `HEAD`, polled by
  `GitStatusStore.worktrees`); a worktree's `.git` is a FILE, so anything
  reading `.git/HEAD` must go through `GitWorktrees.gitDir` (BranchPeek
  does). Create/remove/merge run `git` directly (not in a pane) so errors
  surface in an alert; merge-back needs a clean worktree, merges into
  whatever the main checkout has out, and ABORTS on conflict (offering to
  redo it in a terminal) rather than leave main mid-merge. Git follows
  the workspace (`chatTarget.path`), not just the terminal selection.
- **Documents (2026-10-20): a native rich-text editor over plain `.md`
  files.** `WorkspaceItem.docs` is a workspace module like Chats — bar
  chip "Docs" / side-panel card "DOCS" — listing the project's
  `<project>/docs/*.md` (in the repo, readable by agents, nothing
  Houston-specific) plus a GLOBAL group from one shared folder
  (`HoustonSettings.globalDocsDir`, default `~/Documents/Houston`). A
  row opens the editor as the workspace's third surface (`docTarget`,
  beside chat and terminal; opening a chat or leaving the project
  clears it). Chosen NATIVE over hosting Hierarch's TipTap editor in a
  WKWebView (two toolchains, theme/focus/drag bridging, a web process
  per view) — nothing of Hierarch's editor carries over; the model is
  Hierarch's `DocBlock` idea rebuilt. Pieces: `MarkdownDocument`
  (pure-Foundation parser/serializer for the subset — headings, lists
  with nesting, quotes, fenced code, rules, bold/italic/strike/code/
  links; tables and HTML blocks survive VERBATIM as `.raw` blocks, and
  any unrecognised line is kept as paragraph text, never dropped),
  `DocumentStore` (directory index, polled 2s while a workspace is
  open, create/rename/trash), `DocumentEditorView.swift` (`DocTextView`
  + `DocLayoutManager` + `DocStyle` + `DocText` bridge + the SwiftUI
  shell with the format strip). **The text storage carries semantics,
  not looks**: `.docBlock` (a `DocBlockKind.token` string on the whole
  paragraph, anchored on its NEWLINE — the character that survives
  typing at the paragraph's start) and `.docInline` (a bitmask); fonts,
  indents and colors are re-derived by `DocStyle.restyle` in the
  storage delegate on every edit, and list markers / quote bars / code
  backgrounds / rules are DRAWN by `DocLayoutManager`, never stored as
  characters. An inserted newline must wear the current paragraph's
  kind (`insertNewline` sets it explicitly — the typing attributes may
  lag the cursor). Input rules match TipTap's: `# `, `- `, `1. `, `> `,
  "```" and `---`⏎ convert the paragraph; Enter on an empty item
  leaves the list; Tab/⇧Tab nest; backspace at a block's start demotes
  it, and joining two paragraphs keeps the FIRST one's kind. Copy
  writes markdown to the pasteboard (paste into a chat and the list
  stays a list); paste parses multi-line markdown into structure.
  Autosave is a 0.6s debounce + ⌘S + on unmount; the model re-reads
  the file when its mtime moves and the editor is clean (agents edit
  docs too). The Format menu's items are responder-chain selectors on
  `DocTextView` — enabled only while a document has focus; ⌘B/⌘K/⌘S
  collide with sidebar/clear and the editor claims them first in
  `performKeyEquivalent` (views see key equivalents before the menu).
  `HOUSTON_DOC_SELFTEST=1 .build/debug/Houston` runs a headless check
  of the bridge and the key handling (`DocumentSelfTest`) — run it
  after touching any of this; it's the only test the package has.
  **Slash commands + to-dos (2026-11-17).** "/" at a paragraph's start
  or after a space (never mid-word, never in code/raw) opens the block
  menu: `DocSlashCommand.all`, filtered by the text typed after the
  slash; ↑/↓ move, Return/Tab accept, Esc or no match closes and the
  text stays. The state and keys live in `DocTextView` (`slashStart`,
  `keyDown`); `DocSlashPanel` is only a borderless non-activating child
  window under the caret, so the document keeps the keyboard. A new
  block is one `DocSlashCommand` entry. `.todo(checked:depth:)` is GFM
  `- [ ]` / `- [x]`: a list kind, checkbox DRAWN by the layout manager
  (`checkboxRect`, shared with the click hit-test), `[] ` input rule,
  ⇧⌘9.
  **Tables, callouts, images + the Notion layout (2026-11-17).** A GFM
  table is one `.cell(table:row:col:cols:align:)` block PER CELL
  (consecutive cells sharing an id serialise as one table; a pipe block
  without a delimiter row stays `.raw`). AppKit draws the grid: each
  cell paragraph's style carries an `NSTextTableBlock` from `DocTables`
  — cells of a table must share ONE `NSTextTable`, and a cached block
  per cell keeps styles equal across restyles. Structure is protected
  in ONE place, `shouldChangeText` → `tableAllows`: an edit may not
  delete a cell boundary unless it takes the whole table, nor put a
  newline in a cell (`structural` and undo bypass it). Row/column
  edits rebuild the whole table (`readTable` → `DocTableModel` →
  `writeTable`, one undo step); Tab/⇧Tab/Return move between cells and
  grow the table; right-click has the row/column menu. A table is
  always followed by a real paragraph, and `blockKind` never lets a
  cell or image spill into the empty last line. `.callout(type)` is a
  GitHub alert (`> [!NOTE]`), box drawn from the line rects.
  `.image(src:alt:)` is an empty paragraph whose line height is the
  picture's (`DocImages`, relative to the open document's folder;
  chosen or pasted pictures are copied into `assets/` beside it).
  **A document is a DIALOG, not a workspace surface (2026-11-17):**
  `documentDialogLayer` in `modalLayer` — scrim over the whole app
  (click-away / Esc / ✕ close; edits autosave), rounded page 95% of
  the window tall and 95% wide up to 960pt. `docTarget` no longer
  switches the chat or hides the terminal; what's underneath stays.
  The file's path is not on the page: it heads the settings menu
  beside ✕ (Show in Finder, Copy File Path, Copy as Markdown).
  **Sharing a document (2026-11-17): a published SNAPSHOT, free, at
  `docs.gohouston.live/<id>`.** Share in the document header →
  `DocShareStore.publish` → `PUT https://docs.gohouston.live/api/docs`
  → a stable link, copied to the clipboard; it works with the Mac
  asleep, and links never expire (Aaron's call). The server is the
  Hetzner RELAY (`docs.go` in `~/Apps/houston-relay`; the `docs.` host
  is matched before the tunnel lookup), stored in its sqlite and
  served under a no-script / no-form policy. It is FREE and NOT gated
  by the Pro token: identity is a per-install random secret
  (`DocShareStore.installSecret`, `Application Support/Houston/
  share-identity`, 0600) of which the relay keeps only the hash; caps
  stand in for accounts (100 documents per install, 40 new links per
  address per day, 2 MB of HTML, 40 pictures, a ceiling on the db
  file). Takedown: `relay-admin doc list` / `doc remove --id <id>` on
  the box. `DocHTML` renders the same block model to HTML (everything
  escaped; raw HTML in a file is shown as text); local pictures go up
  as assets behind a `houston-asset:` placeholder the relay rewrites.
  Links are remembered per file in `doc-shares.json` by a stable key,
  so a rename or a republish keeps the link. Test with no production
  involved: `houston-relay serve-local` + `HOUSTON_DOC_SELFTEST=1
  HOUSTON_DOCS_BASE=http://localhost:8787 HOUSTON_DOCSHARE_LIVE=1`;
  drop `HOUSTON_DOCS_BASE` to run the same round trip against the live
  relay with a throwaway identity (deployed and verified 2026-11-17).
  A Supabase + Vercel version was written the same day and removed:
  the site's Supabase project no longer exists, a free project pauses,
  and Vercel caps uploads at 4.5 MB. Header controls are
  `DocHeaderChip`: 32pt, radius md; icon-only chips are ghost, the
  labelled Share chip is the secondary look.
  Layout: no toolbar. The title is a 32pt field INSIDE the text view's
  top inset (`installTitle`), so it sits on the column and scrolls;
  formatting is `DocFormatPanel`, a non-key child window over a
  selection (same pattern as the slash panel). The self-test checks
  the grid headlessly by glyph positions.
  **Space around blocks (2026-11-17).** The settings menu's Small /
  Medium / Large sets `DocStyle.blockMargin` (6 / 14 / 30pt), one
  value for every document (`HoustonSettings.docBlockSpacing`): the
  room above AND below each non-text block — tables, callouts, code,
  images, dividers. It is paragraph spacing on the block's first and
  last line, except tables: `NSTextTable` honours only a TOP margin
  (a bottom margin is ignored on the table and on its cells —
  measured), so the space under a table is added to the paragraph
  after it in `restyleParagraph`. Images and dividers are drawn
  measured up from the line's bottom, since AppKit drops the spacing
  above a document's first paragraph. The shared web page does not
  follow this setting.
  **Boxed blocks pad evenly (code, raw, callout).** The box's top and
  bottom are measured from the TEXT (first line's ascender, last
  line's descender, `boxSpan`) plus `DocStyle.boxPad` — never from the
  line rect, whose line-height stretch sits above the glyphs and made
  the bottom look fatter. The room comes from real paragraph spacing
  on the box's first and last line (`paragraphStyle(kind:first:last:)`,
  `groupEdges`), so `restyle` also restyles one paragraph either side
  of an edit. **Table handles:** hovering a table draws an add-row bar
  under it and an add-column bar beside it, and lights the column
  border under the pointer (`tablePart`, `drawTableHandles`); dragging
  a border resizes (`dragColumnBorder` shows a guide, commits on
  mouse-up). Widths live on the cells' column spec (`DocColumn`,
  "n200" = 20%) and are saved as the delimiter row's DASH COUNTS, one
  dash per 2%, snapped so a save and reload is stable; equal dash
  counts mean equal columns.
  **Block grip.** Hovering a block shows six dots in the left margin
  (`blockHover`, `drawBlockHandle`); dragging them moves the block,
  with an accent line at the landing boundary; a plain click selects
  it. A "block" is `blockRange`: a whole table, a whole code block or
  callout, a list item plus the items nested under it, else one
  paragraph. `moveBlock` is one `replaceCharacters` over the span
  between source and destination, keeping two invariants: every
  paragraph but the document's last ends in its own newline, and a
  table at the end keeps a paragraph under it. **NSTextView CLIPS
  `draw(_:)` to the text container** (proven: clip box = the column),
  so the grip and the add-column bar, which live in the margins, drew
  nothing while their hit-testing worked. All handles paint from
  `DocHandleOverlay`, a click-through subview over the whole page, and
  hover comes from a local mouse-moved monitor (`pointerMoved`), like
  the sidebar's. The self-test renders the view offscreen and checks
  the grip's pixels — run it after touching handles. Reordering is vertical
  only — Notion's side-by-side columns are NOT built (no markdown
  form).
  Hard breaks inside a paragraph are U+2028 (⇧⏎), serialised as a
  trailing `\`. Soft-wrapped source lines join on save — editing a
  hand-wrapped file re-flows its paragraphs; that's accepted.
- **Sidebar branch rows + PR status (2026-12-04).** Under each project,
  after its worktree rows: the repo's other local branches
  (`SidebarEntry.branch`, `BranchSidebarRow` in `Views/BranchRows.swift`).
  `BranchPullStore` (`Services/BranchPulls.swift`) reads branches
  spawn-free from `.git` (loose refs + packed-refs, every 5s); the
  DEFAULT branch is left out, and so is a branch a worktree row already
  shows. PRs come from ONE GraphQL request a minute per repo through
  `gh` (`GitHubAPI.pulls`: open + merged + closed by head branch, with
  `reviewDecision` and the head's `statusCheckRollup`; shape verified
  live), only for repos that have a branch row. The leading glyph is the
  PR's status (`BranchPull.Status` icon + color); nested worktree rows
  wear it too. Hover (or click) opens `PullHoverPanel`: a borderless
  NON-ACTIVATING child window of link cards, kept open by POLLING the
  pointer over row / cards / the strip between. Not a SwiftUI popover:
  that takes key, the sidebar's `.activeInKeyWindow` hover stops, and
  the popover sticks open.
- **A composer pick re-pins the warm process at pick time
  (2026-12-20).** `ChatAgentSession.applyPick` runs on every model /
  effort / permission change (and on composer appear): model and
  Ask/Auto-edits go to the LIVE claude process (`set_model`,
  `set_permission_mode default|acceptEdits`, verified on 2.1.353);
  effort (`set_effort` is unsupported) and a switch INTO Full access
  (`bypass_not_launched` unless spawned with it) respawn right away in
  the background. Never mid-turn or with background tasks — that pick
  waits for `endTurn`. A refused live switch clears the key and
  respawns. New chats prewarm their draft from the composer
  (`onPickChange` → `prewarmDraft`); before this, `prewarmDraft` had no
  caller and every new chat's first send cold-started the CLI.
- **Houston tells Claude it's a chat (2026-12-20).** Every claude chat
  spawn carries `--append-system-prompt HoustonSystemPrompt.claude`
  (`Services/HoustonSystemPrompt.swift`): markdown renders, file
  references are markdown links to the path relative to the cwd with an
  optional `:line`, and a reply needing the user's decision ends on one
  question, optionally followed by `<!-- houston-choices: A | B -->`.
  Only promise what Houston renders. **File links**: `LinkOpener.open`
  resolves a scheme-less or `file:` target through `FileLink.resolve`
  against `\.chatProjectRoot` (set by `ChatBrowserView` and the thread
  panel) and opens it via `Actions.openInEditor(path:line:)` — VS Code /
  Cursor `file/<path>:<line>` URLs, else the plain editor open; a
  relative target naming no file does nothing. **Answer card**:
  `ChatChoices.prompt(for:)` reads the chat's last reply (last block
  text, last line a `?` question; labels from the comment, else Yes / No
  for a yes/no opener, else none); `ChatChoiceCard` (the paradigm's
  small card: the question as its title, the answers as its footer, the
  first one solid) sits under the last row and hides while a turn runs
  or anything is live (`SessionChoiceCard`). While the card shows, the
  reply above renders WITHOUT that question
  (`ChatChoices.withoutQuestion`, switched by `WaitingOnUserGate` on the
  same test), so it is never on screen twice; the reply is whole again
  the moment a turn starts. The comment is stripped in
  `MarkdownBlockView.parse` and the copy text, and held back while it
  streams. All covered by `HOUSTON_CHAT_SELFTEST`.
- **Houston's own MCP server, in-process (2026-12-20,
  `Services/HoustonMCP.swift`).** Every claude chat spawn carries
  `--mcp-config {"mcpServers":{"houston":{"type":"sdk","name":"houston"}}}`
  and its first stdin line is `control_request initialize
  {sdkMcpServers:["houston"]}`; the CLI then sends each JSON-RPC message
  for the server as `control_request mcp_message {server_name, message}`,
  answered by `control_response … response.mcp_response` (initialize →
  notifications/initialized → tools/list → tools/call, verified on
  2.1.353 including a real turn's tool result; `mcp_status` lists it
  connected). No port, no helper process, one server per chat. Tools:
  `update_task_list` (→ `ChatAgentSession.pinnedTasks`, also fed by
  TodoWrite; `PinnedTaskRow` above the composer), `open_file` (editor at
  a line), `open_document` (`.houstonOpenDocument`), `run_in_terminal` /
  `read_terminal` / `show_terminal` (a "Claude" tab per chat,
  `terminalTabID`; `.houstonShowTerminal`). They go through the CLI's
  permission system as `mcp__houston__*`. `read_terminal` uses
  `HoustonTerminalView.screenText()`: libghostty's PUBLIC C
  `ghostty_surface_read_text` (Package.swift adds the `GhosttyKit`
  product), with the surface handle reached by `Mirror` (view → `core` →
  `surface` → `surface`) because the Swift wrapper keeps it internal — a
  package bump that renames one returns nil, never crashes. Unverified:
  `screenText` against a live pane. `HoustonSystemPrompt` tells Claude
  when to use each tool; `HOUSTON_CHAT_SELFTEST` covers the handler.
- **Auto mode + Claude in Chrome (2026-12-20).** `ChatPermissionMode.auto`
  is Claude Code's classifier mode: `--permission-mode auto` on spawn and
  live `set_permission_mode auto` (both verified); `offered(for:)` hides
  it for other harnesses, and codex runs a carried `.auto` as Allow
  edits. `HoustonSettings.chatChrome` (the Permissions section's toggle)
  adds `--chrome`, spawn-only, so it's part of `claudeKey` and a change
  respawns. The approval card's former "Auto" button reads "Allow all"
  now — it still switches to Full access.
- **The approval card's "Auto" means Full access (2026-12-04).**
  `allowAndSwitchToAuto` sets `.full`, sends Claude's live
  `set_permission_mode bypassPermissions`, and `autoApproveIfFull`
  answers any permission request that still arrives (the CLI may refuse
  a live bypass on a process not spawned with it; that switch is
  unverified live). Questions and plans still reach the user.
- **Embedded iOS Simulator (2026-12-16).** A column after the modules
  (`SimulatorPanel`, toggled by the top bar's "Simulator" chip, shown for
  Xcode/SwiftPM/RN projects, or View ▸ Simulator ⇧⌘I). It hosts Xcode's
  OWN display view, `SimulatorKit.SimDisplayView`, so it renders the
  framebuffer and clicks are touches with no input code of ours. Devices,
  boot (`simctl bootstatus -b`) and shutdown go through `simctl`
  (`SimulatorStore`). The one call Swift can't make lives in the C/ObjC
  target `HoustonSimShim`: `SimDisplayView.connect(screen:inputs:)` is
  Swift-only, reached by its dispatch-thunk symbol with clang
  `swiftcall` (self = `swift_context`, error = `swift_error_result`,
  the resilient `ScreenInputDevice` passed BY POINTER, raw value 7).
  Each of those was a crash when wrong. The view ignores its frame and
  draws at its intrinsic size (456×910 with bezel), so
  `SimulatorScreenHost` scales it with a bounds transform on an inner
  box (layers and clicks both follow it, measured). Private API: an
  Xcode update can rename the symbol; `HoustonSimLoad` then reports it
  instead of crashing. `HOUSTON_SIM_SELFTEST=1 .build/debug/Houston`
  checks the parser, the load, and (with a booted iOS simulator) a real
  connection. Unverified: the packaged (hardened-runtime) build loading
  the private frameworks. **Run** (`SimulatorRunner`, `SimulatorRun.swift`):
  the project's Xcode workspace/project, found at the root or ONE folder
  down (Hierarch keeps it in `apple/`, React Native in `ios/`), scheme
  from `xcodebuild -list` (an iOS-named one first: Hierarch's
  project-named scheme is the Mac app; the pick is remembered per
  project), `-showBuildSettings -json` for the simulator `.app` path and
  bundle id (fails fast on a non-app scheme), `xcodebuild build` into
  Xcode's own DerivedData (log under `Application Support/Houston/
  simulator-builds/`), then `simctl install` + `simctl launch`. Add
  `HOUSTON_SIM_RUN=<project>` to the self-test for a real round trip
  (verified on Hierarch 2026-12-16).
  **Android (2026-12-16, `AndroidEmulator.swift`).** Same panel, an
  "Android" section in the device menu (ids prefixed `android:` share
  `SimulatorStore.selectedUDID`; the iOS auto-pick leaves them alone).
  The emulator has no hostable view, so it runs WINDOWLESS
  (`emulator -avd X -no-window -no-audio -no-boot-anim`, log under
  `Application Support/Houston/android-emulator/`) and Houston draws the
  screen: the bundled scrcpy server (`Resources/android/scrcpy-server`,
  v5.1, Apache-2.0, see NOTICE) is pushed and started over `adb`,
  streams H.264 on an `adb forward` socket into an
  `AVSampleBufferDisplayLayer` (Annex-B → AVCC), and takes touches /
  keys / text / scroll as scrcpy control messages on a second socket.
  Framing per the v5.1 server source, verified live: dummy byte, 64-byte
  name, codec id, then 12-byte headers (high bit = session meta with the
  size; else pts+flags, bit 62 = config/SPS+PPS). Touches must carry the
  CURRENT stream size or the server drops them. The server version
  string must equal the jar's (`serverVersion`); bumping the jar means
  bumping it. Swift gotcha that broke the device scan: `adb emu` answers
  with `\r\n`, a SINGLE Character in Swift, so `split(separator: "\n")`
  never splits it; split with `\.isNewline`. A second instance of one AVD
  refuses to start, so `boot` adopts a running one. The SDK is found at
  `ANDROID_HOME` / `ANDROID_SDK_ROOT` / `~/Library/Android/sdk`. The
  self-test covers it: with an emulator running, a real stream, a Home
  key and a tap (checked in `dumpsys input` at display pixels); add
  `HOUSTON_ANDROID_BOOT=<avd>` for Houston's own shutdown + boot.
  No Android "Run" yet (Gradle install + launch).
- **MCPs module (2026-12-18, `WorkspaceItem.mcps`, `Views/MCPModule.swift`).**
  Bar chip "MCPs" / side-panel card: the MCP servers of the chat ON
  SCREEN, from its live Claude process — the `system/init` event's
  `mcp_servers` (`{name, status, source}`, mostly "pending" at init),
  then the `mcp_status` control request (status, `serverInfo`, `tools`,
  `transport`), re-asked while any is pending. Each row's switch is
  `mcp_toggle {serverName, enabled}`, which the CLI PERSISTS per project
  (`disabledMcpServers` in `~/.claude.json`), not just for the session.
  All three shapes verified live 2026-12-18. No live Claude chat (terminal,
  new chat, other harness) → the project's `claude mcp list`
  (`MCPStatusStore`). Sign-in runs `claude mcp login`, then re-asks the
  session.
- `NotifyFeed` / `NotifyStore` — "needs you" notifications off Claude Code's
  `Notification` (permission request / idle waiting) and `Stop` (turn done)
  hooks. One script dumps each hook payload to
  `Application Support/Houston/notify/<HOUSTON_PANE>.….json`; the store polls,
  keeps per-pane attention, and drives the banner (packaged builds only —
  `UNUserNotificationCenter` needs a bundle), the menubar amber dot, and the
  sidebar row badge. An event for the pane the user is watching (its tab
  displayed, app active) is dropped. Unlike the statusline takeover this is a
  non-destructive *merge* into settings.json's `hooks` arrays — install
  appends Houston's entry, restore removes exactly it — but still gated on
  the same consent-dialog pattern (gear menu).
- `EventFeed` — the in-memory session feed (needs-you, finished turns,
  PR checks finishing, commits on the watched branch — HEAD moving on the
  *same* branch, so a branch switch isn't a "commit"). Skills /
  Notifications (and the server page, `ServerPanel`) share one full-height
  right sheet in `MainWindowView`: the
  sheet is ONE always-mounted overlay view sliding by offset, and pinning
  just animates a width reservation in the root HStack — re-parenting it
  between overlay and layout is what made pin/unpin jump. There is NO
  click-away scrim (2026-08-25, deliberate): sheets are swappable — clicking
  another opener (a server row) swaps content in place, and
  sidebar project/shell rows select without dismissing. `closeFloatingSheet`
  fires from: header gaps, the empty-state sky, the sidebar's dead space
  (`onEmptyClick`, a click hitting no row), and clicks INTO the terminal
  (`.houstonTerminalClicked`, posted from `HoustonTerminalView.mouseDown`
  because ghostty consumes clicks before SwiftUI sees them). Selection
  changes alone never auto-dismiss; docked sheets ignore all of it.
- `StatusLineFeed` / `StatusBarView` — the native status bar under the
  terminal (model menu → `/model`, context bar, rate-limit meters), fed by
  the statusline hook (see Gotchas). `MCPStatusStore` adds MCP health via
  `claude mcp list` plus one-click `login`/`logout`, all shelled off-main.
- `EmptyStateView` — the no-selection artwork: a slow solar system, star
  field, and occasional comet, all plain SwiftUI animation.
- `ProcessDetect` / `AgentDetect` / `DevServerDetect` — everything Houston knows
  about the machine. All three sit on `ProcScan`, the one implementation of the
  `ps` snapshot, pid→cwd lookup, and parent-chain walk.
- `ShareProxy` / `MDNSAdvertiser` — shareable dev URLs (featureideas.md tiers
  1+2). A reverse proxy on port 80 (fallback 14080 — deliberately outside the
  3000–9999 scan range so Houston never lists itself as a dev server) routes
  `<project>.localhost` by Host header to the detected dev port, then
  byte-splices untouched after the first request's headers, so WebSockets/
  HMR/SSE work with zero protocol knowledge. `MDNSAdvertiser` registers
  `<project>.local` **A records** via `DNSServiceRegisterRecord` — hostname
  registration, which `NWListener`'s Bonjour support (services only) cannot
  do — so phones on the Wi-Fi reach the proxy, which forwards to loopback;
  the dev server never has to bind beyond localhost. UI is the Sharing
  section in `ServerPanel`, a right-sheet panel like Git — clicking a server
  row toggles `RightPanel.server(id)`, never the selection (server rows
  aren't selectable; the old full-page `ServerDetailView` and the interim
  popover are both gone). Toggle persists as
  `sharingDisabled`; unknown hosts get a listing page; tier 3 (public relay
  links) is only a Coming Soon slot there. Vite blocks non-localhost Host
  headers ("Blocked request"), so `TerminalEnvironment` sets
  `__VITE_ADDITIONAL_SERVER_ALLOWED_HOSTS=.local` — Vite's official escape
  hatch — meaning Vite servers started from Houston panes accept `.local`
  names automatically; servers started elsewhere need
  `server.allowedHosts: ['.local']` in their own vite config.

## Gotchas — all of these were bugs, not theory

- **Transcript rows are EAGER; lazy history was tried and REVERTED
  (2026-12-19 → 12-21).** A `LazyVStack` above an eager tail of 8 cut the
  mean scroll frame from ~5ms to ~1.2ms, but SwiftUI's ESTIMATED row
  heights put the document at about twice its real height (ScrollBench:
  72,868 vs 37,586pt on a 64-message chat), and every row entering the
  viewport corrected the offset mid-scroll: a small scroll up overshot
  far past, scrolling back down pulled against the hand, and p99 frames
  hit 15–26ms. It also made `scrollTo("chat-bottom")` land far up (the
  send jump). Eager is ~5ms mean, smooth in practice; `historyShown`
  bounds the row count. Don't re-add lazy rows without a fix for the
  estimates. Measure any change to message rendering:
  `HOUSTON_SCROLL_BENCH=<transcript.jsonl> .build/debug/Houston`
  (`ScrollBench`; `HOUSTON_SCROLL_VARIANT` = message / message-lazy /
  plain / select…, `HOUSTON_BENCH_KEEP` = text,code,tool to isolate block
  kinds); read "document height" too, not just frame times. Hover state
  in message views lives in `HoverFlag` (a reference the body never
  reads) to keep per-frame cost down. Never scrollTo while already at
  the bottom: `defaultScrollAnchor(.bottom)` owns that case.
- **Chat prose is selectable only in messages the pointer rested on
  (2026-12-21, `SelectableMessages` / `GatedSelection`).** A selectable
  `Text` carries an AppKit selection view and the system repositions
  every one on each scroll frame, off screen too: all-selectable
  scrolled at ~7.8ms a frame, gated at ~2.9ms (same document height, so
  the switch moves nothing). `MessageView` turns its prose selectable
  after the pointer rests on it for 90ms (not on entry: scrolling drags
  every message under a still pointer) and the newest 6 stay
  selectable, so a selection survives the pointer crossing a few
  messages on the way to a menu. Prose outside a `MessageView` defaults
  selectable. Compare with `HOUSTON_BENCH_OFF=gate` (all selectable).

- **Links in chat prose get their pointer from `LinkInteraction`
  (2026-12-18).** SwiftUI never changes the cursor over a Text link, and
  in a selectable Text the click goes to the selection layer; the
  modifier lays the same string out with TextKit at the view's width to
  hit-test links (cursor + tap), deduped against SwiftUI's own open by
  `LinkOpener`. The composer's lists (`ComposerLists`): `- ` becomes a
  `•` in the field and goes out as `- `.

- **`loadDataRepresentation` is BANNED — the release pipeline imports
  its completion as `@MainActor`.** The real root cause of the composer
  drop crash (1.0.31–1.0.35, six+ crash logs): the multi-arch release
  build (`swift build -c release --arch arm64 --arch x86_64`, XCBuild)
  imports that API's completionHandler as `@MainActor @Sendable` while
  the plain debug build imports it nonisolated — PROVEN by the closure
  mangling (`YbScMYc` in every shipped binary vs `Ybc` in debug) — and
  Foundation invokes it on a background queue, so the isolation
  assertion SIGTRAPs in RELEASE ONLY. That's why every dev build
  "verified" fine and every release crashed, and why no closure-side
  fix (file-scope enum, @Sendable, statics-only bodies) could ever
  work. Use `loadItem`/`loadObject` instead — their completions import
  clean in both configs (checked via `nm | grep ScM` on the release
  binary; do this check for any new provider callback). Drop plumbing
  lives in `ComposerDropLoader` (file-scope enum) and posts
  `.houstonComposerStageDrop`; undecodable image data posts "error",
  shown inline in the composer. Crashed on image-DATA drops (screenshot
  thumbnails, browser drags) while Finder fileURL drops worked.

- **Animated slides must land on WHOLE PIXELS every frame** (the right-
  sheet blur, root-caused 2026-09-21 after three partial fixes). Opening
  the sheet fires async work that publishes mid-slide (chatIndex refresh,
  snippet parses, titler results); any row re-rendering then rasterizes
  its glyphs at the sheet's momentary FRACTIONAL x, nothing re-renders it
  after the spring settles, and the baked subpixel phase reads as a
  blurry panel — a full smeared pixel on a 1x external display (verified
  live: the window runs at backingScaleFactor 1.0), near-invisible at 2x,
  hence "sometimes". The left sidebar never blurred because its content
  is leading-anchored (x stays integral while width animates); the sheet
  is trailing-anchored. Neither a layout slide nor `.offset` fixes it —
  both interpolate through fractions. The fix is the `WholePixel*`
  animatable modifiers (rounded per frame): the sheet's trailing inset,
  the root HStack's width reservation, and `pageParent`/`pageChild`
  (which also makes the old interrupted-`.move` freeze land sharp). Any
  NEW animation that moves text horizontally needs the same treatment.

- **Banners need BOTH permissions and a `willPresent` delegate (2026-09-27).**
  Installing the hooks never asked macOS — `requestAuthorization` only ran
  on the consent alert's Enable, so an install predating it (or a system
  dialog lost to a relaunch) fed events into a center that had never been
  authorized. `NotifyStore.start` now asks when hooks are installed and
  the status is `.notDetermined`, tracks `authorization` (refreshed on
  every app activation — the user can flip the switch in System Settings),
  and the consent alert is auto-offered when a Claude session appears,
  chained behind the status-bar alert (SwiftUI shows one alert at a time).
  `.denied` can't be fixed in-app: the alert / gear item deep-link to
  `x-apple.systempreferences:com.apple.Notifications-Settings.extension?
  id=<bundle id>`. Separately, macOS SWALLOWS every banner from the
  frontmost app unless `UNUserNotificationCenterDelegate.willPresent`
  answers — without it a needs-you in project B never showed while the
  user sat in project A. Banners are keyed `needs-you-<paneID>` so a
  re-fired state replaces its predecessor and `markSeen` can pull them out
  of Notification Center. None of this is testable in `swift run`: no
  bundle id means no notification center at all — package to verify.
  Layout note: the root body's `.onReceive`/`.onChange`/`.alert` links now
  live on `consentDialogs` (a `Color.clear` in `.background`, like
  `shortcutListeners`) — the root is at the type-checker's limit, and
  any new observer goes there, not on the root chain.
- **A refused backend connect surfaces as `.waiting`, not `.failed`.**
  Network.framework retries a refused localhost connection forever, so
  ShareProxy treats `.waiting` as down (server died since the lsof scan) and
  serves its offline page instead of hanging the request.

- **The chat must render THINKING, not just text (2026-09-24).** On an
  open-ended build prompt at high/xhigh, Opus 5.5 and Fable 5.1 think for
  minutes right after the first tool result (measured: 10k+ tokens, still
  going at two minutes; a terminal session did the same). The terminal
  shows "Thinking… 7.8k tokens" climbing; the chat handled only
  `text_delta` and showed a bare "Working…", which read as a hang — the
  user interrupted three times and filed it as "Houston is choking".
  `ChatAgentSession.thinkingTokens` now tracks the CLI's
  `system/thinking_tokens` estimate (0 on `content_block_start` of a
  thinking block, nil when a text/tool block opens or the turn ends) and
  `LiveTurnView` shows it. Any new stream state the terminal displays
  during a turn belongs in the live turn too; "Working…" alone is a bug.
- **The live reply is ONE `MessageView`, and block pieces are keyed by
  POSITION (2026-09-28).** Streamed text used to render in a second
  MessageView (its own header) and jump into the first when its block
  finished; and pieces were keyed by content hash, so every streaming
  flush tore the tail paragraph down and rebuilt it. Both read as
  flicker. Deltas reach `streamText` through a frame-paced reveal
  (`appendStream`/`revealStep`, 2026-12-20): about a sixth of the
  backlog per frame, always ending on whitespace, so bursts spread over
  ~100ms instead of landing as 50ms lumps; `flushStream` still empties
  the buffer at once wherever the block's full text is read. Per-token
  publishes re-rendered the whole markdown message. The live views
  render `ChatArchive.streamingStablePrefix(streamText)`, which holds
  back half-written markdown (open `**`/`` ` ``/links, a fence opener,
  a bare block marker, a table until its delimiter row) — always a
  prefix, so nothing is lost; `HOUSTON_CHAT_SELFTEST` covers it. The loader row reads `activity` (the running
  tool in plain words, `toolActivity`) when not thinking; never a bare
  "Working…".
- **Claude's stream carries more than the reply, and a `result` is not
  the end of the work (2026-10-01, both verified against the live CLI).**
  (1) A subagent's `assistant` messages arrive on the same stream tagged
  `parent_tool_use_id` — also AFTER the turn's `result` when it runs in
  the background. They're sidechains on disk, so taking them as the reply
  put text in the live turn that vanished on the re-read, wiped the main
  reply's streaming tail, and fed subagent usage to the context meter.
  `handleClaude` drops anything with a parent. (2) A background shell or
  subagent finishing makes the CLI start a turn NOBODY sent: `result` →
  `system/task_notification` → a full new stream → a second `result`.
  `running` came on only in `begin`, so that work streamed with no
  working row and the first turn's absorb (`clearTurn`) wiped it
  mid-flight — the "indicator vanished but it's still working" report.
  `resumeAutonomousTurn` turns it back on from any main-thread stream
  activity; `backgroundTasks` (`system/background_tasks_changed`, always
  the full list) keeps the row up while a subagent works between turns
  (a background SHELL gets a quiet line — it can run for hours), and
  `turnImminent` bridges notification → first stream event. `phase` is
  `.working` while a subagent runs, which is what keeps the warm-cap and
  TTL sweeps from killing its process. On disk the notification isn't a
  user message, so an autonomous turn MERGES into the previous reply:
  the live section draws it headerless at block spacing (`extendsReply`)
  and `committed` trims it by block (`trimmingLiveTail`).
- **Chat rendering parity pass (2026-10-20) — four bugs, one rule each.**
  (1) Pasted images are base64 `image` content blocks on the user line
  (the TUI's paste; verified in real transcripts) and the parser read
  only `text` blocks, so a pasted picture never rendered and a paste-
  only message VANISHED. `ChatMessage.Block.imageData` carries the bytes;
  `ChatImageBlock` draws file paths and bytes alike. (2) Houston's own
  attachments now go to Claude the same way: `sendClaude` turns the
  composer's paths into `image` blocks via `ImageAttachment` (resampled
  to the API's 1568px cap off-main; SVG/undecodable keep the old path-
  in-text route) — verified live 2026-10-20 (a red PNG block answered
  "red"). The live bubble still renders the paths from `pendingUserText`;
  the re-read swaps in the stored bytes, and the parser drops path
  thumbnails when a line carries bytes so nothing doubles. (3) Fences
  follow CommonMark in `splitMarkdown`: ``` or ~~~, closing fence same
  char and at least as long (a ``` inside ```` stays code), indentation
  KEPT (the whole-block trim ate the first line's leading spaces), only
  the fence's own indent stripped. `MarkdownBlockView.parse` gained pipe
  tables (`.table`, rendered as a wrapping `Grid`), `---` rules, h5/h6,
  indented continuation lines joining their list item, and URL
  promotion that skips code spans and trailing punctuation. (4) The
  working row is ONE view, `TurnActivityRow` — the thread panel had a
  private copy still saying a bare "Working…" for every non-thinking
  step, and rendered the live reply as TWO `MessageView`s (the exact
  flicker fixed in the main view). `HOUSTON_CHAT_SELFTEST=1
  .build/debug/Houston` (`ChatRenderSelfTest`) checks all of this
  headlessly — run it after touching either parser, the transcript
  reader or the encoder.
- **Tool work renders as cards, from a harness-neutral `ToolCall`
  (2026-10-21, desktop parity).** `ChatMessage.Block.tool` carries a
  `ToolCall` (`Services/ToolCall.swift`: kind, title, file, command,
  diff, output, todos, questions, status), never a harness's raw event,
  so the diff card / shell output / task list / plan card work for any
  model that fills the fields and a name-only harness still gets a chip
  (`ToolCall.simple`). Claude's adapter is built on VERIFIED shapes:
  the stream delivers results as `user` events with `tool_use_result`
  (Edit `structuredPatch`, Bash `stdout`/`stderr`, Read `file.content`),
  the transcript line keeps the same object as `toolUseResult`;
  `handleClaude`'s `user` case and `claudeTranscript`'s `pendingCalls`
  pair them by `tool_use_id`. An Edit's diff is computed from the INPUT
  first (`FileDiff.between`, LCS) so the approval prompt shows it before
  the tool runs, then replaced by the patch. Steps now show in FINISHED
  transcripts too (collapsed "N steps"; the task list opens itself) —
  the old "prose only when done" rule is gone, which also means the
  turn-end swap moves nothing because nothing folds. Views live in
  `ToolCallViews.swift` (`ToolRunView` / `ToolCallView` / `DiffView` /
  `ToolOutputBlock` / `TodoListView`). codex and ACP fill what their
  events carry (command, aggregated output, exit code; ACP kind) —
  their tool_result equivalents aren't wired, so those cards are
  chips with a body only when the event had one.
- **AskUserQuestion and ExitPlanMode arrive as permission requests and
  answer through `updatedInput` (2026-10-21).** `ApprovalRequest.kind`
  is `.permission` / `.question` / `.plan` with the typed `call`;
  `ApprovalCard` renders `QuestionCard` (option buttons, multi-select,
  Other field → `session.answer(_:answers:)` = allow + `updatedInput.
  answers` keyed by question text, the SDK's shape) and `PlanCard`
  (markdown + Approve / Reject with feedback → deny with the message).
  Permissions show the typed call (an edit's DiffView, a command block)
  — the card's "Auto" only on `.permission`. The answer shape is the
  SDK's documented one, NOT yet exercised against a live
  AskUserQuestion here.
- **Message toolbars (`MessageToolbar.swift`) and composer completions
  (`ComposerAutocomplete.swift`), 2026-10-21.** Each finished message
  gets copy / retry / edit (user) / branch (assistant) on hover —
  `MessageActions`, wired in `ChatBrowserView.messageActions`; retry is
  a NEW turn with the prompt (a persistent session can't un-say a
  reply), edit posts `.houstonComposerSetDraft` keyed by `draftKey`.
  Completions: `/` as the first token lists `CommandCatalog` (skills +
  `.claude/commands`, Claude only — add a harness case to extend), `@`
  lists `ProjectFileIndex` (`git ls-files` incl. untracked, 30s TTL,
  off-main; a bounded walk for non-repos). Both are expanded by the CLI
  (`@path` attaches the file in print mode — verified live). The list
  sits above the input; Return/Tab accept, ↑/↓ move, Esc closes; the
  ghost suggestion yields while a list is open. `HOUSTON_CHAT_SELFTEST`
  covers the adapter, the diff engine, transcript pairing and the
  completion context.
- **Signed-out Claude has a way back in (2026-10-23).** `ClaudeAuthStore`
  (`Services/ClaudeAuth.swift`) is the one source of truth for "is the
  CLI signed in": it runs `claude auth status` (JSON `loggedIn` /
  `authMethod`, verified on 2.1.305) with `AgentTransport.
  spawnEnvironment()` — the SAME scrub + shell PATH the chat spawns use,
  so the answer matches what Houston's own processes see; env
  credentials (`ANTHROPIC_API_KEY` / `ANTHROPIC_AUTH_TOKEN` / a gateway
  `ANTHROPIC_BASE_URL`, which the desktop app's shells carry) count as
  signed in even when the CLI says "none" — at launch,
  on activation, every 5 min, every 10 s while signed out (finishing the
  terminal login flips the UI by itself), and on any auth-looking turn
  failure. Offers: the composer's "Claude is signed out · Sign in again"
  row, the status bar's signed-out pill (shown with or without a
  session) plus a "Sign in to Claude again…" item in the model menu,
  and the chat's failed-turn card ("Sign in again" + "Retry", which
  re-sends `lastPrompt`). All go through `signIn(project:)` →
  `PromptDelivery.login` (types `claude /login` into the project's
  terminal). The root bug: `result` errors were reported as "The turn
  failed (error_during_execution)" — the CLI's own text ("Invalid API
  key · Please run /login") lives in `result`/`errors`, so `needsLogin`
  never matched a real auth failure; `handleClaude` now carries that
  text through.
- **Git in words: commit / push / pull / merge, run by Houston itself
  (2026-10-23).** `GitActions` (`Services/GitActions.swift`) runs the
  four actions a non-git user needs directly (not typed into a
  terminal), with `GIT_TERMINAL_PROMPT=0` so a credential prompt fails
  fast instead of hanging: `commitAll` (add -A + commit), `push` (sets
  the upstream when missing), `pull` (--ff-only), `mergeIntoDefault`
  (switch to origin/HEAD's branch or main/master, merge --no-edit,
  switch BACK — conflicts abort and return to the branch untouched;
  a dirty tree refuses), `suggestCommitMessage` (on-device model from
  the diff stat + the chat prompt; falls back to the prompt as a
  subject, then file names). Two homes in `GitQuickActions.swift`:
  `ChangesCard` — the chat's "Claude changed N files. Commit everything
  now?" after a turn whose reply had Edit/Write calls and the tree is
  dirty (`reloadThenClear` sets `changesCard`; Not now / done / the
  next send clear it) → commit step with the suggested subject → "Push
  to the remote now?" → done; and `GitPlainRows` in the Branches module
  (under the status line): one row per thing to do, each with a line
  on what it does and what it does NOT do ("nothing leaves your Mac").
  The branch menu's command catalog is unchanged for everything else.
  `HOUSTON_CHAT_SELFTEST` exercises the actions on a throwaway repo,
  including the conflict abort. Push to a real remote is unexercised
  (no remote in the test).
- **The turn-end swap must move nothing.** The live turn is replaced by
  the re-read transcript a beat after it ends; every difference between
  the two renders is a visible jump. So the live reply renders in the
  parser's shape (`ChatArchive.parsedShape` — code fences split out) and
  its step chips fold away the instant `running` drops (finished
  transcripts are prose only), together with the working row. Tool runs
  and markdown parts are keyed by position like the block pieces — a
  count or content hash in the id rebuilt them on every step / flush.
  A change to how transcripts render needs the same change in
  `LiveTurnView`. **One exception, deliberate (2026-12-17):** while the
  activity row is up, the reply's TRAILING tool calls ride
  `TurnActivityRow` (indicator, what it's doing, an "N steps" dropdown)
  instead of a separate "N steps" row above it (`LiveTurnView.
  splitReply`); once text follows them they fold back into the reply at
  the same spot. Replies carry no harness label; the user bubble is the
  neutral `Theme.chatUserBubble`, not the accent. Chat images open in
  `ImageLightbox` (a child window over the main one, Esc / click closes).
- **Side chrome is ONE surface: `ChromeGlass` (2026-10-02).** The left
  sidebar, right sheet, workspace module cards and the top bar pill all
  draw `ChromeGlass` (frosted glass + 70% `sidebarFill`; flat
  `sidebarFill` in terminal view, the same `inTerminalView` flag the
  sidebar uses). They had drifted apart — solid `sidebarFill` bar, lighter
  solid `menuFill` cards, a `background`-tinted sheet — so a new side
  surface wears `ChromeGlass`, never its own fill. `menuFill` stays for
  dropdowns/flyouts only.
- **The composer's whole padded area is the input, and it grabs focus on
  its own (2026-10-02).** Tap-to-focus and the I-beam sit on the padded
  input area, not the inner text well (clicks near the card edge did
  nothing). `focusInput()` (with retries — a sidebar row click leaves the
  table first responder for a beat) runs on composer appear, on
  `.houstonFocusComposer` (posted by `openChat` / `openProjectChats`, since
  re-clicking the open chat changes no state), and on the main window
  becoming key — skipped when another text field already holds the
  keyboard. Separately: SwiftUI's `TextField` edits through its OWN
  `_SystemTextFieldFieldEditor` (19 drag types, file drags included), never
  the window delegate's field editor, so `FieldEditorDropGuard`
  (`MainWindowController.swift`) re-classes the live editor to a no-drop
  runtime subclass or a focused composer swallows image drops.
- **`contextWindow(for:)` defaults to 1M.** The `[1m]` suffix is not persisted
  anywhere on disk — only the bare model id (`claude-opus-5`). Detection is an
  allowlist of the *small*-window models (`smallWindowPatterns`: Haiku, Opus
  ≤4.5, Sonnet ≤4.5) with 1M as the fallback, so a new model reads correctly
  with no code change. The inverse — allowlisting 1M models — is what broke
  Opus 5 and pinned its bar at 100%.
- **`Theme.Context.color(for:)` takes a fraction (0–1), not a percentage.**
- **stream-json `result.usage` is CUMULATIVE across the turn's API calls** —
  a 3-call turn reported ~86k while the real context footprint was ~29k
  (measured). Never feed it to the chat context meter: the last *assistant*
  message's usage is the true occupancy. `result.modelUsage` does carry each
  model's exact `contextWindow`, which `ChatAgentSession` prefers over the
  `contextWindow(for:)` name-pattern guess.
- **Spawned panes MUST get a scrubbed environment.** If Houston is launched from
  a shell already inside a claude session, panes inherit
  `CLAUDE_CODE_CHILD_SESSION`, treat themselves as sub-sessions, and **silently
  disable transcript saving** — no session file, no JSONL, so Houston goes blind
  to its own pane. `env_vars` can only add, not unset, so `TerminalEnvironment`
  overrides the markers to empty strings.
- **Closing a pane needs `view.controller = nil`, not just dropping refs.**
  `TerminalController` retains every surface's callback bridge, so releasing the
  pane leaves the surface unfreed and **the shell still running** (measured).
- **`TerminalHostView` must mount into `TerminalSessionManager.paneContainer`,
  never a container built in `makeNSView`.** SwiftUI recreates representables
  freely; a per-render container detached and reattached the terminal view
  constantly, and a reattach with a torn-down surface makes libghostty build a
  *new* one — i.e. orphaned shells.
- **Agent detection must NOT rely on the `HOUSTON_PANE` env tag.** Panes spawn
  through setuid `login`, and macOS then reports *no* environment for the
  resulting process. Walk pids instead (`AgentDetect`, `isDescendantOfSelf`).
- **Selection is `SidebarSelection`, an enum — never a bare `String`.** A server
  row's id is also a `String`; with a `String?` selection, clicking a server set
  the selection to `"<pid>:<port>"` and Houston opened a shell in a directory of
  that name. `pane(for:)` also refuses non-directories as a backstop.
- **An empty `projectsDirs` must read back as empty.** Treating it as
  "unset → default `~/Apps`" meant removing the last sidebar folder silently
  resurrected it on the next settings read.
- **Anything a sidebar row's content reads must be in its `contentKey`.** The
  Active header's "+" menu reads the selection; with a title-only key the
  header never re-hosted and the menu kept the selection captured at launch
  (nil), so its per-project item never appeared.
- **Sidebar hover follows the LIVE pointer, never only the tracking area
  (2026-10-18).** `HoverTableView`'s `.inVisibleRect` tracking area is
  re-registered by AppKit only when the TABLE's frame changes — and once
  the list is at least as tall as the clip, the table is content-sized, so
  a window resize moves the clip (SwiftUI lays the host out after AppKit's
  resize pass) without touching the table. The area kept its stale
  window-space rect: the rows that slid out of it (the bottom ones in a
  shorter window) got no mouseMoved, while clicks — hit-tested live — still
  landed. Symptom: "hover works at one window height, not another". The
  table now re-registers the area on clip/scroll geometry changes AND
  derives hover from a local mouseMoved monitor + live `hitTest` (which
  also keeps hover off under a flyout or sheet). Diagnosing it: lldb-attach
  and `hitTest:` down the sidebar — a cover shows as the root
  `NSHostingView` claiming the point; synthesized `sendEvent:`/`postEvent:`
  mouseMoved events do NOT drive tracking areas (AppKit uses the real
  cursor), and `CGEventPost` needs Accessibility access, so only a real
  pointer exercises hover. And never `removeObserver(self)` on an
  NSTableView: it strips AppKit's own clip-view observers too, and the
  column stops resizing to the scroll view (every label truncated).
- **One layer draws each highlight.** Selection *and* hover are both drawn by
  `RowChrome`; `table.selectionHighlightStyle = .none`. Every highlight bug in
  this sidebar (three separate times) was two layers drawing the same thing with
  different geometry.
- **Sidebar shows only sessions Houston hosts** (`ActiveSession.isHoustonOwned`,
  decided by walking the parent chain — the tree is `Houston → login → bash →
  claude`, so the immediate parent isn't enough). Houston can *observe* any
  session but can only *display* ones whose pty it owns.
- **"Active" means an agent process is running**, not that a session file
  exists — instant, and works for agents that write no session file. Only Claude
  Code publishes usage on disk, so context % is Claude-only by design.
- **Layout: three traps that all look like "the UI collapsed into a band".**
  (1) `HSplitView` is NSSplitView-backed and sizes to a *fitting* height instead
  of filling its parent — use a plain `HStack` with the hand-drawn
  `splitDivider`. (2) `NSViewRepresentable` has **no intrinsic content size**, so
  `SidebarTable` and `TerminalHostView` each need
  `.frame(maxWidth: .infinity, maxHeight: .infinity)`; `List` was greedy on its
  own, an NSView is not. (3) The root goes in via `contentViewController`
  (`NSHostingController`), not a bare `contentView` — an NSHostingView assigned
  directly doesn't track the window's size.
- **The sidebar must never call `reloadData()` on the poll.** It discards and
  rebuilds every row view, and the entry list changes on every 2s tick *and*
  every click (a project moves Projects → Shells the moment its pane opens) —
  that was the visible flicker. `SidebarTable.apply(_:)` diffs entries with
  `inferringMoves()` — a section jump MUST be a `moveRow`, not remove+insert,
  or the row view (and its hosted SwiftUI content) is torn down mid-jump and
  flashes — and `contentKey` gates re-hosting so a row is only rebuilt when its
  own content actually differs. Three supporting rules, each a measured bug:
  structural updates run with `isSyncing` set (removing the selected row fires
  `selectionDidChange`, which otherwise writes nil into the SwiftUI binding
  mid-update); hover is re-derived from the pointer after rows shift (it's
  tracked by row index, and the old index names whatever row slid into it);
  and NSTableView applies batched calls *serially*, so removals go high-to-low
  against old offsets, inserts/moves low-to-high against new ones, with the
  move source located via a live mirror of the row order.
- **Detector scans never run on the main thread.** They shell out to
  `ps`/`lsof` and block on `waitUntilExit`; `AgentDetect.snapshot` used to run
  straight from the 2s timer and stalled the UI for the length of both. All
  three stores now run scans in `Task.detached` with a single-flight guard so
  a slow pass can't stack onto the next tick.
- **`readUsage` reads the transcript's tail (256KB), not the whole file.**
  Transcripts grow to tens of MB and are re-read every 2s; usage lives in the
  last assistant message. It falls back to a full read only when the tail's
  lines carry no usage at all (e.g. a giant trailing tool result).
- **Focus follows the sidebar selection into the terminal** (deliberate
  reversal, 2026-08-20): `select(_:)` calls `focusTerminal`, and
  `SidebarTable.onRowClick` re-fires it for a click on the already-selected
  row (no `selectionDidChange` then). Click a row → type immediately;
  arrow keys go to the shell, not sidebar navigation — that tradeoff is
  chosen, don't "fix" it back. Focus stays put if it's already in one of
  the tab's split panes.
- **`focusTerminal` must retry until the pane is mounted.** A first open
  mounts the pane on the *next* render pass, and one async hop isn't always
  enough — an in-flight animation (the onboarding dismissal springs) pushes
  the mount past it, and a single-shot `makeFirstResponder` silently drops
  focus: the terminal looks open but typing goes nowhere until the row is
  clicked again. `focusWhenMounted` retries (50ms × 10) until the view has
  a window and `makeFirstResponder` returns true.
- **Onboarding is a full-window takeover, and its dismissal is a
  choreographed handoff** (`OnboardingView`, `onboardingSeen`, replay from
  the footer gear). While it shows, `sidebarRevealed` keeps the sidebar at
  zero width and `EmptyStateView(skyLift: -56)` holds the empty state's sky
  at the welcome screen's lift, so the overlay's solar system and the one
  underneath are aligned; dismissal fades the overlay (0.25s), then one
  spring animates sidebar width + skyLift together — a single diagonal
  glide, no jump. Don't re-anchor the welcome solar system or the empty
  state's without keeping the two lifts equal.
- **The look is the Super DS paradigm (2026-12-21,
  `~/Apps/Super DS/paradigm.md`).** That file is the source of truth for
  how every control and surface looks; a component it doesn't name is
  styled like the ROLE it plays (action, field, in-flow surface, track,
  floating layer, modal, chrome, indicator). The values are COPIED into
  `Theme.swift`, not linked: the `SuperDS` Swift package is a local path,
  and Houston's libraries have to resolve for anyone. If the paradigm
  changes, change `Theme.swift` to match. The pieces:
  - **Tokens** (`HoustonChatUI/Theme.swift`): the paradigm's colour roles
    under their own names (`Theme.card`, `.popover`, `.muted`, `.accent`,
    `.primary`, `.hoverBg`, `.raisedBg`, `.brand` / `.ring`, …), with the
    older Houston names (`text`, `textSecondary`, `borderSidebar`,
    `menuFill`, `buttonFill`, …) aliasing them; `Theme.Control` (24 / 32 /
    36 / 40, every control snaps to one), `Theme.Radius` (sm 5, md 7,
    lg 10, xl 16, `item` 6 inside a floating list), `Theme.Fonts` (14 is
    the default; 12 metadata; 11 uppercase labels; 16 / 18 / 20 titles),
    `Theme.quick` / `.fast` / `.slow` / `.sheet`. Never a hex, a literal
    radius, a literal shadow or a system colour in a view.
  - **Surfaces** (`HoustonChatUI/Surfaces.swift`): `.elevation(_:)` (on
    the background SHAPE: fields xs, cards sm, floating md, toasts lg,
    modals xl), `.cardSurface` / `.mutedSurface` / `.floatingSurface` /
    `.toastSurface` / `.dialogSurface` / `.fieldSurface`, `.focusRing`,
    `.accentBar` (alerts; tool calls that need approval or failed),
    `Badge`, `TintChip`, `Kbd`, `CountBubble`, `SwitchStyle`, `Checkbox`
    / `CheckboxStyle`, `CornerCloseButton` (a dialog's 28pt close).
  - **Controls** (`Components.swift`): `HoustonButton` /
    `HoustonButtonStyle` (solid buttons are raised and move 1pt down when
    pressed; outline is the raised surface; ghost washes with `hoverBg`),
    `Spinner`, `InlineNotice` (the alert shape), `LinkButton`.
  - **States**: "on" is a solid `primary` fill (switches included: no
    green); selected inside a track is a RAISED pill on a `muted` track;
    highlighted or current in a list is `accent` (`rowSelected` /
    `rowHovered` washes on the frosted side chrome, which sits on glass).
  - **Colour is reserved**: `brand` for focus, info and AI activity,
    `destructive`, and `success` / `warning` for icons and dots. Text
    that must be green or amber keeps `textPositive` / `textWarning`: the
    status colours fail 4.5:1 as small text on the light page, which is
    why each hue exists twice.
  - **Links** are `LinkButton`: the text colour, medium, underlined
    always (40%, full under the pointer). Never `.buttonStyle(.link)`
    and never a tinted link.
  - **The accent** (gear ▸ Accent Color…, `AccentBox` / `ChatStyleStore`)
    is neutral `primary` until the user picks one; a picked colour still
    drives `ctaFill` (the send button) and `buttonActive*`.
  - **Dark is warmer and lighter than the paradigm, on purpose
    (2026-12-21).** The paradigm's dark page (`0A0A0A`, cards `171717`)
    read as "we darkened the app". Dark is a soft warm charcoal now:
    page `1E1E1C`, sidebar `191918`, card `242422`, popover / muted
    `2B2B29`, accent `3B3B38`, composer `282826`, text `F3F2ED`, prose
    `E2E0D9`. Light is the paradigm's, unchanged. The two window
    backgrounds (`MainWindowController`, `PreviewWindowController`) and
    the document editor's own tints carry the same family.
  - **Text is drawn like the Claude desktop app's (2026-12-21, values
    read from its stylesheets).** `main.swift` sets the app's
    `AppleFontSmoothing` default to 0 before anything draws: antialiased
    with no stem darkening, CSS's `-webkit-font-smoothing: antialiased`
    (measured: 15% less ink on a light page, 23% on dark). Chat prose is
    15pt on a 21pt line (`MarkdownBlockView.proseSize` / `proseLineGap`),
    one step above the 14pt UI; bold in prose is semibold (the mirror in
    `LinkLayout` must match).
  - **The chat composer has NO focus ring.** It always holds the
    keyboard, so the ring was a permanent coloured glow. Its edge is the
    plain input border; a text drag over it darkens the edge a step.
    Other fields keep the ring. Under a transcript's input, at the
    right: a small context meter and the model chip (`compact`), which
    is also what lifts the card off the window's bottom edge; the page
    colour is drawn from the card's middle down so the transcript never
    shows through that row.
  - **Menus are Houston's own, not NSMenu (2026-12-21,
    `HoustonChatUI/DropdownMenu.swift`).** A native menu can't be
    restyled, so every menu that opens in the window is drawn to the
    Super DS menu spec (numbers in the file's header, from
    `elements.css`): `DropdownMenu { rows } label: { }` in place of
    SwiftUI's `Menu`, `.dropdownContextMenu { rows }` in place of
    `.contextMenu`, `MenuPresenter.popUp(menu, at:in:)` /
    `.popUpContextMenu(menu)` for an `NSMenu` built elsewhere (the
    adapter reads titles, states, shortcuts, section headers and
    submenus). Rows are `.item` / `.check` / `.radio` / `.separator` /
    `.label` / `.submenu`. Never add a SwiftUI `Menu`, a `.contextMenu`
    or an `NSMenu.popUp` to the app. What stays native: the menu BAR,
    the menubar status item's menu, the system share picker, and a text
    view's own Cut / Copy / Paste menu. How it works: one borderless
    panel per level that never takes the keyboard (the key window keeps
    its first responder, so responder-chain actions still land), with a
    local event monitor owning keys, clicks, scroll and hover while a
    menu is up. `popUp` RETURNS AT ONCE, unlike NSMenu's: anything that
    ran "after the menu closed" belongs in `onClose` or the row's
    action. A pick runs on the next main-queue turn. The terminal
    library can't import the UI kit, so its right-click goes through the
    `TerminalKit.presentContextMenu` hook (set in `HoustonMCP.swift`).
    Lists inside flyouts that act as menus (rail flyouts, the bar's
    module dropdown, servers) take the same row metrics through the
    `\.floatingList` environment flag. A menu caps at 360pt tall and
    scrolls past that, so a long menu nests (the model chip's Effort,
    Permissions and Manage are submenus for that reason). A menu that
    must show every row passes `maxHeight: .infinity` (the gear's
    settings menu does); it is still held to the screen.
    `HOUSTON_MENU_SELFTEST=1 .build/debug/Houston` checks the builder,
    the layout arithmetic, the adapter, keys, clicks, submenus, and that
    a right-click layer still lets left clicks through; run it after
    touching the file.
  - The terminal's colors come from a `TerminalTheme` (design-matched by
    default, or any `GhosttyThemeCatalog` theme via the footer gear) and
    are NOT part of this; font/cursor/padding ride in the base
    `TerminalConfiguration` so they hold across themes, and
    `controller.setTheme` restyles running shells. The ghostty surface
    tracks the appearance itself.
  - Copy-to-clipboard is `CopyIconButton` (hover chrome + checkmark
    confirm).
- **`sendText` is a paste, not typing.** `ghostty_surface_text` delivers text
  as a bracketed paste, so zsh leaves a pasted trailing `\n` sitting
  highlighted in the line editor instead of executing it — `claude\n` just sat
  at the prompt. `TerminalPane.send` peels a trailing newline off and delivers
  it as the `text:\r` binding action, which writes the CR raw to the pty like
  a real Return keypress.
- **The Claude statusline command must be single-quoted.** Claude Code hands
  `statusLine.command` to `sh -c`, and Houston's feed script lives under
  `Application Support` — unquoted, the shell executed
  `/Users/…/Library/Application`, the status line silently blanked, and the
  feed never ran. `StatusLineFeed.statusLineCommand` wraps the path in quotes;
  the state check accepts both forms.
- **The status bar's data comes from Claude's own statusline hook, not
  transcripts.** `StatusLineFeed` (with user consent — it rewrites
  `~/.claude/settings.json`, backing the old value up for restore) installs a
  script that dumps the statusline JSON payload to
  `Application Support/Houston/statusline/<HOUSTON_PANE>.json` and prints
  nothing, which blanks the in-terminal status row *and* suppresses the hint
  badges. The payload carries the model's real context-window size (no
  `contextWindow(for:)` guessing), session cost, and account rate limits.
  Claude re-runs the hook on events (assistant message, /compact, permission
  mode change), **not** on a timer, and a *running* session keeps its cached
  command until its next real interaction — don't expect an installed feed to
  take over an idle session.
- **Assigning `contentViewController` resizes the window to the view's fitting
  size** — with `sizingOptions = []` that's ~1×1, an invisible window. The
  debug build masked it for months: its frame autosave restored a saved size
  over the collapse, and only the packaged app's fresh prefs domain exposed
  it. `MainWindowController` re-asserts the default size after assignment and
  refuses to restore a degenerate (<400×300) saved frame.
- **Window frame and sidebar width persist in `settings.json`, not the frame
  autosave.** Debug and packaged builds have different UserDefaults domains,
  so the autosave never carried between them; `WindowFrameSaver` (the window
  delegate) writes `windowFrame` `[x,y,w,h]` on move/resize-end and restore
  prefers it over the autosave (kept as fallback). Same degenerate-frame guard
  on save and restore, plus an on-some-screen check; `sidebarWidth` is written
  on divider-drag end and clamped to the 180–420 drag range on read.
- **Server health probes must hit `localhost`, not `127.0.0.1`.** Node dev
  servers routinely bind only the IPv6 loopback (`::1`); probing the IPv4
  address alone reported a healthy server as down (red icon). The hostname
  resolves both families. Probes are HEAD requests at most every 30s per
  server — a per-tick `GET /` keeps a Next.js dev server permanently
  recompiling.
- **The mission skills ship in the app.** `Resources/skills/{start-mission,
  handoff,log-mission,end-mission}` are copied into `~/.claude/skills` at
  launch when missing (`HoustonSkills.installMissing`), never overwriting the
  user's copies. The header's Handoff is `HandoffCoordinator`: /log-mission →
  watch `missionlog.md`'s mtime → /clear → /handoff — orchestrated by Houston
  because a session cannot `/clear` itself.
- **Peak hours is wall-clock, not API data.** The statusline payload carries
  no peak-hours fields (checked against the docs); `PeakHoursPill` ports the
  user's old statusline script: peak = 9:00–18:00 local.
- **`SVGIcon` renders bundled SVGs as template images** (`NSImage` decodes SVG
  natively on macOS 11+), so `foregroundStyle` tints them like SF Symbols —
  used for the rocket; `servers.svg` was simple enough to draw as a `Shape`
  (`ServerGlyph`) instead.
- **UI glyphs are Lucide, not SF Symbols (2026-09-22).** Every
  `Image(systemName:)` was replaced by `LucideIcon("<kebab-name>", size:)`
  (Components.swift, rides `SVGIcon.template`); the SVGs are vendored from
  `node_modules/lucide-static/icons` into `Resources/icons/lucide` — a name
  without a vendored SVG renders NOTHING, so copy the file when using a new
  icon. Icon-name params/properties hold Lucide names now (`systemName` →
  `icon`). Sizing: Lucide draws on a padded 24-grid, so an icon replacing an
  SF symbol at font size N wants `size: N + 2`. Brand art (rocket, redirect,
  houstonlogo, provider logos, `ServerGlyph`) stays non-Lucide.
- **Sessions die with Houston.** Accepted tradeoff — same as sessions dying with
  Ghostty today. To make them survive, launch `tmux new-session -A -s
  houston-<project>` instead of the bare shell; that's the whole change.
- **Repo: `Cougler/houston` (public).** The Electron app's history lives in
  the same repo — the Swift rewrite is grafted on top of it (`29de87b` is the
  last Electron commit), so the old code stays reachable without a separate
  archive repo.
- **The chat model list refreshes without a release (2026-09-23).**
  `ModelCatalog` (model chip ▸ Refresh Model List) merges two sources
  over the shipped defaults: the repo's curated `models.json` (raw
  GitHub, args CLI-verified — the authoritative labels/order) and
  models.dev's open catalog (no auth) for anything newer than the
  curated frontier that isn't already covered — filtered to the chat
  families each CLI runs (`isChatFamily`: no dated snapshots, no
  pro/mini/nano). The merge is cached under `Application Support/
  Houston/models.json` and re-applied at launch. Discovered args are the
  provider ids (`claude-fable-5-1`), which both CLIs accept verbatim.
  `ChatModelChoice.claude/openAI` are `@MainActor static var`s for this;
  `piModelIDs` stays compiled in, so a discovered model shows Pi grayed.
- **Updates come from GitHub Releases.** `UpdateChecker` polls
  `releases/latest` (public API, no auth) and compares the tag against
  `CFBundleShortVersionString` — so releases MUST be tagged `vX.Y.Z` with the
  DMG attached: `scripts/package.sh X.Y.Z && gh release create vX.Y.Z
  dist/Houston.dmg`. Debug builds have no bundle version and never auto-check;
  the footer pill / rail badge appear only in the packaged app.
- **Updates install in place (1.0.4+).** `UpdateInstaller` downloads the
  release DMG, mounts it, and refuses anything that isn't Houston: intact
  `codesign --verify --deep --strict`, `TeamIdentifier=4CDVHNL984`, and a
  passing `spctl` assess (i.e. still notarized). The swap moves the old
  bundle aside first (running executables keep their inode) and rolls back on
  failure; `ditto`, not FileManager copy — a plain copy can break the seal.
  Relaunch is a detached `sh` child that waits for our pid to exit. Only a
  packaged app self-installs; dev builds and DMG-less releases fall back to
  the browser. Installing relaunches Houston, so every entry point confirms —
  sessions die with Houston.

## History — deliberately removed, don't re-add
Houston began as a port of an Electron menubar app. Deleted 2026-08-11 (~3,200
lines):

- **Menubar popover UI** (ContentView + Projects/Servers/Skills/Settings tabs +
  ProjectDetailView) — duplicated the desktop window over the same data.
- **Onboarding flow** (~1,270 lines) — walked users through the Accessibility
  permission that embedded terminals made unnecessary.
- **AppleScript spawn path** (TerminalAdapter, AppleScript, Permissions,
  MissionLauncher) — drove Ghostty by *synthesising System Events keystrokes*
  and polled `~/.claude/sessions/` for 30s hoping to find what it spawned.
  Owning the pty replaced all of it; `/start-mission` is now a pty write.
- Settings shrank to `projectsDir`; the Electron-era keys have no consumer.

Removed 2026-12-19: **Reminders** (`TrackedStore`, the `/track` skill,
the titlebar flyout, the menubar popover's Reminders page) and the
**GitHub Inbox** (issue/PR module, headless PR review, policy/triage/
escalation, "Work on it"). The app had grown bloated; both were cut to
slim it down. The sidebar's branch rows still show PR status through the
slim `Services/GitHub.swift`. The menubar popover is servers only.

Removed 2026-12-15: **Tasks** — the workspace module, the titlebar Tasks
flyout and All Tasks sheet, the menubar popover's Tasks page, ⌘S "Add
Selection to Tasks", and the onboarding slide. Unused. Reminders (the
sheet's old second tab) stand on their own now, and the web preview's
saved changes (`AnnotationStore`) stay, relabeled "Saved changes" /
"Save for Later".

## What's Next
- Verify keyboard nav (arrows, type-ahead) in the sidebar — the reason for the
  `NSTableView` wrapper, not yet confirmed by hand.
- Terminal focus after switching panes is unverified.
- The bottom status strip exists now: `StatusBarView` under the terminal,
  fed by `StatusLineFeed`/`StatusLineStore` (see Gotchas), reusing
  `ContextBar` + `formatTokens` + `Theme.Context`. The transcript-based
  pipeline (`ProcessDetect` → `ActiveSessionStore`) still runs and is still
  used for selection pruning; the status bar does not use it.
- The header's Skills button opens `~/.claude/skills` in Finder as a
  placeholder — the design doesn't define its behaviour.
