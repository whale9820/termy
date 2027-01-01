import AppKit

extension NSColor {
    convenience init(_ hex: Int) {
        self.init(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255,
                  blue: CGFloat(hex & 255) / 255, alpha: 1)
    }
    static let backdrop = NSColor(0x10121d)
    static let terminal = NSColor(0x181a29)
    static var terminalBackground: NSColor { Theme.current?.background ?? .terminal }
    static let canvas = NSColor(0x1e2032)
    static let panel = NSColor(0x282b3c)
    static let line = NSColor(0x343747)
    static let field = NSColor(0x3e4256)
    static let secondary = NSColor(0x9ca2b8)
    static let blueAccent = NSColor(0x2093f4)
    static let ink = NSColor(0xf9f9ff)
}

class Surface: NSView {
    override var isFlipped: Bool { true }

    init(_ color: NSColor = .clear, _ radius: CGFloat = 0) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = color.cgColor
        layer?.cornerRadius = radius
    }
    required init?(coder: NSCoder) { fatalError() }
}

extension NSView {
    @discardableResult
    func put<T: NSView>(_ view: T, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> T {
        view.frame = NSRect(x: x, y: y, width: max(w, 0), height: max(h, 0))
        if view.superview !== self { addSubview(view) }
        return view
    }

    func outline(_ color: NSColor, _ width: CGFloat = 1) {
        layer?.borderColor = color.cgColor
        layer?.borderWidth = width
    }
}

func label(_ title: String, _ size: CGFloat = 14, _ weight: NSFont.Weight = .regular, _ color: NSColor = .ink) -> NSTextField {
    let view = NSTextField(labelWithString: title)
    let face = weight == .bold ? "Bold" : weight == .regular ? "Medium" : "DemiBold"
    view.font = NSFont(name: "AvenirNext-" + face, size: size) ?? .systemFont(ofSize: size, weight: weight)
    view.textColor = color
    view.lineBreakMode = .byTruncatingTail
    return view
}

func symbol(_ name: String, _ size: CGFloat = 13, _ color: NSColor = .ink) -> NSImageView {
    let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)!
    let view = NSImageView(image: image)
    view.symbolConfiguration = .init(pointSize: size, weight: .semibold)
    view.contentTintColor = color
    return view
}

final class Button: NSButton {
    let run: () -> Void
    var background: NSColor { didSet { layer?.backgroundColor = background.cgColor } }
    let inset: CGFloat?
    var caption: NSTextField?
    var glyph: NSImageView?
    var doubleClick: (() -> Void)?
    override var isFlipped: Bool { true }

    init(_ text: String = "", icon: String = "", bg: NSColor = .clear,
         color: NSColor = .ink, radius: CGFloat = 9, inset: CGFloat? = nil,
         hint: String = "", action: @escaping () -> Void) {
        run = action
        background = bg
        self.inset = inset
        super.init(frame: .zero)
        title = ""
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = radius
        layer?.backgroundColor = bg.cgColor
        target = self
        self.action = #selector(performAction)
        setAccessibilityLabel(hint.isEmpty ? text : hint)
        if !hint.isEmpty { toolTip = hint }
        if !text.isEmpty {
            caption = label(text, 14, .medium, color)
            addSubview(caption!)
        }
        if !icon.isEmpty {
            glyph = symbol(icon, 13, color)
            addSubview(glyph!)
        }
    }

