import Foundation
import Testing
@testable import MKVStudio

@MainActor
struct SeasonPreparationTests {
    @Test("Episode identifiers are deterministic, season-scoped and reject ambiguity")
    func episodeKeys() throws {
        func key(_ stem: String) throws -> SeasonEpisodeKey {
            try SeasonPreparation.key(for: URL(fileURLWithPath: "/tmp/" + stem + ".mkv"), season: 2)
        }
        #expect(try key("Series S02E03").episode == 3)
        #expect(try key("[Team] Series - 01 [1080p HEVC]").episode == 1)
        #expect(try key("03 rus").episode == 3)
        #expect(try key("E12").episode == 12)
        #expect(throws: (any Error).self) { _ = try key("Series S01E03") }
        #expect(throws: (any Error).self) { _ = try key("S02E03-E04") }
        #expect(throws: (any Error).self) { _ = try key("S02E03E04") }
        #expect(throws: (any Error).self) { _ = try key("S02E03 S02E04") }
        #expect(throws: (any Error).self) { _ = try key("Series - 01 - 02") }
        #expect(throws: (any Error).self) { _ = try key("Series 2024 [1080p]") }
    }

    private func sourceFiles(_ fixture: Fixture) throws -> [SeasonRole: [MediaFileItem]] {
        var found: [SeasonRole: [MediaFileItem]] = [:]
        for role in SeasonRole.allCases {
            for episode in 1...3 {
                let file = fixture.directory.appendingPathComponent("\(role.rawValue) S02E0\(episode).mkv")
                try Data([UInt8(episode), 0, 1]).write(to: file)
                let track = TrackRow(sourceID: 0, kind: role.trackKind, codec: "Fake", codecID: "fake", language: role == .video ? "ja" : "ru", name: "", defaultTrack: true, forced: true, details: "")
                found[role, default: []].append(MediaFileItem(url: file, container: "Matroska", durationSeconds: 1, size: 3, title: "", tracks: [track], attachments: [], chapterCount: 0))
            }
        }
        return found
    }

