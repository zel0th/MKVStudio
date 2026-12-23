import Foundation
import ImageIO

enum SeasonRole: String, CaseIterable, Identifiable, Sendable {
    case video, russianAudio, subtitles, signs
    var id: Self { self }
    var title: String {
        switch self {
        case .video: "Видео эпизодов"
        case .russianAudio: "Русская озвучка"
        case .subtitles: "Полные русские субтитры"
        case .signs: "Русские субтитры надписей"
        }
    }
    var trackKind: TrackKind {
        switch self {
        case .video: .video
        case .russianAudio: .audio
        case .subtitles, .signs: .subtitles
        }
    }
}

struct SeasonEpisodeKey: Hashable, Comparable, Sendable {
    let season: Int
    let episode: Int
    var label: String { String(format: "S%02dE%02d", season, episode) }
    static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.season, lhs.episode) < (rhs.season, rhs.episode)
    }
}

struct SeasonEpisode: Identifiable, Sendable {
    let id: SeasonEpisodeKey
    let video: MediaFileItem
    let sidecars: [SeasonRole: MediaFileItem]
    var englishTitle = ""
    var russianTitle = ""
    var sourceStamps: [SeasonSourceStamp] = []
}

/// Lock the preview to the same files when queued and again when a saved queued
/// job starts. This is a cheap stat check rather than reading gigabytes of media.
struct SeasonSourceStamp: Codable, Equatable, Sendable {
    let url: URL
    let canonicalPath: String
    let size: Int64
    let modificationDate: Date
    static func capture(_ input: URL) throws -> Self {
        let url = URL(fileURLWithPath: input.path)
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey])
        guard values.isRegularFile == true, let size = values.fileSize, let date = values.contentModificationDate else {
            throw StudioError.message("Недоступен исходный файл «\(input.lastPathComponent)».")
        }
        return Self(url: url, canonicalPath: url.standardizedFileURL.resolvingSymlinksInPath().path,
                    size: Int64(size), modificationDate: date)
    }
    func verify() throws {
        guard try Self.capture(url) == self else {
            throw StudioError.message("Исходный файл «\(url.lastPathComponent)» изменился после предпросмотра. Сопоставьте эпизоды заново.")
        }
    }
}

struct SeasonNaming: Sendable {
    var englishSeries = ""
    var russianSeries = ""
    var year = ""
    var russianAudioDefault = true
    var outputDirectory: URL?
    var poster: URL?
}