    override func layout() {
        super.layout()
        let offset: CGFloat = glyph == nil ? 0 : caption == nil ? 18 : 26
        let width = ceil(caption?.intrinsicContentSize.width ?? 0) + (caption == nil ? 0 : 5)
        let x = inset ?? max(0, floor((bounds.width - width - offset) / 2))
        glyph?.frame = NSRect(x: x, y: 0, width: 18, height: bounds.height)
        caption?.frame = NSRect(x: x + offset, y: floor((bounds.height - 18) / 2),
                                width: max(0, bounds.width - offset - x * 2), height: 19)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .inVisibleRect, .activeInKeyWindow], owner: self))
    }

    private func hover(_ active: Bool) {
        guard isEnabled, let layer else { return }
        let color = background == .clear ? NSColor.white.withAlphaComponent(0.065) : background.blended(withFraction: 0.08, of: .white)
        let target = active ? color?.cgColor : background.cgColor
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let animation = CABasicAnimation(keyPath: "backgroundColor")
            animation.fromValue = layer.presentation()?.backgroundColor ?? layer.backgroundColor
            animation.toValue = target
            animation.duration = 0.13
            layer.add(animation, forKey: "hover")
        }
        layer.backgroundColor = target
    }

    override func mouseEntered(with event: NSEvent) { hover(true) }
    override func mouseExited(with event: NSEvent) { hover(false) }
    override func mouseDown(with event: NSEvent) {
        press()
        super.mouseDown(with: event)
    }

    func press() {
        if isEnabled && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let press = CAKeyframeAnimation(keyPath: "opacity")
            press.values = [1, 0.7, 1]
            press.duration = 0.16
            layer?.add(press, forKey: "press")
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func draw(_ dirtyRect: NSRect) {
        if isHighlighted || window?.firstResponder === self {
            NSColor.white.withAlphaComponent(0.10).setFill()
            bounds.fill()
        }
    }
    @objc func performAction() {
        if let doubleClick, let event = NSApp.currentEvent, event.type == .leftMouseUp, event.clickCount == 2 { doubleClick() }
        else { run() }
    }
}

final class HostGrid: Surface {
    var cards: [UUID: Button] = [:]
    var marked: Set<UUID> = [] {
        didSet { for (id, card) in cards { card.outline(.blueAccent, marked.contains(id) ? 2 : 0) } }
    }
    var changed: (() -> Void)?
    var remove: (() -> Void)?
    var open: (() -> Void)?
    var cancel: (() -> Void)?
    private let band = Surface(NSColor.blueAccent.withAlphaComponent(0.15), 4)
    private var start = NSPoint.zero
    private var base: Set<UUID> = []
    private var dragging = false

    override var acceptsFirstResponder: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit is Button && !cards.values.contains { $0 === hit } ? hit : self
    }

    private func extends(_ event: NSEvent) -> Bool {
        !event.modifierFlags.intersection([.command, .shift]).isEmpty
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        start = convert(event.locationInWindow, from: nil)
        base = extends(event) ? marked : []
        dragging = false
        cards.values.first { $0.frame.contains(start) }?.press()
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard dragging || hypot(point.x - start.x, point.y - start.y) > 4 else { return }
        dragging = true
        autoscroll(with: event)
        let area = NSRect(x: min(start.x, point.x), y: min(start.y, point.y), width: abs(point.x - start.x), height: abs(point.y - start.y))
        band.outline(.blueAccent)
        put(band, area.minX, area.minY, area.width, area.height)
        marked = base.union(cards.filter { $0.value.frame.intersects(area) }.keys)
    }

    override func mouseUp(with event: NSEvent) {
        if dragging {
            dragging = false
            band.removeFromSuperview()
            changed?()
        } else if let (id, card) = cards.first(where: { $0.value.frame.contains(start) }) {
            if extends(event) {
                marked.formSymmetricDifference([id])
                changed?()
            } else if event.clickCount == 2 {
                card.doubleClick?()
            } else {
                card.run()
            }
        } else if !extends(event) {
            marked = []
        }
    }

    override func selectAll(_ sender: Any?) {
        marked = Set(cards.keys)
        changed?()
    }

    override func keyDown(with event: NSEvent) {
        switch event.charactersIgnoringModifiers {
        case "\u{7f}", "\u{f728}": remove?()
        case "\r", "\u{3}": open?()
        case "\u{1b}": cancel?()
        default: super.keyDown(with: event)
        }
    }
}

