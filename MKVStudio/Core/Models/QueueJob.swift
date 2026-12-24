import Foundation

enum QueueJobState: String, Codable, Sendable {
    case waiting, running, finished, warning, failed, cancelled
    var title: String {
        switch self {
        case .waiting: "Ожидает"; case .running: "Выполняется"; case .finished: "Готово"
        case .warning: "Готово с предупреждениями"; case .failed: "Ошибка"; case .cancelled: "Отменено"
        }
    }
}
struct QueueJob: Identifiable, Codable, Sendable {
    var id = UUID()
    var title: String
    var executable: URL
    var arguments: [String]
    var output: URL
    var stagingDirectory: URL
    var stagedOutput: URL
    var progress = 0.0
    var state: QueueJobState = .waiting
    var log = ""
    var createdAt = Date()
    var isExtraction = false
    var copySource: URL?
    var splitOutput: Bool?
    var chapterXML: String?
    var tagOptions: TagJobOptions?
    // Optional for compatibility with existing persisted single-file jobs.
    var seasonSourceStamps: [SeasonSourceStamp]?
    var seasonAudit: SeasonAuditExpectation?
    var seasonOutputDigest: SeasonFileDigest?

    func relocatingBundledTools(to bundleURL: URL = Bundle.main.bundleURL) -> Self {
        var job = self
        job.executable = ToolLocator.relocatedExecutable(executable, bundleURL: bundleURL)
        if var tags = tagOptions {
            tags.extract = ToolLocator.relocatedExecutable(tags.extract, bundleURL: bundleURL)
            tags.propedit = ToolLocator.relocatedExecutable(tags.propedit, bundleURL: bundleURL)
            job.tagOptions = tags
        }
        return job
    }
}
