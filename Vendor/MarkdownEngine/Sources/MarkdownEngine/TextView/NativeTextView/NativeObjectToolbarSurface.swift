import AppKit

/// One reusable floating control surface per text view. This is a system glass
/// view where the SDK supports it, not a rendering effect applied to the text.
@MainActor final class NativeObjectToolbarSurface: NSView {
    private enum Treatment: Equatable { case glass, material, solid }
    private let host = NSView()
    private let stack = NSStackView()
    private var background: NSView?
    private var treatment: Treatment?
    private var tracking: NSTrackingArea?
    private var hovering = false
    var onHover: ((Bool) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel("Markdown 对象工具栏")
        stack.orientation = .horizontal
        stack.spacing = 3
        stack.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -6),
            stack.topAnchor.constraint(equalTo: host.topAnchor, constant: 3),
            stack.bottomAnchor.constraint(equalTo: host.bottomAnchor, constant: -3)
        ])
        host.autoresizingMask = [.width, .height]
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(updateAccessibility),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        updateAccessibility()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func replaceButtons(_ buttons: [NSButton]) {
        for old in stack.arrangedSubviews {
            stack.removeArrangedSubview(old)
            old.removeFromSuperview()
        }
        for button in buttons { stack.addArrangedSubview(button) }
        let size = stack.fittingSize
        frame.size = NSSize(width: size.width + 12, height: max(28, size.height + 6))
        needsLayout = true
    }

    func resetHover() {
        hovering = false
    }

    override func layout() {
        super.layout()
        background?.frame = bounds
        let corners = max(0, bounds.height / 2)
        if #available(macOS 26, *), let glass = background as? NSGlassEffectView {
            glass.cornerRadius = corners
        } else {
            (background as? NSVisualEffectView)?.layer?.cornerRadius = corners
        }
    }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let next = NSTrackingArea(rect: .zero,
            options: [.mouseEnteredAndExited, .inVisibleRect, .activeInKeyWindow], owner: self)
        addTrackingArea(next)
        tracking = next
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        onHover?(true)
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        onHover?(false)
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        background?.needsDisplay = true
    }

    var pointerInside: Bool { hovering }
    var firstAction: NSButton? { stack.arrangedSubviews.compactMap { $0 as? NSButton }.first(where: \.isEnabled) }
    var treatmentName: String {
        switch treatment {
        case .glass: "glass"
        case .material: "material"
        case .solid: "solid"
        case nil: "none"
        }
    }

    @objc private func updateAccessibility() {
        let accessibility = NSWorkspace.shared
        let next: Treatment
        if accessibility.accessibilityDisplayShouldReduceTransparency || accessibility.accessibilityDisplayShouldIncreaseContrast {
            next = .solid
        } else if #available(macOS 26, *) {
            next = .glass
        } else {
            next = .material
        }
        guard treatment != next else { return }
        treatment = next
        if #available(macOS 26, *), let old = background as? NSGlassEffectView { old.contentView = nil }
        host.removeFromSuperview()
        background?.removeFromSuperview()
        let plate: NSView
        if #available(macOS 26, *), next == .glass {
            let glass = NSGlassEffectView(frame: bounds)
            glass.style = .regular
            glass.contentView = host
            plate = glass
        } else if next == .material {
            let blur = NSVisualEffectView(frame: bounds)
            blur.material = .popover
            blur.blendingMode = .withinWindow
            blur.state = .followsWindowActiveState
            blur.wantsLayer = true
            blur.layer?.masksToBounds = true
            blur.addSubview(host)
            plate = blur
        } else {
            let solid = ObjectToolbarSolidPlate(frame: bounds)
            solid.addSubview(host)
            plate = solid
        }
        host.frame = plate.bounds
        addSubview(plate)
        background = plate
        needsLayout = true
    }
}

@MainActor private final class ObjectToolbarSolidPlate: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let radius = bounds.height / 2
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        NSColor.windowBackgroundColor.setFill()
        path.fill()
        NSColor.separatorColor.setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}
