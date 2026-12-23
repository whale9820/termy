import AppKit

final class ModelPicker: Surface, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    private let provider: ChatSettings
    private let select: (ChatModel?, String?) -> Void
    private let search = input("Search models")
    private let table = NSTableView()
    private lazy var list = scrolling(table)
    private let status = label("", 11, .medium, .secondary)
    private let effortHeading = label("Effort", 11, .medium, .secondary)
    private let message = label("", 13, .medium, .secondary)
    private let spinner = Spinner()
    private lazy var reload = Button(icon: "arrow.clockwise", hint: "Refresh models") { [weak self] in self?.load() }
    private var task: Task<Void, Never>?
    private var models: [ChatModel] = []
    private var results: [ChatModel] = []
    private var loading = false
    private var refreshError: String?

    init(_ provider: ChatSettings, select: @escaping (ChatModel?, String?) -> Void) {
        self.provider = provider
        self.select = select
        super.init(.panel, 12)
        outline(.field)
        box(search, 8, 8, 220, "magnifyingglass")
        search.delegate = self
        search.superview?.outline(.blueAccent)
        table.addTableColumn(NSTableColumn(identifier: .init("id")))
        table.headerView = nil
        table.backgroundColor = .clear
        table.style = .plain
        table.rowHeight = 32
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        table.setAccessibilityLabel("Available models")
        status.lineBreakMode = .byTruncatingTail
        message.alignment = .center
        message.lineBreakMode = .byWordWrapping
        message.cell?.wraps = true
        message.maximumNumberOfLines = 5
        load()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window { window.makeFirstResponder(search) }
        else { task?.cancel() }
    }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        search.superview?.frame.size.width = w - 56
        search.frame.size.width = w - 98
        put(reload, w - 42, 9, 34, 34)
        put(spinner, w - 35, 16, 20, 20)
        put(list, 8, 75, w - 16, h - 84)
        table.tableColumns[0].width = w - 22
        put(message, 16, h / 2 - 28, w - 32, 98)
        put(status, 13, 51, w - 116, 18)
        put(effortHeading, w - 86, 51, 75, 18)
    }

    private func load() {
        task?.cancel()
        let initial = models.isEmpty
        if initial, let cached = ModelCache.shared.models(for: provider.baseURL) {
            models = cached
        }
        loading = true
        refreshError = nil
        filter(highlightSelection: initial)
        if models.isEmpty { message.stringValue = "Fetching models…" }
        reload.isHidden = true
        spinner.isHidden = false
        spinner.start()
        task = Task { [weak self, provider] in
            if let self, !models.isEmpty {
                let cachedEfforts = await EffortCatalog.shared.current
                guard !Task.isCancelled else { return }
                let updated = models.map { $0.updated(using: cachedEfforts) }
                if updated != models {
                    models = updated
                    filter(highlightSelection: false)
                }
            }
            do {
                let fetched = try await provider.models()
                let cached = await EffortCatalog.shared.current
                guard !Task.isCancelled, let self else { return }
                let currentSelection = results.indices.contains(table.selectedRow) ? results[table.selectedRow].id : nil
                let resolved = fetched.map { $0.updated(using: cached) }
                ModelCache.shared.save(resolved, for: provider.baseURL)
                loading = false
                refreshError = nil
                models = resolved
                filter(highlightSelection: currentSelection == nil, preferredID: currentSelection)
                finishLoading()
                let fresh = await EffortCatalog.shared.refresh(for: fetched)
                guard !Task.isCancelled, fresh != cached else { return }
                let updated = fetched.map { $0.updated(using: fresh) }
                if updated != models {
                    let preserved = results.indices.contains(table.selectedRow) ? results[table.selectedRow].id : nil
                    ModelCache.shared.save(updated, for: provider.baseURL)
                    models = updated
                    filter(highlightSelection: false, preferredID: preserved)
                }
            } catch {
                guard !Task.isCancelled, let self else { return }
                loading = false
                if models.isEmpty {
                    message.stringValue = error.localizedDescription
                } else {
                    refreshError = error.localizedDescription
                }
                filter(highlightSelection: false)
                finishLoading()
            }
        }
    }

    private func finishLoading() {
        spinner.stop()
        spinner.isHidden = true
        reload.isHidden = false
    }

    private func filter(highlightSelection: Bool = true, preferredID: String? = nil) {
        let text = search.stringValue.trimmed
        results = text.isEmpty ? models : models.filter { $0.id.localizedCaseInsensitiveContains(text) }
        table.reloadData()
        list.isHidden = results.isEmpty
        effortHeading.isHidden = results.isEmpty
        message.isHidden = !results.isEmpty
        if !models.isEmpty { message.stringValue = "No matching models" }
        var summary = models.isEmpty ? provider.name : "\(results.count) of \(models.count) models  ·  \(provider.name)"
        if loading && !models.isEmpty { summary += "  ·  Updating…" }
        else if refreshError != nil && !models.isEmpty { summary += "  ·  Cached" }
        status.stringValue = summary
        status.toolTip = refreshError
        if !results.isEmpty {
            if let preferredID, let index = results.firstIndex(where: { $0.id == preferredID }) {
                highlight(index)
            } else if highlightSelection {
                highlight(results.firstIndex { $0.id == provider.model } ?? 0)
            }
        }
    }

    private func highlight(_ index: Int) {
        table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        table.scrollRowToVisible(index)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { results.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let option = results[row]
        let id = option.id
        let cell = NSTableCellView(frame: NSRect(x: 0, y: 0, width: tableColumn?.width ?? 250, height: 32))
        let field = cell.put(label(id, 13, .regular), 24, 6, cell.bounds.width - 112, 20)
        field.autoresizingMask = .width
        field.lineBreakMode = .byTruncatingMiddle
        cell.textField = field
        cell.toolTip = id
        if id == provider.model { cell.put(symbol("checkmark", 11, .blueAccent), 4, 7, 16, 18) }
        field.setAccessibilityLabel(id)
        let menu = cell.put(NSPopUpButton(frame: .zero, pullsDown: false), cell.bounds.width - 86, 4, 84, 24)
        menu.autoresizingMask = .minXMargin
        menu.controlSize = .small
        menu.font = .systemFont(ofSize: 12, weight: .medium)
        menu.setAccessibilityLabel("Reasoning effort for \(id)")
        menu.toolTip = option.efforts.isEmpty ? "No effort control for this model" : "Set reasoning effort for \(id)"
        menu.isEnabled = !option.efforts.isEmpty
        if !menu.isEnabled { menu.addItem(withTitle: "None") }
        let current = provider.selectedEffort(option)
        for effort in option.efforts {
            let title = effort == "xhigh" ? "XHigh" : effort.capitalized
            menu.addItem(withTitle: title)
            menu.lastItem?.representedObject = effort
            if effort == current { menu.select(menu.lastItem) }
        }
        menu.tag = row
        menu.target = self
        menu.action = #selector(changeEffort(_:))
        return cell
    }

    @objc private func changeEffort(_ menu: NSPopUpButton) {
        guard results.indices.contains(menu.tag), let item = menu.selectedItem else { return }
        select(results[menu.tag], item.representedObject as? String)
    }

    private func choose(_ row: Int) {
        guard results.indices.contains(row) else { return }
        let option = results[row]
        select(option, provider.selectedEffort(option))
    }

    @objc private func clicked() { choose(table.clickedRow) }

    func controlTextDidChange(_ notification: Notification) { filter() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        switch command {
        case #selector(cancelOperation(_:)): select(nil, nil)
        case #selector(insertNewline(_:)):
            choose(table.selectedRow)
        case #selector(moveUp(_:)), #selector(moveDown(_:)):
            guard !results.isEmpty else { return true }
            let delta = command == #selector(moveUp(_:)) ? -1 : 1
            highlight((table.selectedRow + delta + results.count) % results.count)
        default: return false
        }
        return true
    }
}
