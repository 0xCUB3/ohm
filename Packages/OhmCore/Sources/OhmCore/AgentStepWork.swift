import Foundation

/// What one step of an agent ran, changed or found, as the person can open it in the chat. An agent tells it in
/// parts, which `merge` puts together.
public struct AgentStepWork: Codable, Hashable, Sendable {
    // MARK: - Static Variables

    /// How much output a step keeps, of which the end says the most.
    private static let outputLimit = 400_000

    // MARK: - Types

    /// One thing a plan says to do.
    public struct Task: Codable, Hashable, Sendable {
        public enum State: String, Codable, Hashable, Sendable { case waiting, active, done }

        public let text: String
        public let state: State

        public init(text: String, state: State) {
            self.text = text
            self.state = state
        }
    }

    /// The page a step worked in.
    public struct Page: Codable, Hashable, Sendable {
        public var title: String?
        public var address: String?
        public var tabID: UUID?

        public init(title: String? = nil, address: String? = nil, tabID: UUID? = nil) {
            self.title = title
            self.address = address
            self.tabID = tabID
        }
    }

    /// One thing a search found.
    public struct Link: Codable, Hashable, Sendable {
        public let title: String
        public let address: String
        public let excerpt: String?

        public init(title: String, address: String, excerpt: String? = nil) {
            self.title = title
            self.address = address
            self.excerpt = excerpt
        }
    }

    // MARK: - Variables

    /// The command, as a person would type it.
    public var command: String?
    /// What another tool was given: a script, a request or its arguments as JSON.
    public var input: String?
    public private(set) var output: String?
    /// Whether `output` lost its beginning.
    public private(set) var isOutputCut = false
    /// The number of the file line `output` starts with, when it is part of a file.
    public var firstLine: Int?
    public var exitCode: Int?
    public var changes: [AgentFileChange] = []
    public var plan: [Task] = []
    public var links: [Link] = []
    public var page: Page?

    /// Whether there is nothing in it to open; a page is gone to instead.
    public var isEmpty: Bool {
        var rest = self
        rest.page = nil
        rest.exitCode = nil
        return rest == AgentStepWork()
    }

    // MARK: - Initializers

    public init(
        command: String? = nil, input: String? = nil, output: String? = nil, firstLine: Int? = nil,
        exitCode: Int? = nil, changes: [AgentFileChange] = [], plan: [Task] = [], links: [Link] = [], page: Page? = nil
    ) {
        self.command = command
        self.input = input
        self.firstLine = firstLine
        self.exitCode = exitCode
        self.changes = changes
        self.plan = plan
        self.links = links
        self.page = page
        if let output { append(output: output) }
    }

    // MARK: - Actions

    /// Takes what `newer` knows, and keeps the rest.
    public mutating func merge(_ newer: AgentStepWork) {
        command = newer.command ?? command
        input = newer.input ?? input
        firstLine = newer.firstLine ?? firstLine
        exitCode = newer.exitCode ?? exitCode
        if newer.output != nil { (output, isOutputCut) = (newer.output, newer.isOutputCut) }
        if !newer.changes.isEmpty { changes = newer.changes }
        if !newer.plan.isEmpty { plan = newer.plan }
        if !newer.links.isEmpty { links = newer.links }
        if let newest = newer.page {
            page = Page(
                title: newest.title ?? page?.title, address: newest.address ?? page?.address,
                tabID: newest.tabID ?? page?.tabID)
        }
    }

    /// Adds what a command printed since. Past the limit the oldest lines go, a good part at a time.
    public mutating func append(output chunk: String) {
        var text = (output ?? "") + chunk
        if text.utf8.count > Self.outputLimit {
            let kept = text.utf8.suffix(Self.outputLimit * 3 / 4)
            let start = kept.firstIndex(of: UInt8(ascii: "\n")).map { kept.index(after: $0) } ?? kept.startIndex
            text = String(decoding: kept[start...], as: UTF8.self)
            isOutputCut = true
        }
        output = text
    }
}
