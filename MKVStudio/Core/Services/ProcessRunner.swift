import Foundation

struct ProcessExecutionResult: Sendable {
    var output: String
    var exitCode: Int32
}

/// Owns one child process. Cancellation can race safely with launch.
final class ProcessToken: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false
    func launch(_ process: Process) throws {
        lock.lock(); defer { lock.unlock() }
        guard !cancelled else { throw CancellationError() }
        try process.run()
        self.process = process
    }
    func cancel() {
        lock.lock(); defer { lock.unlock() }
        cancelled = true
        if let process, process.isRunning { process.terminate() }
    }
    var processIdentifier: Int32? { lock.lock(); defer { lock.unlock() }; return process?.isRunning == true ? process?.processIdentifier : nil }
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
}

enum ProcessRunner {
    // Pass the bounded thread-safe mailbox directly instead of converting a UI
    // actor-isolated closure to an escaping Sendable callback. Swift 6.3.3's
    // optimized IRGen crashed while emitting a matching String callback thunk.
    static func run(executable: URL, arguments: [String], token: ProcessToken = ProcessToken(), outputLimit: Int = 32 * 1024 * 1024, outputBuffer: ProcessOutputBuffer? = nil) async throws -> ProcessExecutionResult {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    let process = Process()
                    process.executableURL = executable
                    process.arguments = arguments
                    var env = ProcessInfo.processInfo.environment
                    env["LC_ALL"] = "en_US.UTF-8"; env["LANG"] = "en_US.UTF-8"
                    process.environment = env
                    let pipe = Pipe()
                    process.standardOutput = pipe
                    process.standardError = pipe
                    defer { try? pipe.fileHandleForReading.close(); try? pipe.fileHandleForWriting.close() }
                    do {
                        try token.launch(process)
                        // One merged pipe, drained continuously off the main thread.
                        try? pipe.fileHandleForWriting.close()
                        var data = Data()
                        var framer = ProcessLineFramer()
                        var truncated = false
                        let limit = max(1024, outputLimit)
                        while true {
                            let chunk = pipe.fileHandleForReading.availableData
                            if chunk.isEmpty { break }
                            data.append(chunk)
                            if data.count > limit { truncated = true }
                            // Compact in batches, avoiding a copy of the entire capture for each pipe read.
                            if data.count > limit * 2 { data = Data(data.suffix(limit)) }
                            if let outputBuffer { framer.append(chunk, to: outputBuffer) }
                        }
                        if let outputBuffer { framer.finish(to: outputBuffer) }
                        process.waitUntilExit()
                        try? pipe.fileHandleForReading.close()
                        if token.isCancelled { throw CancellationError() }
                        continuation.resume(returning: ProcessExecutionResult(output: (truncated ? "[Ранний вывод сокращён]\n" : "") + String(decoding: data.suffix(limit), as: UTF8.self), exitCode: process.terminationStatus))
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: { token.cancel() }
    }
}

/// One bounded mailbox instead of an unbounded MainActor task for every log line.
final class ProcessOutputBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    private var bytes = 0
    private var progress: String?
    func append(_ line: String) {
        lock.lock(); defer { lock.unlock() }
        if line.hasPrefix("#GUI#progress ") { progress = line; return }
        let clipped = String(line.suffix(16_384))
        lines.append(clipped); bytes += clipped.utf8.count
        while bytes > 100_000, !lines.isEmpty { bytes -= lines.removeFirst().utf8.count }
    }
    func drain() -> [String] {
        lock.lock(); defer { lock.unlock() }
        let result = lines + [progress].compactMap { $0 }
        lines.removeAll(keepingCapacity: true); bytes = 0; progress = nil
        return result
    }
}

/** Frames diagnostics only for jobs with a UI mailbox. Carry is compacted once per read. */
struct ProcessLineFramer {
    private var pending = Data()

    mutating func append(_ chunk: Data, to buffer: ProcessOutputBuffer) {
        let carry = pending.count
        pending.append(chunk)
        var lineStart = pending.startIndex
        // Existing carry contains no delimiters; visit newly appended bytes once.
        for index in pending.indices.dropFirst(carry) {
            let byte = pending[index]
            guard byte == 10 || byte == 13 else { continue }
            if lineStart < index {
                buffer.append(String(decoding: pending[lineStart..<index], as: UTF8.self))
            }
            lineStart = pending.index(after: index)
        }
        if lineStart != pending.startIndex {
            pending.removeSubrange(pending.startIndex..<lineStart)
        }
        // Preserve the old clipping boundary for malformed newline-free output.
        if pending.count > 65_536 {
            buffer.append(String(decoding: pending.prefix(65_536), as: UTF8.self))
            pending = Data(pending.dropFirst(65_536))
        }
    }

    mutating func finish(to buffer: ProcessOutputBuffer) {
        if !pending.isEmpty { buffer.append(String(decoding: pending, as: UTF8.self)) }
        pending.removeAll()
    }
}
