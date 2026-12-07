import Foundation
import AppKit
import CoreText

/// Simple paginated PDF with CoreText. No network, no extra libraries.
enum SharePDF {
    static func attributed(_ meetings: [ShareMeeting], includeTranscript: Bool) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let body = NSFont.systemFont(ofSize: 11)
        let mono = NSFont.monospacedSystemFont(ofSize: 9.5, weight: .regular)
        let h1 = NSFont.boldSystemFont(ofSize: 20)
        let h2 = NSFont.boldSystemFont(ofSize: 13)
        let gray = NSColor.darkGray
        func add(_ text: String, _ font: NSFont, color: NSColor = .black) {
            out.append(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color]))
        }
        let f = DateFormatter()
        f.dateStyle = .long
        f.timeStyle = .short
        for (index, m) in meetings.enumerated() {
            if index > 0 { add("\n\n\n", body) }
            add(m.title + "\n", h1)
            var meta = f.string(from: m.startedAt)
            if let d = m.durationMinutes { meta += "  |  \(d) min" }
            if !m.people.isEmpty { meta += "  |  " + m.people.prefix(8).joined(separator: ", ") }
            add(meta + "\n\n", body, color: gray)
            if !m.summary.isEmpty {
                add("Summary\n", h2)
                add(m.summary + "\n\n", body)
            }
            if includeTranscript, !m.segments.isEmpty {
                add("Transcript\n", h2)
                add(ShareFormat.transcriptText(m) + "\n", mono)
            }
        }
        if out.length == 0 { add(" ", body) }
        return out
    }

    static func data(_ meetings: [ShareMeeting], includeTranscript: Bool) -> Data {
        let text = attributed(meetings, includeTranscript: includeTranscript)
        let result = NSMutableData()
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let consumer = CGDataConsumer(data: result as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else { return Data() }
        let framesetter = CTFramesetterCreateWithAttributedString(text)
        let textRect = mediaBox.insetBy(dx: 54, dy: 54)
        var location = 0
        let total = text.length
        var pages = 0
        while location < total, pages < 2000 {
            ctx.beginPDFPage(nil)
            let path = CGPath(rect: textRect, transform: nil)
            let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: location, length: 0), path, nil)
            CTFrameDraw(frame, ctx)
            let visible = CTFrameGetVisibleStringRange(frame)
            ctx.endPDFPage()
            pages += 1
            if visible.length <= 0 { break }
            location += visible.length
        }
        ctx.closePDF()
        return result as Data
    }

    static func pageCount(_ pdf: Data) -> Int {
        guard let provider = CGDataProvider(data: pdf as CFData), let doc = CGPDFDocument(provider) else { return 0 }
        return doc.numberOfPages
    }
}
