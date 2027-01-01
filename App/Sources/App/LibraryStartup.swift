import AppKit
import Observation
import SwiftUI
import VespertineLibrary

@Observable @MainActor
final class LibraryStartup {
    var model: AppModel?
    var error: String?
    private(set) var opening = false
    private(set) var backupFailed = false
    private var selectedDirectory: URL?
    /// The app's one startup, for what runs outside its windows (Shortcuts' actions).
    private(set) static weak var current: LibraryStartup?

    init() {
        Self.current = self
        // Vespertine is drawn dark only. Without this, whatever SwiftUI's preferredColorScheme doesn't reach (the menu
        // bar window, popovers, alerts, open and save panels, menus, the About panel) followed the Mac's Light Mode and
        // could show dark text on Vespertine's dark backgrounds (issue #68). Set before the migration alerts can appear.
        NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
        LegacyMigration.runIfNeeded()
        open()
    }

    func open(at directory: URL? = nil, withoutBackup: Bool = false) {
        guard !opening, model == nil, !withoutBackup || backupFailed else { return }
        if let directory { selectedDirectory = directory }
        let selected = selectedDirectory
        opening = true
        error = nil
        backupFailed = false
        Task {
            defer { opening = false }
            let (folder, database) = await Self.prepare(at: selected, withoutBackup: withoutBackup)
            // Retry and Continue apply to this library, even if another
            // instance has changed the preferred folder in the meantime.
            selectedDirectory = folder
            do {
                model = try AppModel(dataDirectory: folder, openedDatabase: database.get())
            } catch {
                backupFailed = error is LibraryDatabase.SnapshotFailure
                self.error = error.localizedDescription
            }
        }
    }

    static func prepare(at selected: URL?, withoutBackup: Bool = false) async -> (URL, Result<LibraryDatabase, Error>) {
        await Task.detached(priority: .userInitiated) {
            let folder = AppSettings.libraryDirectory(dataDirectory: selected)
            return (folder, Result {
                try LibraryDatabase(url: folder.appendingPathComponent("Library.sqlite"),
                                    allowUpgradeWithoutBackup: withoutBackup)
            })
        }.value
    }

    func chooseLibrary() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.message = String(localized: "Choose a folder for a Vespertine library. Your existing library will be preserved.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        UserDefaults.standard.set(url.path, forKey: "LibraryDataDirectory")
        open(at: url)
    }
}

struct LibraryRecoveryView: View {
    let startup: LibraryStartup
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if startup.backupFailed {
                Text("Couldn’t save a library backup. Free up space and retry, or continue the upgrade without a backup.")
            } else {
                Text("Couldn’t open the library").font(.title)
            }
            (startup.error.map { Text($0) } ?? Text("An unexpected library error occurred.")).textSelection(.enabled)
            if !startup.backupFailed {
                Text("Your existing files have been preserved. Retry after reconnecting the drive or choose another library folder.")
            }
            HStack {
                Button("Retry") { startup.open() }
                if startup.backupFailed {
                    Button("Continue") { startup.open(withoutBackup: true) }
                } else {
                    Button("Choose Library…") { startup.chooseLibrary() }
                }
                Button("Quit") { NSApp.terminate(nil) }
            }
        }.padding(32).frame(minWidth: 560, minHeight: 240)
    }
}

struct LibraryContent<Content: View>: View {
    let startup: LibraryStartup
    @ViewBuilder let content: (AppModel) -> Content
    var body: some View {
        if let model = startup.model { content(model) }
        else if startup.opening {
            ProgressView("Opening library…").padding(32).frame(minWidth: 320, minHeight: 160)
        } else { LibraryRecoveryView(startup: startup) }
    }
}
