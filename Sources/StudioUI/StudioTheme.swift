import AppKit
import MarkdownEngine
import Observation
import SwiftUI

public enum StudioAppearance: String, CaseIterable, Identifiable, Sendable {
    case system, light, dark
    public var id: Self { self }
    public var title: String {
        switch self {
        case .system: "跟随系统"
        case .light: "亮色"
        case .dark: "暗色"
        }
    }
    var detail: String {
        switch self {
        case .system: "自动使用 Mac 的外观"
        case .light: "始终以亮色显示"
        case .dark: "始终以暗色显示"
        }
    }
    var symbol: String {
        switch self {
        case .system: "circle.lefthalf.filled"
        case .light: "sun.max"
        case .dark: "moon.stars"
        }
    }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
    func requestedAppKitName(highContrast: Bool) -> NSAppearance.Name? {
        switch self {
        case .system: nil
        case .light: highContrast ? .accessibilityHighContrastAqua : .aqua
        case .dark: highContrast ? .accessibilityHighContrastDarkAqua : .darkAqua
        }
    }

    func appKit(highContrast: Bool) -> NSAppearance? {
        guard let name = requestedAppKitName(highContrast: highContrast) else { return nil }
        // AppKit can normalize the returned name to Aqua/DarkAqua when high
        // contrast itself is off; the app does not toggle that OS preference.
        return NSAppearance(named: name)
    }
}

struct StudioDisplayOptions: Equatable, Sendable {
    var highContrast = false
    var reduceTransparency = false
    var reduceMotion = false
    var differentiateWithoutColor = false

    @MainActor static func snapshot() -> Self {
        let workspace = NSWorkspace.shared
        return .init(highContrast: workspace.accessibilityDisplayShouldIncreaseContrast,
                     reduceTransparency: workspace.accessibilityDisplayShouldReduceTransparency,
                     reduceMotion: workspace.accessibilityDisplayShouldReduceMotion,
                     differentiateWithoutColor: workspace.accessibilityDisplayShouldDifferentiateWithoutColor)
    }
}

private struct StudioDisplayOptionsKey: EnvironmentKey {
    static let defaultValue = StudioDisplayOptions()
}

extension EnvironmentValues {
    var studioDisplayOptions: StudioDisplayOptions {
        get { self[StudioDisplayOptionsKey.self] }
        set { self[StudioDisplayOptionsKey.self] = newValue }
    }
}

private final class ThemeNotification {
    let center: NotificationCenter
    let token: any NSObjectProtocol
    init(center: NotificationCenter, token: any NSObjectProtocol) { self.center = center; self.token = token }
    deinit { center.removeObserver(token) }
}

@MainActor @Observable
public final class ThemeManager {
    static let preferenceKey = "IntentStudio.Appearance"
    public private(set) var mode: StudioAppearance
    private(set) var display: StudioDisplayOptions
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let controlsApplication: Bool
    @ObservationIgnored private var notification: ThemeNotification?

    public init(defaults: UserDefaults? = .standard, controlsApplication: Bool = true) {
        self.defaults = defaults
        self.controlsApplication = controlsApplication
        display = controlsApplication ? StudioDisplayOptions.snapshot() : .init()
        mode = defaults?.string(forKey: Self.preferenceKey).flatMap(StudioAppearance.init(rawValue:)) ?? .system
    }

    public func select(_ value: StudioAppearance) {
        if mode != value {
            mode = value
            defaults?.set(value.rawValue, forKey: Self.preferenceKey)
        }
        applyToApplication()
    }

    func updateDisplay(_ options: StudioDisplayOptions) {
        guard display != options else { return }
        display = options
        applyToApplication()
    }