    @Test("Ambiguous, missing, wrong-language and duplicate selections block the whole plan")
    func mappingAndCollisions() async throws {
        let fixture = try Fixture(); defer { fixture.remove() }
        let inputs = try sourceFiles(fixture)
        var missing = inputs; missing[.signs]?.removeLast()
        #expect(throws: (any Error).self) { _ = try SeasonPreparation.match(missing, season: 2) }
        var duplicate = inputs
        let firstVideo = duplicate[.video]![0]
        duplicate[.video]?.append(firstVideo)
        #expect(throws: (any Error).self) { _ = try SeasonPreparation.match(duplicate, season: 2) }
        var other = inputs
        other[.subtitles]?[0].tracks[0].language = "en"
        #expect(throws: (any Error).self) { _ = try SeasonPreparation.match(other, season: 2) }
        var duplicateEpisode = inputs
        var copy = duplicateEpisode[.video]![0]
        copy.url = fixture.directory.appendingPathComponent("Another S02E01.mkv")
        try Data([1, 0, 1]).write(to: copy.url)
        duplicateEpisode[.video]?.append(copy)
        #expect(throws: (any Error).self) { _ = try SeasonPreparation.match(duplicateEpisode, season: 2) }

        let matched = try SeasonPreparation.match(inputs, season: 2)
        #expect(matched.map(\.id.episode) == [1, 2, 3])
        #expect(throws: (any Error).self) { _ = try SeasonPreparation.applyTitles("1\tEpisode\t../bad", to: matched) }
        #expect(throws: (any Error).self) { _ = try SeasonPreparation.applyTitles("1\tEpisode\tЭпизод\n1\tAgain\tДубль", to: matched) }
        let titled = try SeasonPreparation.applyTitles("1\tFirst\tПервый\n2\tSecond\tВторой\n3\tThird\tТретий", to: matched)
        var naming = SeasonNaming(englishSeries: "Series", russianSeries: "Сериал", year: "2026", outputDirectory: fixture.directory)
        #expect(try SeasonPreparation.filename(for: titled[0], naming: naming) == "Series - Сериал (2026) S02E01 - First - Первый.mkv")
        var question = titled[0]
        question.englishTitle = "What's next?"
        question.russianTitle = "Что дальше?"
        #expect(try SeasonPreparation.filename(for: question, naming: naming) == "Series - Сериал (2026) S02E01 - What's next - Что дальше.mkv")
        let normalized = try SeasonPreparation.project(for: question, naming: naming)
        #expect(normalized.title == "Series - Сериал (2026) S02E01 - What's next? - Что дальше?")
        let args = MKVCommandBuilder.remux(project: normalized, output: MKVCommandBuilder.destination(normalized))
        #expect(args.contains(normalized.title), "Literal title including question marks is passed to mkvmerge")
        var punctuationOnly = question
        punctuationOnly.russianTitle = "???"
        #expect(throws: (any Error).self) { _ = try SeasonPreparation.filename(for: punctuationOnly, naming: naming) }
        var pathLike = question
        pathLike.englishTitle = "Episode\\unexpected"
        #expect(throws: (any Error).self) { _ = try SeasonPreparation.filename(for: pathLike, naming: naming) }
        let tool = URL(fileURLWithPath: "/bin/true")
        let tools = ValidatedTools(mkvmerge: tool, mkvinfo: tool, mkvextract: tool, mkvpropedit: tool)
        let normalizedOutput = MKVCommandBuilder.destination(normalized)
        try Data("occupied normalized name".utf8).write(to: normalizedOutput)
        #expect(throws: (any Error).self) { _ = try SeasonPreparation.jobs(episodes: [question], naming: naming, tools: tools) }
        #expect(try String(contentsOf: normalizedOutput, encoding: .utf8) == "occupied normalized name")
        try FileManager.default.removeItem(at: normalizedOutput)
        let jobs = try SeasonPreparation.jobs(episodes: titled, naming: naming, tools: tools)
        let state = AppState(persistenceEnabled: false)
        try state.addSeasonJobs([jobs[1]])
        #expect(throws: (any Error).self) { try state.addSeasonJobs(jobs) }
        #expect(state.jobs.map(\.id) == [jobs[1].id], "No partial batch enqueue")
        try Data("already here".utf8).write(to: jobs[2].output)
        #expect(throws: (any Error).self) { _ = try SeasonPreparation.jobs(episodes: titled, naming: naming, tools: tools) }
        #expect(try String(contentsOf: jobs[2].output, encoding: .utf8) == "already here")
        try FileManager.default.removeItem(at: jobs[2].output)

        naming.russianAudioDefault = false
        let project = try SeasonPreparation.project(for: titled[0], naming: naming)
        #expect(!project.files[1].tracks[0].defaultTrack)
        #expect(!project.files[0].tracks[0].forced && !project.files[1].tracks[0].forced)
        #expect(!project.files[2].tracks[0].forced && project.files[3].tracks[0].forced)
        let stage = jobs[2].stagingDirectory
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
        let sentinel = stage.appendingPathComponent("existing")
        try Data("keep".utf8).write(to: sentinel)
        let stageState = AppState(persistenceEnabled: false)
        try stageState.addSeasonJobs([jobs[2]])
        await stageState.execute(jobs[2].id)
        #expect(stageState.jobs.first?.state == .failed)
        #expect(try String(contentsOf: sentinel, encoding: .utf8) == "keep")
        try FileManager.default.removeItem(at: stage)
        try Data("changed after preview".utf8).write(to: titled[0].video.url)
        #expect(throws: (any Error).self) { _ = try SeasonPreparation.jobs(episodes: titled, naming: naming, tools: tools) }
        #expect(throws: (any Error).self) { try MKVCommandBuilder.prepare(jobs[0]) }
        #expect(!FileManager.default.fileExists(atPath: jobs[0].stagingDirectory.path))
    }