enum SeasonPreparation {
    // Explicit season+episode tokens take precedence. Do not infer from arbitrary digit
    // runs (release years, resolutions, checksums) or silently map multi-episode files.
    static func key(for url: URL, season: Int) throws -> SeasonEpisodeKey {
        guard (0...99).contains(season) else { throw StudioError.message("Номер сезона должен быть от 0 до 99.") }
        let stem = url.deletingPathExtension().lastPathComponent
        let full = NSRegularExpression.safe("(?i)(?<![A-Za-z0-9])S([0-9]{1,2})[ ._-]*E([0-9]{1,3})(?![A-Za-z0-9])")
        let range = NSRange(stem.startIndex..., in: stem)
        let all = full.matches(in: stem, range: range)
        if all.count == 1, let match = all.first,
           let a = Range(match.range(at: 1), in: stem), let b = Range(match.range(at: 2), in: stem),
           let matched = Range(match.range, in: stem),
           let s = Int(stem[a]), let e = Int(stem[b]) {
            let tail = String(stem[matched.upperBound...])
            // Examples: S01E01-E02, S01E01-02, S01E01 & 02.
            let combined = NSRegularExpression.safe("(?i)^[ ._]*(?:[-+&][ ._]*(?:E)?[0-9]{1,3}(?![0-9])|E[0-9])")
            guard combined.firstMatch(in: tail, range: NSRange(tail.startIndex..., in: tail)) == nil else {
                throw invalidEpisode(url)
            }
            guard s == season else {
                throw StudioError.message("«\(url.lastPathComponent)» относится к сезону \(s), выбран сезон \(season).")
            }
            return SeasonEpisodeKey(season: s, episode: e)
        }
        guard all.isEmpty else { throw invalidEpisode(url) }

        // Common release patterns without season: "01", "Show - 01 [1080p]",
        // "Show E01". A bare numeric suffix such as "Show 2024" is not accepted.
        // The user explicitly selects the season for these inputs.
        let clean = stem.replacingOccurrences(of: "\\[[^\\[\\]]*\\]", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let suffix = "(?i)(?:^|^EP?[ ._-]*|[ ._]+-[ ._]+|[ ._-]+EP?[ ._-]*)([0-9]{1,3})(?:v[0-9]+)?(?:[ ._-]+(?:ru|rus|russian|signs|forced|full|subtitles))*$"
        let fallback = NSRegularExpression.safe(suffix)
        if let match = fallback.firstMatch(in: clean, range: NSRange(clean.startIndex..., in: clean)),
           let span = Range(match.range(at: 1), in: clean), let whole = Range(match.range, in: clean), let episode = Int(clean[span]) {
            // Never salvage a suffix from a malformed/concatenated season token.
            let broken = NSRegularExpression.safe("(?i)S[0-9]{1,2}[ ._-]*E[0-9]")
            let prefix = String(clean[..<whole.lowerBound])
            let earlier = NSRegularExpression.safe("(?i)(?:^|[ ._-])(?:EP?[ ._-]*)?[0-9]{1,3}(?:v[0-9]+)?[ ._-]*$")
            guard broken.firstMatch(in: clean, range: NSRange(clean.startIndex..., in: clean)) == nil,
                  earlier.firstMatch(in: prefix, range: NSRange(prefix.startIndex..., in: prefix)) == nil else {
                throw invalidEpisode(url)
            }
            return SeasonEpisodeKey(season: season, episode: episode)
        }
        throw invalidEpisode(url)
    }

    private static func invalidEpisode(_ url: URL) -> StudioError {
        .message("Неоднозначный или отсутствующий номер эпизода: «\(url.lastPathComponent)». Используйте S01E01, отдельный номер 01 или «Название - 01».")
    }

    static func match(_ inputs: [SeasonRole: [MediaFileItem]], season: Int) throws -> [SeasonEpisode] {
        guard let videos = inputs[.video], !videos.isEmpty else { throw StudioError.message("Выберите видео эпизодов.") }
        var usedPaths = Set<String>()
        var grouped: [SeasonRole: [SeasonEpisodeKey: MediaFileItem]] = [:]
        for role in SeasonRole.allCases {
            for media in inputs[role] ?? [] {
                let path = collisionKey(media.url)
                guard usedPaths.insert(path).inserted else {
                    throw StudioError.message("Файл выбран в нескольких группах: «\(media.fileName)».")
                }
                try validate(media, role: role)
                let id = try key(for: media.url, season: season)
                if let existing = grouped[role]?[id] {
                    throw StudioError.message("\(role.title), \(id.label): выбрано несколько файлов (\(existing.fileName), \(media.fileName)). Уточните выбор.")
                }
                grouped[role, default: [:]][id] = media
            }
        }
        let base = grouped[.video] ?? [:]
        for role in SeasonRole.allCases where role != .video {
            guard let media = grouped[role], !media.isEmpty else { continue }
            let extras = Set(media.keys).subtracting(base.keys).sorted()
            let missing = Set(base.keys).subtracting(media.keys).sorted()
            if !extras.isEmpty { throw StudioError.message("\(role.title): нет видео для \(extras.map(\.label).joined(separator: ", ")).") }
            if !missing.isEmpty {
                throw StudioError.message("\(role.title): не хватает файлов для \(missing.map(\.label).joined(separator: ", ")). Выберите полный набор или уберите эту группу.")
            }
        }
        return try base.keys.sorted().compactMap { id in
            guard let video = base[id] else { return nil }
            var sidecars: [SeasonRole: MediaFileItem] = [:]
            for role in SeasonRole.allCases where role != .video { sidecars[role] = grouped[role]?[id] }
            let stamps = try ([video] + sidecars.values.sorted { $0.url.path < $1.url.path }).map { media in
                let stamp = try SeasonSourceStamp.capture(media.url)
                guard stamp.size == media.size else {
                    throw StudioError.message("Исходник «\(media.fileName)» изменился во время анализа.")
                }
                return stamp
            }
            return SeasonEpisode(id: id, video: video, sidecars: sidecars, sourceStamps: stamps)
        }
    }

    private static func validate(_ media: MediaFileItem, role: SeasonRole) throws {
        if role == .video {
            guard media.tracks.contains(where: { $0.kind == .video }) else {
                throw StudioError.message("«\(media.fileName)» не содержит видео.")
            }
        } else {
            guard media.tracks.count == 1, let track = media.tracks.first, track.kind == role.trackKind else {
                throw StudioError.message("«\(media.fileName)»: для группы «\(role.title)» требуется ровно одна отдельная дорожка нужного типа.")
            }
            let language = track.language.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? ""
            guard ["", "und", "ru", "rus"].contains(language) else {
                throw StudioError.message("«\(media.fileName)»: указан язык \(track.language), а группа предназначена для русского языка.")
            }
        }
    }

    static func applyTitles(_ text: String, to episodes: [SeasonEpisode]) throws -> [SeasonEpisode] {
        var updated = episodes
        var seen = Set<Int>()
        for line in text.components(separatedBy: .newlines) where !line.trimmingCharacters(in: .whitespaces).isEmpty {
            let values = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard values.count == 3, let number = Int(values[0].trimmingCharacters(in: .whitespaces)),
                  let index = updated.firstIndex(where: { $0.id.episode == number }), seen.insert(number).inserted else {
                throw StudioError.message("Строка «\(line)»: ожидаются уникальный номер эпизода, английское и русское названия через табуляцию.")
            }
            updated[index].englishTitle = try validName(values[1], field: "Английское название эпизода")
            updated[index].russianTitle = try validName(values[2], field: "Русское название эпизода")
        }
        guard !seen.isEmpty else { throw StudioError.message("Вставьте хотя бы одну строку с названиями.") }
        return updated
    }

    private static func validName(_ raw: String, field: String) throws -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let prohibited = CharacterSet(charactersIn: "/:\\").union(.controlCharacters)
        guard !value.isEmpty, value != ".", value != "..",
              value.rangeOfCharacter(from: prohibited) == nil else {
            throw StudioError.message("\(field): введите название без двоеточия, прямой или обратной косой черты и управляющих символов.")
        }
        // Keep hidden Unix files and misleading path-like input out of generated names.
        guard !value.hasPrefix(".") else { throw StudioError.message("\(field): название не должно начинаться с точки.") }
        return value
    }

