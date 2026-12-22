import Foundation

struct AppendDiagnostics {
    var blockingIssue: String?
    var languageWarnings: [String] = []
}

enum MKVCommandBuilder {
    static func validate(_ project: StudioProject) throws {
        guard !project.files.isEmpty, project.files.contains(where: { $0.tracks.contains(where: \.included) }) else {
            throw StudioError.message("Добавьте файл и выберите хотя бы одну дорожку.")
        }
        guard !project.outputPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw StudioError.message("Выберите, куда сохранить MKV.")
        }
        let output = destination(project).standardizedFileURL.resolvingSymlinksInPath()
        try project.split.validate()
        try project.tagEdits?.validate()
        if project.useChapterEditor == true { _ = try project.chapterDocument?.xml() }
        if project.mode == .append { try validateAppend(project) }
        let inputs = project.files.map(\.url) + project.attachments.map(\.url) + (project.useChapterEditor == true ? [] : [project.chaptersURL].compactMap { $0 })
        for input in inputs {
            guard FileManager.default.isReadableFile(atPath: input.path) else { throw StudioError.message("Файл недоступен: \(input.path)") }
            guard input.standardizedFileURL.resolvingSymlinksInPath() != output else { throw StudioError.message("Файл результата совпадает с исходным. Выберите другое имя.") }
        }
        guard !FileManager.default.fileExists(atPath: output.path) else { throw StudioError.message("Файл уже существует. Выберите новое имя, чтобы сохранить обе версии.") }
        for track in project.files.flatMap(\.tracks) where track.included {
            if track.kind == .video { try HDRField.validate(track.hdr) }
            guard !track.language.isEmpty, track.language.range(of: "^[A-Za-z0-9]+(-[A-Za-z0-9]+)*$", options: .regularExpression) != nil else {
                throw StudioError.message("Укажите код языка, например ru, en, ja или und.")
            }
        }
    }

    static func remux(project: StudioProject, output: URL, chaptersOverride: URL? = nil) -> [String] {
        var args = ["--ui-language", "en_US", "--gui-mode", "-o", output.path, "--title", project.title]
        if let chapters = chaptersOverride ?? project.chaptersURL { args += ["--chapters", chapters.path] }
        if project.split.enabled {
            args += ["--split", project.split.specification]
            if project.split.maxFiles > 0 { args += ["--split-max-files", String(project.split.maxFiles)] }
            if project.split.linkFiles { args += ["--link"] }
        }
        if project.mode == .append, project.files.count > 1 {
            args += ["--append-mode", "file"]
            var mappings: [String] = []
            for i in 1..<project.files.count {
                let previous = project.files[i - 1].tracks.filter(\.included)
                for (source, target) in zip(project.files[i].tracks.filter(\.included), previous) {
                    mappings.append("\(i):\(source.sourceID):\(i - 1):\(target.sourceID)")
                }
            }
            args += ["--append-to", mappings.joined(separator: ",")]
        }
        let order = project.files.enumerated().flatMap { index, file in
            (project.mode == .append && index > 0 ? [] : file.tracks.filter(\.included)).map { "\(index):\($0.sourceID)" }
        }
        args += ["--track-order", order.joined(separator: ",")]
        for (fileIndex, file) in project.files.enumerated() {
            for kind in TrackKind.allCases {
                let ids = file.tracks.filter { $0.kind == kind && $0.included }.map { String($0.sourceID) }
                args += ids.isEmpty ? [kind.exclusionOption] : [kind.selectionOption, ids.joined(separator: ",")]
            }
            for track in file.tracks where track.included {
                let id = track.sourceID
                args += ["--language", "\(id):\(track.language)", "--track-name", "\(id):\(track.name)", "--default-track-flag", "\(id):\(track.defaultTrack ? 1 : 0)", "--forced-display-flag", "\(id):\(track.forced ? 1 : 0)"]
                if track.kind == .video && (project.mode != .append || fileIndex == 0) { args += HDRField.arguments(track.hdr, id: id) }
                if track.delayMS != 0 { args += ["--sync", "\(id):\(track.delayMS)"] }
            }
            if !file.includeChapters || project.chaptersURL != nil || chaptersOverride != nil { args += ["--no-chapters"] }
            if !file.includeTags { args += ["--no-global-tags", "--no-track-tags"] }
            let attachments = file.attachments.filter(\.included).map { String($0.sourceID) }
            args += attachments.isEmpty ? ["--no-attachments"] : ["--attachments", attachments.joined(separator: ",")]
            // '=' disables automatic discovery of similarly numbered input files.
            if project.mode == .append && fileIndex > 0 { args += ["+"] }
            args += ["=", file.url.path]
        }
        for attachment in project.attachments {
            args += ["--attachment-mime-type", attachment.mimeType, "--attachment-name", attachment.name, "--attach-file", attachment.url.path]
        }
        return args
    }

    static func makeJob(project: StudioProject, tools: ValidatedTools) throws -> QueueJob {
        try validate(project)
        let output = destination(project)
        let stage = output.deletingLastPathComponent().appendingPathComponent(".mkvstudio-\(UUID().uuidString)", isDirectory: true)
        let staged = stage.appendingPathComponent(project.split.enabled ? "result" : output.lastPathComponent, isDirectory: project.split.enabled)
        // Never pass user-controlled printf patterns to split output naming.
        let muxOutput = project.split.enabled ? staged.appendingPathComponent("part.mkv") : staged
        let xml = project.useChapterEditor == true ? try (project.chapterDocument ?? ChapterDocument()).xml() : nil
        let chapterPath = xml == nil ? nil : stage.appendingPathComponent("chapters.xml")
        return QueueJob(title: output.lastPathComponent, executable: tools.mkvmerge, arguments: remux(project: project, output: muxOutput, chaptersOverride: chapterPath), output: output, stagingDirectory: stage, stagedOutput: staged, splitOutput: project.split.enabled, chapterXML: xml, tagOptions: project.tagEdits.flatMap { $0.values.isEmpty ? nil : TagJobOptions(edits: $0, extract: tools.mkvextract, propedit: tools.mkvpropedit) })
    }

    static func destination(_ project: StudioProject) -> URL {
        let file = URL(fileURLWithPath: project.outputPath)
        return project.split.enabled ? file.deletingPathExtension().appendingPathExtension("parts") : file
    }
    static func validateAppend(_ project: StudioProject) throws {
        if let message = appendDiagnostics(project).blockingIssue { throw StudioError.message(message) }
    }

    /// Mirrors --append-to: each selected track continues the same selected position in the previous file.
    static func appendDiagnostics(_ project: StudioProject) -> AppendDiagnostics {
        guard project.files.count >= 2 else {
            return AppendDiagnostics(blockingIssue: "Для склейки добавьте минимум два файла.")
        }
        var result = AppendDiagnostics()
        var previous = project.files[0].tracks.filter(\.included)
        for i in 1..<project.files.count {
            let current = project.files[i].tracks.filter(\.included)
            func pair(_ position: Int, _ left: TrackRow?, _ right: TrackRow?) -> String {
                let first = "Файл \(i) «\(project.files[i - 1].fileName)» — " + appendTrackDescription(left)
                let second = "Файл \(i + 1) «\(project.files[i].fileName)» — " + appendTrackDescription(right)
                return "Позиция \(position + 1) среди выбранных дорожек.\n\(first)\n\(second)"
            }
            for (position, tracks) in zip(previous, current).enumerated() {
                let (left, right) = tracks
                let reason: String?
                if left.kind != right.kind {
                    reason = "Разный тип дорожек."
                } else if (left.codecID.isEmpty || right.codecID.isEmpty)
                            ? left.codec != right.codec : left.codecID != right.codecID {
                    // Some input containers report a codec name without a Matroska codec ID.
                    reason = "Разные кодеки."
                } else if left.details != right.details {
                    reason = "Разные технические параметры дорожек."
                } else {
                    reason = nil
                }
                if let reason {
                    if result.blockingIssue == nil { result.blockingIssue = reason + "\n" + pair(position, left, right) }
                } else if let lhs = appendLanguage(left.language), let rhs = appendLanguage(right.language), lhs != rhs {
                    result.languageWarnings.append("Разные языки в выбранной паре.\n" + pair(position, left, right))
                }
            }
            if result.blockingIssue == nil, previous.count != current.count {
                let position = min(previous.count, current.count)
                result.blockingIssue = "Разное число выбранных дорожек (\(previous.count) и \(current.count)).\n"
                    + pair(position, position < previous.count ? previous[position] : nil, position < current.count ? current[position] : nil)
            }
            previous = current
        }
        if result.blockingIssue == nil, previous.isEmpty { result.blockingIssue = "Выберите хотя бы одну дорожку в каждом файле." }
        return result
    }

    private static func appendTrackDescription(_ track: TrackRow?) -> String {
        guard let track else { return "нет выбранной дорожки на этой позиции" }
        let codec = [track.codec, track.codecID == track.codec ? "" : track.codecID].filter { !$0.isEmpty }.joined(separator: " / ")
        return ["\(track.kind.title), ID \(track.sourceID)", track.name, codec, track.details, track.language].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private static func appendLanguage(_ value: String) -> String? {
        // Compare known primary languages, ignoring case, region and ISO 639-2 spelling variants.
        let base = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().prefix { $0 != "-" && $0 != "_" }
        guard !base.isEmpty, !["und", "mul", "zxx", "mis"].contains(String(base)) else { return nil }
        let aliases = ["alb": "sqi", "arm": "hye", "baq": "eus", "bur": "mya", "chi": "zho", "cze": "ces",
                       "dut": "nld", "fre": "fra", "geo": "kat", "ger": "deu", "gre": "ell", "ice": "isl",
                       "mac": "mkd", "mao": "mri", "may": "msa", "per": "fas", "rum": "ron", "slo": "slk",
                       "tib": "bod", "wel": "cym"]
        return Locale.Language(identifier: aliases[String(base)] ?? String(base)).languageCode?.identifier(.alpha3)
    }

    static func prepare(_ job: QueueJob) throws {
        guard !FileManager.default.fileExists(atPath: job.output.path) else { throw StudioError.message("Результат уже существует. Выберите другое имя.") }
        for stamp in job.seasonSourceStamps ?? [] { try stamp.verify() }
        let manager = FileManager.default
        guard !manager.fileExists(atPath: job.stagingDirectory.path),
              (try? manager.destinationOfSymbolicLink(atPath: job.stagingDirectory.path)) == nil else {
            throw StudioError.message("Временная папка уже существует. Создайте новое задание.")
        }
        try manager.createDirectory(at: job.stagingDirectory, withIntermediateDirectories: false)
        do {
            if job.isExtraction || job.splitOutput == true { try manager.createDirectory(at: job.stagedOutput, withIntermediateDirectories: false) }
            if let xml = job.chapterXML { try xml.write(to: job.stagingDirectory.appendingPathComponent("chapters.xml"), atomically: true, encoding: .utf8) }
        } catch {
            // Only remove a directory this invocation successfully created.
            try? manager.removeItem(at: job.stagingDirectory)
            throw error
        }
    }

    static func extractJob(file: MediaFileItem, track: TrackRow, outputDirectory: URL, tools: ValidatedTools) throws -> QueueJob {
        guard file.isMatroska else { throw StudioError.message("Для извлечения сначала соберите файл в Matroska.") }
        let base = file.url.deletingPathExtension().lastPathComponent
        let destination = outputDirectory.appendingPathComponent("\(base) — дорожка \(track.sourceID)", isDirectory: true)
        guard !FileManager.default.fileExists(atPath: destination.path) else { throw StudioError.message("Папка извлечения уже существует. Выберите другую папку назначения.") }
        let stage = outputDirectory.appendingPathComponent(".mkvstudio-\(UUID().uuidString)", isDirectory: true)
        // All companion files (e.g. VobSub .idx/.sub) live inside the staged folder.
        let staged = stage.appendingPathComponent("result", isDirectory: true)
        let path = staged.appendingPathComponent("track-\(track.sourceID).\(track.extractionExtension)")
        return QueueJob(title: "Извлечь: \(track.name.isEmpty ? track.kind.title : track.name)", executable: tools.mkvextract, arguments: [file.url.path, "tracks", "\(track.sourceID):\(path.path)"], output: destination, stagingDirectory: stage, stagedOutput: staged, isExtraction: true)
    }

    static func headerJob(file: MediaFileItem, title: String, output: URL, tools: ValidatedTools) throws -> QueueJob {
        guard file.isMatroska else { throw StudioError.message("Правка заголовков доступна для Matroska.") }
        guard !FileManager.default.fileExists(atPath: output.path) else { throw StudioError.message("Выберите новое имя файла.") }
        let stage = output.deletingLastPathComponent().appendingPathComponent(".mkvstudio-\(UUID().uuidString)", isDirectory: true)
        let staged = stage.appendingPathComponent(output.lastPathComponent)
        var args = ["--ui-language", "en_US", staged.path, "--edit", "info", "--set", "title=\(title)"]
        for track in file.tracks {
            guard let uid = track.uid else { throw StudioError.message("Не найден UID дорожки. Повторно импортируйте файл.") }
            args += ["--edit", "track:=\(uid)", "--set", "name=\(track.name)", "--set", "language=\(track.language)", "--set", "flag-default=\(track.defaultTrack ? 1 : 0)", "--set", "flag-forced=\(track.forced ? 1 : 0)"]
        }
        return QueueJob(title: "Заголовки: " + output.lastPathComponent, executable: tools.mkvpropedit, arguments: args, output: output, stagingDirectory: stage, stagedOutput: staged, copySource: file.url)
    }

    static func publish(_ job: QueueJob) throws {
        // moveItem refuses an existing destination, including a race after preflight.
        try FileManager.default.moveItem(at: job.stagedOutput, to: job.output)
    }
}
