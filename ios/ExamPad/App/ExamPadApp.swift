import SwiftUI

@main
struct ExamPadApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var library: PaperLibrary
    @StateObject private var store: SessionStore
    @StateObject private var themeSettings = ThemeSettings()

    init() {
        let lib = PaperLibrary()
        let persistence = FileSessionPersistence(fileURL: lib.recoveryFileURL)
        _library = StateObject(wrappedValue: lib)
        _store = StateObject(wrappedValue: SessionStore(persistence: persistence))
    }

    var body: some Scene {
        WindowGroup {
            ExamWorkspaceView(store: store, library: library, themeSettings: themeSettings)
                .preferredColorScheme(themeSettings.theme == .dark ? .dark : .light)
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .background || newPhase == .inactive {
                store.flush(force: true)
                if store.startTs != nil {
                    try? library.saveSessionSnapshot(store.makeSnapshot())
                }
            }
        }
    }
}