    private struct Names {
        let filename: String
        let metadataTitle: String
    }

    private static func safeFilenameComponent(_ raw: String, field: String) throws -> String {
        // Removing Windows/SMB-incompatible punctuation here does not change the
        // displayed or Matroska title. Revalidate so punctuation-only names fail
        // instead of turning into an empty or hidden/path-like filename component.
        let forbidden = CharacterSet(charactersIn: "?*<>|\"")
        let sanitized = raw.components(separatedBy: forbidden).joined()
        return try validName(sanitized, field: field)
    }

    private static func names(for episode: SeasonEpisode, naming: SeasonNaming) throws -> Names {
        let seriesEN = try validName(naming.englishSeries, field: "Английское название сериала")
        let seriesRU = try validName(naming.russianSeries, field: "Русское название сериала")
        let titleEN = try validName(episode.englishTitle, field: "\(episode.id.label): английское название")
        let titleRU = try validName(episode.russianTitle, field: "\(episode.id.label): русское название")
        let year = naming.year.trimmingCharacters(in: .whitespacesAndNewlines)
        guard year.isEmpty || (year.count == 4 && year.utf8.allSatisfy { (48...57).contains($0) }) else {
            throw StudioError.message("Год должен состоять из четырёх цифр.")
        }
        let yearSuffix = year.isEmpty ? "" : " (\(year))"
        func stem(_ seriesEN: String, _ seriesRU: String, _ titleEN: String, _ titleRU: String) -> String {
            let show = seriesEN == seriesRU ? seriesEN : "\(seriesEN) - \(seriesRU)"
            let title = titleEN == titleRU ? titleEN : "\(titleEN) - \(titleRU)"
            return "\(show)\(yearSuffix) \(episode.id.label) - \(title)"
        }
        let metadataTitle = stem(seriesEN, seriesRU, titleEN, titleRU)
        guard metadataTitle.utf8.count <= 4096 else {
            throw StudioError.message("\(episode.id.label): слишком длинное название эпизода.")
        }
        let result = try stem(
            safeFilenameComponent(seriesEN, field: "Английское название сериала"),
            safeFilenameComponent(seriesRU, field: "Русское название сериала"),
            safeFilenameComponent(titleEN, field: "\(episode.id.label): английское название"),
            safeFilenameComponent(titleRU, field: "\(episode.id.label): русское название")
        ) + ".mkv"
        let normalized = result.precomposedStringWithCanonicalMapping
        guard normalized.utf8.count <= 240 else {
            throw StudioError.message("\(episode.id.label): слишком длинное имя файла. Сократите названия.")
        }
        return Names(filename: normalized, metadataTitle: metadataTitle)
    }

    static func filename(for episode: SeasonEpisode, naming: SeasonNaming) throws -> String {
        try names(for: episode, naming: naming).filename
    }

    static func collisionKey(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path.precomposedStringWithCanonicalMapping.lowercased()
    }

    private static func existing(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path) || (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil
    }

