# CedarNotes

A private, local-first meeting notetaker for macOS — Granola-style, with no
subscriptions and no cloud. See SETUP.md for build and setup.

- Captures system audio + microphone (ScreenCaptureKit + AVAudioEngine), no bot
- Auto-detects meetings, auto start/stop
- Live on-device transcription (Apple Speech framework)
- Who said what: You vs Others live; post-meeting per-speaker split (sherpa-onnx)
- Summaries on-device (Apple Intelligence or Ollama)
- Searchable local library (SQLite FTS5)
- Imports your old notes: Granola's on-Mac data (cache-v3.json) and Zoom
  transcripts (.vtt), plus any markdown/text notes
- Exports everything in open formats (one Markdown file per meeting plus a
  single JSON document) so your notes are never locked in

Everything stays on the Mac.

## Development

```bash
bash build.sh          # build CedarNotes.app
bash tests/run-tests.sh # compile + run the importer test suite
```

Layout: `Sources/CedarNotes/{Audio,Transcription,Detect,Summarize,Store,Import,UI}`,
`Resources/` (plist, diarization helper, icon), `tests/` (importer tests with
fixtures). No secrets or credentials in this repo.
