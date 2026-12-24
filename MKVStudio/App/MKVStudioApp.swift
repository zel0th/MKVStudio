import SwiftUI

@main
struct MKVStudioApp: App {
    @NSApplicationDelegateAdaptor(StudioAppDelegate.self) private var delegate
    @StateObject private var owner = AppOwner()
    private var state: AppState { owner.state }
    var body: some Scene {
        Window("MKVStudio", id: "main") {
            RootSplitView(state: state)
                .preferredColorScheme(state.appearance == "light" ? .light : state.appearance == "dark" ? .dark : nil)
                .task { delegate.state = state; await state.bootstrap() }
        }
        .defaultSize(width: 1380, height: 860)
        .windowResizability(.contentMinSize)
        .windowToolbarStyle(.unified)
        .commands { ToolbarCommands(state: state) }
        Settings { StudioSettings(state: state) }
            .windowResizability(.contentSize)
    }
}

struct StudioSettings: View {
    @Bindable var state: AppState
    @State private var updateMessage: String?
    @State private var checkingUpdate = false
    @State private var updateTask: Task<Void, Never>?
    var body: some View {
        TabView {
            general.tabItem { Label("Основные", systemImage: "gearshape") }
            KinopoiskSettingsView().tabItem { Label("Поиск информации", systemImage: "magnifyingglass") }
        }
        .padding(16).frame(width: 740, height: 670)
        .background(Color(nsColor: .windowBackgroundColor))
        .background(StudioWindowAnchor(role: .settings))
    }
    private var general: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Настройки").font(.title2.weight(.semibold))
            GroupBox("Оформление") {
                Picker("Тема", selection: $state.appearance) {
                    Text("Системная").tag("system")
                    Text("Светлая").tag("light")
                    Text("Тёмная").tag("dark")
                }.padding(12)
            }
            GroupBox("Консольные утилиты") {
              VStack(alignment: .leading, spacing: 14) {
                LabeledContent("Версия", value: state.toolVersion)
                Divider()
                ForEach(ToolLocator.names, id: \.self) { name in
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(name).font(.callout.monospaced())
                            Text(state.toolPath(name)).font(.body).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(state.toolPath(name))
                        }
                        Spacer()
                        Button("Выбрать…") { state.chooseTool(name) }
                    }
                }
                HStack {
                    Button("Выбрать папку…", action: state.chooseTools)
                    Button("Проверить") { Task { await state.detectTools() } }
                    Button("Использовать встроенные") { Task { await state.useBundledTools() } }
                        .disabled(ToolLocator.bundledDirectory() == nil)
                }
                Text("Все четыре утилиты включены в приложение. Дополнительная установка не нужна. При желании можно выбрать собственные версии.")
                    .font(.body).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
              }.padding(12)
            }
            HStack {
                Text("MKVStudio \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.6.2")").foregroundStyle(.secondary)
                Spacer()
                Button("Проверить обновления", action: checkUpdate).disabled(checkingUpdate)
                Link("Выпуски на GitHub", destination: URL(string: "https://github.com/zel0th/MKVStudio/releases")!)
                Link("Документация mkvmerge", destination: URL(string: "https://man.archlinux.org/man/mkvmerge.1.en")!)
            }
            if checkingUpdate { HStack { ProgressView().controlSize(.small); Text("Проверяем стабильные выпуски…") } }
            if let updateMessage { Text(updateMessage).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            Spacer(minLength: 0)
        }
        .padding(20)
        .onDisappear { updateTask?.cancel() }
    }
    private func checkUpdate() {
        guard !checkingUpdate else { return }
        checkingUpdate = true; updateMessage = nil
        let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.6.2"
        updateTask = Task {
            defer { checkingUpdate = false; updateTask = nil }
            do {
                let result = try await StudioUpdateCheck.check(current: current)
                try Task.checkCancellation()
                switch result {
                case .current(let version): updateMessage = "Установленная версия не старее стабильного выпуска \(version)."
                case .newer(let version): updateMessage = "Доступен стабильный выпуск \(version). Проверьте его на GitHub; приложение ничего не скачивает и не устанавливает."
                }
            } catch is CancellationError {} catch { updateMessage = error.localizedDescription }
        }
    }
}

// Keeps observable workspace identity stable on macOS 14 and the command-line SDK.
@MainActor final class AppOwner: ObservableObject { let state = AppState() }

@MainActor final class StudioAppDelegate: NSObject, NSApplicationDelegate {
    var state: AppState?
    func applicationWillTerminate(_ notification: Notification) { state?.finishSession() }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let state, state.activeJob != nil || state.queueRunning else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Обработка ещё не завершена"
        alert.informativeText = "Можно продолжить работу или отменить текущее задание и выйти. Исходные файлы сохранятся."
        alert.addButton(withTitle: "Продолжить работу")
        alert.addButton(withTitle: "Отменить и выйти")
        guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        state.stopQueue()
        Task {
            while state.activeJob != nil { try? await Task.sleep(for: .milliseconds(100)) }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
