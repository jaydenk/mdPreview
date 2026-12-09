import AppKit

/// Shows where the link under the pointer goes, as Safari's status overlay does: a small rounded
/// box at the page's bottom-leading corner, in the tool-tip material, in the small system font, at
/// most two thirds of the page's width. It moves to the trailing corner when the pointer is where
/// it would be.
///
/// It is an AppKit view above the web view, not part of the page. So WebKit's find never lands on
/// its words and the app's match count (which reads only the page's `#doc`) never counts them; it
/// cannot be selected or copied with the document's text; printing and Export as PDF draw only the
/// web view, so it never prints; pinch magnification and page zoom scale only the web view, so they
/// neither scale nor hide it; and it takes no space in the page's layout.
///
/// It takes no clicks (`hitTest` finds nothing in it), so the page beneath works as if it were not
/// there. It is not an accessibility element and posts no announcement: a pointer moving over links
/// is not a focus change, and VoiceOver users hear a link's destination from VoiceOver itself. It
/// follows the window's appearance (the theme's), and draws a border with Increase Contrast. It
/// does nothing while hidden or while the pointer is still: it changes only when told to, when its
/// own area is entered, or when a menu opens.
@MainActor final class LinkStatusOverlay: NSView {
    enum Side: Equatable {
        case leading, trailing

        /// The trailing corner when `pointer` is inside the frame the overlay would have at the
        /// leading corner, otherwise the leading one.
        static func avoiding(pointer: NSPoint?, leadingFrame: NSRect) -> Side {
            if let pointer, leadingFrame.contains(pointer) { .trailing } else { .leading }
        }
    }

