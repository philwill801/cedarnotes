# CedarNotes setup

CedarNotes is your private meeting notetaker for this Mac. It listens to Zoom,
Google Meet, Microsoft Teams, and any other call (no bot joins), transcribes on
this Mac, splits speakers, summarizes, and keeps every meeting searchable.
No subscriptions, no accounts, no cloud: audio and transcripts never leave this Mac.

## 1. Build (one time, ~5 minutes)

Open Terminal and run:

```bash
xcode-select --install          # skip if it says already installed
cd ~/Downloads/cedarnotes       # wherever you unzipped this project
bash build.sh
```

When it finishes you have `CedarNotes.app`. Move it to /Applications if you like.

## 2. First launch: approve three permissions

Open CedarNotes.app. It lives in the menu bar (waveform icon). macOS will ask
for three permissions the first time you record; approve each:

1. **Screen & System Audio Recording** — captures the other people on the call.
   Only audio is captured, never screen content.
2. **Microphone** — captures your side.
3. **Speech Recognition** — transcribes on-device.

If you ever need to change these: System Settings > Privacy & Security.

## 3. Use it

- **Automatic**: with "Auto-detect meetings" on (default), CedarNotes starts
  recording about 10 seconds after a call begins and stops about 30 seconds
  after it ends. The menu-bar icon turns into a red record dot.
- **Manual**: menu bar icon > Start Recording / Stop Recording.
- **After each meeting**: the app splits speakers (Speaker 1, Speaker 2…) and
  writes a summary. Both take a minute or two; watch the spinner in the list.
- **Rename speakers**: open the meeting, click a speaker chip (e.g. Speaker 1),
  type their name. Renames apply to that meeting.
- **Search**: the search box above the meeting list searches every transcript.
- **Copy**: Actions > Copy transcript puts the whole thing on the clipboard.

## 4. Summaries (automatic, free)

On macOS 26 with Apple Intelligence, summaries just work. On older macOS,
install Ollama once (free, local):

```bash
brew install ollama  # or download from ollama.com
ollama pull llama3.1:8b
```

The app finds it automatically. Without either, transcripts and speaker labels
still work; click Summarize later after setting one up.

## 5. "Who said what" speaker labels (one-time setup, free)

Live transcripts separate **You** from **Others** exactly. To split Others into
Speaker 1, Speaker 2, etc. after each meeting, run once:

```bash
bash CedarNotes.app/Contents/Resources/setup-diarization.sh
```

This creates a small private Python environment for CedarNotes under
`~/Library/Application Support/CedarNotes/diarization/` (nothing system-wide,
works with any Python 3), installs the open-source sherpa-onnx package there,
and downloads two free model files (no account needed). About 2 minutes and
500 MB.

Notes:
- Labels come out as Speaker 1/2/3 until you rename them; the model separates
  voices but does not know names.
- The split runs after the meeting ends, not live.
- Overlapping speech or very similar voices can occasionally merge into one
  speaker; call audio quality is the main factor.

## Importing your old notes (Granola, Zoom)

Open CedarNotes and look at the bottom of the sidebar:

- **From Granola** (appears when Granola is installed): reads Granola's data on
  this Mac and imports every meeting transcript, labeled You vs Others, with
  original dates and titles.
- **From Zoom** (appears when ~/Documents/Zoom exists): scans your local Zoom
  recordings folder for transcript (.vtt) files and imports them with speaker
  names and timestamps.
- **Import...**: pick any files or folder yourself - Zoom .vtt transcripts,
  exported Granola notes (markdown), or plain text notes.

Imports land in the same library, grouped by day and labeled by source. They
are searchable, summarizable, and deletable like any recorded meeting. Running
an import again skips what's already in the library.

## Exporting your notes (never locked in)

Click **Export** at the bottom of the sidebar and pick a folder. CedarNotes
writes a "CedarNotes export" folder there with one Markdown file per meeting
(title, date, source, summary, and the full timestamped transcript) plus one
cedar-notes-export.json with the whole library in a machine-readable form.
Both are open formats you can take to any other service.

## Where your data lives

`~/Library/Application Support/CedarNotes/` — the SQLite library plus one audio
file per meeting (kept for speaker re-splitting). Delete a meeting in the app
and both are removed. To remove everything, quit the app and delete that folder.

## Legal note

Recording calls is your responsibility to disclose. Utah is a one-party-consent
state, but participants in other states may require all-party consent. When in
doubt, say you're recording.

## Known limits (v0.4)

- Built for macOS 14+, best on Apple Silicon.
- Transcription language: English.
- Very long silences in a call can split a meeting into two recordings.
- This build was written without a Mac to compile on; if anything fails to
  build, send the exact error output and it will be fixed.

## Google Calendar OAuth credentials

`Sources/CedarNotes/Calendar/GoogleOAuthConfig.swift` is generated and
gitignored. `build.sh` runs `Scripts/gen-oauth-config.sh` automatically: with
`config/oauth-client.json` present (the Google Cloud Console "Desktop app"
client download) it injects the real client ID/secret; without it the app
builds with placeholders and Google sign-in reports that it is not configured.
Never commit the generated file or the JSON. To edit the config source, edit
`GoogleOAuthConfig.swift.template` and re-run the script.