    @Test("Three real episodes: explicit mapping, flags, identical encoded video and audio, attachments and queue rollback")
    func threeEpisodes() async throws {
        let fixture = try Fixture(); defer { fixture.remove() }
        let tools = try EngineTests().tools()
        let defaultSample = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Samples/Видео.mp4").path
        let sample = ProcessInfo.processInfo.environment["MKVSTUDIO_SAMPLE_PATH"] ?? defaultSample
        let output = fixture.directory.appendingPathComponent("Выход", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
        var inputs: [SeasonRole: [MediaFileItem]] = [:]
        var before: [URL: Data] = [:]
        for episode in 1...3 {
            let originalPCM = fixture.directory.appendingPathComponent("original-\(episode).wav")
            let rusPCM = fixture.directory.appendingPathComponent("russian-\(episode).wav")
            var pcm = try Data(contentsOf: fixture.wave)
            pcm[44] = UInt8(episode)
            try pcm.write(to: originalPCM)
            pcm[44] = UInt8(episode + 20)
            try pcm.write(to: rusPCM)
            let video = fixture.directory.appendingPathComponent("[Test] Series - 0\(episode) [1080p].mkv")
            let a = try await ProcessRunner.run(executable: tools.mkvmerge, arguments: ["-o", video.path, "--language", "0:ja", sample,
                  "--language", "0:ja", "--default-track-flag", "0:1", originalPCM.path,
                  "--attachment-name", "original.png", "--attachment-mime-type", "image/png", "--attach-file", fixture.cover.path])
            #expect(a.exitCode <= 1, a.output)
            let audio = fixture.directory.appendingPathComponent("Russian S02E0\(episode).mka")
            let b = try await ProcessRunner.run(executable: tools.mkvmerge, arguments: ["-o", audio.path, "--language", "0:ru", rusPCM.path])
            #expect(b.exitCode <= 1, b.output)
            let full = fixture.directory.appendingPathComponent("0\(episode) rus.srt")
            let signs = fixture.directory.appendingPathComponent("S02E0\(episode) signs.srt")
            try "1\n00:00:00,000 --> 00:00:00,500\nРеплика \(episode)\n\n".write(to: full, atomically: true, encoding: .utf8)
            try "1\n00:00:00,000 --> 00:00:00,500\nНадпись \(episode)\n\n".write(to: signs, atomically: true, encoding: .utf8)
            for (role, url) in [(SeasonRole.video, video), (.russianAudio, audio), (.subtitles, full), (.signs, signs)] {
                let file = try await ToolLocator.identify(url, tools: tools)
                inputs[role, default: []].insert(file, at: 0) // reverse selection order
                before[url] = try Data(contentsOf: url)
            }
        }
        let episodes = try SeasonPreparation.applyTitles("1\tFirst?\tПервый?\n2\tSecond\tВторой\n3\tThird\tТретий",
                                                         to: SeasonPreparation.match(inputs, season: 2))
        let naming = SeasonNaming(englishSeries: "Series", russianSeries: "Сериал", year: "2026", outputDirectory: output, poster: fixture.cover)
        let jobs = try SeasonPreparation.jobs(episodes: episodes, naming: naming, tools: tools)
        let state = AppState(persistenceEnabled: false)
        state.project = StudioProject(files: [episodes[0].video], title: "Do not clear this project")
        let manual = state.project
        try state.addSeasonJobs(jobs)
        for (index, job) in jobs.enumerated() {
            await state.execute(job.id) // same execution path as startQueue()
            #expect(state.jobs[index].state == .finished || state.jobs[index].state == .warning, state.jobs[index].log)
            #expect(state.project == manual, "Season jobs must not clear a manual workspace")
            #expect(!FileManager.default.fileExists(atPath: job.stagingDirectory.path))
            let actual = try await ToolLocator.identify(job.output, tools: tools)
            if index == 0 {
                #expect(job.output.lastPathComponent == "Series - Сериал (2026) S02E01 - First - Первый.mkv")
                #expect(actual.title == "Series - Сериал (2026) S02E01 - First? - Первый?")
            }
            #expect(actual.tracks.map(\.kind) == [.video, .audio, .audio, .subtitles, .subtitles])
            #expect(actual.tracks[1].language == "ja" && actual.tracks[2].language == "ru")
            #expect(!actual.tracks[1].defaultTrack && actual.tracks[2].defaultTrack)
            #expect(actual.tracks.filter(\.forced).map(\.name) == ["Русские надписи"])
            #expect(Set(actual.attachments.map(\.name)) == Set(["original.png", "cover.png"]))
            let episode = episodes[index]
            let original = episode.video
            let audio = episode.sidecars[.russianAudio]!
            for (source, inputID, outputID) in [(original.url, 0, 0), (original.url, 1, 1), (audio.url, 0, 2)] {
                let a = fixture.directory.appendingPathComponent("before-\(index)-\(outputID).bin")
                let b = fixture.directory.appendingPathComponent("after-\(index)-\(outputID).bin")
                let one = try await ProcessRunner.run(executable: tools.mkvextract, arguments: [source.path, "tracks", "\(inputID):\(a.path)"])
                let two = try await ProcessRunner.run(executable: tools.mkvextract, arguments: [job.output.path, "tracks", "\(actual.tracks[outputID].sourceID):\(b.path)"])
                #expect(one.exitCode == 0 && two.exitCode == 0)
                #expect(try Data(contentsOf: a) == Data(contentsOf: b), "Encoded elementary stream must be identical")
            }
            for (trackIndex, role) in [(3, SeasonRole.subtitles), (4, .signs)] {
                let extracted = fixture.directory.appendingPathComponent("sub-\(index)-\(trackIndex).srt")
                let result = try await ProcessRunner.run(executable: tools.mkvextract, arguments: [job.output.path, "tracks", "\(actual.tracks[trackIndex].sourceID):\(extracted.path)"])
                #expect(result.exitCode == 0)
                let text = try String(contentsOf: extracted, encoding: .utf8)
                #expect(text.contains(role == .signs ? "Надпись \(index + 1)" : "Реплика \(index + 1)"))
            }
        }
        for (url, data) in before { #expect(try Data(contentsOf: url) == data) }

        // A later output collision must not alter the occupied destination or a
        // previously completed episode, and must remove only its staging data.
        let next = fixture.directory.appendingPathComponent("Повтор", isDirectory: true)
        try FileManager.default.createDirectory(at: next, withIntermediateDirectories: false)
        var retryNaming = naming; retryNaming.outputDirectory = next
        let retry = try SeasonPreparation.jobs(episodes: episodes, naming: retryNaming, tools: tools)
        try state.addSeasonJobs(retry)
        await state.execute(retry[0].id)
        let completed = try Data(contentsOf: retry[0].output)
        try Data("occupied".utf8).write(to: retry[1].output)
        await state.execute(retry[1].id)
        #expect(state.jobs.first(where: { $0.id == retry[1].id })?.state == .failed)
        #expect(try String(contentsOf: retry[1].output, encoding: .utf8) == "occupied")
        #expect(try Data(contentsOf: retry[0].output) == completed)
        #expect(!FileManager.default.fileExists(atPath: retry[1].stagingDirectory.path))
        #expect(state.project == manual)
    }

    @Test("Embedded forced subtitles survive without replacement; new signs become the only forced track")
    func embeddedForcedSubtitlePolicy() async throws {
        let fixture = try Fixture(); defer { fixture.remove() }
        let tools = try EngineTests().tools()
        let sample = ProcessInfo.processInfo.environment["MKVSTUDIO_SAMPLE_PATH"] ??
            URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Samples/Видео.mp4").path
        let source = fixture.directory.appendingPathComponent("Series S02E01.mkv")
        let audio = fixture.directory.appendingPathComponent("Russian S02E01.mka")
        let full = fixture.directory.appendingPathComponent("S02E01 full.mks")
        let signs = fixture.directory.appendingPathComponent("S02E01 signs.srt")
        try "1\n00:00:00,000 --> 00:00:00,500\nНовые надписи\n\n".write(to: signs, atomically: true, encoding: .utf8)
        let a = try await ProcessRunner.run(executable: tools.mkvmerge, arguments: [
            "-o", source.path, "--no-audio", "--no-subtitles", sample,
            "--language", "0:ja", "--forced-display-flag", "0:1", fixture.wave.path,
            "--language", "0:ru", "--track-name", "0:Embedded signs", "--forced-display-flag", "0:1", fixture.subtitle.path,
            "--language", "0:ru", "--track-name", "0:Embedded captions", "--forced-display-flag", "0:0", signs.path
        ])
        #expect(a.exitCode <= 1, a.output)
        let b = try await ProcessRunner.run(executable: tools.mkvmerge, arguments: [
            "-o", audio.path, "--language", "0:ru", "--forced-display-flag", "0:1", fixture.wave.path
        ])
        #expect(b.exitCode <= 1, b.output)
        let c = try await ProcessRunner.run(executable: tools.mkvmerge, arguments: [
            "-o", full.path, "--language", "0:ru", "--forced-display-flag", "0:1", fixture.subtitle.path
        ])
        #expect(c.exitCode <= 1, c.output)

        let original = try await ToolLocator.identify(source, tools: tools)
        let russianAudio = try await ToolLocator.identify(audio, tools: tools)
        let fullCaptions = try await ToolLocator.identify(full, tools: tools)
        let newSigns = try await ToolLocator.identify(signs, tools: tools)
        #expect(original.tracks.filter { $0.kind == .subtitles && $0.forced }.map(\.name) == ["Embedded signs"])
        #expect(original.tracks.contains { $0.kind == .audio && $0.forced })
        #expect(russianAudio.tracks[0].forced && fullCaptions.tracks[0].forced)
        let before = try [source, audio, full, signs].map { try Data(contentsOf: $0) }
        for replacement in [false, true] {
            var inputs: [SeasonRole: [MediaFileItem]] = [
                .video: [original], .russianAudio: [russianAudio], .subtitles: [fullCaptions]
            ]
            if replacement { inputs[.signs] = [newSigns] }
            let episodes = try SeasonPreparation.applyTitles("1\tEpisode\tЭпизод", to: SeasonPreparation.match(inputs, season: 2))
            let output = fixture.directory.appendingPathComponent(replacement ? "replacement" : "preservation", isDirectory: true)
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
            let naming = SeasonNaming(englishSeries: "Series", russianSeries: "Сериал", year: "2026", outputDirectory: output)
            let job = try #require(SeasonPreparation.jobs(episodes: episodes, naming: naming, tools: tools).first, "Season job")
            try MKVCommandBuilder.prepare(job)
            let result = try await ProcessRunner.run(executable: job.executable, arguments: job.arguments)
            #expect(result.exitCode <= 1, result.output)
            try MKVCommandBuilder.publish(job)
            try FileManager.default.removeItem(at: job.stagingDirectory)
            let actual = try await ToolLocator.identify(job.output, tools: tools)
            #expect(actual.tracks.filter(\.forced).map(\.name) == [replacement ? "Русские надписи" : "Embedded signs"])
            #expect(actual.tracks.contains { $0.name == "Embedded signs" })
            #expect(actual.tracks.contains { $0.name == "Embedded captions" && !$0.forced })
            #expect(actual.tracks.contains { $0.name == "Русские субтитры" && !$0.forced })
            #expect(actual.tracks.filter { $0.kind == .audio }.count == 2)
            #expect(actual.tracks.filter { $0.kind == .audio && $0.defaultTrack }.map(\.name) == ["Русская озвучка"])
            #expect(actual.tracks.filter { $0.kind == .audio }.allSatisfy { !$0.forced })
        }
        #expect(try [source, audio, full, signs].map { try Data(contentsOf: $0) } == before)
    }
}
