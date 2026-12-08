import SwiftUI

@main
struct ExamPadApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var library: PaperLibrary
    @StateObject private var store: SessionStore
    @StateObject private var themeSettings = ThemeSettings()
    @StateObject private var memoryStore = LearningMemoryStore()
    @StateObject private var reportStore = AIReportStore()
    @StateObject private var answerKeyStore = AnswerKeyStore()
    @StateObject private var spacedReviewStore = SpacedReviewStore()
    @ObservedObject private var deepLinkState = DeepLinkState.shared

    init() {
        let lib = PaperLibrary()
        let persistence = FileSessionPersistence(fileURL: lib.recoveryFileURL)
        _library = StateObject(wrappedValue: lib)
        _store = StateObject(wrappedValue: SessionStore(persistence: persistence))
    }

    var body: some Scene {
        WindowGroup {
            MainTabShellView(
                store: store,
                library: library,
                themeSettings: themeSettings,
                memoryStore: memoryStore,
                reportStore: reportStore,
                answerKeyStore: answerKeyStore,
                spacedReviewStore: spacedReviewStore
            )
            .preferredColorScheme(themeSettings.theme == .dark ? .dark : .light)
            .onOpenURL { url in
                _ = deepLinkState.handleIncomingURL(url)
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .background || newPhase == .inactive {
                store.flush(force: true)
                if store.startTs != nil {
                    try? library.saveSessionSnapshot(store.makeSnapshot())
                    HubSyncService.shared.triggerAutoSyncIfEnabled(
                        library: library,
                        memoryStore: memoryStore,
                        latestQuestionId: store.activeQuestionId,
                        dueReviewCount: spacedReviewStore.dueItems().count
                    )
                }
            }
        }
    }
}
