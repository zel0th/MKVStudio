import AppKit
import SwiftUI

// The CLT integration harness also compiles this native editor. Use the
// property wrapper directly on SDKs where the newer State macro is unavailable.
private typealias WorkspaceViewState<Value> = SwiftUI.State<Value>

struct AttachmentsView: View {
    @Bindable var state: AppState
    var body: some View {
        Form {
            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Вложения").font(.title2.weight(.semibold))
                        Text("Обложки, шрифты и метаданные.").foregroundStyle(.secondary)
                    }
                    Spacer()
                    if state.isPreparingPreview { ProgressView().controlSize(.small) }
                    Button("Добавить…", action: state.addAttachments)
                }
            }
            Section("Добавленные вложения") {
                if state.project.attachments.isEmpty { Text("Добавьте обложку или шрифты для субтитров.").foregroundStyle(.secondary) }
                ForEach(state.project.attachments) { item in
                    HStack {
                        Image(systemName: item.mimeType.hasPrefix("image/") ? "photo" : "doc")
                        VStack(alignment: .leading) {
                            TextField("Имя вложения", text: addedNameBinding(item))
                            Text(item.url.lastPathComponent).font(.body).foregroundStyle(.secondary)
                        }
                        Button("Просмотр", systemImage: "eye") { state.previewAddedAttachment(item) }
                            .disabled(state.isPreparingPreview)
                        Button { state.removeAddedAttachment(item.id) } label: { Image(systemName: "minus.circle") }.help("Убрать вложение")
                    }
                }
            }
            ForEach(state.files) { file in
                Section(file.fileName) {
                    Toggle("Сохранить главы (\(file.chapterCount))", isOn: fileBinding(file, \.includeChapters)).disabled(state.project.chaptersURL != nil || state.project.useChapterEditor == true)
                    HStack {
                        Toggle("Сохранить теги", isOn: fileBinding(file, \.includeTags))
                        Button("Просмотр тегов", systemImage: "doc.text.magnifyingglass") {
                            Task { await state.previewTags(file: file) }
                        }.disabled(!file.isMatroska || state.isPreparingPreview || state.tools == nil)
                    }
                    ForEach(file.attachments) { attachment in
                        HStack {
                            Toggle(isOn: attachmentBinding(file, attachment)) {
                                VStack(alignment: .leading) {
                                    Text(attachment.name)
                                    Text("\(attachment.mimeType) · \(ByteCountFormatter.string(fromByteCount: attachment.size, countStyle: .file))").foregroundStyle(.secondary)
                                }
                            }
                            Button("Просмотр", systemImage: "eye") {
                                Task { await state.previewAttachment(file: file, attachment: attachment) }
                            }.disabled(state.isPreparingPreview || state.tools == nil)
                                .help("Просмотреть «\(attachment.name)»")
                        }.accessibilityElement(children: .contain)
                        .accessibilityLabel(attachment.name)
                    }
                }
            }
            Section("Внешний файл глав") {
                if state.project.useChapterEditor == true { Text("Сейчас используются главы из редактора.").foregroundStyle(.secondary) }
                HStack {
                    Text(state.project.chaptersURL?.lastPathComponent ?? "Используются главы исходных файлов").foregroundStyle(.secondary)
                    Spacer()
                    Button("Выбрать…", action: state.chooseChapters)
                    if state.project.chaptersURL != nil { Button("Убрать") { state.project.chaptersURL = nil } }
                }
            }
        }.formStyle(.grouped)
    }
    // An AppKit field editor or delayed SwiftUI event can outlive a removed row.
    // Resolve every access by stable identity, never an old collection index.
    func addedNameBinding(_ item: AddedAttachment) -> Binding<String> {
        Binding(get: { state.project.attachments.first { $0.id == item.id }?.name ?? item.name },
                set: { value in state.updateAddedAttachment(item.id) { $0.name = value } })
    }
    func fileBinding<Value>(_ file: MediaFileItem, _ key: WritableKeyPath<MediaFileItem, Value>) -> Binding<Value> {
        Binding(get: { state.files.first { $0.id == file.id }?[keyPath: key] ?? file[keyPath: key] },
                set: { value in state.updateFile(file.id) { $0[keyPath: key] = value } })
    }
    func attachmentBinding(_ file: MediaFileItem, _ attachment: MediaAttachment) -> Binding<Bool> {
        Binding(get: { state.files.first { $0.id == file.id }?.attachments.first { $0.id == attachment.id }?.included ?? attachment.included },
                set: { value in state.updateAttachment(fileID: file.id, attachmentID: attachment.id) { $0.included = value } })
    }
}

