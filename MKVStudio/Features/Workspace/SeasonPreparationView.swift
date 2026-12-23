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
                        Text("В имена файлов не попадают символы ? * < > | и двойные кавычки; внутри MKV оригинальное название сохраняется.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Toggle("Сделать добавленную русскую озвучку основной", isOn: $naming.russianAudioDefault)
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
            .disabled(busy)
            HStack {
                Text("Предпросмотр: \(episodes.count) эпизодов").font(.headline)
                Spacer()
                Button("Вставить названия списком…") { showPaste = true }.disabled(episodes.isEmpty || busy)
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
            if let message { Text(message).font(.callout).foregroundStyle(.red).textSelection(.enabled) }
            Text("При ошибке или отмене удаляются только временные данные текущего эпизода. Уже готовые файлы других эпизодов сохраняются; перезаписи нет.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Закрыть") { scanTask?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if state.queueRunning { Text("Сначала дождитесь завершения текущей очереди.").foregroundStyle(.secondary) }
                Button("В очередь") { enqueue(start: false) }.disabled(cannotSubmit)
                Button("Собрать сезон") { enqueue(start: true) }.buttonStyle(.borderedProminent).disabled(cannotSubmit)
            }
        }
        .padding(20)
        .frame(minWidth: 940, idealWidth: 1020, minHeight: 680, idealHeight: 780)
        .onDisappear { scanTask?.cancel() }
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

    private var cannotSubmit: Bool { episodes.isEmpty || busy || state.queueRunning || naming.outputDirectory == nil || state.tools == nil }
    private func invalidate() { episodes = []; message = nil }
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
