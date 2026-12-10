## Where things stand

Houston now has a ticket-processing side beside chat, terminal and docs. Release 1.0.53 shipped on 2026-11-17. The Docs editor was then rebuilt with a slash menu, real blocks and a Notion-style layout. That last piece is built and tested but not committed.

Nothing from the Docs editor work is committed or released yet. The dev build has it, the installed 1.0.53 does not.

## Direction

Aaron wanted Houston to help people process tickets in their own repo, with adjustable human-in-the-loop thresholds. The decision on 2026-11-04 was additive, not a pivot: one app, several basic useful functions. Terminal, chat and docs stay as they are.

## Ticket pipeline

| Phase | What | State |
| --- | --- | --- |
| 1 | Inbox: open issues and PRs through the `gh` login, read-only | Built, released |
| 2 | One headless Claude review per PR in a throwaway worktree, verdict card | Built, released |
| 3 | Per-repo policy, triage, second model, escalation, Work on it | Built, released |
| 4 | Issue to implementation to PR | Not started |
| 5 | Run ledger, budgets, rate-limit-aware pausing | Not started |

Verified: all triage rules and a full review run on a local fixture repo.

Not verified: the automation loop and the Inbox UI against a real PR. The Houston repo has no open PRs.

## Release 1.0.53

- Committed everything as 9c40fff and pushed main.
- First two notarization attempts failed with Apple's 403 for an unsigned agreement. Notarized once the agreement had propagated.
- Published the GitHub release and the site DMG. Both verified at the same size.
- The site repo still has an uncommitted version bump in its site file.

## Docs editor rebuild

- **Slash menu:** type `/` at a line start or after a space. Filters as you type, arrows and Return to pick, Esc to close.
- **To-do blocks:** clickable checkboxes, saved as standard task markdown.
- **Tables:** a real grid. Tab moves between cells and grows the table, right-click edits rows and columns.
- **Callouts and images:** callouts save as GitHub alerts. Images are copied into an assets folder beside the document.
- **Layout:** no toolbar. A large page title, one centered column, and a format bar that floats over selected text.

The first table was only raw markdown text, which is what prompted the real build.

## Open items

- Look at the editor by eye: table borders, callout colors, title position, floating bar placement.
- Toggle blocks are not built.
- Commit the Docs editor work.
- Phase 4 of the ticket pipeline.
