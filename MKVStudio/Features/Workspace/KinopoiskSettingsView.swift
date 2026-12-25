import SwiftUI

// Select the back-deployable wrapper explicitly: CLT lacks the SDK 27 State macro plugin.
typealias StudioViewState<Value> = SwiftUI.State<Value>

struct KinopoiskSettingsView: View {
    @StudioViewState private var draft = ""
    @StudioViewState private var stored = false
    @StudioViewState private var status = ""
    @StudioViewState private var failed = false
    @StudioViewState private var working = false
    @StudioViewState private var resultID = UUID()
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Информация о фильмах").font(.title2.weight(.semibold))
            GroupBox("Kinopoisk Unofficial API") {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Поиск названий, описаний, участников съёмочной группы и постеров. Это независимый сервис доступа к данным Кинопоиска.")
                    SecureField(stored ? "Новый ключ API (текущий сохранён)" : "Ключ API", text: $draft).textFieldStyle(.roundedBorder)
                        .accessibilityLabel("Ключ Kinopoisk Unofficial API").disabled(working)
                    HStack {
                        Button("Сохранить ключ") {
                            let value = draft
                            perform(clearDraft: true) {
                                try APIKeyStore().save(value)
                                return (true, "Ключ сохранён в Связке ключей macOS.")
                            }
                        }.disabled(working || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        Button("Удалить ключ", role: .destructive) {
                            perform(clearDraft: true) {
                                try APIKeyStore().delete()
                                return (false, "Ключ удалён.")
                            }
                        }.disabled(working || (!stored && !failed))
                        Button("Проверить доступ") {
                            // The user explicitly requests a potentially interactive Security operation.
                            perform {
                                let exists = try APIKeyStore().read(allowInteraction: true) != nil
                                return (exists, exists ? "Связка ключей разрешила доступ." : "Ключ пока не задан")
                            }
                        }.disabled(working)
                        if working { ProgressView().controlSize(.small) }
                    }
                    Label(status.isEmpty ? (stored ? "Ключ сохранён" : "Ключ пока не задан") : status,
                          systemImage: failed ? "exclamationmark.triangle" : "key")
                        .foregroundStyle(failed ? Color.red : Color.secondary)
                    Text("Если после обновления Связка ключей не разрешает поиск, нажмите «Проверить доступ» и ответьте на системный запрос либо сохраните ключ заново. Ключ не попадает в проекты, журналы и репозиторий. Поиск запускается вручную; видео и аудио не отправляются.")
                        .foregroundStyle(.secondary)
                    Link("Регистрация и получение ключа", destination: URL(string: "https://kinopoiskapiunofficial.tech/")!)
                    Link("Документация и лимиты сервиса", destination: URL(string: "https://kinopoiskapiunofficial.tech/documentation/api/")!)
                }.padding(14)
            }
            Spacer(minLength: 0)
        }.padding(20)
        .task { await refreshStoredKey() }
        .onDisappear { resultID = UUID(); working = false; draft = "" }
    }
    private func refreshStoredKey() async {
        let id = UUID(); resultID = id; working = true; failed = false; status = "Проверка Связки ключей…"
        defer { if resultID == id { working = false } }
        do {
            let exists = try await APIKeyStore().readForNetwork() != nil
            guard resultID == id && !Task.isCancelled else { return }
            stored = exists; status = ""; failed = false
        } catch is CancellationError {
        } catch {
            guard resultID == id && !Task.isCancelled else { return }
            status = error.localizedDescription; failed = true
        }
    }
    private func perform(clearDraft: Bool = false, _ action: @escaping @Sendable () throws -> (Bool, String)) {
        guard !working else { return }
        let id = UUID(); resultID = id; working = true; failed = false
        status = "Ожидание Связки ключей macOS… При запросе разрешите доступ в системном диалоге."
        Task {
            defer { if resultID == id { working = false } }
            do {
                let (exists, message) = try await Task.detached(priority: .userInitiated) { try action() }.value
                guard resultID == id else { return }
                stored = exists; status = message
                if clearDraft { draft = "" }
            } catch {
                guard resultID == id else { return }
                status = error.localizedDescription; failed = true
            }
        }
    }
}
