import AppKit

final class Tab {
    let root: Split
    var focused: Session
    var zoomed = false
    var sessions: [Session] { root.sessions }

    init(_ session: Session) {
        root = Split(session)
        focused = session
    }
}

final class Split {
    private enum Content {
        case session(Session)
        case pair(Split, Split, vertical: Bool)
    }

    private var content: Content
    private var ratio: CGFloat = 0.5
    private lazy var divider = Divider()

    init(_ session: Session) { content = .session(session) }

    var sessions: [Session] {
        switch content {
        case .session(let session): return [session]
        case .pair(let first, let second, _): return first.sessions + second.sessions
        }
    }

    func split(_ session: Session, with new: Session, vertical: Bool) {
        switch content {
        case .session(let own):
            if own === session { content = .pair(Split(own), Split(new), vertical: vertical) }
        case .pair(let first, let second, _):
            first.split(session, with: new, vertical: vertical)
            second.split(session, with: new, vertical: vertical)
        }
    }

    func remove(_ session: Session) {
        guard case .pair(let first, let second, _) = content else { return }
        for (child, other) in [(first, second), (second, first)] {
            if case .session(let own) = child.content, own === session {
                content = other.content
                ratio = other.ratio
                return
            }
            child.remove(session)
        }
    }

    func place(in area: NSRect, moved: @escaping () -> Void) -> (panes: [(Session, NSRect)], dividers: [Divider]) {
        switch content {
        case .session(let session): return ([(session, area)], [])
        case .pair(let first, let second, let vertical):
            let gap: CGFloat = 17
            let space = (vertical ? area.width : area.height) - gap
            let size = floor(space * ratio)
            var a = area, b = area, line = area
            if vertical {
                a.size.width = size
                line.origin.x += size
                line.size.width = gap
                b.origin.x = line.maxX
                b.size.width = space - size
            } else {
                a.size.height = size
                line.origin.y += size
                line.size.height = gap
                b.origin.y = line.maxY
                b.size.height = space - size
            }
            divider.vertical = vertical
            divider.frame = line
            divider.drag = { [weak self] point in
                guard let self, space > 0 else { return }
                let position = vertical ? point.x - area.minX : point.y - area.minY
                ratio = min(max((position - gap / 2) / space, 0.1), 0.9)
                moved()
            }
            let left = first.place(in: a, moved: moved), right = second.place(in: b, moved: moved)
            return (left.panes + right.panes, [divider] + left.dividers + right.dividers)
        }
    }
}

final class Divider: Surface {
    var vertical = true
    var drag: ((NSPoint) -> Void)?
    private let line = Surface(.line)

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if vertical { put(line, floor(newSize.width / 2), 0, 1, newSize.height) }
        else { put(line, 0, floor(newSize.height / 2), newSize.width, 1) }
        window?.invalidateCursorRects(for: self)
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: vertical ? .resizeLeftRight : .resizeUpDown) }
    override func mouseDown(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) {
        if let superview { drag?(superview.convert(event.locationInWindow, from: nil)) }
    }
}
