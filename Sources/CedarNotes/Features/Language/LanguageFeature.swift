import SwiftUI
import Speech
import UniformTypeIdentifiers

// Area "Language" (branch feature/language-import): speech language, custom
// vocabulary, post-transcription replacements, summary language, and transcript
// import (paste or file: VTT, SRT, TXT, Zoom, Teams). Owned by one builder.
// Edit ONLY files under Features/Language/. Shared files are wired once by the
// integrator: the speech engines need the LanguageStore hook lines listed in
// this area's report (locale + contextualStrings + applyReplacements).

struct LanguageSidebarLink: View {
    var body: some View {
        Button { FeatureNav.shared.route = .language } label: {
            Label("Language & Import", systemImage: "globe")
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
        .padding(.vertical, 2)
    }
}

/// Full settings + import screen for speech language, vocabulary, replacements
/// and transcript import.
struct LanguageRouteView: View {
    @EnvironmentObject private var state: AppState
    @State private var locales: [Locale] = []
    @State private var speechId = LanguageStore.speechLocaleId
    @State private var summaryId = LanguageStore.summaryLocaleId
    @State private var vocab: [String] = []
    @State private var newPhrase = ""
    @State private var rules: [LanguageStore.Replacement] = []
    @State private var newFrom = ""
    @State private var newTo = ""
    @State private var importTitle = ""
    @State private var importDate = Date()
    @State private var paste = ""
    @State private var importMessage = ""
    @State private var pickingFile = false

