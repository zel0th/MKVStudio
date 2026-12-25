import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SeasonPreparationView: View {
    @Bindable var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var selected: [SeasonRole: [URL]] = [:]
    @State private var season = 1
    @State private var naming = SeasonNaming()
    @State private var episodes: [SeasonEpisode] = []
    @State private var titleList = ""
    @State private var showPaste = false
    @State private var busy = false
    @State private var message: String?
    @State private var scanTask: Task<Void, Never>?
    @State private var showMetadata = false
    @State private var metadataQuery = ""
    @State private var metadataCandidates: [KinopoiskFilm] = []
    @State private var metadataPreview: SeasonTitlePreview?
    @State private var metadataOnlyEmpty = true
    @State private var metadataMessage: String?
    @State private var metadataBusy = false
    @State private var metadataPhase: String?
    @State private var metadataTask: Task<Void, Never>?
    @State private var metadataRequest = UUID()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Подготовить сезон для Infuse").font(.title2.weight(.semibold))
            Text("Соберите отдельный MKV для каждого эпизода, сохранив оригинальные дорожки, главы и вложения. Исходные файлы не меняются.")
                .foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 16) {
                GroupBox("Исходные материалы") {
                    VStack(alignment: .leading, spacing: 9) {
                        Stepper(value: $season, in: 0...99) { Text("Сезон: \(season)") }
                            .onChange(of: season) { invalidate() }
                        ForEach(SeasonRole.allCases) { role in selectionRow(role) }
                        Text("Выбирайте файлы одной группы и одного сезона. Номера S01E01, 01 или «Название - 01» должны однозначно совпасть во всех выбранных группах.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        HStack {
                            Button("Сопоставить эпизоды", action: scan).buttonStyle(.borderedProminent)
                                .disabled(busy || (selected[.video] ?? []).isEmpty || state.tools == nil)
                            if busy { ProgressView().controlSize(.small) }
                        }
                    }.padding(8)
                }
                GroupBox("Названия и результат") {
                    VStack(alignment: .leading, spacing: 9) {
                        TextField("Сериал — на английском", text: $naming.englishSeries)
                        TextField("Сериал — на русском", text: $naming.russianSeries)
                        TextField("Год (необязательно)", text: $naming.year)
                        Text("В имена файлов не попадают символы : ? * < > | и двойные кавычки; внутри MKV оригинальное название сохраняется.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        HStack {
                            Menu("Профили обработки") {
                                Button("Русская озвучка при наличии") { naming.profile = .preferred }
                                Button("Сохранить основное аудио исходника") { naming.profile = .original }
                                Button("Требовать русское аудио и надписи") { naming.profile = .strict }
                                Divider()
                                Button("Загрузить мой профиль") { if let profile = SeasonProfile.saved(in: state.defaults) { naming.profile = profile } }
                                    .disabled(SeasonProfile.saved(in: state.defaults) == nil)
                                Button("Сохранить мой профиль") { naming.profile.save(to: state.defaults); message = nil }
                            }
                            Spacer()
                        }
                        Toggle("Сделать добавленную русскую озвучку основной", isOn: $naming.russianAudioDefault)
                        Toggle("Требовать русскую озвучку", isOn: $naming.requireRussianAudio)
                        Toggle("Требовать русские надписи", isOn: $naming.requireSigns)
                        HStack {
                            Text(naming.outputDirectory?.path ?? "Папка для новых MKV не выбрана").lineLimit(1).truncationMode(.middle).help(naming.outputDirectory?.path ?? "")
                            Spacer()
                            Button("Выбрать папку…", action: chooseOutput)
                        }
                        HStack {
                            Text(naming.poster?.lastPathComponent ?? "Без общего постера").lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button("Постер…", action: choosePoster)
                            if naming.poster != nil { Button("Убрать") { naming.poster = nil } }
                        }
                        Text("Если выбраны новые надписи, флаг forced ставится только на них; иначе исходные флаги субтитров сохраняются. Аудио и добавляемые полные субтитры не получают forced. Постер добавляется во вложения, но Infuse может использовать свои метаданные.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }.padding(8)
                }
            }
            .disabled(busy || metadataBusy)
            HStack {
                Text("Предпросмотр: \(episodes.count) эпизодов").font(.headline)
                Spacer()
                Button("Найти названия эпизодов…") {
                    if metadataQuery.isEmpty { metadataQuery = naming.russianSeries.isEmpty ? naming.englishSeries : naming.russianSeries }
                    metadataCandidates = []; metadataPreview = nil; metadataMessage = nil; showMetadata = true
                }
                .disabled(episodes.isEmpty || busy)
                .popover(isPresented: $showMetadata) { metadataPanel }
                Button("Вставить названия списком…") { showPaste = true }.disabled(episodes.isEmpty || busy || metadataBusy)
                    .popover(isPresented: $showPaste) { pastePanel }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if episodes.isEmpty {
                        ContentUnavailableView("Эпизоды не сопоставлены", systemImage: "film.stack", description: Text("Сначала выберите материалы и запустите сопоставление."))
                            .frame(maxWidth: .infinity, minHeight: 170)
                    }
                    ForEach($episodes) { $episode in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(alignment: .top) {
                                Text(episode.id.label).font(.headline.monospacedDigit()).frame(width: 85, alignment: .leading)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(episode.video.fileName).font(.callout.weight(.medium)).textSelection(.enabled)
                                    ForEach(SeasonRole.allCases.filter { $0 != .video }) { role in
                                        if let sidecar = episode.sidecars[role] {
                                            Text("\(role.title): \(sidecar.fileName)").font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                                        }
                                    }
                                }
                                Spacer(minLength: 10)
                            }
                            HStack {
                                TextField("Название эпизода — английское", text: $episode.englishTitle)
                                TextField("Название эпизода — русское", text: $episode.russianTitle)
                            }
                            Text((try? SeasonPreparation.filename(for: episode, naming: naming)) ?? "Имя результата появится после заполнения двух названий.")
                                .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                        .padding(10)
                        Divider()
                    }
                }
            }
            .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            .disabled(metadataBusy)
            if let message { Text(message).font(.callout).foregroundStyle(.red).textSelection(.enabled) }
            Text("При ошибке или отмене удаляются только временные данные текущего эпизода. Уже готовые файлы других эпизодов сохраняются; перезаписи нет.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Закрыть") { scanTask?.cancel(); cancelMetadata(); dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if state.queueRunning { Text("Сначала дождитесь завершения текущей очереди.").foregroundStyle(.secondary) }
                Button("В очередь") { enqueue(start: false) }.disabled(cannotSubmit)
                Button("Собрать сезон") { enqueue(start: true) }.buttonStyle(.borderedProminent).disabled(cannotSubmit)
            }
        }
        .padding(20)
        .frame(minWidth: 940, idealWidth: 1020, minHeight: 680, idealHeight: 780)
        .onDisappear { scanTask?.cancel(); cancelMetadata() }
    }

    private func selectionRow(_ role: SeasonRole) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(role.title)
                Text("\((selected[role] ?? []).count) файлов").font(.caption).foregroundStyle(.secondary)
            }
            .help((selected[role] ?? []).map(\.lastPathComponent).joined(separator: "\n"))
            Spacer()
            Button("Выбрать…") { choose(role) }
            if !(selected[role] ?? []).isEmpty {
                Button { selected[role] = []; invalidate() } label: { Image(systemName: "xmark.circle") }.buttonStyle(.plain).help("Убрать группу")
            }
        }
    }

    private var pastePanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Названия эпизодов").font(.headline)
            Text("Одна строка на эпизод: номер, английское название и русское название, разделённые табуляцией.").font(.callout)
            TextEditor(text: $titleList).font(.body.monospaced()).frame(minHeight: 160).border(.secondary.opacity(0.3))
            Button("Применить") {
                do {
                    episodes = try SeasonPreparation.applyTitles(titleList, to: episodes)
                    message = nil; showPaste = false
                } catch { message = error.localizedDescription; showPaste = false }
            }.buttonStyle(.borderedProminent)
        }.padding().frame(width: 480)
    }

    private var metadataPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Названия эпизодов — Кинопоиск Unofficial API").font(.headline)
            Text("Выберите сериал (сезон \(season)). Требуется сохранённый ключ в настройках. В сеть отправляются только название или ID, затем ID сериала; ни имена файлов, ни видео не передаются. Переводы не придумываются.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                TextField("Название, ID или ссылка Кинопоиска", text: Binding(get: { metadataQuery }, set: { value in
                    guard value != metadataQuery else { return }
                    cancelMetadata()
                    metadataQuery = value; metadataCandidates = []; metadataPreview = nil; metadataMessage = nil
                })).onSubmit { if !metadataBusy { searchSeries() } }
                Button("Найти", action: searchSeries).buttonStyle(.borderedProminent)
                    .disabled(metadataBusy || metadataQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if metadataBusy {
                    ProgressView().controlSize(.small)
                    Button("Остановить") { cancelMetadata(); metadataMessage = "Запрос остановлен." }
                }
            }
            if let metadataPhase { Text(metadataPhase).font(.caption).foregroundStyle(.secondary) }
            if let metadataMessage { Text(metadataMessage).font(.caption).foregroundStyle(.orange).textSelection(.enabled) }
            if let preview = metadataPreview {
                Text("\(preview.film.title) · ID \(preview.film.id) · сезон \(preview.season)").font(.headline)
                Text("EN: \(preview.englishSeries ?? "нет пригодного")  |  RU: \(preview.russianSeries ?? "нет пригодного")").font(.caption)
                if !preview.missingLocal.isEmpty {
                    Text("В каталоге есть эпизоды, которых нет в выбранных файлах: \(preview.missingLocal.map(String.init).joined(separator: ", ")). Проверьте полноту сезона.")
                        .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(preview.rows) { row in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(row.id.label).font(.headline.monospacedDigit())
                                Text("EN: \(row.english ?? "—")")
                                Text("RU: \(row.russian ?? "—")")
                                if let issue = row.issue { Text(issue).font(.caption).foregroundStyle(.orange) }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            Divider()
                        }
                    }
                }.frame(maxHeight: 230)
                Toggle("Заполнять только пустые поля", isOn: $metadataOnlyEmpty)
                HStack {
                    Button("Другой сериал") { metadataPreview = nil }
                    Spacer()
                    Button("Применить названия") {
                        do {
                            episodes = try SeasonPreparation.applyPreview(preview, to: episodes, onlyEmpty: metadataOnlyEmpty)
                            SeasonPreparation.applySeriesTitles(preview, to: &naming, onlyEmpty: metadataOnlyEmpty)
                            message = nil; showMetadata = false
                        } catch { metadataMessage = error.localizedDescription }
                    }.buttonStyle(.borderedProminent).disabled(metadataBusy)
                }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(metadataCandidates) { candidate in
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(candidate.title).font(.headline)
                                    Text("\(candidate.year.map(String.init) ?? "—") · ID \(candidate.id) · \(candidate.nameEn ?? candidate.nameOriginal ?? "—")").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Выбрать") { loadSeason(candidate) }.disabled(metadataBusy)
                            }
                            Divider()
                        }
                    }
                }.frame(minHeight: 110, maxHeight: 230)
            }
        }.padding().frame(width: 520).onDisappear { cancelMetadata() }
    }

    private func cancelMetadata() {
        metadataRequest = UUID(); metadataTask?.cancel(); metadataTask = nil; metadataBusy = false; metadataPhase = nil
    }
    private func searchSeries() {
        cancelMetadata()
        let id = metadataRequest
        let query = metadataQuery
        metadataCandidates = []; metadataPreview = nil; metadataMessage = nil; metadataBusy = true; metadataPhase = "Проверка ключа API…"
        metadataTask = Task {
            defer { if metadataRequest == id { metadataBusy = false; metadataTask = nil; metadataPhase = nil } }
            do {
                let client = try await KinopoiskClient.saved()
                try Task.checkCancellation(); guard metadataRequest == id else { return }
                metadataPhase = "Поиск сериала…"
                let found = try await client.search(query)
                try Task.checkCancellation(); guard metadataRequest == id else { return }
                metadataCandidates = found.items.filter(\.isSeries)
                if metadataCandidates.isEmpty { metadataMessage = "Сериалы не найдены. Уточните название или введите ID/ссылку." }
                else if found.totalPages > 1 { metadataMessage = "Показана первая страница. Уточните название или введите ID, если нужного сериала нет." }
            } catch is CancellationError {
                if metadataRequest == id && !Task.isCancelled { metadataMessage = "Запрос прерван. Повторите поиск." }
            } catch { if metadataRequest == id && !Task.isCancelled { metadataMessage = error.localizedDescription } }
        }
    }
    private func loadSeason(_ candidate: KinopoiskFilm) {
        cancelMetadata()
        let id = metadataRequest
        let chosenSeason = season, selectedEpisodes = episodes
        metadataPreview = nil; metadataMessage = nil; metadataBusy = true; metadataPhase = "Проверка ключа API…"
        metadataTask = Task {
            defer { if metadataRequest == id { metadataBusy = false; metadataTask = nil; metadataPhase = nil } }
            do {
                let client = try await KinopoiskClient.saved()
                try Task.checkCancellation(); guard metadataRequest == id else { return }
                metadataPhase = "Загрузка названий сезона…"
                let response = try await client.seasons(candidate.id)
                let preview = try SeasonPreparation.titlePreview(film: candidate, response: response, season: chosenSeason, episodes: selectedEpisodes)
                try Task.checkCancellation(); guard metadataRequest == id else { return }
                metadataPreview = preview
            } catch is CancellationError {
                if metadataRequest == id && !Task.isCancelled { metadataMessage = "Запрос прерван. Повторите поиск." }
            } catch { if metadataRequest == id && !Task.isCancelled { metadataMessage = error.localizedDescription } }
        }
    }

    private var cannotSubmit: Bool { episodes.isEmpty || busy || metadataBusy || state.queueRunning || naming.outputDirectory == nil || state.tools == nil }
    private func invalidate() { cancelMetadata(); metadataPreview = nil; episodes = []; message = nil }
    private func choose(_ role: SeasonRole) {
        let panel = NSOpenPanel(); panel.allowsMultipleSelection = true
        panel.canChooseFiles = true; panel.canChooseDirectories = false
        panel.message = "Выберите: \(role.title)."
        if let first = selected[role]?.first { panel.directoryURL = first.deletingLastPathComponent() }
        guard panel.runModal() == .OK else { return }
        selected[role] = panel.urls
        invalidate()
    }
    private func chooseOutput() {
        let panel = NSOpenPanel(); panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.canCreateDirectories = true
        panel.message = "Новые MKV будут сохранены в этой папке; существующие файлы не заменяются."
        panel.directoryURL = naming.outputDirectory
        if panel.runModal() == .OK { naming.outputDirectory = panel.url }
    }
    private func choosePoster() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.jpeg, .png]; panel.allowsMultipleSelection = false
        panel.message = "Выберите общий постер для вложений эпизодов."
        if panel.runModal() == .OK { naming.poster = panel.url }
    }
    private func scan() {
        guard let tools = state.tools, !busy else { return }
        let requested = selected
        let chosenSeason = season
        episodes = []; message = nil; busy = true
        scanTask = Task {
            defer { busy = false; scanTask = nil }
            do {
                var inputs: [SeasonRole: [MediaFileItem]] = [:]
                for role in SeasonRole.allCases {
                    for url in requested[role] ?? [] {
                        try Task.checkCancellation()
                        // Never use source metadata from a previous project or guess track type by extension.
                        let media = try await ToolLocator.identify(url, tools: tools)
                        inputs[role, default: []].append(media)
                    }
                }
                try Task.checkCancellation()
                episodes = try SeasonPreparation.match(inputs, season: chosenSeason)
            } catch is CancellationError {} catch { message = error.localizedDescription }
        }
    }
    private func enqueue(start: Bool) {
        guard let tools = state.tools else { return }
        do {
            // All names/inputs are validated again immediately before joining the normal queue.
            let jobs = try SeasonPreparation.jobs(episodes: episodes, naming: naming, tools: tools)
            try state.addSeasonJobs(jobs)
            if start { state.startQueue() }
            dismiss()
        } catch { message = error.localizedDescription }
    }
}