final class Badge: Surface {
    init(_ icon: String, size: CGFloat = 40) {
        super.init(icon == "ubuntu" ? NSColor(0xe95420) : icon == "debian" ? NSColor(0xcc0051) : .blueAccent, size * 0.29)
        if let image = NSImage(named: icon), ["ubuntu", "debian"].contains(icon) {
            let view = NSImageView(image: image)
            view.imageScaling = .scaleProportionallyUpOrDown
            put(view, size/4 - (icon == "ubuntu" ? 1 : 0), size/4, size/2, size/2)
        } else {
            put(symbol("terminal.fill", size * 0.43), 0, 0, size, size)
        }
    }
    required init?(coder: NSCoder) { fatalError() }
}

func scrolling(_ content: NSView) -> NSScrollView {
    let view = NSScrollView()
    view.drawsBackground = false
    view.hasVerticalScroller = true
    view.scrollerStyle = .overlay
    view.autohidesScrollers = true
    view.documentView = content
    return view
}

func input(_ placeholder: String, field: NSTextField = NSTextField()) -> NSTextField {
    field.isBezeled = false
    field.drawsBackground = false
    field.font = NSFont(name: "AvenirNext-Medium", size: 14) ?? .systemFont(ofSize: 14)
    field.textColor = .ink
    field.focusRingType = .none
    field.cell?.usesSingleLineMode = true
    field.cell?.isScrollable = true
    field.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [.font: field.font!, .foregroundColor: NSColor.secondary])
    field.setAccessibilityLabel(placeholder)
    return field
}

extension NSView {
    func box(_ field: NSTextField, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ icon: String = "", extra: CGFloat = 0) {
        let container = put(Surface(.panel, 10), x, y, width, 36)
        container.outline(.field)
        let left: CGFloat = icon.isEmpty ? 9 : 32
        if !icon.isEmpty { container.put(symbol(icon, 11, .secondary), 9, 0, 17, 36) }
        container.put(field, left, 9, width - left - 8 - extra, 19)
    }
}

func report(_ error: Error) { notify(NSAlert(error: error)) }

func notify(_ alert: NSAlert) {
    let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
        guard event.keyCode == 53 else { return event }
        alert.buttons.first?.performClick(nil)
        return nil
    }
    alert.runModal()
    monitor.map(NSEvent.removeMonitor)
}

func confirm(_ title: String, _ detail: String, _ action: String) -> Bool {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = detail
    alert.addButton(withTitle: action)
    alert.addButton(withTitle: "Cancel")
    return alert.runModal() == .alertFirstButtonReturn
}

final class Spinner: NSView {
    private let arc = CAShapeLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        arc.fillColor = nil
        arc.strokeColor = NSColor.blueAccent.cgColor
        arc.lineWidth = 3
        arc.lineCap = .round
        arc.strokeStart = 0
        arc.strokeEnd = 0.3
        layer?.addSublayer(arc)
        start()
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        arc.frame = bounds
        arc.path = CGPath(ellipseIn: bounds.insetBy(dx: 3, dy: 3), transform: nil)
    }

    func start() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, arc.animation(forKey: "spin") == nil else { return }
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = 0
        spin.toValue = -Double.pi * 2
        spin.duration = 0.9
        spin.repeatCount = .infinity
        arc.add(spin, forKey: "spin")
    }

    func stop() {
        arc.removeAnimation(forKey: "spin")
    }
}

final class ConnectionOverlay: Surface {
    private let spinner = Spinner()
    private let failureIcon = symbol("exclamationmark.triangle.fill", 34, .systemRed)
    private let title = label("", 21, .semibold)
    private let subtitle = label("", 13, .regular, .secondary)
    private let reason = label("", 13, .regular, .secondary)
    private var retry: Button!
    private var hosts: Button!
    private(set) var failed = false
    var retryAction: (() -> Void)?
    var hostsAction: (() -> Void)?