struct InformationView: View {
    @Bindable var state: AppState
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Информация о файле").font(.title2.weight(.semibold))
            HStack {
                Picker("Файл", selection: $state.selectedFileID) {
                    ForEach(state.files) { file in Text(file.fileName).tag(Optional(file.id)) }
                }
                Button("Прочитать") { Task { await state.readInfo() } }.disabled(state.selectedFile == nil || state.isReadingInfo || state.tools == nil)
                if state.isReadingInfo { ProgressView().controlSize(.small) }
            }
            if let file = state.selectedFile {
                HStack(spacing: 18) {
                    Label(file.container, systemImage: "doc.zipper")
                    Label(file.duration, systemImage: "clock")
                    Text(file.fileSize)
                }.font(.callout).foregroundStyle(.secondary)
                Button("Сохранить правки заголовков в копию…", action: state.editHeaders).disabled(!file.isMatroska || state.tools == nil)
                    .help("Название, языки и флаги дорожек из инспектора; без изменения состава дорожек и задержек")
            }
            ScrollView([.vertical, .horizontal]) {
                Text(state.infoText).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .topLeading).padding(16)
            }
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            Text("Структура контейнера · mkvinfo").font(.body).foregroundStyle(.secondary)
        }.padding(24)
        .onChange(of: state.selectedFileID) {
            if state.trackSource?.id != state.selectedFileID { state.selectedTrackID = state.selectedFile?.tracks.first?.id }
            state.infoText = "Нажмите «Прочитать», чтобы получить структуру выбранного файла."
        }
    }
}

