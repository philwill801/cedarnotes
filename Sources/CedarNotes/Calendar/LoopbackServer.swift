import Foundation
import Network

/// One-shot HTTP listener on 127.0.0.1 for the OAuth loopback redirect.
/// Google redirects the browser to http://127.0.0.1:<port>/?code=... after the
/// user consents; this server captures the code and shows a "close this tab" page.
final class LoopbackServer {
    enum Result {
        case code(String)
        case error(String)
    }

    enum Failure: Error {
        case listenerFailed
        case timedOut
        case cancelled
    }

    private var listener: NWListener?
    private var continuation: CheckedContinuation<Result, Error>?
    private var finished = false

    /// Start listening on an ephemeral loopback port. Returns the redirect URI to
    /// put in the authorization URL.
    func start() throws -> URL {
        let params = NWParameters.tcp
        params.requiredInterfaceType = .loopback
        guard let listener = try? NWListener(using: params, on: .any) else {
            throw Failure.listenerFailed
        }
        self.listener = listener
        listener.newConnectionHandler = { [weak self] conn in
            self?.handle(conn)
        }
        listener.start(queue: .global(qos: .userInitiated))
        guard let port = listener.port?.rawValue else {
            listener.cancel()
            throw Failure.listenerFailed
        }
        return URL(string: "http://127.0.0.1:\(port)")!
    }

    /// Wait for the redirect, up to `timeout` seconds.
    func waitForCode(timeout: TimeInterval = 300) async throws -> Result {
        try await withCheckedThrowingContinuation { cont in
            self.continuation = cont
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
                self?.fail(Failure.timedOut)
            }
        }
    }

    func cancel() {
        fail(Failure.cancelled)
    }

    private func fail(_ error: Error) {
        guard !finished else { return }
        finished = true
        listener?.cancel()
        listener = nil
        continuation?.resume(throwing: error)
        continuation = nil
    }

    private func finish(value: Result) {
        guard !finished else { return }
        finished = true
        listener?.cancel()
        listener = nil
        continuation?.resume(returning: value)
        continuation = nil
    }

    private func handle(_ conn: NWConnection) {
        conn.start(queue: .global(qos: .userInitiated))
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, _, _ in
            guard let self else { conn.cancel(); return }
            let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let outcome = Self.parse(requestLine: request.components(separatedBy: "\r\n").first ?? "")
            let body: String
            switch outcome {
            case .code:
                body = "<html><body style='font-family:sans-serif;text-align:center;padding-top:4em'><h2>CedarNotes is connected.</h2><p>You can close this tab.</p></body></html>"
            case .error(let message):
                body = "<html><body style='font-family:sans-serif;text-align:center;padding-top:4em'><h2>Sign-in did not complete.</h2><p>\(message)</p></body></html>"
            }
            let response = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
            conn.send(content: Data(response.utf8), completion: .contentProcessed { _ in
                conn.cancel()
            })
            self.finish(value: outcome)
        }
    }

    /// Extract ?code= / ?error= from an HTTP request line like
    /// "GET /?code=4/abc&scope=... HTTP/1.1".
    static func parse(requestLine: String) -> Result {
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2, let url = URL(string: "http://127.0.0.1\(parts[1])"),
              let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else {
            return .error("The redirect did not carry a response CedarNotes understands.")
        }
        if let err = query.first(where: { $0.name == "error" })?.value {
            return .error(err == "access_denied"
                ? "Access was denied in Google sign-in."
                : "Google sign-in returned: \(err)")
        }
        if let code = query.first(where: { $0.name == "code" })?.value {
            return .code(code)
        }
        return .error("The redirect carried no authorization code.")
    }
}