    /// A nil override is intentional: AppKit/SwiftUI own the live system appearance,
    /// accent color and accessibility changes, rather than a sampled Aqua value.
    public func applyToApplication() {
        guard controlsApplication else { return }
        if notification == nil {
            let center = NSWorkspace.shared.notificationCenter
            let token = center.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
                                           object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateDisplay(.snapshot()) }
            }
            notification = ThemeNotification(center: center, token: token)
        }
        let app = NSApplication.shared
        let appearance = mode.appKit(highContrast: display.highContrast)
        if app.appearance?.name != appearance?.name { app.appearance = appearance }
    }
}

public struct StudioAppearanceCommand: View {
    let manager: ThemeManager

    public init(manager: ThemeManager) { self.manager = manager }

    public var body: some View {
        Picker("外观", selection: Binding(get: { manager.mode }, set: { mode in manager.select(mode) })) {
            ForEach(StudioAppearance.allCases) { mode in
                Label(mode.title, systemImage: mode.symbol).tag(mode)
            }
        }
    }
}

/// SwiftUI preferences travel through the presentation hierarchy. AppKit child
/// views inherit the owning window; isolated diagnostics override that window
/// alone without mutating global appearance or a running user's preferences.
struct StudioThemeScope: ViewModifier {
    let manager: ThemeManager
    func body(content: Content) -> some View {
        content
            .preferredColorScheme(manager.mode.colorScheme)
            .tint(StudioPalette.accent)
            .environment(\.studioDisplayOptions, manager.display)
            .background(StudioAppearanceAnchor(mode: manager.mode, highContrast: manager.display.highContrast).frame(width: 0, height: 0))
    }
}

private struct StudioAppearanceAnchor: NSViewRepresentable {
    let mode: StudioAppearance
    let highContrast: Bool
    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) {
        view.mode = mode
        view.highContrast = highContrast
        view.updateWindow()
    }

    @MainActor final class Anchor: NSView {
        var mode: StudioAppearance = .system
        var highContrast = false
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); updateWindow() }
        func updateWindow() {
            guard let window else { return }
            let desired = mode.appKit(highContrast: highContrast)
            guard window.appearance?.name != desired?.name else { return }
            window.appearance = desired
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

enum StudioPalette {
    static let window = Color(nsColor: .windowBackgroundColor)
    static let canvas = Color(nsColor: .textBackgroundColor)
    static let rail = Color(nsColor: .controlBackgroundColor)
    static let elevated = Color(nsColor: .windowBackgroundColor)
    static let separator = Color(nsColor: .separatorColor)
    static let edge = Color(nsColor: .separatorColor)
    static let primary = Color(nsColor: .labelColor)
    static let secondary = Color(nsColor: .secondaryLabelColor)
    static let tertiary = Color(nsColor: .tertiaryLabelColor)
    static let disabled = Color(nsColor: .disabledControlTextColor)
    static let accent = Color(nsColor: .controlAccentColor)
    static let selection = Color(nsColor: .selectedContentBackgroundColor)
    static let selectionWash = accent.opacity(0.14)
    static let hover = Color(nsColor: .quaternaryLabelColor).opacity(0.23)
    static let focus = Color(nsColor: .keyboardFocusIndicatorColor)
    static let success = Color(nsColor: .systemGreen)
    static let warning = Color(nsColor: .systemOrange)
    static let error = Color(nsColor: .systemRed)
    static let searchInk = NSColor.findHighlightColor
    static let linkInk = NSColor.linkColor
    static let syntaxComment = NSColor.secondaryLabelColor
    static let syntaxString = NSColor.systemGreen
    static let syntaxNumber = NSColor.systemOrange
    static let syntaxKeyword = NSColor.systemPurple
    static let codeSurface = NSColor.secondaryLabelColor.withAlphaComponent(0.065)

    static let editor = MarkdownEditorTheme(
        bodyText: .labelColor, mutedText: .secondaryLabelColor, disabledText: .tertiaryLabelColor,
        headingMarker: .secondaryLabelColor, link: linkInk, incompleteLink: .controlAccentColor,
        findMatchHighlight: searchInk, findCurrentMatchHighlight: searchInk,
        strikethroughColor: .secondaryLabelColor
    )
}
