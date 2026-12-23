import CoreGraphics
import Foundation

/// What a hand does besides clicking and typing.
extension ComputerHand {
    // MARK: - Actions - Moving

    /// Brings `element` into view, or moves the scroll area it lies in, or the largest one, by `pages`.
    public func scroll(_ element: Element?, _ direction: ComputerDirection?, pages: Int) throws -> ComputerOutcome {
        guard let direction else {
            // One in view already has nothing to show for it.
            guard let element,
                var revealed = try carryOut(
                    .value, on: element, [Way(.accessibility) { self.screen.reveal(element) }], mayRepeat: { false })
            else {
                throw BrowserBridgeError.scriptError("That control can't be brought into view. Scroll by `direction`.")
            }
            show(.move, on: element)
            (revealed.ok, revealed.note) = (true, nil)
            return revealed
        }
        var area = element ?? largestScrollArea()
        while let current = area, screen.read(current)?.role != "AXScrollArea" { area = screen.parent(of: current) }
        guard let area else { throw BrowserBridgeError.scriptError("\(name) shows nothing that scrolls.") }
        show(.move, on: area)
        let isEnd = direction == .top || direction == .bottom
        return try inOneGo {
            var last = outcome(.accessibility)
            for _ in 0..<(isEnd ? 1 : max(1, pages)) {
                last = try set(area) { self.screen.scroll(area, direction) }
                guard last.ok else { throw BrowserBridgeError.scriptError("It is at the end that way already.") }
            }
            return last
        }
    }

    /// Changes `element` by `change`, which says whether it has.
    private func set(_ element: Element, by change: @escaping () -> Bool) throws -> ComputerOutcome {
        var hasChanged = false
        let before = screen.value(of: element)
        let way = Way(.accessibility) {
            hasChanged = change()
            return true
        }
        let shows = { hasChanged || self.screen.value(of: element) != before }
        guard var outcome = try carryOut(.value, on: element, [way], mayRepeat: { false }, shows: shows) else {
            return refused("the value")
        }
        outcome.ok = outcome.note == nil
        return outcome
    }

    /// The largest in the window the app works in, or in the next that has one.
    private func largestScrollArea() -> Element? {
        ((try? screen.roots()) ?? []).lazy.compactMap(largestScrollArea).first
    }

    private func largestScrollArea(in root: Element) -> Element? {
        var queue = [root]
        var best: (area: CGFloat, element: Element)?
        var visited = 0
        while !queue.isEmpty, visited < 400 {
            let element = queue.removeFirst()
            visited += 1
            guard let reading = screen.read(element), !reading.role.hasPrefix("AXMenu") else { continue }
            let area = reading.frame.map { $0.width * $0.height } ?? 0
            if reading.role == "AXScrollArea" {
                if area > best?.area ?? 0 { best = (area, element) }
            } else {
                queue += reading.children
            }
        }
        return best?.element
    }

    /// Drags from one place to another, which only the pointer can, so the app comes forward for it.
    public func drag(from start: CGPoint, to end: CGPoint, near element: Element?, flags: UInt64) throws
        -> ComputerOutcome
    {
        screen.show(.press, at: CGRect(origin: start, size: .zero))
        let drag = Way(.front, .front) {
            self.screen.show(.move, at: CGRect(origin: end, size: .zero))
            try self.screen.drag(from: start, to: end, flags: flags)
            return true
        }
        return try carryOut(.press, on: element, [drag]) ?? refused("the drag")
    }

    // MARK: - Actions - Values

    /// Gives `element` a value: a slider its number, a checkbox on or off, a pop-up menu one of its items and a field
    /// its text.
    public func set(_ element: Element, to value: String) throws -> ComputerOutcome {
        try refuseSecure(element)
        guard let reading = screen.read(element) else { throw gone }
        if ["AXTextField", "AXTextArea", "AXComboBox"].contains(reading.role) {
            return try type(value, into: element, replaces: true)
        }
        show(.press, on: element)
        guard ["AXPopUpButton", "AXMenuButton"].contains(reading.role) else {
            let outcome = try set(element) { self.screen.set(element, to: value) }
            guard outcome.ok else { throw BrowserBridgeError.scriptError("That control didn't take \(value).") }
            return outcome
        }
        guard screen.press(element) || screen.perform(.showMenu, on: element) else {
            throw BrowserBridgeError.scriptError("That menu didn't open.")
        }
        for _ in 0..<20 {
            screen.pause(0.05)
            let items = (screen.read(element)?.children ?? []).flatMap { screen.read($0)?.children ?? [] }
            guard !items.isEmpty else { continue }
            if let item = items.first(where: { isCalled(value, screen.read($0)?.name) }), screen.press(item) {
                return outcome(.menu)
            }
            let names = items.compactMap { screen.read($0)?.name }.filter { !$0.isEmpty }
            try? screen.send(.escape)
            throw BrowserBridgeError.scriptError("It has no \(value). It offers \(names.joined(separator: ", ")).")
        }
        throw BrowserBridgeError.scriptError("That menu opened and shows no items. Read the tree.")
    }