struct QueueView: View {
    @Bindable var state: AppState
    @WorkspaceViewState private var auditPresented = false
    @WorkspaceViewState private var auditBatch: UUID?
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 7) {
                    Text("Очередь заданий").font(.system(size: 25, weight: .semibold))
                    Text(state.queueRunning ? "Обработка файлов…" : "Каждое задание хранит свои настройки.").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Проверить сезон перед NAS…") {
                    auditBatch = state.selectedJob?.seasonAudit?.batchID
                    auditPresented = auditBatch != nil
                }.disabled(state.queueRunning || state.tools == nil || state.selectedJob?.seasonAudit == nil)
                    .help("Выберите задание нужного сезона. Проверка не изменяет и не переносит файлы.")
                if state.queueRunning {
                    Button("Остановить", action: state.stopQueue)
                } else {
                    Button("Запустить", action: state.startQueue).buttonStyle(.borderedProminent).disabled(state.waitingCount == 0)
                }
            }.padding(24)
            if state.jobs.isEmpty {
                ContentUnavailableView("Очередь пуста", systemImage: "list.bullet.rectangle", description: Text("Подготовьте дорожки и добавьте сборку в очередь."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(selection: $state.selectedJobID) {
                    ForEach(state.jobs) { job in
                        HStack(spacing: 14) {
                            Image(systemName: icon(job.state)).font(.title2).foregroundStyle(color(job.state)).frame(width: 28)
                            VStack(alignment: .leading, spacing: 7) {
                                Text(job.title).font(.headline).lineLimit(1)
                                Text(job.state.title).font(.body).foregroundStyle(.secondary)
                                if job.state == .running { ProgressView(value: job.progress) }
                            }
                            Spacer()
                            if job.state == .running { Text(job.progress, format: .percent.precision(.fractionLength(0))).monospacedDigit() }
                            if job.state == .waiting { Button { state.cancelWaiting(job.id) } label: { Image(systemName: "xmark.circle") }.buttonStyle(.borderless).help("Отменить задание") }
                            if job.state == .finished || job.state == .warning { Button { state.reveal(job.output) } label: { Image(systemName: "folder") }.buttonStyle(.borderless).help("Показать результат") }
                        }.padding(.vertical, 10).tag(job.id)
                    }
                }.listStyle(.inset)
            }
            if state.isLogVisible {
                Divider()
                ScrollView {
                    Text(state.selectedJob.flatMap { $0.log.isEmpty ? nil : $0.log } ?? "Здесь появится отчёт выбранного задания.")
                        .font(.system(.body, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(16)
                }.frame(height: 180).background(Color(nsColor: .controlBackgroundColor))
            }
            Divider()
            HStack {
                Button { state.isLogVisible.toggle() } label: {
                    Label("Журнал", systemImage: state.isLogVisible ? "chevron.down" : "chevron.up")
                }
                Spacer()
                Button(role: .destructive, action: state.clearFinishedJobs) {
                    Label("Убрать завершённые", systemImage: "trash")
                        .frame(minWidth: 180)
                }
                .buttonStyle(.borderedProminent).tint(.red).controlSize(.large)
                .help("Убрать завершённые задания из списка. Файлы результатов сохраняются.")
            }.padding(16).background(.bar)
        }
        .sheet(isPresented: $auditPresented) {
            if let batch = auditBatch, let tools = state.tools {
                SeasonAuditView(batch: batch, jobs: state.jobs, tools: tools)
            }
        }
    }
    private func icon(_ state: QueueJobState) -> String {
        switch state { case .waiting: "clock"; case .running: "arrow.triangle.2.circlepath"; case .finished: "checkmark.circle.fill"; case .warning: "exclamationmark.triangle.fill"; case .failed: "xmark.circle.fill"; case .cancelled: "minus.circle" }
    }
    private func color(_ state: QueueJobState) -> Color {
        switch state { case .finished: .green; case .warning: .orange; case .failed: .red; case .running: .blue; default: .secondary }
    }
}


private struct SeasonAuditView: View {
    let batch: UUID
    let jobs: [QueueJob]
    let tools: ValidatedTools
    @Environment(\.dismiss) private var dismiss
    @WorkspaceViewState private var report: SeasonAuditReport?
    @WorkspaceViewState private var error: String?
    @WorkspaceViewState private var working = true
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Проверка сезона перед переносом на NAS").font(.title2.weight(.semibold))
            Text("Проверяются выбранные при сборке эпизоды, структура MKV и SHA-256 всех байтов. Файлы не изменяются; это не проверка воспроизведения или полноты всего сериала.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if working { HStack { ProgressView(); Text("Проверяем файлы последовательно. Большие MKV требуют времени.") } }
            if let error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            if let report {
                Text(report.summary).font(.headline).foregroundStyle(report.verified ? Color.green : Color.orange)
                ScrollView { Text(report.text).font(.system(.body, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                Button("Скопировать отчёт") {
                    NSPasteboard.general.clearContents(); NSPasteboard.general.setString(report.text, forType: .string)
                }
            }
            Spacer()
            HStack { Spacer(); Button(working ? "Отмена" : "Закрыть") { dismiss() }.keyboardShortcut(.cancelAction) }
        }.padding(20).frame(minWidth: 620, minHeight: 330)
        .task {
            defer { working = false }
            do { report = try await SeasonOutputAudit.verify(batch: batch, jobs: jobs, tools: tools) }
            catch is CancellationError {} catch { self.error = error.localizedDescription }
        }
    }
}