    private static let importTypes: [UTType] = {
        var types: [UTType] = [.plainText, .text]
        if let vtt = UTType(filenameExtension: "vtt") { types.append(vtt) }
        if let srt = UTType(filenameExtension: "srt") { types.append(srt) }
        return types
    }()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                languageSection
                vocabularySection
                replacementsSection
                importSection
            }
            .padding(20)
            .frame(maxWidth: 720, alignment: .leading)
        }
        .onAppear { reload() }
        .fileImporter(isPresented: $pickingFile, allowedContentTypes: Self.importTypes) { outcome in
            guard case .success(let url) = outcome else { return }
            let opened = url.startAccessingSecurityScopedResource()
            defer { if opened { url.stopAccessingSecurityScopedResource() } }
            do {
                let result = try TranscriptImport.importFile(url)
                importMessage = "Imported \"\(result.title)\" (\(result.segments) lines)."
                state.reloadMeetings()
            } catch TranscriptImport.Failure.duplicate {
                importMessage = "That transcript is already in your library."
            } catch {
                importMessage = "Nothing importable found in that file."
            }
        }
    }

    // MARK: - Sections

    private var languageSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Language").font(.headline)
            Picker("Speech language for new calls", selection: $speechId) {
                ForEach(locales, id: \.identifier) { locale in
                    Text(LanguageStore.displayName(locale.identifier)).tag(locale.identifier)
                }
            }
            .frame(maxWidth: 360)
            .onChange(of: speechId) { _, v in LanguageStore.speechLocaleId = v }
            Picker("Write summaries in", selection: $summaryId) {
                Text("Same as the speech language").tag("")
                ForEach(locales, id: \.identifier) { locale in
                    Text(LanguageStore.displayName(locale.identifier)).tag(locale.identifier)
                }
            }
            .frame(maxWidth: 360)
            .onChange(of: summaryId) { _, v in LanguageStore.summaryLocaleId = v }
            Text("Only languages Apple's on-device speech engine supports on this Mac are listed. The speech model downloads once, free, from the system.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var vocabularySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Custom vocabulary").font(.headline)
            Text("Names and jargon the speech engine should listen for (people, products, companies).")
                .font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                TextField("e.g. Jory, Cedarbench", text: $newPhrase)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 280)
                    .onSubmit { addPhrase() }
                Button("Add") { addPhrase() }
                    .disabled(newPhrase.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if !vocab.isEmpty {
                ForEach(vocab, id: \.self) { phrase in
                    HStack {
                        Text(phrase)
                        Spacer()
                        Button { LanguageStore.removeVocabulary(phrase); reload() } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: 360)
                }
            }
        }
    }

    private var replacementsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Replacements").font(.headline)
            Text("Fixed after every transcription. Example: \"granola\" becomes \"CedarNotes\".")
                .font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                TextField("heard", text: $newFrom)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 170)
                Image(systemName: "arrow.right").foregroundStyle(.secondary)
                TextField("written", text: $newTo)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 170)
                Button("Add") {
                    if LanguageStore.addReplacement(from: newFrom, to: newTo) != nil {
                        newFrom = ""; newTo = ""; reload()
                    }
                }
                .disabled(newFrom.trimmingCharacters(in: .whitespaces).isEmpty || newTo.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if !rules.isEmpty {
                ForEach(rules) { rule in
                    HStack {
                        Text(rule.from)
                        Image(systemName: "arrow.right").foregroundStyle(.secondary)
                        Text(rule.to)
                        Spacer()
                        Button { LanguageStore.deleteReplacement(id: rule.id); reload() } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: 420)
                }
            }
        }
    }

    private var importSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Import a transcript").font(.headline)
            Text("Paste a transcript or choose a file: VTT (Zoom, Teams), SRT, or plain text. It becomes a meeting in your library with speaker names and timestamps.")
                .font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                TextField("Title (optional)", text: $importTitle)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 260)
                DatePicker("Date", selection: $importDate, displayedComponents: [.date, .hourAndMinute])
                    .labelsHidden()
                Button("Choose file…") { pickingFile = true }
            }
            TextEditor(text: $paste)
                .font(.system(.callout, design: .monospaced))
                .frame(minHeight: 140, maxHeight: 220)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
            HStack(spacing: 10) {
                Button("Import pasted transcript") {
                    do {
                        let result = try TranscriptImport.importText(paste, title: importTitle, date: importDate)
                        importMessage = "Imported \"\(result.title)\" (\(result.segments) lines)."
                        paste = ""; importTitle = ""
                        state.reloadMeetings()
                    } catch TranscriptImport.Failure.duplicate {
                        importMessage = "That transcript is already in your library."
                    } catch {
                        importMessage = "Nothing importable found. Paste a VTT, SRT, Teams or plain-text transcript."
                    }
                }
                .disabled(paste.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if !importMessage.isEmpty {
                    Text(importMessage).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func addPhrase() {
        LanguageStore.addVocabulary(newPhrase)
        newPhrase = ""
        reload()
    }

    private func reload() {
        locales = LanguageStore.supportedSpeechLocales()
        speechId = LanguageStore.speechLocaleId
        summaryId = LanguageStore.summaryLocaleId
        vocab = LanguageStore.vocabulary()
        rules = LanguageStore.replacements()
    }
}

/// No per-meeting section for this area.
struct LanguageDetailSection: View {
    let meeting: Meeting
    var body: some View { EmptyView() }
}

enum LanguageFeature {
    /// Called once at app launch (after the database is open).
    @MainActor static func start() {
        LanguageStore.wrapGuidanceHook()
    }
    /// Called when a meeting finishes and its transcript is final.
    @MainActor static func meetingFinished(id: Int64) {}
}

/// Headless checks run by `CedarNotes --features-test` in CI. Return (name, passed).
enum LanguageTests {
    @MainActor static func run() -> [(String, Bool)] {
        var r: [(String, Bool)] = []

        // --- VTT parser (Zoom style, with <v Speaker> tags) ---
        let vtt = """
        WEBVTT

        1
        00:00:01.500 --> 00:00:04.250
        <v Phil Williams>Let's review the Cedarbench pipeline.</v>

        2
        00:00:05.000 --> 00:00:08.000
        <v Justin Jory>Two new targets came in yesterday.</v>
        """
        let vttCues = TranscriptParsers.parseVTT(vtt)
        r.append(("VTT parser reads cues, speakers and times",
                  vttCues.count == 2
                  && vttCues[0].speaker == "Phil Williams"
                  && vttCues[0].text.contains("Cedarbench pipeline")
                  && abs(vttCues[0].start - 1.5) < 0.001
                  && abs(vttCues[1].end - 8.0) < 0.001))

        // --- SRT parser ---
        let srt = """
        1
        00:00:10,000 --> 00:00:12,500
        Phil: Ship the release on Friday.

        2
        00:00:13,000 --> 00:00:15,000
        Justin: Agreed, Friday works.
        """
        let srtCues = TranscriptParsers.parseSRT(srt)
        r.append(("SRT parser reads cues, speakers and comma times",
                  srtCues.count == 2
                  && srtCues[0].speaker == "Phil"
                  && abs(srtCues[0].start - 10.0) < 0.001
                  && srtCues[1].text.contains("Friday works")))

        // --- Teams text copy ---
        let teams = """
        Phil Williams 0:05
        Welcome everyone to the call.

        Justin Jory 1:12
        Thanks for having me.
        """
        let teamsCues = TranscriptParsers.parseTeamsText(teams)
        r.append(("Teams text parser reads speakers and offsets",
                  teamsCues.count == 2
                  && teamsCues[0].speaker == "Phil Williams"
                  && abs(teamsCues[1].start - 72.0) < 0.001
                  && teamsCues[0].end == teamsCues[1].start))

        // --- Format detection ---
        r.append(("detect finds VTT, SRT, Teams and plain",
                  TranscriptParsers.detect(vtt) == .vtt
                  && TranscriptParsers.detect(srt) == .srt
                  && TranscriptParsers.detect(teams) == .teamsText
                  && TranscriptParsers.detect("Just some notes\n\nAnother paragraph") == .plain))

        // --- Plain text fallback ---
        let plain = TranscriptParsers.parse("Just some notes\n\nAnother paragraph")
        r.append(("plain text becomes note lines", plain.count == 2 && plain.allSatisfy { $0.speaker == "Note" }))

        // --- Merge of consecutive same-speaker cues ---
        let merged = TranscriptParsers.merged([
            ParsedCue(start: 0, end: 1, speaker: "Phil", text: "first part"),
            ParsedCue(start: 2, end: 3, speaker: "Phil", text: "second part"),
            ParsedCue(start: 10, end: 11, speaker: "Justin", text: "reply"),
        ])
        r.append(("merge joins consecutive same-speaker cues",
                  merged.count == 2 && merged[0].text == "first part second part"))

        // --- Replacement rules (pure) ---
        let fixed = LanguageStore.applyRules(
            [(from: "granola", to: "CedarNotes"), (from: "cedar bench", to: "Cedarbench")],
            to: "we use granola at cedar bench every day")
        r.append(("replacement list applied, case-insensitive",
                  fixed == "we use CedarNotes at Cedarbench every day"))
        r.append(("replacement keeps unmatched text",
                  LanguageStore.applyRules([(from: "granola", to: "CedarNotes")], to: "nothing to change") == "nothing to change"))

        // --- Replacement store round trip (kv store lives in the app database) ---
        guard let rule = LanguageStore.addReplacement(from: "zz-test-heard", to: "ZZ Test Written") else {
            r.append(("replacement store round trip", false))
            return r
        }
        r.append(("replacement saved and applied from store",
                  LanguageStore.replacements().contains(where: { $0.id == rule.id })
                  && LanguageStore.applyReplacements("say zz-test-heard aloud") == "say ZZ Test Written aloud"))
        LanguageStore.deleteReplacement(id: rule.id)
        r.append(("replacement deleted", !LanguageStore.replacements().contains(where: { $0.id == rule.id })))

        // --- Vocabulary bias list ---
        LanguageStore.addVocabulary("ZZ Test Jory")
        LanguageStore.addVocabulary("ZZ Test Cedarbench")
        LanguageStore.addVocabulary("zz test jory") // duplicate, different case
        let bias = LanguageStore.contextualStrings()
        r.append(("vocabulary bias list built, trimmed and deduped",
                  bias == ["ZZ Test Jory", "ZZ Test Cedarbench"]))
        LanguageStore.addVocabulary("   ")
        r.append(("blank vocabulary entry ignored", LanguageStore.contextualStrings() == bias))
        // Cap respected: add enough junk to overflow, then confirm the cap and clean up.
        for i in 0..<(LanguageStore.maxContextualStrings + 10) {
            LanguageStore.addVocabulary(String(format: "ZZ Cap %03d", i))
        }
        r.append(("bias list capped", LanguageStore.contextualStrings().count == LanguageStore.maxContextualStrings))
        var vocab = LanguageStore.vocabulary()
        vocab.removeAll { $0.hasPrefix("ZZ Test") || $0.hasPrefix("zz test") || $0.hasPrefix("ZZ Cap") }
        FeatureKV.setJSON(LanguageStore.area, "vocabulary", vocab)
        r.append(("vocabulary cleaned up", !LanguageStore.vocabulary().contains { $0.hasPrefix("ZZ Test") || $0.hasPrefix("ZZ Cap") }))

        // --- Supported locales: non-empty and filtered ---
        let supported = Speech.SFSpeechRecognizer.supportedLocales()
        let offered = LanguageStore.supportedSpeechLocales()
        r.append(("supported-locale list non-empty and filtered",
                  !supported.isEmpty
                  && !offered.isEmpty
                  && offered.allSatisfy { LanguageStore.isSupported($0.identifier, supported: supported) }
                  && offered.allSatisfy { LanguageStore.curatedLocaleIds.contains($0.identifier) }))

        // --- Summary language directive ---
        let oldSummary = LanguageStore.summaryLocaleId
        LanguageStore.summaryLocaleId = "fr-FR"
        r.append(("summary language directive names the language",
                  LanguageStore.summaryLanguageDirective().contains("French")))
        LanguageStore.summaryLocaleId = "en-US"
        r.append(("English summary language adds no directive",
                  LanguageStore.summaryLanguageDirective().isEmpty))
        LanguageStore.summaryLocaleId = oldSummary

        // --- Guidance hook chaining keeps other areas' guidance ---
        let oldHook = Summarizer.guidanceHook
        LanguageStore.summaryLocaleId = "de-DE"
        Summarizer.guidanceHook = { _ in
            var g = Summarizer.Guidance()
            g.extra = "EXISTING GUIDANCE"
            return g
        }
        LanguageStore.wrapGuidanceHook()
        let combined = Summarizer.guidanceHook?(nil)
        r.append(("language directive chains onto existing guidance",
                  (combined?.extra.contains("EXISTING GUIDANCE") ?? false)
                  && (combined?.extra.contains("German") ?? false)))
        Summarizer.guidanceHook = oldHook
        LanguageStore.summaryLocaleId = oldSummary

        // --- Import end to end (seeded, then deleted) ---
        let stamp = Int(Date().timeIntervalSince1970)
        let title = "ZZ Test Import \(stamp)"
        do {
            let result = try TranscriptImport.importText(vtt, title: title, date: Date(timeIntervalSince1970: 1_700_000_000))
            let segs = Database.shared.segments(meetingId: result.meetingId)
            r.append(("imported transcript lands in the library with speakers",
                  segs.count == 2
                      && segs[0].channel == "Phil Williams"
                      && segs[1].channel == "Justin Jory"
                      && segs[0].text.contains("Cedarbench pipeline")))
            let dup = try? TranscriptImport.importText(vtt, title: title, date: Date(timeIntervalSince1970: 1_700_000_000))
            r.append(("duplicate import rejected", dup == nil))
            for seg in segs { Database.shared.deleteSegment(id: seg.id) }
            Database.shared.deleteMeeting(id: result.meetingId)
        } catch {
            r.append(("imported transcript lands in the library", false))
            r.append(("duplicate import rejected", false))
        }

        return r
    }
}
