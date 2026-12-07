# CedarNotes vs Granola: gap list and build plan

Source: Granola's own help center (docs.granola.ai, index at https://docs.granola.ai/llms.txt) and its site. Pages read: Granola 101, AI-enhanced notes, templates, taking notes, transcription, chatting with meetings, recipes, pre-meeting briefs, follow-up emails, snapshots of shared screens, plus the full feature index.

Rules for every area: no subscriptions or fees, speech and AI stay on this Mac, unsigned Apple-silicon build, nothing tested on Phil's Mac (CI only), and anything CI cannot prove is listed as "not CI-testable" in the area's report.

## What CedarNotes already has
Auto-detect Zoom/Meet/Teams, on-device transcription, on-device summary (v0.5.1: chunked, fallback, backfill), speaker labels and naming, live transcript with "Ask about this meeting", Google Calendar connect, Granola/Zoom import, Markdown/JSON export, encryption at rest, in-app updater, People/Companies extraction, start-capture prompt, permissions check, smart titles.

## Gap list

| Granola feature | How it works in Granola | CedarNotes today | Plan |
|---|---|---|---|
| Private notes you type during the call | Notepad, markdown, checkboxes; your points guide the AI notes | Missing | Area 1 Notes |
| Templates (built-in, custom, `/` picker, favorites) | Pick a structure for the summary; regenerate with another | Missing | Area 1 |
| Regenerate and edit AI notes | Re-run with template/edit text | Summarize button only | Area 1 |
| Source traceability | Click a note line, see the transcript quotes behind it | Missing | Area 1 |
| Chat across meetings (one, folder, selection, all) | Cmd+J chat, cites meetings, can edit notes | Single meeting only | Area 2 Chat |
| Recipes (saved prompts) | `/` menu: follow-up email, action items, etc. | Missing | Area 2 |
| Folders / organization | Folders, add/remove notes | Missing | Area 3 Library |
| Trash and restore | Deleted notes can be restored | Missing (hard delete) | Area 3 |
| Transcript auto-delete, PII redaction | Retention and redaction settings | Missing | Area 3 |
| Transcript search, copy/delete parts | Search, edit transcript | Basic search | Area 3 |
| Calendar sync incl. Outlook, upcoming meetings | Google + Outlook calendars, list of next meetings | Google only | Area 4 Prep (Apple Calendar via macOS accounts incl. Outlook/Exchange/iCloud, plus ICS links) |
| Notifications (meeting soon, notes ready) | System notifications | Missing | Area 4 |
| Pre-meeting briefs | Overnight prep from earlier notes, calendar, web, optional Gmail | Missing | Area 4 (from your own notes and the event; no web or Gmail lookups) |
| Follow-up email drafts | Draft after external meetings, send via Gmail | Missing | Area 4 (draft opens in Mail; no sending by the app) |
| Live meeting indicator, pause | Floating indicator, pause/resume | Missing | Area 5 Capture |
| Snapshots of shared screens | Auto screenshots added to the note | Missing | Area 5 |
| Consent ("Heads Up") messaging | Copyable notice for participants | Missing | Area 5 |
| Custom vocabulary / jargon | Boosts names and terms | Missing | Area 6 Language |
| Multi-language (32 in Granola) | Choose language | English only | Area 6 (languages Apple's on-device engine supports) |
| Import transcripts (paste, VTT/SRT) | Turn a transcript into a note | Granola/Zoom import only | Area 6 |
| Voice Typing (dictate in any app) | Hotkey, dictation styles, dictionary | Missing | Area 7 VoiceTyping |
| People and Companies directory | Auto-built from meetings, chat per person/company | Extraction only, no directory | Area 8 People |
| Profile and preferences context | Your role/context shapes summaries | Missing | Area 8 |
| Year-in-review (Crunched) | Stats on your meetings | Missing | Area 8 |
| Export (CSV etc.), sharing | Share links, Slack, Notion, CSV | Markdown/JSON | Area 9 Share |
| Integrations: Slack, Notion, Zapier, webhooks, MCP, API | Push notes elsewhere; agents read notes | Missing | Area 9 (your own webhook URLs and tokens, plus a local MCP/API server) |
| Mobile (iOS, Android), Apple Watch, phone calls | Separate apps | Mac only | Not buildable here (needs separate apps and App Store signing) |
| Teams: workspaces, shared folders, user groups, admin, SSO, customer calls | Server-backed sharing | Single user | Not buildable without a hosted service (and a fee) |
| Cloud AI model choice | Pick hosted models | On-device by rule | Not planned (conflicts with the on-device rule) |

## Architecture (for builders)

Repo: philwill801/cedarnotes (Swift package, `Sources/CedarNotes`). Base branch: `main` at the scaffold commit.

Each area owns ONE folder, `Sources/CedarNotes/Features/<Area>/`, with a stub `<Area>Feature.swift` already wired in:
- `<Area>SidebarLink` view (sidebar entry; set `FeatureNav.shared.route`)
- `<Area>RouteView` (full-pane screen)
- `<Area>DetailSection(meeting:)` (section under an open meeting's header)
- `<Area>Feature.start()` (launch hook) and `.meetingFinished(id:)` (call finished)
- `<Area>Tests.run()` returns `(name, passed)` pairs; CI runs them with `CedarNotes --features-test`.

Rules:
1. Edit only your own folder. New tables: create them yourself in your own code with `Database.shared.exec("CREATE TABLE IF NOT EXISTS ...")` (exec/prepare/bindText/columnText are now internal). Prefix table names with your area.
2. Read existing data through `Database.shared` (meetings, segments, transcript). Do not change `Meeting` or existing tables. Exceptions: Library may edit `Database.meetings()` to hide trashed calls; Capture may edit the start/stop region of `AppState` for pause; Notes and People may add an overload next to `Summarizer`'s public function in their own folder, not edit it.
3. Anything shared (AppState, ContentView, MeetingDetailView, SelfTest, workflows, Info.plist, Package.swift) is integrator-only. If you need a change there, say so in your report with the exact lines.
4. On-device only. No network calls except ones the user configures (webhook URLs, Slack, Notion, ICS links). No third-party packages.
5. Apple FoundationModels code must sit inside `#if compiler(>=6.2)` and `#if canImport(FoundationModels)` and have a non-model fallback; the Intel CI job cannot compile it, so write it carefully and keep it tiny.
6. Push your branch `feature/<name>`. The Intel runtime-verify workflow runs on every branch push (builds and runs `--features-test`). The macOS 26 build only runs on `main`. Keep pushes to a minimum (runner capacity is limited).
7. Acceptance tests below must exist in `<Area>Tests.run()` and pass. Add more as needed. Tests use seeded temporary data, never real user data.
8. Report: branch, commit, what works, what is NOT CI-testable.

## Areas

### 1. Notes and templates — branch `feature/notes-templates`, folder `Features/Notes`
Build: private notes editor (markdown, checkboxes, highlight marks) available during and after a call; typed notes steer the summary. Templates: 8+ built-ins (General, 1:1, Standup, Sales call, Interview, Customer discovery, Project update, Board), custom create/edit/delete, favorites, `/` picker, regenerate any call with a chosen template. Editable summary. Source traceability: each summary line links to the transcript segments it came from (deterministic text matching).
Tests: template CRUD round trip; at least 8 built-ins each with a non-empty prompt; typed notes appear in the generated summary prompt; traceability returns the right segment for a line quoted from a seeded transcript; checkbox toggle function.
Not CI-testable: real Apple Intelligence quality.

### 2. Chat and recipes — branch `feature/chat-recipes`, folder `Features/Chat`
Build: chat pane (Cmd+J) over one meeting, a selection, a list of meeting ids (so Library folders and People can pass theirs), or everything; retrieval ranking in Swift (BM25 style) over transcripts, summaries and notes; answers cite meeting and timestamp; fallback answer that quotes the best transcript lines when no model works. Recipes: create/edit/delete, `/` menu, defaults (follow-up email, action items, decisions, weekly recap, prep for the next call, feedback on how I ran the call). Chat can rewrite a summary with Undo.
Tests: retrieval ranks the right seeded meeting first; scope filtering; recipe CRUD and `/` filtering; fallback answer includes a quote with its timestamp; rewrite then Undo restores the original.

### 3. Library — branch `feature/library`, folder `Features/Library`
Build: folders (create, rename, delete, add/remove calls, multi-select), trash with restore and purge (soft delete), retention setting (auto-delete transcripts and audio after N days, off by default), PII redaction (emails, phone numbers, card and SSN-like numbers) applied on demand and on export, stronger search (title, summary, transcript, notes; filter by folder, date, person), copy and delete parts of a transcript, pin/favorite.
Tests: folder membership round trip; trash then restore then purge; retention deletes only calls older than N; redaction masks seeded PII and leaves normal text; search filter by folder and date.

### 4. Calendar and prep — branch `feature/calendar-prep`, folder `Features/Prep`
Build: Apple Calendar via EventKit (covers Outlook, Exchange, iCloud, Google accounts set up in macOS) plus ICS subscription URLs, merged with the existing Google events into one upcoming-meetings list with Join & Record; notifications (starting soon, notes ready); pre-meeting brief per upcoming meeting built on-device from past calls with the same people or company, open action items, and the event agenda; follow-up email draft after calls with outside guests, opened in Mail (never sent by the app).
Tests: ICS parser on sample files (recurring, all-day, time zones); brief builder pulls the seeded earlier meeting and its action items; follow-up draft text includes attendees and action items; notification schedule function.
Not CI-testable: real calendar access prompts, delivered notifications.

### 5. Capture — branch `feature/capture`, folder `Features/Capture`
Build: floating live indicator (elapsed time, pause/resume, stop), pause that stops feeding audio to transcription, snapshots of shared screens (low-rate frames from ScreenCaptureKit while someone presents, skipping near-duplicates, stored encrypted, shown as a gallery in the call), copyable consent notice ("Heads Up") with a one-click copy to clipboard.
Tests: duplicate-frame check on synthetic images; pause state machine; snapshot encrypt/decrypt round trip; consent text templates.
Not CI-testable: real screen sharing capture, the floating window on screen.

### 6. Language and import — branch `feature/language-import`, folder `Features/Language`
Build: custom vocabulary (names, jargon) fed to the speech engine where it supports it, plus a post-transcription replacement list; language choice from locales the on-device engine really supports, summaries in that language; import transcripts by paste or file: VTT, SRT, TXT, Zoom and Teams transcripts.
Tests: VTT and SRT parsers on samples; replacement list applied; vocabulary bias list built; supported-locale list non-empty and filtered.
Not CI-testable: recognition gain from vocabulary, non-English recognition accuracy.

### 7. Voice typing — branch `feature/voice-typing`, folder `Features/VoiceTyping`
Build: global hotkey (push-to-talk or toggle) that dictates on-device into whatever app is focused (paste then restore the clipboard), dictation styles (casual, formal, bullets) via rule-based cleanup (filler words, punctuation, capitals), personal dictionary, small floating mic indicator, settings pane.
Tests: style and cleanup functions on samples; dictionary replace; clipboard save/restore logic with a fake pasteboard; hotkey config parsing.
Not CI-testable: global hotkey, typing into other apps, microphone dictation.

### 8. People, profile, insights — branch `feature/people-insights`, folder `Features/People`
Build: People and Companies directory built from extracted names and calendar attendees, a profile page per person or company (calls, notes, open action items, chat scoped to them), merge and rename duplicates, "About me" profile (role, company, glossary, summary style and length) that feeds summaries, year-in-review stats (calls, hours, top people and topics, busiest day) computed locally.
Tests: directory aggregation on seeded calls; merge keeps all calls; stats numbers match seeded data; profile text appears in the summary prompt.

### 9. Share and integrations — branch `feature/share-integrations`, folder `Features/Share`
Build: export per call or in bulk as Markdown, PDF and CSV; system share sheet; Slack incoming-webhook post and a generic webhook fired when a call finishes (URLs the user pastes, stored in Keychain); Notion page creation with the user's own integration token; action items to Apple Reminders; a local MCP and REST server on localhost with a token (read-only by default) so other AI tools can read notes.
Tests: payload builders; CSV escaping; PDF is non-empty and has pages; local server round trip in CI (valid token 200, missing token 401, read-only blocks writes).
Not CI-testable: real Slack, Notion and Reminders accounts.

## Integration order
Integrator merges branches one at a time into `main`, resolves wiring, runs the full CI (including the macOS 26 build), and cuts one final release. Order: Library, Notes, Language, People, Chat, Prep, Capture, Share, VoiceTyping.
