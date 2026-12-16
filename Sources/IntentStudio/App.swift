import AppKit
import SwiftUI
import StudioUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var session: StudioSession?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let session else { return .terminateNow }
        do {
            try session.flush()
            if session.progress != nil {
                let alert = NSAlert()
                alert.messageText = "正在处理文件，请结束后再退出。"
                alert.runModal()
                return .terminateCancel
            }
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
    @MainActor static func main() {
        do {
            if try StudioCommand.run(arguments: Array(CommandLine.arguments.dropFirst())) { return }
            IntentStudioApp.main()
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(1)
        }
    }
}

struct IntentStudioApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private let workspace: Result<StudioSession, Error>

    init() {
        let args = CommandLine.arguments
        // An optional separate workspace is useful for demos, QA, and isolated client projects.
        let root: URL?
        if let index = args.firstIndex(of: "--workspace"), args.indices.contains(index + 1) {
            root = URL(filePath: args[index + 1], directoryHint: .isDirectory)
        } else { root = nil }
        workspace = Result { try StudioSession(root: root) }
    }

    var body: some Scene {
        Window("Intent Studio", id: "studio") {
            switch workspace {
            case .success(let session):
                StudioWindow(session: session).onAppear { delegate.session = session }
            case .failure(let error):
                ContentUnavailableView("无法打开工作空间", systemImage: "externaldrive.badge.exclamationmark",
                                       description: Text(error.localizedDescription))
                    .frame(width: 500, height: 300)
            }
        }.defaultSize(width: 1240, height: 800).windowResizability(.contentMinSize)
    }
}
