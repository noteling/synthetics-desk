import Foundation
import Observation

final class DeskTransport: NSObject, URLSessionTaskDelegate {
    static func configuration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 15
        return config
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    static func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let session = URLSession(configuration: configuration(), delegate: DeskTransport(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (body, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (body, http)
    }
}

@MainActor @Observable public final class DeskSession {
    private static let origin = "http://127.0.0.1:8766"
    private var cookie: String?
    public var paired: Bool { cookie != nil }
    public private(set) var busy = false
    public private(set) var inbox: Inbox?
    public private(set) var message: String?

    typealias Send = @MainActor (URLRequest) async throws -> (Data, HTTPURLResponse)
    private let send: Send

    public convenience init() {
        self.init { try await DeskTransport.send($0) }
    }

    init(send: @escaping Send) {
        self.send = send
    }

    public func pair(_ code: String) async {
        guard !busy, !paired, !code.isEmpty else { return }
        busy = true
        defer { busy = false }
        message = nil
        var request = URLRequest(url: URL(string: Self.origin + "/pair")!)
        request.httpMethod = "POST"
        request.setValue(Self.origin, forHTTPHeaderField: "Origin")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let escaped = code.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        request.httpBody = Data("code=\(escaped)".utf8)
        guard let (_, response) = try? await send(request),
              response.url == request.url, response.statusCode == 303,
              let header = response.value(forHTTPHeaderField: "Set-Cookie"),
              let value = header.split(separator: ";").first,
              value.hasPrefix("desk="), value.count == 69,
              value.dropFirst(5).allSatisfy({ $0.isHexDigit && $0.isASCII }) else {
            message = "Couldn’t pair. Check the local desk and try a fresh one-time code."
            return
        }
        cookie = String(value)
        await loadInbox()
    }

    public func refresh() async {
        guard !busy, paired else { return }
        busy = true
        defer { busy = false }
        await loadInbox()
    }

    private func loadInbox() async {
        var request = URLRequest(url: URL(string: Self.origin + "/api/v1/inbox")!)
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        do {
            let (data, response) = try await send(request)
            guard response.url == request.url else { throw URLError(.badServerResponse) }
            if response.statusCode == 401 {
                clear()
                message = "Session expired. Pair again."
                return
            }
            guard response.statusCode == 200 else { throw URLError(.badServerResponse) }
            inbox = try JSONDecoder().decode(Inbox.self, from: data)
            message = nil
        } catch {
            message = "Couldn’t refresh. Check the local desk and try again."
        }
    }

    public func disconnect() {
        guard !busy else { return }
        clear()
    }

    private func clear() {
        cookie = nil
        inbox = nil
        message = nil
    }
}