    init() {
        super.init(.terminal, 12)
        outline(.line)
        retry = Button("Retry", icon: "arrow.clockwise", bg: .blueAccent) { [weak self] in self?.retryAction?() }
        hosts = Button("Back to Hosts", icon: "chevron.left", bg: .field) { [weak self] in self?.hostsAction?() }
        addSubview(spinner)
        addSubview(failureIcon)
        addSubview(title)
        addSubview(subtitle)
        addSubview(reason)
        addSubview(hosts)
        addSubview(retry)
        failureIcon.isHidden = true
        retry.isHidden = true
        hosts.isHidden = true
        title.alignment = .center
        subtitle.alignment = .center
        reason.alignment = .center
        reason.lineBreakMode = .byWordWrapping
        reason.maximumNumberOfLines = 4
        reason.cell?.wraps = true
    }
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { failed }

    override func keyDown(with event: NSEvent) {
        switch event.charactersIgnoringModifiers {
        case "\r", "\u{3}": retry.run()
        case "\u{1b}": hosts.run()
        default: super.keyDown(with: event)
        }
    }

    func connecting(to name: String, stage: String) {
        if failed { reset() }
        title.stringValue = "Connecting to \(name)"
        subtitle.stringValue = stage
        needsLayout = true
    }

    func reset() {
        failed = false
        reason.stringValue = ""
        spinner.isHidden = false
        failureIcon.isHidden = true
        retry.isHidden = true
        hosts.isHidden = true
        spinner.start()
        needsLayout = true
    }

    func failure(name: String, reason text: String) {
        let first = !failed
        failed = true
        title.stringValue = "Couldn't connect to \(name)"
        subtitle.stringValue = "Check the host details or your network and try again."
        reason.stringValue = text
        spinner.stop()
        spinner.isHidden = true
        failureIcon.isHidden = false
        retry.isHidden = false
        hosts.isHidden = false
        needsLayout = true
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if first && !reduce {
            failureIcon.arrive(y: -6, duration: 0.25)
            reason.arrive(y: 6, duration: 0.25)
            retry.arrive(y: 8, duration: 0.28)
            hosts.arrive(y: 8, duration: 0.28)
        }
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        let center = floor(w / 2)
        let top = max(36, floor(h * 0.27))
        let badge = NSRect(x: center - 24, y: top, width: 48, height: 48)
        spinner.frame = badge
        failureIcon.frame = badge
        title.frame = NSRect(x: 40, y: top + 66, width: max(0, w - 80), height: 28)
        subtitle.frame = NSRect(x: 40, y: top + 102, width: max(0, w - 80), height: 20)
        let width = min(560, max(220, w - 100))
        reason.frame = NSRect(x: center - width / 2, y: top + 136, width: width, height: failed ? 62 : 0)
        let buttons = failed ? top + 216 : h + 100
        hosts.frame = NSRect(x: center - 143, y: buttons, width: 150, height: 34)
        retry.frame = NSRect(x: hosts.frame.maxX + 20, y: buttons, width: 116, height: 34)
    }
}

extension NSView {
    func arrive(x: CGFloat = 0, y: CGFloat = 0, duration: Double = 0.2) {
        guard let layer, window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let slide = CABasicAnimation(keyPath: "transform")
        slide.fromValue = CATransform3DMakeTranslation(x, y, 0)
        slide.toValue = CATransform3DIdentity
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.3
        fade.toValue = 1
        let group = CAAnimationGroup()
        group.animations = [slide, fade]
        group.duration = duration
        group.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.7, 0.25, 1)
        layer.add(group, forKey: "arrival")
    }
}

final class ReplyText: NSTextView {
    convenience init() {
        self.init(usingTextLayoutManager: false)
        isEditable = false
        isSelectable = true
        drawsBackground = false
        isRichText = true
        textContainerInset = .zero
        textContainer?.lineFragmentPadding = 0
        isVerticallyResizable = false
        isHorizontallyResizable = false
    }

