import AppKit
import SwiftUI
import StudioUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var session: VaultSession?
    var stream: StreamWorkspace?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let session else { return .terminateNow }
        do {
            if session.progress != nil {
                let alert = NSAlert()
                alert.messageText = "正在处理文件，请结束后再退出。"
                alert.runModal()
                return .terminateCancel
            }
            if let stream { try stream.saveBeforeClosing() } else { try session.flush() }
            return .terminateNow
        } catch {
            let alert = NSAlert(error: error)
            alert.messageText = "工作稿未保存"
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: "返回编辑")
            alert.addButton(withTitle: "放弃未保存改动并退出")
            return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
        }
    }
}

@main
enum Launcher {
    @MainActor static func main() async {
        do {
            let args = Array(CommandLine.arguments.dropFirst())
            if try await VaultCommand.run(args) { return }
            IntentStudioApp.main()
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(1)
        }
    }
}

struct IntentStudioApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Environment(\.openWindow) private var openWindow
    private let workspace: VaultSession
    private let stream: StreamWorkspace
    @State private var theme = ThemeManager()

    init() {
        let args = CommandLine.arguments
        let root: URL?
        if let index = args.firstIndex(of: "--vault"), args.indices.contains(index + 1) {
            root = URL(filePath: args[index + 1], directoryHint: .isDirectory)
        } else { root = nil }
        let session = VaultSession(root: root, preferences: root == nil, intentStream: true)
        workspace = session
        stream = StreamWorkspace(session: session)
    }

    var body: some Scene {
        Window("Intent Studio", id: "studio") {
            IntentStreamWindow(workspace: stream, theme: theme).onAppear {
                delegate.session = workspace
                delegate.stream = stream
                theme.applyToApplication()
            }
        }.defaultSize(width: 1100, height: 735).windowResizability(.contentMinSize)
            .commands {
                CommandGroup(replacing: .appInfo) {
                    Button("关于 Intent Studio") { openWindow(id: "studio-about") }
                }
                CommandGroup(after: .sidebar) {
                    StudioAppearanceCommand(manager: theme)
                }
                CommandGroup(after: .saveItem) {
                    Button("保存工作稿") { stream.saveCurrentWorkingFiles() }.keyboardShortcut("s")
                    Button("保存 Prompt 新版本") { Task { await stream.saveCurrentPromptVersion() } }
                        .keyboardShortcut("s", modifiers: [.command, .shift]).disabled(!stream.canSaveCurrentPromptVersion)
                }
            }
        Settings { IntentStudioPreferences(theme: theme) }
        Window("关于 Intent Studio", id: "studio-about") {
            StudioAbout(theme: theme)
        }.windowResizability(.contentSize)
    }
}
