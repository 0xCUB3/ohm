import CoreGraphics
import Foundation

/// What a window's outline needs from one accessibility element.
public struct ComputerElementReading<Element> {
    // MARK: - Variables

    public let role: String
    public let name: String?
    public let value: String?
    public let enabled: Bool?
    public let isSecure: Bool
    public let frame: CGRect?
    public let children: [Element]
    public let hiddenRows: Int

    /// Whether it only holds other controls, so the outline shows those in its place.
    var isWrapper: Bool {
        ["AXGroup", "AXSplitGroup", "AXUnknown"].contains(role) && !isSecure && name == nil && value == nil
    }

    // MARK: - Initializers

    public init(
        role: String, name: String? = nil, value: String? = nil, enabled: Bool? = nil, isSecure: Bool = false,
        frame: CGRect? = nil, children: [Element] = [], hiddenRows: Int = 0
    ) {
        self.role = role
        self.name = name
        self.value = value
        self.enabled = enabled
        self.isSecure = isSecure
        self.frame = frame
        self.children = children
        self.hiddenRows = hiddenRows
    }

    // MARK: - Actions

    /// Whether an app nested this control in `outer` to say the same thing twice.
    func repeats(_ outer: Self) -> Bool {
        ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField", "AXButton", "AXGroup", "AXStaticText"]
            .contains(role) && role == outer.role && name != nil && name == outer.name && !isSecure && !outer.isSecure
    }
}

/// How far a walk of a window goes before it answers with what it has.
public struct ComputerOutlineLimits: Sendable {
    // MARK: - Static Variables

    /// Enough of a window to see what is in it.
    public static let look = Self(nodes: 400, visits: 3_000, children: 80, duration: .milliseconds(800))
    /// Enough to find something named, wherever it is.
    public static let search = Self(nodes: 4_000, visits: 12_000, children: 400, duration: .milliseconds(2_500))
    static let depth = 24
    /// Counts the wrappers left out too.
    static let physicalDepth = 80

    // MARK: - Variables

    let nodes: Int
    let visits: Int
    public let children: Int
    let duration: Duration

    // MARK: - Initializers

    public init(nodes: Int, visits: Int, children: Int, duration: Duration) {
        (self.nodes, self.visits, self.children, self.duration) = (nodes, visits, children, duration)
    }
}

/// Reads a window's controls level by level, a turn for each pane, so a long sidebar can't use up what the others need.
public struct ComputerOutlineWalk<Element> {
    // MARK: - Types

    private struct Entry {
        let element: Element
        let reading: ComputerElementReading<Element>
        let depth: Int
        let physicalDepth: Int
        /// The nearest one above that isn't a wrapper.
        let holder: Int?
        var children: [Int] = []
        var isShown: Bool
        let isFocused: Bool
        /// The one shown of controls that repeat each other.
        var shownAs: Int
    }

    private struct Pane {
        var waiting: [(element: Element, parent: Int?)]
        var next = 0
    }

    // MARK: - Variables

    public private(set) var nodes: [ComputerNode] = []
    /// The element of each node.
    public private(set) var elements: [Element] = []
    public private(set) var isTruncated = false
    /// A page that hasn't told Accessibility what it holds yet.
    public private(set) var hasEmptyPage = false

    private var entries: [Entry] = []

    // MARK: - Initializers

    public init(
        of root: Element, limits: ComputerOutlineLimits = .look,
        read: (Element) -> ComputerElementReading<Element>?,
        isFocused: (Element) -> Bool = { _ in false },
        isEditable: (Element) -> Bool = { _ in false }
    ) {
        let deadline = ContinuousClock.now + limits.duration
        var panes = [Pane(waiting: [(root, nil)])]
        var shown = 0
        var visits = 0
        var turn = 0
        while let index = Self.nextPane(in: panes, from: turn) {
            guard shown < limits.nodes, visits < limits.visits, ContinuousClock.now < deadline else {
                isTruncated = true
                break
            }
            turn = index + 1
            visits += 1
            let (element, parent) = panes[index].waiting[panes[index].next]
            panes[index].next += 1
            guard let reading = read(element) else { continue }
            let entry = add(element, reading, under: parent, isFocused: isFocused(element), isEditable: isEditable)
            shown += entry.shownChange
            if reading.role == "AXWebArea", reading.children.isEmpty { hasEmptyPage = true }
            guard !reading.children.isEmpty else { continue }
            let added = entries[entry.index]
            guard added.depth < ComputerOutlineLimits.depth, added.physicalDepth < ComputerOutlineLimits.physicalDepth
            else {
                isTruncated = true
                continue
            }
            if reading.children.count > limits.children { isTruncated = true }
            let children = reading.children.prefix(limits.children).map { (element: $0, parent: Int?(entry.index)) }
            if reading.role == "AXSplitGroup" {
                panes += children.map { Pane(waiting: [$0]) }
            } else {
                panes[index].waiting += children
            }
        }
        if !entries.isEmpty { list(0, depth: 0, path: []) }
        entries = []
    }

    // MARK: - Actions

    private static func nextPane(in panes: [Pane], from turn: Int) -> Int? {
        (0..<panes.count).lazy.map { (turn + $0) % panes.count }.first { panes[$0].next < panes[$0].waiting.count }
    }

    private mutating func add(
        _ element: Element, _ reading: ComputerElementReading<Element>, under parent: Int?, isFocused: Bool,
        isEditable: (Element) -> Bool
    ) -> (index: Int, shownChange: Int) {
        let index = entries.count
        let above = parent.map { entries[$0] }
        let holder = parent.flatMap { entries[$0].reading.isWrapper ? entries[$0].holder : $0 }
        let isShown = isFocused || !reading.isWrapper
        entries.append(
            Entry(
                element: element, reading: reading, depth: (above?.depth ?? -1) + (isShown ? 1 : 0),
                physicalDepth: (above?.physicalDepth ?? -1) + 1, holder: holder, isShown: isShown,
                isFocused: isFocused, shownAs: index))
        if let parent { entries[parent].children.append(index) }
        guard isShown, let holder, reading.repeats(entries[holder].reading) else { return (index, isShown ? 1 : 0) }
        // The one that takes the keyboard or can be typed in stands for them all.
        let outer = entries[holder].shownAs
        let isBetter =
            isFocused || (!entries[outer].isFocused && isEditable(element) && reading.enabled != false)
        entries[isBetter ? outer : index].isShown = false
        entries[index].shownAs = isBetter ? index : outer
        return (index, 0)
    }

    /// Lists the shown ones in reading order.
    private mutating func list(_ index: Int, depth: Int, path: [String]) {
        let entry = entries[index]
        var (depth, path) = (depth, path)
        if entry.isShown {
            let reading = entry.reading
            nodes.append(
                ComputerNode(
                    ref: "", depth: depth, role: reading.role, name: reading.name, value: reading.value,
                    enabled: reading.enabled, focused: entry.isFocused ? true : nil,
                    secure: reading.isSecure ? true : nil, bounds: reading.frame.map(ComputerBounds.init),
                    parentPath: Array(path.suffix(4)), hiddenRows: reading.hiddenRows > 0 ? reading.hiddenRows : nil))
            elements.append(entry.element)
            depth += 1
            path.append(reading.name.map { "\(reading.role):\($0.prefix(32))" } ?? reading.role)
        }
        for child in entry.children { list(child, depth: depth, path: path) }
    }
}