    private static func posterAttachment(_ url: URL) throws -> AddedAttachment {
        let resource = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard resource.isRegularFile == true, let size = resource.fileSize, size > 0, size <= 8 * 1024 * 1024,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil), let type = CGImageSourceGetType(source) as String?,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 80_000_000 / height else {
            throw StudioError.message("Постер должен быть корректным изображением JPEG/PNG до 8 МБ и 80 Мп.")
        }
        switch type {
        case "public.jpeg": return AddedAttachment(url: url, name: "cover.jpg", mimeType: "image/jpeg")
        case "public.png": return AddedAttachment(url: url, name: "cover.png", mimeType: "image/png")
        default: throw StudioError.message("Выберите постер JPEG или PNG.")
        }
    }

    static func project(for episode: SeasonEpisode, naming: SeasonNaming) throws -> StudioProject {
        guard let directory = naming.outputDirectory else { throw StudioError.message("Выберите папку для новых файлов.") }
        var base = episode.video
        let hasDefaultRussian = naming.russianAudioDefault && episode.sidecars[.russianAudio] != nil
        let hasReplacementSigns = episode.sidecars[.signs] != nil
        // Keep existing subtitle forced flags unless the user explicitly selects
        // replacement signs. Audio and other non-subtitle tracks are never forced.
        for i in base.tracks.indices {
            base.tracks[i].included = true
            if hasReplacementSigns || base.tracks[i].kind != .subtitles {
                base.tracks[i].forced = false
            }
            if hasDefaultRussian && base.tracks[i].kind == .audio { base.tracks[i].defaultTrack = false }
        }
        var files = [base]
        for role in SeasonRole.allCases where role != .video {
            guard var sidecar = episode.sidecars[role] else { continue }
            try validate(sidecar, role: role)
            sidecar.includeChapters = false
            sidecar.includeTags = false
            sidecar.tracks[0].included = true
            sidecar.tracks[0].language = "ru"
            sidecar.tracks[0].name = role == .russianAudio ? "Русская озвучка" : role == .signs ? "Русские надписи" : "Русские субтитры"
            sidecar.tracks[0].defaultTrack = role == .russianAudio && hasDefaultRussian
            sidecar.tracks[0].forced = role == .signs
            files.append(sidecar)
        }
        let name = try names(for: episode, naming: naming)
        var project = StudioProject(files: files, title: name.metadataTitle, outputPath: directory.appendingPathComponent(name.filename).path)
        if let url = naming.poster {
            let attachment = try posterAttachment(url)
            let existingCoverNames = Set(["cover.jpg", "cover.jpeg", "cover.png"])
            guard !files.flatMap(\.attachments).contains(where: { existingCoverNames.contains($0.name.lowercased()) }) else {
                throw StudioError.message("\(episode.id.label): в исходнике уже есть cover.jpg/cover.png. Уберите новый общий постер, чтобы не менять существующие вложения.")
            }
            project.attachments = [attachment]
        }
        return project
    }

    static func jobs(episodes: [SeasonEpisode], naming: SeasonNaming, tools: ValidatedTools) throws -> [QueueJob] {
        guard !episodes.isEmpty, let directory = naming.outputDirectory else {
            throw StudioError.message("Сопоставьте эпизоды и выберите папку для новых файлов.")
        }
        var folder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &folder), folder.boolValue,
              FileManager.default.isWritableFile(atPath: directory.path) else {
            throw StudioError.message("Папка результата недоступна для записи.")
        }
        let inputs = Set(episodes.flatMap { [$0.video.url] + $0.sidecars.values.map(\.url) }.map(collisionKey))
            .union([naming.poster].compactMap { $0 }.map(collisionKey))
        // Check all planned destinations before adding any job. Detect case and Unicode
        // collisions conservatively even when the current filesystem is case-sensitive.
        let existingNames = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        var destinations = Set(existingNames.map(collisionKey))
        var jobs: [QueueJob] = []
        var keys = Set<SeasonEpisodeKey>()
        for episode in episodes {
            guard keys.insert(episode.id).inserted else { throw StudioError.message("Дублируется \(episode.id.label).") }
            let project = try project(for: episode, naming: naming)
            let output = MKVCommandBuilder.destination(project)
            let destination = collisionKey(output)
            guard !existing(output), !inputs.contains(destination), destinations.insert(destination).inserted else {
                throw StudioError.message("Результат «\(output.lastPathComponent)» уже существует или совпадает с другим файлом. Выберите другую папку или название.")
            }
            for stamp in episode.sourceStamps { try stamp.verify() }
            var job = try MKVCommandBuilder.makeJob(project: project, tools: tools)
            var stamps = episode.sourceStamps
            if let poster = naming.poster { stamps.append(try SeasonSourceStamp.capture(poster)) }
            job.seasonSourceStamps = stamps
            jobs.append(job)
        }
        return jobs
    }
}

private extension NSRegularExpression {
    // The patterns above are static constants, not user-provided regexes.
    static func safe(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern) }
}