    func show(_ text: String, width: CGFloat) -> CGFloat {
        guard let textContainer, let layoutManager else { return 0 }
        frame.size.width = width
        textContainer.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        textStorage?.setAttributedString(text.utf8.count < 8000 ? markdown(text, width: width) : NSAttributedString(string: text, attributes: [
            .font: NSFont(name: "AvenirNext-Medium", size: 14) ?? .systemFont(ofSize: 14), .foregroundColor: NSColor.ink]))
        layoutManager.ensureLayout(for: textContainer)
        return ceil(layoutManager.usedRect(for: textContainer).height) + 2
    }
}

func markdown(_ text: String, width: CGFloat) -> NSAttributedString {
    guard let parsed = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible)) else {
        return NSAttributedString(string: text, attributes: [.font: NSFont(name: "AvenirNext-Medium", size: 14) ?? .systemFont(ofSize: 14), .foregroundColor: NSColor.ink])
    }
    let result = NSMutableAttributedString()
    var block: Int?
    var paragraphStart = 0
    var style = NSParagraphStyle()
    var listItem: Int?
    var table: (id: Int, grid: NSTextTable, row: Int?, rowIndex: Int, column: Int, header: Bool, widths: [CGFloat])?
    let border = NSColor(0x3a3f55)
    let regular = NSFont(name: "AvenirNext-Medium", size: 12.5) ?? .systemFont(ofSize: 12.5)
    let heavy = NSFont(name: "AvenirNext-Bold", size: 12.5) ?? .boldSystemFont(ofSize: 12.5)
    let mono = NSFont.monospacedSystemFont(ofSize: 12, weight: .medium)
    var cells: [Int: (table: Int, column: Int, size: CGFloat, word: CGFloat)] = [:]
    for run in parsed.runs {
        let components = run.presentationIntent?.components ?? []
        guard let grid = components.first(where: { if case .table = $0.kind { return true }; return false }),
              let found = components.first(where: { if case .tableCell = $0.kind { return true }; return false }),
              case .tableCell(let column) = found.kind else { continue }
        let header = components.contains { if case .tableHeaderRow = $0.kind { return true }; return false }
        let font = run.inlinePresentationIntent?.contains(.code) == true ? mono : header ? heavy : regular
        let piece = String(parsed[run.range].characters)
        let size = (piece as NSString).size(withAttributes: [.font: font]).width
        let word = piece.split(whereSeparator: \.isWhitespace).map { (String($0) as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        let cell = cells[found.identity] ?? (grid.identity, column, 2, 0)
        cells[found.identity] = (cell.table, cell.column, cell.size + size, max(cell.word, ceil(word) + 2))
    }
    var natural: [Int: [Int: CGFloat]] = [:]
    var longest: [Int: [Int: CGFloat]] = [:]
    for cell in cells.values {
        natural[cell.table, default: [:]][cell.column] = max(natural[cell.table]?[cell.column] ?? 0, ceil(cell.size))
        longest[cell.table, default: [:]][cell.column] = max(longest[cell.table]?[cell.column] ?? 0, cell.word)
    }
    func columnWidths(_ id: Int, _ count: Int) -> [CGFloat] {
        let available = max(CGFloat(count) * 20, width - CGFloat(count) * 9 - 1)
        let full = (0..<count).map { max(12, natural[id]?[$0] ?? 12) }
        let words = (0..<count).map { min(full[$0], max(12, longest[id]?[$0] ?? 12)) }
        let total = full.reduce(0, +), minimum = words.reduce(0, +)
        if total <= available { return full.map { $0 + (available - total) / CGFloat(count) } }
        if minimum <= available {
            let spare = available - minimum, wanted = total - minimum
            return (0..<count).map { words[$0] + spare * (full[$0] - words[$0]) / wanted }
        }
        var low: CGFloat = 0, high = words.max() ?? available
        for _ in 0..<24 {
            let level = (low + high) / 2
            if words.map({ min($0, level) }).reduce(0, +) > available { high = level } else { low = level }
        }
        return words.map { min($0, low) }
    }

    func endParagraph() {
        guard block != nil else { return }
        result.append(NSAttributedString(string: "\n"))
        result.addAttribute(.paragraphStyle, value: style, range: NSRange(location: paragraphStart, length: result.length - paragraphStart))
        paragraphStart = result.length
    }

    func cell(_ grid: NSTextTable, row: Int, column: Int, header: Bool) -> NSMutableParagraphStyle {
        let cell = NSTextTableBlock(table: grid, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)
        cell.setWidth(0.5, type: .absoluteValueType, for: .border)
        cell.setBorderColor(border)
        cell.setWidth(4, type: .absoluteValueType, for: .padding)
        if let widths = table?.widths, widths.indices.contains(column) { cell.setValue(floor(widths[column]), type: .absoluteValueType, for: .width) }
        if header { cell.backgroundColor = NSColor(0x2b2f44) }
        let paragraph = NSMutableParagraphStyle()
        paragraph.textBlocks = [cell]
        paragraph.lineBreakMode = .byWordWrapping
        return paragraph
    }

    func finishRow() {
        guard let current = table, current.row != nil else { return }
        for column in current.column..<current.grid.numberOfColumns {
            style = cell(current.grid, row: current.rowIndex, column: column, header: current.header)
            block = -1
            endParagraph()
        }
        table?.column = current.grid.numberOfColumns
    }

    for run in parsed.runs {
        let components = run.presentationIntent?.components ?? []
        let id = components.first?.identity ?? 0
        let piece = String(parsed[run.range].characters)
        if id != block {
            endParagraph()
            let kinds = components.map(\.kind)
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byWordWrapping
            paragraph.paragraphSpacing = 7
            let lists = kinds.filter { if case .orderedList = $0 { return true }; if case .unorderedList = $0 { return true }; return false }.count
            if let grid = components.first(where: { if case .table = $0.kind { return true }; return false }) {
                if case .table(let columns) = grid.kind, table?.id != grid.identity {
                    finishRow()
                    let created = NSTextTable()
                    created.numberOfColumns = max(1, columns.count)
                    created.collapsesBorders = true
                    created.layoutAlgorithm = .fixedLayoutAlgorithm
                    table = (grid.identity, created, nil, -1, 0, false, columnWidths(grid.identity, created.numberOfColumns))
                }
                let row = components.first { if case .tableHeaderRow = $0.kind { return true }; if case .tableRow = $0.kind { return true }; return false }
                var column = 0
                if let found = components.first(where: { if case .tableCell = $0.kind { return true }; return false }), case .tableCell(let index) = found.kind { column = index }
                if let row, table?.row != row.identity {
                    finishRow()
                    table?.row = row.identity
                    table?.rowIndex += 1
                    table?.column = 0
                    if case .tableHeaderRow = row.kind { table?.header = true } else { table?.header = false }
                }
                if let current = table {
                    for gap in current.column..<max(current.column, column) {
                        block = -1
                        style = cell(current.grid, row: current.rowIndex, column: gap, header: current.header)
                        endParagraph()
                    }
                    table?.column = column + 1
                    style = cell(current.grid, row: current.rowIndex, column: column, header: current.header)
                }
            } else {
                finishRow()
                if table != nil { paragraph.paragraphSpacingBefore = 8 }
                table = nil
                if lists > 0 {
                    paragraph.headIndent = CGFloat(lists) * 18
                    paragraph.firstLineHeadIndent = CGFloat(lists - 1) * 18
                    paragraph.paragraphSpacing = 3
                }
                if kinds.contains(where: { if case .blockQuote = $0 { return true }; return false }) {
                    let quote = NSTextBlock()
                    quote.setValue(width - 13, type: .absoluteValueType, for: .width)
                    quote.setWidth(3, type: .absoluteValueType, for: .border, edge: .minX)
                    quote.setBorderColor(NSColor(0x2093f4), for: .minX)
                    quote.setWidth(10, type: .absoluteValueType, for: .padding, edge: .minX)
                    paragraph.textBlocks = [quote]
                }
                if let code = components.first(where: { if case .codeBlock = $0.kind { return true }; return false }), code.identity == id {
                    let box = NSTextBlock()
                    box.setValue(width - 18, type: .absoluteValueType, for: .width)
                    box.backgroundColor = NSColor(0x161928)
                    box.setWidth(8, type: .absoluteValueType, for: .padding)
                    box.setWidth(1, type: .absoluteValueType, for: .border)
                    box.setBorderColor(border)
                    box.setWidth(4, type: .absoluteValueType, for: .margin, edge: .maxY)
                    paragraph.textBlocks = [box]
                    paragraph.lineBreakMode = .byCharWrapping
                }
                if kinds.contains(where: { if case .thematicBreak = $0 { return true }; return false }) {
                    let rule = NSTextBlock()
                    rule.setValue(width, type: .absoluteValueType, for: .width)
                    rule.setWidth(1, type: .absoluteValueType, for: .border, edge: .maxY)
                    rule.setBorderColor(border)
                    paragraph.textBlocks = [rule]
                }
                style = paragraph
                if let item = components.first(where: { if case .listItem = $0.kind { return true }; return false }), item.identity != listItem {
                    listItem = item.identity
                    var ordered = false
                    if let list = components.first(where: { if case .orderedList = $0.kind { return true }; if case .unorderedList = $0.kind { return true }; return false }),
                       case .orderedList = list.kind { ordered = true }
                    var marker = "•"
                    if ordered, case .listItem(let ordinal) = item.kind { marker = "\(ordinal)." }
                    paragraph.tabStops = [NSTextTab(textAlignment: .left, location: CGFloat(lists) * 18)]
                    block = id
                    result.append(NSAttributedString(string: marker + "\t", attributes: [
                        .font: NSFont(name: "AvenirNext-DemiBold", size: 14) ?? .systemFont(ofSize: 14), .foregroundColor: NSColor(0x70beff)]))
                }
            }
            block = id
        }
        let inline = run.inlinePresentationIntent ?? []
        let kinds = components.map(\.kind)
        var size: CGFloat = table == nil ? 14 : 12.5
        var bold = inline.contains(.stronglyEmphasized) || table?.header == true
        if let heading = kinds.lazy.compactMap({ kind -> Int? in if case .header(let level) = kind { return level }; return nil }).first {
            size = heading == 1 ? 18 : heading == 2 ? 16 : 14.5
            bold = true
        }
        let italic = inline.contains(.emphasized)
        let codeBlock = kinds.contains { if case .codeBlock = $0 { return true }; return false }
        let code = inline.contains(.code) || codeBlock
        let face = code ? NSFont.monospacedSystemFont(ofSize: codeBlock || table != nil ? 12 : 13, weight: .medium) :
            NSFont(name: "AvenirNext-" + (bold ? (italic ? "BoldItalic" : "Bold") : (italic ? "MediumItalic" : "Medium")), size: size) ?? .systemFont(ofSize: size)
        var color: NSColor = code ? (codeBlock ? NSColor(0xd6e2ff) : NSColor(0x89ccff)) : .ink
        if kinds.contains(where: { if case .blockQuote = $0 { return true }; return false }) { color = .secondary }
        if run.link != nil { color = NSColor(0x70beff) }
        var attributes: [NSAttributedString.Key: Any] = [.font: face, .foregroundColor: color]
        if inline.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        let rule = kinds.contains { if case .thematicBreak = $0 { return true }; return false }
        if rule { attributes[.font] = NSFont.systemFont(ofSize: 4) }
        result.append(NSAttributedString(string: rule ? " " : codeBlock ? piece.trimmingCharacters(in: .newlines) : piece, attributes: attributes))
    }
    endParagraph()
    finishRow()
    if table == nil, result.string.hasSuffix("\n") { result.deleteCharacters(in: NSRange(location: result.length - 1, length: 1)) }
    return result
}
