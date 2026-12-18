import Foundation
import Speech

/// Re-transcribes a saved call recording from disk, on-device, into the meeting's
/// transcript. Used when live transcription captured nothing (e.g. Dictation was
/// off during the call) and for recovering any meeting whose audio exists but
/// whose transcript is empty.
enum OfflineTranscriber {
    enum Outcome {
        case segmentsAdded(Int)
        case unavailable(String)
    }

    static let noSpeechMessage = "Nothing was transcribed from the audio."

    struct Row {
        let text: String
        let t: TimeInterval
        let end: TimeInterval?
    }

    static func transcribe(meetingId: Int64, audioURL: URL, onRow: ((Row) -> Void)? = nil) async -> Outcome {
        guard FileManager.default.fileExists(atPath: audioURL.path) else {
            return .unavailable("No audio file found for this meeting.")
        }
        // Preferred engine on macOS 26+: SpeechAnalyzer's own on-device model,
        // which does NOT need the Dictation setting (Alex's requirement,
        // 2026-12-02). nil means the engine cannot run here at all; only then
        // fall through to the classic recognizer (which does need Dictation).
        if #available(macOS 26.0, *) {
            if let outcome = await transcribeWithSpeechAnalyzer(meetingId: meetingId, audioURL: audioURL, onRow: onRow) {
                return outcome
            }
            NSLog("CedarNotes: SpeechAnalyzer unavailable for saved-audio transcribe; trying classic recognizer")
        }
        let status = await ChannelTranscriber.requestAuthorization()
        guard status == .authorized else {
            return .unavailable("Speech recognition is not authorized; allow CedarNotes in System Settings > Privacy & Security > Speech Recognition.")
        }
        guard ChannelTranscriber.onDeviceSupported else {
            return .unavailable("On-device transcription needs Dictation. Turn it on in System Settings > General > Keyboard > Dictation, then transcribe again.")
        }
        guard let recognizer = SFSpeechRecognizer(locale: LanguageStore.speechLocale), recognizer.isAvailable else {
            return .unavailable("Speech recognition is unavailable on this Mac right now.")
        }

        // Buffer-feed the file through the same request type the live path
        // uses: SFSpeechURLRecognitionRequest with requiresOnDeviceRecognition
        // can hang forever with no callback (observed on the macOS 15 CI runner,
        // 2026-12-02), while the buffer path is what the live pipeline proves
        // every run. The wav reader is the app's own (SelfTest.readWAVMonoFloat);
        // AVAudioFile.read throws on some afconvert-written WAVEs.
        guard let audio = SelfTest.readWAVMonoFloat(audioURL.path) else {
            return .unavailable("Could not read the saved audio file.")
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = false
        // Strict on-device by design (Alex's decision): never Apple servers.
        request.requiresOnDeviceRecognition = true
        if #available(macOS 13, *) { request.addsPunctuation = true }

        final class Box: @unchecked Sendable {
            var task: SFSpeechRecognitionTask?
            var finals: [SFTranscription] = []
            var failed: String?
        }
        let box = Box()
        box.task = recognizer.recognitionTask(with: request) { result, error in
            if let error {
                let ns = error as NSError
                if ns.domain == "kLSRErrorDomain" && ns.code == 201 {
                    box.failed = "On-device transcription needs Dictation. Turn it on in System Settings > General > Keyboard > Dictation, then transcribe again."
                } else {
                    box.failed = "Transcription failed: \(error.localizedDescription)"
                }
                return
            }
            if let result, result.isFinal {
                box.finals.append(result.bestTranscription)
            }
        }

        // Feed in 1-second chunks at ~50x realtime so recognition keeps up.
        let format = audio.format
        let total = Int(audio.frameLength)
        var pos = 0
        while pos < total, box.failed == nil {
            let n = min(16000, total - pos)
            if let piece = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)) {
                piece.frameLength = AVAudioFrameCount(n)
                memcpy(piece.floatChannelData![0], audio.floatChannelData![0].advanced(by: pos), n * MemoryLayout<Float32>.size)
                request.append(piece)
            }
            pos += n
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        request.endAudio()

        // Buffer requests have no end-of-stream signal: settle when the finals
        // stop growing for 3s, fail fast on error, backstop at 600s.
        var lastCount = -1
        var stableRounds = 0
        var waited = 0
        while waited < 600 {
            if box.failed != nil { break }
            if box.finals.count == lastCount, lastCount > 0 {
                stableRounds += 1
                if stableRounds >= 3 { break }
            } else {
                stableRounds = 0
            }
            lastCount = box.finals.count
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            waited += 1
        }
        box.task?.cancel()
        if let failed = box.failed { return .unavailable(failed) }

