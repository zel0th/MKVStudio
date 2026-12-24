import Foundation
import CryptoKit

/// The exact mux plan saved with a queued episode; old queue records decode without it.
struct SeasonAuditExpectation: Codable, Equatable, Sendable {
    struct Track: Codable, Equatable, Sendable {
        let kind: TrackKind
        let codecID: String
        let language: String
        let name: String
        let defaultTrack: Bool
        let forced: Bool
        init(_ track: TrackRow) {
            kind = track.kind; codecID = track.codecID; language = track.language
            name = track.name; defaultTrack = track.defaultTrack; forced = track.forced
        }
    }
    let batchID: UUID
    let total: Int
    let label: String
    let filename: String
    let title: String
    let tracks: [Track]
    init(batchID: UUID, total: Int, label: String, project: StudioProject) {
        self.batchID = batchID; self.total = total; self.label = label
        filename = MKVCommandBuilder.destination(project).lastPathComponent; title = project.title
        tracks = project.files.flatMap { $0.tracks.filter(\.included).map(Track.init) }
    }
    private static func language(_ raw: String) -> String {
        let normalized = raw.lowercased()
        let parts = normalized.replacingOccurrences(of: "_", with: "-").split(separator: "-")
        let primary = parts.first.map(String.init) ?? "und"
        let code = Locale.Language(identifier: primary).languageCode?.identifier(.alpha3) ?? primary
        return ([code] + parts.dropFirst().map(String.init)).joined(separator: "-")
    }
    func problems(_ item: MediaFileItem) -> [String] {
        var result: [String] = []
        if !item.isMatroska || item.size <= 0 { result.append("Не Matroska или пустой файл.") }
        if item.fileName != filename { result.append("Имя файла не совпадает с планом.") }
        if item.title != title { result.append("Название контейнера не совпадает с планом.") }
        if item.tracks.count != tracks.count { result.append("Число дорожек: \(item.tracks.count) вместо \(tracks.count).") }
        for (index, pair) in zip(tracks, item.tracks).enumerated() {
            let (expected, actual) = pair
            let prefix = "Дорожка \(index + 1): "
            if expected.kind != actual.kind { result.append(prefix + "тип не совпадает.") }
            if !expected.codecID.isEmpty && !actual.codecID.isEmpty && expected.codecID != actual.codecID { result.append(prefix + "кодек не совпадает.") }
            if Self.language(expected.language) != Self.language(actual.language) { result.append(prefix + "язык не совпадает.") }
            if expected.name != actual.name { result.append(prefix + "название не совпадает.") }
            if expected.defaultTrack != actual.defaultTrack { result.append(prefix + "флаг default не совпадает.") }
            if expected.forced != actual.forced { result.append(prefix + "флаг forced не совпадает.") }
        }
        return result
    }
}

struct SeasonFileDigest: Codable, Equatable, Sendable {
    let bytes: Int64
    let sha256: String
    /// Check the full output, not merely its headers; read sequential 1 MiB chunks.
    /// A stat before and after the read rejects modifications during verification.
    static func calculate(_ url: URL, token: ProcessToken = ProcessToken()) async throws -> Self {
        let task = Task.detached(priority: .utility) { () throws -> Self in
            let attributes = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard attributes.isRegularFile == true, attributes.isSymbolicLink != true else { throw StudioError.message("Результат не является обычным файлом.") }
            let before = try SeasonSourceStamp.capture(url)
            guard before.size > 0 else { throw StudioError.message("Файл результата пуст.") }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var digest = SHA256()
            var bytes: Int64 = 0
            while true {
                try Task.checkCancellation()
                if token.isCancelled { throw CancellationError() }
                guard let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty else { break }
                bytes += Int64(chunk.count)
                guard bytes <= before.size else { throw StudioError.message("Размер файла изменился во время проверки.") }
                digest.update(data: chunk)
            }
            try Task.checkCancellation()
            if token.isCancelled { throw CancellationError() }
            try before.verify()
            guard bytes == before.size else { throw StudioError.message("Размер файла изменился во время проверки.") }
            return Self(bytes: bytes, sha256: digest.finalize().map { String(format: "%02x", $0) }.joined())
        }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }
}

struct SeasonAuditReport: Sendable {
    struct Row: Identifiable, Sendable {
        let id: UUID
        let label: String
        let filename: String
        let problems: [String]
        let warning: Bool
        let digest: SeasonFileDigest?
    }
    let expectedCount: Int
    let batchProblems: [String]
    let rows: [Row]
    var verified: Bool { batchProblems.isEmpty && rows.count == expectedCount && rows.allSatisfy { $0.problems.isEmpty && !$0.warning } }
    var summary: String {
        verified ? "Все \(expectedCount) выбранных эпизодов проверены." : "Проверка выбранного набора обнаружила проблемы или предупреждения."
    }
    var text: String {
        ([summary] + batchProblems + rows.flatMap { row in
            ["\(row.label) — \(row.filename)"] + (row.problems.isEmpty ? [row.warning ? "Сборка с предупреждениями; проверьте журнал." : "OK"] : row.problems) + [row.digest.map { "SHA-256: \($0.sha256) (\($0.bytes) байт)" }].compactMap { $0 }
        }).joined(separator: "\n")
    }
}

enum SeasonOutputAudit {
    static func verify(batch: UUID, jobs: [QueueJob], tools: ValidatedTools) async throws -> SeasonAuditReport {
        let selected = jobs.filter { $0.seasonAudit?.batchID == batch }
        guard let first = selected.first?.seasonAudit else { throw StudioError.message("В очереди нет плана этого сезона.") }
        var batchProblems: [String] = []
        if selected.count != first.total || selected.contains(where: { $0.seasonAudit?.total != first.total }) || Set(selected.compactMap { $0.seasonAudit?.label }).count != selected.count || Set(selected.map { SeasonPreparation.collisionKey($0.output) }).count != selected.count {
            batchProblems.append("Неполный или неоднозначный набор: найдено \(selected.count), ожидается \(first.total).")
        }
        var rows: [SeasonAuditReport.Row] = []
        for job in selected.sorted(by: { ($0.seasonAudit?.label ?? "") < ($1.seasonAudit?.label ?? "") }) {
            try Task.checkCancellation()
            guard let expected = job.seasonAudit else { continue }
            var problems: [String] = []
            var actualDigest: SeasonFileDigest?
            if job.state != .finished && job.state != .warning { problems.append("Задание не завершено: \(job.state.title).") }
            else if let baseline = job.seasonOutputDigest {
                do {
                    let attributes = try job.output.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                    guard attributes.isRegularFile == true, attributes.isSymbolicLink != true else { throw StudioError.message("Результат не является обычным файлом.") }
                    let before = try SeasonSourceStamp.capture(job.output)
                    let actual = try await ToolLocator.identify(job.output, tools: tools)
                    problems += expected.problems(actual)
                    let digest = try await SeasonFileDigest.calculate(job.output)
                    try before.verify()
                    actualDigest = digest
                    if digest != baseline { problems.append("Контрольная сумма или размер отличаются от сохранённой при сборке.") }
                } catch is CancellationError { throw CancellationError() }
                catch { problems.append("Не удалось проверить результат: \(error.localizedDescription)") }
            } else { problems.append("Нет сохранённой контрольной суммы сборки; целостность не подтверждена.") }
            rows.append(.init(id: job.id, label: expected.label, filename: expected.filename, problems: problems, warning: job.state == .warning, digest: actualDigest))
        }
        return SeasonAuditReport(expectedCount: first.total, batchProblems: batchProblems, rows: rows)
    }
}