    /// The gap between the overlay and the page's edges.
    static let inset: CGFloat = 6
    static let cornerRadius: CGFloat = 6
    private static let horizontalPadding: CGFloat = 6
    private static let verticalPadding: CGFloat = 3
    /// Room left for the text field's own margins when fitting the text, so the field never
    /// truncates it again.
    private static let fittingSlack: CGFloat = 8
    static let font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)

    /// The widest the overlay may be: two thirds of the page's width (`PageContainerViewController`).
    var maximumWidth: CGFloat = 0 {
        didSet { if maximumWidth != oldValue { refit() } }
    }
    /// The pointer, in the coordinates of the view the overlay is attached to; read once each time
    /// the overlay is shown. Tests replace it.
    lazy var pointerLocation: () -> NSPoint? = { [weak self] in
        guard let container = self?.superview, let window = container.window else { return nil }
        return container.convert(window.mouseLocationOutsideOfEventStream, from: nil)
    }
    /// The text shown, as fitted.
    var shownText: String { label.stringValue }
    private(set) var side: Side = .leading
    /// The text's base writing direction: always left to right.
    var baseWritingDirection: NSWritingDirection { label.baseWritingDirection }
    /// Called when the overlay hides itself (a menu opened), so the page can be told.
    var onHide: (() -> Void)?
    /// The border's width: 1 with Increase Contrast, otherwise none.
    var borderWidth: CGFloat { effect.layer?.borderWidth ?? 0 }

    private let effect = NSVisualEffectView()
    private let label = NSTextField(labelWithString: "")
    private var display: LinkStatus.Display?
    private var leadingConstraint: NSLayoutConstraint?
    private var trailingConstraint: NSLayoutConstraint?
    private let increasesContrast: () -> Bool

    /// `notificationCenter` tells it when a menu opens (`NSMenuDidBeginTrackingNotification`,
    /// `NSMenu.h`); `increasesContrast` reads the Increase Contrast setting
    /// (`accessibilityDisplayShouldIncreaseContrast`, `NSAccessibility.h`), which is read again when
    /// the workspace says the display options changed.
    init(notificationCenter: NotificationCenter = .default,
         increasesContrast: @escaping () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast })
    {
        self.increasesContrast = increasesContrast
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isHidden = true
        setAccessibilityElement(false)

        effect.material = .toolTip
        effect.blendingMode = .withinWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = Self.cornerRadius
        effect.layer?.cornerCurve = .continuous
        effect.layer?.masksToBounds = true
        effect.translatesAutoresizingMaskIntoConstraints = false
        effect.setAccessibilityElement(false)
        addSubview(effect)

        label.font = Self.font
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingMiddle
        // Left to right whatever the text holds: right-to-left letters in a path must not reorder
        // the slashes and digits beside them (`NSControl.baseWritingDirection`, `NSControl.h`).
        label.baseWritingDirection = .leftToRight
        label.maximumNumberOfLines = 1
        label.usesSingleLineMode = true
        label.isSelectable = false
        label.isEditable = false
        label.setAccessibilityElement(false)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        effect.addSubview(label)

        NSLayoutConstraint.activate([
            effect.leadingAnchor.constraint(equalTo: leadingAnchor),
            effect.trailingAnchor.constraint(equalTo: trailingAnchor),
            effect.topAnchor.constraint(equalTo: topAnchor),
            effect.bottomAnchor.constraint(equalTo: bottomAnchor),
            label.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: Self.horizontalPadding),
            label.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -Self.horizontalPadding),
            label.topAnchor.constraint(equalTo: effect.topAnchor, constant: Self.verticalPadding),
            label.bottomAnchor.constraint(equalTo: effect.bottomAnchor, constant: -Self.verticalPadding),
        ])

        notificationCenter.addObserver(
            self, selector: #selector(menuBeganTracking(_:)), name: NSMenu.didBeginTrackingNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(accessibilityDisplayOptionsChanged),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        applyContrast()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Adds the overlay to `container`, at its bottom corners, at most two thirds of its width.
    func attach(to container: NSView) {
        container.addSubview(self)
        let leading = leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: Self.inset)
        let trailing = trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -Self.inset)
        leadingConstraint = leading
        trailingConstraint = trailing
        NSLayoutConstraint.activate([
            bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -Self.inset),
            widthAnchor.constraint(lessThanOrEqualTo: container.widthAnchor, multiplier: 2.0 / 3.0),
            leading,
        ])
    }

    /// Shows `display`, or hides the overlay when it is nil.
    func show(_ display: LinkStatus.Display?) {
        guard let display else {
            hide()
            return
        }
        self.display = display
        refit()
        place(on: Side.avoiding(pointer: pointerLocation(), leadingFrame: leadingFrame()))
        isHidden = false
    }

    func hide() {
        display = nil
        isHidden = true
    }

    /// Nothing in the overlay takes a click: the page beneath gets it.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    // MARK: Avoiding the pointer

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    /// The pointer came into the overlay's area: it moves to the other corner.
    override func mouseEntered(with event: NSEvent) {
        guard !isHidden else { return }
        place(on: side == .leading ? .trailing : .leading)
    }

    private func place(on side: Side) {
        self.side = side
        leadingConstraint?.isActive = side == .leading
        trailingConstraint?.isActive = side == .trailing
    }

    /// Where the overlay would be at the leading corner, at its size for the text it now holds.
    private func leadingFrame() -> NSRect {
        guard let container = superview else { return .zero }
        let size = fittingSize
        let x = container.userInterfaceLayoutDirection == .rightToLeft
            ? container.bounds.maxX - Self.inset - size.width : container.bounds.minX + Self.inset
        let y = container.isFlipped ? container.bounds.maxY - Self.inset - size.height : container.bounds.minY + Self.inset
        return NSRect(x: x, y: y, width: size.width, height: size.height)
    }

    // MARK: Text

    /// Fits the text to the widest the overlay may be (`LinkStatus.fitted`), measured in its font.
    private func refit() {
        guard let display else { return }
        let available = maximumWidth > 0
            ? maximumWidth - 2 * Self.horizontalPadding - Self.fittingSlack : .greatestFiniteMagnitude
        let attributes: [NSAttributedString.Key: Any] = [.font: Self.font]
        label.stringValue = LinkStatus.fitted(display, maxWidth: available) { text in
            (text as NSString).size(withAttributes: attributes).width
        }
    }

    // MARK: Hiding and contrast

    @objc private func menuBeganTracking(_ notification: Notification) {
        guard !isHidden else { return }
        hide()
        onHide?()
    }

    @objc func accessibilityDisplayOptionsChanged() {
        applyContrast()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyContrast()
    }

    /// With Increase Contrast, a one-point border in the label colour of the current appearance
    /// (resolved now, and again when the appearance changes, since a layer's colour does not follow it).
    private func applyContrast() {
        guard let layer = effect.layer else { return }
        if increasesContrast() {
            layer.borderWidth = 1
            effectiveAppearance.performAsCurrentDrawingAppearance {
                layer.borderColor = NSColor.labelColor.cgColor
            }
        } else {
            layer.borderWidth = 0
        }
    }
}