    /// Selects `text` in `element`, or everything in it or where the keyboard is.
    public func select(_ text: String?, in element: Element?) throws -> ComputerOutcome {
        guard let target = element ?? screen.focused else {
            throw BrowserBridgeError.scriptError("\(name) has the keyboard nowhere. Name a field by `ref`.")
        }
        try refuseSecure(target)
        show(.type, on: target)
        let wanted = text ?? screen.value(of: target)
        if wanted == "" { return outcome(.accessibility) }
        let way = Way(.accessibility) {
            _ = self.screen.focus(target)
            return self.screen.selectText(text, in: target)
        }
        // A web page breaks lines differently in what it holds and what is selected.
        func words(_ text: String?) -> String? { text.map { $0.filter { !$0.isWhitespace } } }
        let isMarked = { self.screen.selectedText(in: target).map { words($0) == words(wanted) } ?? false }
        let marked = try carryOut(.value, on: target, [way], mayRepeat: { false }, shows: isMarked)
        if let marked, marked.ok || text != nil { return marked }
        guard text == nil else {
            throw BrowserBridgeError.scriptError("That text isn't in the control, or it lets no part be selected.")
        }
        return try press(.selectAll, on: target)
    }

    /// Everything `element` says, or what is selected, whole.
    public func text(of element: Element?) throws -> String? {
        try refuseSecure(element ?? screen.focused)
        guard let element else { return screen.focused.flatMap { screen.selectedText(in: $0) } }
        guard let reading = screen.read(element) else { throw gone }
        return reading.value ?? screen.value(of: element) ?? reading.name
    }

    // MARK: - Actions - Menus

    /// The item `path` leads to, by the names the menus show, and what a menu it leads to holds. One name alone is
    /// looked for in every menu.
    public func menuItem(_ path: [String]) throws -> (item: Element?, holds: [String]) {
        guard let bar = screen.menuBar else { throw BrowserBridgeError.scriptError("\(name) has no menus.") }
        var item: Element?
        var items = held(by: bar)
        for (index, wanted) in path.enumerated() {
            var next = items.first { isCalled(wanted, $0.reading.name) }
            if next == nil, index == 0, path.count == 1 { next = deepItem(wanted, in: items) }
            guard let next else {
                let names = items.compactMap(\.reading.name).filter { !$0.isEmpty }.joined(separator: ", ")
                throw BrowserBridgeError.scriptError("There is no menu item \(wanted). There is \(names).")
            }
            item = next.element
            items = held(by: next.element)
        }
        return (item, items.map { line($0.reading, $0.element) }.filter { !$0.isEmpty })
    }

    /// Chooses the item `path` leads to, or lists the menu there.
    public func choose(_ path: [String]) throws -> (outcome: ComputerOutcome, holds: [String]) {
        let (item, holds) = try menuItem(path)
        guard let item, holds.isEmpty else { return (outcome(.menu), holds) }
        let isOn = { self.screen.read(item)?.isEnabled == true }
        let press = Way(.menu) { isOn() && self.screen.press(item) }
        // Most apps say which items are on for text only when active, and some only with the menu open.
        let pressAwake = Way(.menu, .awake) { isOn() && self.screen.press(item) }
        let open = Way(.front, .front) {
            for menu in self.menus(above: item) {
                _ = self.screen.press(menu)
                self.screen.pause(0.12)
            }
            if isOn(), self.screen.press(item) { return true }
            try self.screen.send(.escape)
            return false
        }
        guard let chosen = try carryOut(.menu, on: nil, [press, pressAwake, open], mayRepeat: { false }) else {
            throw BrowserBridgeError.scriptError("\(path.last ?? "") can't be chosen now.")
        }
        return (chosen, [])
    }

    /// The menu bar's item and the submenus `item` lies in, from the top.
    private func menus(above item: Element) -> [Element] {
        var menus: [Element] = []
        var next = screen.parent(of: item)
        while let current = next, let role = screen.read(current)?.role, role.hasPrefix("AXMenu"), role != "AXMenuBar" {
            if role != "AXMenu" { menus.insert(current, at: 0) }
            next = screen.parent(of: current)
        }
        return menus
    }

    private func held(by element: Element) -> [(element: Element, reading: ComputerReading<Element>)] {
        let children = screen.read(element)?.children ?? []
        // An item with a submenu holds one menu, and that the items.
        let menu = children.count == 1 ? children.first.flatMap { screen.read($0) } : nil
        return (menu?.role == "AXMenu" ? menu?.children ?? [] : children)
            .compactMap { child in screen.read(child).map { (child, $0) } }
    }

    private func deepItem(
        _ wanted: String, in items: [(element: Element, reading: ComputerReading<Element>)]
    ) -> (element: Element, reading: ComputerReading<Element>)? {
        var queue = items
        while !queue.isEmpty {
            let next = queue.removeFirst()
            if isCalled(wanted, next.reading.name) { return next }
            if !next.reading.children.isEmpty { queue += held(by: next.element) }
        }
        return nil
    }

    private func line(_ reading: ComputerReading<Element>, _ element: Element) -> String {
        guard let name = reading.name, !name.isEmpty else { return "" }
        return name + (reading.children.isEmpty ? "" : " >") + (reading.isEnabled ? "" : " (off)")
    }

    /// Whether a person would say `name` is `wanted`: an ellipsis and capitals make no difference.
    private func isCalled(_ wanted: String, _ name: String?) -> Bool {
        func plain(_ text: String) -> String {
            text.replacingOccurrences(of: "...", with: "").replacingOccurrences(of: "…", with: "")
                .trimmingCharacters(in: .whitespaces).lowercased()
        }
        return name.map(plain) == plain(wanted)
    }

    /// What choosing the item at `path` presses, and whether that pays.
    public func weigh(choosing path: [String]) -> (names: [String], pays: Bool) {
        guard let found = try? menuItem(path), found.holds.isEmpty else { return ([], false) }
        return weigh(clicking: found.item)
    }

    private var gone: BrowserBridgeError { .scriptError("That control is no longer on screen. Read the tree again.") }
}
