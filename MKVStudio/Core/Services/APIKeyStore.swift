import Foundation
import Security

struct APIKeyStore: Sendable {
    var service = "com.zshfan.MKVStudio.kinopoisk"
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "api-key"]
    }
    func read(allowInteraction: Bool = false) throws -> String? {
        var query = query
        // Request noninteractive access during search, to avoid a hidden prompt behind its sheet.
        // Save/remove in Settings remain explicit operations on the same item.
        if !allowInteraction { query[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail }
        query[kSecReturnData as String] = true; query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data, let value = String(data: data, encoding: .utf8) else { throw failure(status) }
        return value
    }
    /// SecItemCopyMatching is synchronous and can block on the security daemon.
    /// Do not call it from MainActor; its deadline must not depend on the daemon.
    func readForNetwork(timeout: TimeInterval = 8) async throws -> String? {
        try await Self.boundedRead(timeout: timeout) { try self.read() }
    }

    private static let readQueue = DispatchQueue(label: "MKVStudio.kinopoisk.credentials", qos: .userInitiated)
    static func boundedRead(timeout: TimeInterval, reader: @escaping @Sendable () throws -> String?) async throws -> String? {
        let result = CredentialReadResult()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard result.install(continuation) else { return }
                // Independent timer: a queued or blocked synchronous read cannot keep the UI spinning.
                DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeout) {
                    result.finish(.failure(StudioError.message("Связка ключей macOS не ответила. Откройте настройки MKVStudio и проверьте доступ к ключу API.")))
                }
                readQueue.async {
                    guard result.isPending else { return }
                    result.finish(Result { try reader() })
                }
            }
        } onCancel: { result.finish(.failure(CancellationError())) }
    }
    func save(_ value: String) throws {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard KinopoiskClient.validKey(value) else { throw StudioError.message("Введите ключ без пробелов и переносов строк.") }
        let data = Data(value.utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query; item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            let added = SecItemAdd(item as CFDictionary, nil)
            guard added == errSecSuccess else { throw failure(added) }
        } else if status != errSecSuccess { throw failure(status) }
    }
    func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw failure(status) }
    }
    private func failure(_ status: OSStatus) -> StudioError {
        switch status {
        case errSecInteractionNotAllowed, errSecAuthFailed, errSecUserCanceled:
            return .message("Связка ключей не разрешила доступ. Откройте настройки MKVStudio, нажмите «Проверить доступ» и при необходимости разрешите системный запрос. Можно сохранить ключ API заново.")
        default:
            return .message("Не удалось получить доступ к Связке ключей macOS (\(status)).")
        }
    }
}

// Exactly one completion wins, even if cancellation arrives before installation
// or if the synchronous Security call eventually returns after the deadline.
private final class CredentialReadResult: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<String?, any Error>?
    private var finished = false

    var isPending: Bool {
        lock.lock(); defer { lock.unlock() }
        return !finished
    }
    func install(_ continuation: CheckedContinuation<String?, any Error>) -> Bool {
        lock.lock()
        guard !finished else { lock.unlock(); continuation.resume(throwing: CancellationError()); return false }
        self.continuation = continuation
        lock.unlock()
        return true
    }
    func finish(_ result: Result<String?, any Error>) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        let callback = continuation
        continuation = nil
        lock.unlock()
        callback?.resume(with: result)
    }
}