        // Evidence for CI and diagnostics: do the recognizer's word
        // timestamps track audio position on this machine? (The Intel macOS 15
        // CI VM stamps by processing time: the same 11s wav reported finals at
        // 11.1s one run and 3.4s the next, so rows all land at ~0 there.)
        let allWords = box.finals.flatMap { $0.segments }
        if let maxWord = allWords.map({ $0.timestamp + $0.duration }).max() {
            let audioSeconds = Double(audio.frameLength) / audio.format.sampleRate
            NSLog("CedarNotes: classic retranscribe: %d words, timestamps span 0..%.1fs over %.1fs of audio", allWords.count, maxWord, audioSeconds)
        }
        let pieces = chunk(allWords)
        for piece in pieces {
            let text = LanguageStore.applyReplacements(piece.text)
            // Classic Speech can stamp by processing time on some hardware.
            if let onRow { onRow(Row(text: text, t: piece.t, end: nil)) }
            else { Database.shared.addSegment(meetingId: meetingId, t: piece.t, channel: "Others", text: text) }
        }
        return pieces.isEmpty
            ? .unavailable(noSpeechMessage)
            : .segmentsAdded(pieces.count)
    }

#if compiler(>=6.2)
    /// SpeechAnalyzer file transcription (macOS 26+): one timestamped row per
    /// finalized utterance, entirely on-device, no Dictation setting involved.
    /// Module policy in AnalyzerModule: Apple's new model where the hardware
    /// supports it, the dictation-model module otherwise. Returns nil only when
    /// no SpeechAnalyzer module can run here at all.
    @available(macOS 26.0, *)
    static func transcribeWithSpeechAnalyzer(meetingId: Int64, audioURL: URL, onRow: ((Row) -> Void)? = nil) async -> Outcome? {
        let prepared: (AnalyzerModule, Bool)
        do {
            prepared = try await AnalyzerModule.prepare(live: false)
        } catch AnalyzerEngineError.noSupportedModule {
            return nil
        } catch {
            return .unavailable("The on-device speech model could not be prepared: \(error.localizedDescription)")
        }
        let (module, createdReservation) = prepared
        NSLog("CedarNotes: saved-audio transcribe using module %@", module.name)
        defer {
            if createdReservation {
                Task { _ = await AssetInventory.release(reservedLocale: module.locale) }
            }
        }
        let audioFile: AVAudioFile
        do {
            audioFile = try AVAudioFile(forReading: audioURL)
        } catch {
            return .unavailable("Could not read the saved audio file: \(error.localizedDescription)")
        }
        let analyzer = SpeechAnalyzer(modules: [module.speechModule])
        async let rows = collectRows(module)
        do {
            try await analyzer.start(inputAudioFile: audioFile, finishAfterFile: true)
        } catch {
            await analyzer.cancelAndFinishNow()
            return .unavailable("On-device transcription of the saved audio failed: \(error.localizedDescription)")
        }
        let collected = await rows
        for row in collected {
            let text = LanguageStore.applyReplacements(row.text)
            if let onRow { onRow(Row(text: text, t: row.t, end: row.end)) }
            else { Database.shared.addSegment(meetingId: meetingId, t: row.t, channel: "Others", text: text) }
        }
        return collected.isEmpty
            ? .unavailable(noSpeechMessage)
            : .segmentsAdded(collected.count)
    }

    /// Collect finalized, timestamped utterance rows from whichever module ran.
    /// Consumption must start before the analyzer starts (results stream live).
    @available(macOS 26.0, *)
    private static func collectRows(_ module: AnalyzerModule) async -> [Row] {
        func row(_ raw: AttributedString, _ range: CMTimeRange) -> Row? {
            let text = String(raw.characters).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let s = CMTimeGetSeconds(range.start)
            let e = CMTimeGetSeconds(CMTimeRangeGetEnd(range))
            return Row(text: text, t: s.isFinite && s >= 0 ? s : 0, end: s.isFinite && s >= 0 && e.isFinite && e > s ? e : nil)
        }
        var rows: [Row] = []
        switch module {
        case .transcriber(let t, _):
            do {
                for try await r in t.results where r.isFinal {
                    if let row = row(r.text, r.range) { rows.append(row) }
                }
            } catch {
                NSLog("CedarNotes: SpeechAnalyzer file results stream ended: %@", error.localizedDescription)
            }
        case .dictation(let d, _):
            // The dictation module (the fallback when SpeechTranscriber's new
            // model is not offered on this hardware, e.g. CI VMs) can finalize
            // a whole file as ONE result whose range starts at 0, which would
            // write every meeting row at t=0. Its preset (timeIndexedLong-
            // Dictation) attaches a per-word audioTimeRange attribute, so
            // build utterance rows from those word ranges instead: real,
            // audio-anchored timestamps. Dedupe by word start in case a final
            // repeats earlier text.
            var words: [TimeInterval: (end: TimeInterval, text: String)] = [:]
            do {
                for try await r in d.results where r.isFinal {
                    for run in r.text.runs {
                        guard let range = run.audioTimeRange else { continue }
                        let start = CMTimeGetSeconds(range.start)
                        let end = CMTimeGetSeconds(range.end)
                        guard start.isFinite, start >= 0, end.isFinite, end >= start else { continue }
                        let word = String(r.text[run.range].characters)
                        if words[start] == nil { words[start] = (end, word) }
                    }
                }
            } catch {
                NSLog("CedarNotes: SpeechAnalyzer file results stream ended: %@", error.localizedDescription)
            }
            rows = chunkTimedWords(words.sorted { $0.key < $1.key }.map { (start: $0.key, end: $0.value.end, text: $0.value.text) })
            if rows.isEmpty {
                NSLog("CedarNotes: dictation module gave no word time ranges; no rows written")
            }
        }
        return rows
    }

    /// Group time-anchored words into utterance rows, same rules as chunk()
    /// for the classic recognizer: a new row on a pause over 1.2s, once a row
    /// spans more than 8 seconds of audio, or once it passes ~400 characters.
    @available(macOS 26.0, *)
    private static func chunkTimedWords(_ words: [(start: TimeInterval, end: TimeInterval, text: String)]) -> [Row] {
        var rows: [Row] = []
        var current = ""
        var currentStart: TimeInterval = 0
        var lastEnd: TimeInterval = 0
        for w in words {
            let word = w.text
            if current.isEmpty {
                current = word
                currentStart = w.start
            } else if w.start - lastEnd > 1.2 || w.start - currentStart > 8.0 || current.count > 400 {
                rows.append(Row(text: current.trimmingCharacters(in: .whitespacesAndNewlines), t: currentStart, end: lastEnd))
                current = word
                currentStart = w.start
            } else {
                let isPunct = word.unicodeScalars.allSatisfy { CharacterSet.punctuationCharacters.contains($0) }
                current += (word.hasPrefix(" ") || isPunct) ? word : " " + word
            }
            lastEnd = w.end
        }
        let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty { rows.append(Row(text: tail, t: currentStart, end: lastEnd)) }
        return rows
    }
