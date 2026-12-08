# Granola vs CedarNotes: audit of Dec 8, 2026

Sources read live on Dec 8: the full Granola docs index (https://docs.granola.ai/llms.txt, 195 pages) and these pages in full:
notifications, transcription, snapshots, workflows in Chat, chatting with meetings, recipes, agent brief, pre-meeting briefs, follow-up emails, dictation history and privacy, spelling names and terms, AI-enhanced notes, templates, people and companies, Crunched, webhooks, MCP, exporting notes, customizing transcription, transcribing policies, stop transcription.
All under https://docs.granola.ai/help-center/ (and /api-reference for the API).
Rules for what counts as buildable: no fee or subscription, AI and speech on this Mac, Mac only, no hosted server, unsigned build.
"Built" means present in 0.6.x source. Nothing below is proven on Phil's Mac.

## A. Not buildable under the rules
| Granola feature | Why not |
|---|---|
| iPhone, Android, Apple Watch, phone-call recording, mobile voice typing | Separate apps and App Store signing |
| Workspaces, shared Spaces and folders, user groups, customer calls, SSO/SCIM, MDM deploy, transfer between workspaces | Needs a hosted multi-user server |
| Share links to notes on the web, Heads Up pages, participant "stop Granola" control, Watermark pages | Needs hosting |
| Analytics API, Audit API, Legal holds API, admin policies, HIPAA/BAA, SOC 2 | Team and enterprise admin, server side |
| Cloud model choice (GPT, Claude), model training opt-out | Conflicts with on-device rule |
| Web search and LinkedIn in briefs, Gmail-thread context | Needs network services or a Google mail scope (Gmail read is possible only with Phil's own Google sign-in and is listed as optional in H3) |
| Granola Crunched emailing, billing, referrals, nonprofit | n/a |

## B. Built (parity on paper)
Auto-detect Zoom/Meet/Teams, on-device transcript, speaker labels and naming, summaries with templates, private notes guiding the summary, regenerate, edit, Trash and restore, folders and pin, retention, redaction, search, chat across calls with recipes, People and Companies, About-me profile feeding summaries, year in review, upcoming meetings from Apple Calendar/Outlook/ICS/Google, start notification, briefs on demand, follow-up email draft in Mail, snapshots of shared screens, pause, live indicator, consent notice, voice typing (hotkey, styles, dictionary), languages and vocabulary and replacements, transcript import (VTT, SRT, Zoom, Teams, paste or file), export (Markdown, JSON, CSV, PDF), Slack, Notion, Reminders, generic webhook (Zapier/Make), local MCP and REST server, in-app updates, encryption at rest.

## C. Buildable gaps (to build for 0.7.0), ranked
1. **Chat that does things, with a review step.** Granola Chat drafts and sends an email, posts to Slack, finds a time and creates a calendar event. It also edits summaries, titles, private notes and folders, imports pasted transcripts, scopes to selected meetings, a folder, a person or a company, takes file uploads for context, and accepts voice input. Ours answers questions, has recipes and summary rewrite only. Build: email draft (Mail), Slack post (existing webhook), calendar event with free/busy check and suggested times (EventKit), edit/regenerate/rename/folder commands through chat, import transcript in chat, selected-meetings/folder/person/company scope, attach a file as context, dictate into the chat bar. Nothing is sent or created until Phil confirms.
2. **Agent brief ("My context").** Granola builds a brief of your priorities, key relationships, projects, glossary, habits, communication style and role from your meetings, lets you edit each card, refreshes overnight, and serves it to connected AI tools (`get_agent_brief`). Ours has a hand-typed About-me. Build: on-device generated brief after 10 calls, editable cards, nightly refresh, used in summaries, exposed through the local MCP server.
3. **Automatic pre-meeting briefs.** Granola prepares them overnight for external meetings and shows them at the top of the note. Ours are on demand. Build: generate overnight and at launch for upcoming meetings with outside guests, show on the note, skip when nothing useful.
4. **Granola-style pop-ups and detection.** One-minute-before pop-up (only events with 2+ attendees), ad-hoc detection when the mic is in use with "Huddle/Call/Meeting detected" wording, a 15-minute association with the nearest calendar event, per-app mute, reposition window for meetings, own pop-up windows rather than system banners. Ours has system notifications with a lead time and a start prompt.
5. **Transcription lifecycle.** Auto-stop when the call ends (app releases the mic, scheduled end), after 10 minutes without speech, and on sleep; resume on the same note after it ended; button to split back-to-back calls; copy or delete sections from the live transcript panel. Ours has pause, live indicator and range tools in Library.
6. **Voice typing parity.** History (copy, delete, clear, retry within 24 hours with encrypted audio), auto-deletion period (off, 24 h, immediately), dictionary of up to 300 terms, auto-add a word when you correct a spelling, smart context (app, window and nearby text through Accessibility, password fields skipped) so styles follow the app (email, work chat, personal chat, other), spoken-phrase replacements, a pill with error and retry. Ours has hotkey, style, dictionary and clipboard-safe paste.
7. **Local API, MCP and webhooks at Granola's level.** Granola MCP/API tools: list, search and get meetings, search transcripts, get transcript, folders (list, create, update), update title, update private notes, update summary, list templates, get attachment, import transcript, delete note or transcript, get agent brief. Webhooks: signing secret, test event, retries, per-folder filter, notes-changed events. Ours has list/search/get/set_summary and a plain webhook. Build the rest on the local server, signed webhooks with retries.
8. **CRM sync.** HubSpot, Salesforce, Attio, Affinity, Pipedrive: push notes to records by folder or attendee, using Phil's own API tokens (free). Zapier is already covered by the webhook.
9. **Notes extras.** More built-in templates (Granola ships many: sales, 1:1, stand-up, user interview, candidate interview, board, retro, discovery, etc.), attachments and pasted images in notes, per-meeting template memory, recipes shared as files and a curated "Discover" set, "made for single or multiple meetings" scope on recipes.
10. **Home and navigation.** Command palette (Cmd+K: go to people, companies, new note, search), "+ New note" for ad-hoc calls, home with Coming up and the chat bar, rename an upcoming meeting, add attendees to a note, private prep notes before the meeting starts, Cmd+J that works from any screen.
11. **Transparency helpers.** Copy-paste disclosure text and an optional automatic message in the meeting chat on Zoom, Meet and Teams (through Accessibility, best effort and not testable in CI). The Heads Up pages themselves need hosting and are not buildable.

## D. Not verified on a real Mac
Everything in B and C needing audio, hotkeys, Accessibility, screen capture, calendar or notification prompts, Slack/Notion/CRM accounts, Apple Intelligence quality.
