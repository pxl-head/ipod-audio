import AppKit

@main
struct EntryPoint {
    @MainActor static func main() {
        let app = NSApplication.shared
        let controller = AudioApp()
        app.delegate = controller
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(controller) { app.run() }
    }
}

@MainActor
final class AudioApp: NSObject, NSApplicationDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private enum Status {
        case queued, running, done(URL), skipped, failed(String)
        var text: String {
            switch self {
            case .queued: return "В очереди"
            case .running: return "Конвертация…"
            case .done: return "Готово"
            case .skipped: return "Пропущен"
            case .failed: return "Ошибка · двойной клик"
            }
        }
    }
    private struct Row { var track: Track; var status = Status.queued }
    private let prefs = UserDefaults.standard
    private var rows: [Row] = []
    private var token: StopToken?
    private var scanning = false
    private var output: URL?
    private var lastResults: [URL] = []
    private let bitrates = [128, 160, 192, 224, 256, 320]
    private let table = NSTableView()
    private let format = NSPopUpButton(frame: .zero, pullsDown: false)
    private let bitrate = NSPopUpButton(frame: .zero, pullsDown: false)
    private let summary = NSTextField(labelWithString: "")
    private let path = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let feedback = NSTextField(labelWithString: "Добавь аудиофайлы или папку.")
    private let meter = NSProgressIndicator()
    private var window: NSWindow!
    private var icon: NSStatusItem!
    private lazy var add = button("Добавить…", #selector(addFiles))
    private lazy var remove = button("Убрать выбранные", #selector(removeSelected))
    private lazy var clear = button("Очистить", #selector(clearQueue))
    private lazy var choose = button("Выбрать…", #selector(chooseOutput))
    private lazy var reset = button("Рядом с исходниками", #selector(resetOutput))
    private lazy var openResult = button("Показать результат", #selector(revealResults))
    private lazy var start = button("Конвертировать", #selector(startBatch))
    private lazy var cancel = button("Остановить", #selector(stopBatch))
    private lazy var cover = NSButton(checkboxWithTitle: "Сохранять встроенные обложки", target: self, action: #selector(settingsChanged))
    private lazy var skip = NSButton(checkboxWithTitle: "Пропускать существующие файлы", target: self, action: #selector(settingsChanged))

    func applicationDidFinishLaunching(_ note: Notification) {
        makeWindow()
        makeMenus()
        // Opening the bundle directly shows the window; closing it leaves the menu item available.
        window.makeKeyAndOrderFront(nil)
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow(); return true
    }
    func application(_ application: NSApplication, open urls: [URL]) {
        if window == nil { makeWindow() }
        window.makeKeyAndOrderFront(nil)
        enqueue(urls)
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard token == nil else { stopBatch(); return .terminateCancel }
        return .terminateNow
    }

    private func button(_ title: String, _ action: Selector) -> NSButton {
        NSButton(title: title, target: self, action: action)
    }
    private func muted(_ text: String) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.textColor = .secondaryLabelColor
        field.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        return field
    }
    private func row(_ views: [NSView], spacing: CGFloat = 8) -> NSStackView {
        let h = NSStackView(views: views); h.orientation = .horizontal; h.alignment = .centerY; h.spacing = spacing
        return h
    }
    private func spacer() -> NSView {
        let view = NSView(); view.setContentHuggingPriority(.defaultLow, for: .horizontal); return view
    }
    private func makeMenus() {
        icon = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = icon.button {
            let custom = Bundle.main.url(forResource: "MenuIcon", withExtension: "png").flatMap { NSImage(contentsOf: $0) }
            if let custom {
                custom.size = NSSize(width: 18, height: 18)
                button.image = custom
            } else {
                let fallback = NSImage(systemSymbolName: "waveform", accessibilityDescription: "iPod Audio")
                fallback?.isTemplate = true
                button.image = fallback
            }
            button.toolTip = "iPod Audio"; button.setAccessibilityLabel("iPod Audio")
        }
        let menu = NSMenu()
        func item(_ title: String, _ action: Selector, _ key: String = "") -> NSMenuItem {
            let result = NSMenuItem(title: title, action: action, keyEquivalent: key); result.target = self; return result
        }
        menu.addItem(item("Открыть конвертер", #selector(showWindow)))
        menu.addItem(.separator())
        menu.addItem(item("Выйти из iPod Audio", #selector(quit), "q"))
        icon.menu = menu
        let main = NSMenu()
        let application = NSMenuItem(); main.addItem(application)
        let appMenu = NSMenu(title: "iPod Audio"); application.submenu = appMenu
        appMenu.addItem(item("Открыть конвертер", #selector(showWindow)))
        appMenu.addItem(item("Добавить…", #selector(addFiles), "o"))
        appMenu.addItem(.separator())
        appMenu.addItem(item("Выйти из iPod Audio", #selector(quit), "q"))
        NSApp.mainMenu = main
    }
    private func makeWindow() {
        guard window == nil else { return }
        prefs.register(defaults: ["format": "alac", "bitrate": 192, "cover": true, "skip": false])
        if let saved = prefs.string(forKey: "output"), !saved.isEmpty { output = URL(fileURLWithPath: saved, isDirectory: true) }
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 510), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "iPod Audio"; window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 665, height: 455); window.center()
        let host = NSView(); window.contentView = host
        let stack = NSStackView(); stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false; host.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 20), stack.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: host.topAnchor, constant: 18), stack.bottomAnchor.constraint(equalTo: host.bottomAnchor, constant: -16)
        ])
        func addLine(_ view: NSView) {
            stack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        let title = NSTextField(labelWithString: "Музыка для iPod")
        title.font = .systemFont(ofSize: 23, weight: .semibold)
        stack.addArrangedSubview(title)
        stack.setCustomSpacing(2, after: title)
        let subtitle = muted("Профили для iPod 3-го поколения (A1040) · конвертация на этом Mac")
        stack.addArrangedSubview(subtitle)
        stack.setCustomSpacing(16, after: subtitle)

        let tools = row([add, remove, clear, spacer(), summary]); addLine(tools)
        summary.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        summary.textColor = .secondaryLabelColor

        let input = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("track"))
        input.title = "Исходный файл"; input.width = 475; input.minWidth = 360
        let status = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("status"))
        status.title = "Статус"; status.width = 151; status.minWidth = 131
        table.addTableColumn(input); table.addTableColumn(status)
        table.dataSource = self; table.delegate = self; table.allowsMultipleSelection = true
        table.allowsColumnReordering = false; table.usesAlternatingRowBackgroundColors = true
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.rowHeight = 23; table.doubleAction = #selector(activateRow); table.target = self
        table.registerForDraggedTypes([.fileURL]); table.setDraggingSourceOperationMask([], forLocal: true)
        table.setAccessibilityLabel("Очередь аудиофайлов")
        let scroll = NSScrollView(); scroll.borderType = .bezelBorder; scroll.documentView = table; scroll.hasVerticalScroller = true
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true
        addLine(scroll)
        let dropHint = muted("Можно перетащить файлы и папки из Finder прямо в список.")
        stack.setCustomSpacing(5, after: scroll); stack.addArrangedSubview(dropHint)
        stack.setCustomSpacing(15, after: dropHint)

        format.addItems(withTitles: ["ALAC · без потерь", "AAC-LC · компактнее", "MP3 · для старой прошивки"])
        let chosen = AudioFormat(rawValue: prefs.string(forKey: "format") ?? "") ?? .alac
        format.selectItem(at: AudioFormat.allCases.firstIndex(of: chosen) ?? 0)
        format.target = self; format.action = #selector(settingsChanged); format.setAccessibilityLabel("Формат")
        bitrate.addItems(withTitles: bitrates.map { "\($0) кбит/с" })
        bitrate.selectItem(at: bitrates.firstIndex(of: prefs.integer(forKey: "bitrate")) ?? 2)
        bitrate.target = self; bitrate.action = #selector(settingsChanged); bitrate.setAccessibilityLabel("Битрейт")
        addLine(row([NSTextField(labelWithString: "Формат:"), format, bitrate, spacer()]))
        detail.font = .systemFont(ofSize: NSFont.smallSystemFontSize); detail.textColor = .secondaryLabelColor
        addLine(detail)
        cover.state = prefs.bool(forKey: "cover") ? .on : .off
        skip.state = prefs.bool(forKey: "skip") ? .on : .off
        addLine(row([cover, skip, spacer()], spacing: 18))
        path.lineBreakMode = .byTruncatingMiddle
        path.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addLine(row([NSTextField(labelWithString: "Сохранять:"), path, spacer(), choose, reset]))

        meter.minValue = 0; meter.maxValue = 1; meter.controlSize = .small; meter.isIndeterminate = false
        meter.setAccessibilityLabel("Прогресс конвертации")
        addLine(meter)
        feedback.lineBreakMode = .byTruncatingTail
        feedback.font = .systemFont(ofSize: 12); feedback.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        start.keyEquivalent = "\r"; start.bezelColor = .controlAccentColor
        addLine(row([feedback, spacer(), openResult, cancel, start]))
        refresh()
    }
    private var currentFormat: AudioFormat { AudioFormat.allCases[max(0, format.indexOfSelectedItem)] }
    private var busy: Bool { token != nil || scanning }
    private func refresh() {
        summary.stringValue = "В очереди: \(rows.count)"
        path.stringValue = output.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? "папка iPod Audio рядом с исходником"
        path.toolTip = output?.path ?? path.stringValue
        switch currentFormat {
        case .alac: detail.stringValue = "16 бит / 44,1 кГц / стерео · параметры CD сохраняются; hi-res приводится к ним."
        case .aac: detail.stringValue = "44,1 кГц / стерео · с потерями, но занимает меньше места."
        case .mp3: detail.stringValue = "44,1 кГц / стерео · с потерями; запасной вариант для старой прошивки."
        }
        for control in [add, clear, choose, cover, skip] as [NSControl] { control.isEnabled = !busy }
        remove.isEnabled = !busy && table.numberOfSelectedRows > 0
        clear.isEnabled = !busy && !rows.isEmpty
        format.isEnabled = !busy; bitrate.isEnabled = !busy && currentFormat != .alac
        reset.isEnabled = !busy && output != nil
        start.isEnabled = !busy && !rows.isEmpty
        cancel.isEnabled = token.map { !$0.isCancelled } ?? false
        openResult.isEnabled = !lastResults.isEmpty
    }
    @objc private func showWindow() {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func settingsChanged() {
        prefs.set(currentFormat.rawValue, forKey: "format")
        prefs.set(bitrates[max(0, bitrate.indexOfSelectedItem)], forKey: "bitrate")
        prefs.set(cover.state == .on, forKey: "cover"); prefs.set(skip.state == .on, forKey: "skip")
        refresh()
    }
    @objc private func addFiles() {
        guard !busy, window.attachedSheet == nil else { return }
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = true
        panel.allowsMultipleSelection = true; panel.resolvesAliases = false; panel.prompt = "Добавить"
        panel.beginSheetModal(for: window) { response in
            if response == .OK { self.enqueue(panel.urls) }
        }
    }
    @objc private func chooseOutput() {
        guard !busy, window.attachedSheet == nil else { return }
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.canCreateDirectories = true; panel.prompt = "Сохранять сюда"; panel.directoryURL = output
        panel.beginSheetModal(for: window) { response in
            if response == .OK, let url = panel.url {
                self.output = url; self.prefs.set(url.path, forKey: "output"); self.refresh()
            }
        }
    }
    @objc private func resetOutput() { output = nil; prefs.removeObject(forKey: "output"); refresh() }
    private func enqueue(_ urls: [URL]) {
        guard !busy else { NSSound.beep(); return }
        scanning = true; feedback.stringValue = "Ищу аудиофайлы…"; refresh()
        DispatchQueue.global(qos: .userInitiated).async {
            let found = Sources.gather(urls)
            DispatchQueue.main.async {
                self.scanning = false
                var known = Set(self.rows.map(\.track.url.path))
                let new = found.tracks.filter { known.insert($0.url.path).inserted }
                self.rows += new.map { Row(track: $0) }
                self.table.reloadData()
                self.feedback.stringValue = new.isEmpty ? "Новых аудиофайлов не найдено." : "Добавлено: \(new.count)"
                if !found.ignored.isEmpty { self.feedback.stringValue += " · Не добавлено: \(found.ignored.count)" }
                self.feedback.toolTip = found.ignored.joined(separator: "\n")
                self.refresh()
            }
        }
    }
    @objc private func removeSelected() {
        guard !busy else { return }
        for index in table.selectedRowIndexes.reversed() { rows.remove(at: index) }
        table.deselectAll(nil); table.reloadData(); refresh()
    }
    @objc private func clearQueue() {
        guard !busy else { return }
        rows.removeAll(); lastResults.removeAll(); meter.doubleValue = 0
        feedback.stringValue = "Добавь аудиофайлы или папку."; feedback.toolTip = nil
        table.reloadData(); refresh()
    }
    @objc private func revealResults() {
        guard let first = lastResults.first else { return }
        if lastResults.allSatisfy({ $0.deletingLastPathComponent() == first.deletingLastPathComponent() }) {
            NSWorkspace.shared.activateFileViewerSelecting([first])
        } else if let output {
            NSWorkspace.shared.open(output)
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([first])
        }
    }
    @objc private func activateRow() {
        let index = table.clickedRow
        guard rows.indices.contains(index) else { return }
        switch rows[index].status {
        case let .done(url): NSWorkspace.shared.activateFileViewerSelecting([url])
        case let .failed(error):
            guard window.attachedSheet == nil else { return }
            let alert = NSAlert(); alert.messageText = rows[index].track.url.lastPathComponent
            alert.informativeText = String(error.prefix(2000)); alert.addButton(withTitle: "Закрыть")
            alert.beginSheetModal(for: window)
        default: break
        }
    }
    @objc private func startBatch() {
        guard !busy, !rows.isEmpty else { return }
        let tools: Toolchain
        do { tools = try Toolchain.locate() }
        catch {
            let alert = NSAlert(error: error); alert.beginSheetModal(for: window)
            return
        }
        let encoder = Converter(tools: tools), stop = StopToken(), tracks = rows.map(\.track), output = output
        let options = Options(format: currentFormat, bitrate: bitrates[max(0, bitrate.indexOfSelectedItem)], cover: cover.state == .on, skipExisting: skip.state == .on)
        token = stop; lastResults.removeAll(); feedback.toolTip = nil
        for i in rows.indices { rows[i].status = .queued }
        meter.doubleValue = 0; table.reloadData(); refresh()
        DispatchQueue.global(qos: .userInitiated).async {
            var succeeded = 0, skipped = 0, failed = 0
            var outputs: [URL] = []
            for (index, track) in tracks.enumerated() {
                if stop.isCancelled { break }
                DispatchQueue.main.async {
                    self.rows[index].status = .running
                    self.feedback.stringValue = "\(index + 1) из \(tracks.count) · \(track.url.lastPathComponent)"
                    self.redraw(index)
                }
                let result: Status
                do {
                    if let url = try encoder.convert(track, to: output, options: options, stop: stop) {
                        result = .done(url); succeeded += 1; outputs.append(url)
                    } else { result = .skipped; skipped += 1 }
                } catch is CancellationError {
                    DispatchQueue.main.async { self.rows[index].status = .queued; self.redraw(index) }
                    break
                } catch { result = .failed(error.localizedDescription); failed += 1 }
                DispatchQueue.main.async {
                    self.rows[index].status = result
                    self.meter.doubleValue = Double(index + 1) / Double(tracks.count)
                    self.redraw(index)
                }
            }
            let results = outputs
            let status = "\(stop.isCancelled ? "Остановлено · " : "")Готово: \(succeeded) · Пропущено: \(skipped) · Ошибок: \(failed)"
            DispatchQueue.main.async {
                self.token = nil; self.lastResults = results
                self.feedback.stringValue = status; self.refresh()
            }
        }
    }
    @objc private func stopBatch() { token?.cancel(); feedback.stringValue = "Останавливаю…"; refresh() }
    private func redraw(_ index: Int) {
        table.reloadData(forRowIndexes: IndexSet(integer: index), columnIndexes: IndexSet(integersIn: 0..<table.numberOfColumns))
    }
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableViewSelectionDidChange(_ notification: Notification) { refresh() }
    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row index: Int) -> NSView? {
        guard rows.indices.contains(index), let column else { return nil }
        let cell = tableView.makeView(withIdentifier: column.identifier, owner: nil) as? NSTableCellView ?? makeCell(column.identifier)
        let row = rows[index]
        if column.identifier.rawValue == "track" {
            let name = row.track.relativeFolders + [row.track.url.lastPathComponent]
            cell.textField?.stringValue = name.joined(separator: " / "); cell.toolTip = row.track.url.path
        } else {
            cell.textField?.stringValue = row.status.text; cell.toolTip = nil
            if case let .failed(error) = row.status { cell.textField?.textColor = .systemRed; cell.toolTip = error }
            else { cell.textField?.textColor = .secondaryLabelColor }
        }
        return cell
    }
    private func makeCell(_ id: NSUserInterfaceItemIdentifier) -> NSTableCellView {
        let cell = NSTableCellView(); cell.identifier = id
        let text = NSTextField(labelWithString: ""); text.lineBreakMode = .byTruncatingMiddle
        text.translatesAutoresizingMaskIntoConstraints = false; cell.addSubview(text); cell.textField = text
        NSLayoutConstraint.activate([
            text.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6), text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
            text.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }
    func tableView(_ tableView: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int, proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
        guard !busy, info.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) else { return [] }
        tableView.setDropRow(-1, dropOperation: .on); return .copy
    }
    func tableView(_ tableView: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        guard !busy, let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty else { return false }
        enqueue(urls); return true
    }
}