#else
    @available(macOS 26.0, *)
    static func transcribeWithSpeechAnalyzer(meetingId: Int64, audioURL: URL, onRow: ((Row) -> Void)? = nil) async -> Outcome? {
        // Pre-Xcode-26 toolchain: no SpeechAnalyzer SDK types; engine absent.
        nil
    }
#endif

    /// Group raw word segments into utterance rows: a new row on a pause over
    /// 1.2s, once a row spans more than 8 seconds of audio, or once it passes
    /// ~400 characters. The 8s cap keeps mid-sentence timestamps granular
    /// enough for Ask ("what was said at 5:00") even through unbroken speech.
    /// Rows carry the timestamp of their first word so the speaker splitter
    /// can align them to diarization.
    private static func chunk(_ segments: [SFTranscriptionSegment]) -> [(text: String, t: TimeInterval)] {
        var rows: [(text: String, t: TimeInterval)] = []
        var current = ""
        var currentStart: TimeInterval = 0
        var lastEnd: TimeInterval = 0
        for seg in segments {
            let word = seg.substring
            if current.isEmpty {
                current = word
                currentStart = seg.timestamp
            } else if seg.timestamp - lastEnd > 1.2 || seg.timestamp - currentStart > 8.0 || current.count > 400 {
                rows.append((current.trimmingCharacters(in: .whitespacesAndNewlines), currentStart))
                current = word
                currentStart = seg.timestamp
            } else {
                // Punctuation arrives as its own segment (addsPunctuation) and
                // glues to the previous word; a one-letter WORD like "I" must
                // still get its space.
                let isPunct = word.unicodeScalars.allSatisfy { CharacterSet.punctuationCharacters.contains($0) }
                current += (word.hasPrefix(" ") || isPunct) ? word : " " + word
            }
            lastEnd = seg.timestamp + seg.duration
        }
        let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty { rows.append((tail, currentStart)) }
        return rows
    }
}
