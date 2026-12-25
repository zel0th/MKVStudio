import Foundation

/// An ephemeral transfer with a hard byte limit, no cookies/cache, and cancellable I/O.
/// Delegate callbacks are serialized; the lock coordinates cancellation from Swift tasks.
final class BoundedHTTP: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<HTTPPayload, any Error>?
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var finished = false
    private var data = Data()
    private var status = 0
    private var deadline: (any DispatchSourceTimer)?
    private let limit: Int
    private let poster: Bool
    init(limit: Int, poster: Bool) { self.limit = limit; self.poster = poster }
    static func load(_ request: URLRequest, limit: Int, poster: Bool, maximumDuration: TimeInterval = 30) async throws -> HTTPPayload {
        let transfer = BoundedHTTP(limit: limit, poster: poster)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { transfer.start(request, maximumDuration: maximumDuration, continuation: $0) }
        } onCancel: { transfer.complete(.failure(CancellationError())) }
    }
    private static let setupQueue = DispatchQueue(label: "MKVStudio.http.setup", qos: .userInitiated)
    private func start(_ request: URLRequest, maximumDuration: TimeInterval, continuation: CheckedContinuation<HTTPPayload, any Error>) {
        lock.lock()
        guard !finished else { lock.unlock(); continuation.resume(throwing: CancellationError()); return }
        self.continuation = continuation
        // The independent timer also covers session setup, missing delegate
        // completion and trickled data. Do not hold the lock while calling
        // Foundation or run its setup in the continuation's synchronous body.
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
        timer.schedule(deadline: .now() + maximumDuration)
        timer.setEventHandler { [weak self] in self?.complete(.failure(Self.timeoutError)) }
        deadline = timer
        timer.resume()
        lock.unlock()
        Self.setupQueue.async { self.configure(request, maximumDuration: maximumDuration) }
    }
    private var isPending: Bool {
        lock.lock(); defer { lock.unlock() }
        return !finished
    }
    private func configure(_ request: URLRequest, maximumDuration: TimeInterval) {
        guard isPending else { return }
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil; config.urlCredentialStorage = nil; config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 25; config.timeoutIntervalForResource = maximumDuration
        config.waitsForConnectivity = false
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        let task = session.dataTask(with: request)
        lock.lock()
        guard !finished else { lock.unlock(); session.invalidateAndCancel(); return }
        self.session = session; self.task = task
        lock.unlock()
        // Cancellation after unlock invalidates the session; a cancelled
        // suspended task cannot send a request when resume races with cancel.
        task.resume()
    }
    private func complete(_ result: Result<HTTPPayload, any Error>) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        let callback = continuation, session = session, timer = deadline
        continuation = nil; self.session = nil; task = nil; deadline = nil; data.removeAll(keepingCapacity: false)
        lock.unlock()
        timer?.cancel()
        // Resume the caller before asking Foundation to tear the transfer down.
        callback?.resume(with: result); session?.invalidateAndCancel()
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        guard let response = response as? HTTPURLResponse else {
            complete(.failure(StudioError.message("Сервис вернул не HTTP-ответ."))); completionHandler(.cancel); return
        }
        guard response.expectedContentLength <= limit else {
            complete(.failure(StudioError.message("Ответ сервиса превышает допустимый размер."))); completionHandler(.cancel); return
        }
        lock.lock()
        guard !finished else { lock.unlock(); completionHandler(.cancel); return }
        status = response.statusCode; lock.unlock()
        completionHandler(.allow)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        guard chunk.count <= limit - data.count else {
            lock.unlock(); complete(.failure(StudioError.message("Ответ сервиса превышает допустимый размер."))); return
        }
        data.append(chunk); lock.unlock()
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        lock.lock(); let result = HTTPPayload(status: status, data: data); lock.unlock()
        if let error {
            // Only our cancellation handler reports CancellationError. An
            // unsolicited URLSession cancellation is a visible network failure.
            complete(.failure(Self.networkError(error)))
        } else { complete(.success(result)) }
    }
    static var timeoutError: StudioError {
        .message("Сервис не ответил вовремя. Проверьте соединение и повторите запрос.")
    }
    static func networkError(_ error: any Error) -> StudioError {
        let value = error as NSError
        guard value.domain == NSURLErrorDomain else { return .message("Не удалось получить ответ сервиса. Повторите запрос.") }
        switch value.code {
        case NSURLErrorTimedOut: return timeoutError
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
            return .message("Не удалось определить адрес сервиса (DNS). Проверьте настройки сети.")
        case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorCannotConnectToHost:
            return .message("Не удалось подключиться к сервису. Проверьте интернет и повторите запрос.")
        case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasBadDate,
             NSURLErrorServerCertificateHasUnknownRoot, NSURLErrorServerCertificateNotYetValid:
            return .message("Не удалось установить защищённое соединение (TLS). Проверьте дату, сеть и сертификат сервиса.")
        case NSURLErrorCancelled:
            return .message("Соединение с сервисом прервано. Повторите запрос.")
        default: return .message("Не удалось получить ответ сервиса. Проверьте интернет и повторите запрос.")
        }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard poster, let url = request.url, KinopoiskClient.posterURL(url.absoluteString) == url else { completionHandler(nil); return }
        var safe = request; safe.setValue(nil, forHTTPHeaderField: "X-API-KEY")
        completionHandler(safe)
    }
}


/// Explicit, read-only release lookup. Never install an archive or trust an arbitrary URL.
enum StudioUpdateCheck {
    enum Result: Sendable, Equatable { case current(String), newer(String) }
    struct Release: Decodable, Sendable {
        let tag_name: String
        let draft: Bool
        let prerelease: Bool
    }
    static func version(_ raw: String) -> [Int]? {
        let value = raw.hasPrefix("v") ? String(raw.dropFirst()) : raw
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return nil }
        let numbers = parts.compactMap { Int($0) }
        return numbers.count == 3 ? numbers : nil
    }
    static func check(current: String, transport: KinopoiskTransport = { request, limit, poster in
        try await BoundedHTTP.load(request, limit: limit, poster: poster)
    }) async throws -> Result {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/zel0th/MKVStudio/releases/latest")!)
        request.timeoutInterval = 20
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("MKVStudio-update-check", forHTTPHeaderField: "User-Agent")
        let response = try await transport(request, 1_048_576, false)
        guard response.status == 200 else { throw StudioError.message("Не удалось проверить выпуски (HTTP \(response.status)).") }
        let release = try JSONDecoder().decode(Release.self, from: response.data)
        guard !release.draft, !release.prerelease, let installed = version(current), let latest = version(release.tag_name) else {
            throw StudioError.message("Не удалось сравнить версии. Откройте страницу выпусков для проверки.")
        }
        let normalized = latest.map(String.init).joined(separator: ".")
        return installed.lexicographicallyPrecedes(latest) ? .newer(normalized) : .current(normalized)
    }
}
