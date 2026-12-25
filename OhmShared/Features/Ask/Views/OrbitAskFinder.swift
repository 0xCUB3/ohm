import Observation
import SwiftUI

/// Find in Chat: the words the person looks for, every place they are in, and the one shown now.
@MainActor
@Observable
final class OrbitAskFinder {
    // MARK: - Types

    struct Place: Hashable {
        let turnID: UUID
        /// Which of its turn's places it is, those in the prompt first.
        let index: Int
    }

    // MARK: - Variables

    var isShown = false
    var words = ""
    private(set) var places: [Place] = []
    private(set) var position = 0
    @ObservationIgnored private var searchedWords = ""
    @ObservationIgnored private var pendingLook: Task<Void, Never>?

    var place: Place? { places.indices.contains(position) ? places[position] : nil }

    // MARK: - Actions

    /// Looks through `turns` again, staying at the place shown while it is still there.
    func look(in turns: [BrowserAskTurn], links: (BrowserAskTurn) -> OrbitAskLinks?) {
        cancelPendingLook()
        let shown = place
        searchedWords = words.isEmpty || !isShown ? "" : words
        places =
            searchedWords.isEmpty
            ? []
            : turns.flatMap { turn in
                let reply = OrbitAskMarkdown.pieces(of: turn.reply, about: turn.citedPage)
                let texts = [turn.displayPrompt] + Self.texts(in: reply, links: links(turn))
                let count = texts.reduce(0) { $0 + OrbitAskTextView.places(of: searchedWords, in: $1).count }
                return (0..<count).map { Place(turnID: turn.id, index: $0) }
            }
        // A new search starts at the newest place, where the person is reading.
        position = shown.flatMap(places.firstIndex) ?? max(0, places.count - 1)
    }

    /// Debounces repeated `words` updates so typing over long chats stays responsive.
    func scheduleLook(
        in turns: [BrowserAskTurn], links: @escaping @MainActor (BrowserAskTurn) -> OrbitAskLinks?
    ) {
        pendingLook?.cancel()
        pendingLook = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled, let self else { return }
            self.pendingLook = nil
            self.look(in: turns, links: links)
        }
    }

    func cancelPendingLook() {
        pendingLook?.cancel()
        pendingLook = nil
    }

    func move(by step: Int) {
        guard !places.isEmpty else { return }
        position = (position + step + places.count) % places.count
    }

    func close() {
        cancelPendingLook()
        isShown = false
        words = ""
        searchedWords = ""
        places = []
    }

    /// What `turn` marks.
    func found(in turn: BrowserAskTurn) -> OrbitAskFound {
        guard isShown, !searchedWords.isEmpty else { return OrbitAskFound() }
        return OrbitAskFound(words: searchedWords, current: place?.turnID == turn.id ? place?.index : nil)
    }

    /// The texts `pieces` of a reply are set as, in order.
    static func texts(in pieces: [OrbitAskMarkdown.Piece], links: OrbitAskLinks?) -> [String] {
        let prose = OrbitAskProse(metrics: OrbitAskTextMetrics(size: 14), colorScheme: .light, links: links)
        return pieces.flatMap { piece -> [String] in
            guard case .blocks(let blocks) = piece else { return [] }
            return prose.sections(of: blocks).flatMap(prose.findable)
        }
    }
}

extension OrbitAskFound {
    /// What a text marks that comes after `count` places of its reply.
    func after(_ count: Int) -> OrbitAskFound { OrbitAskFound(words: words, current: current.map { $0 - count }) }
}

extension EnvironmentValues {
    /// What the replies below mark for Find in Chat.
    @Entry var orbitAskFound = OrbitAskFound()
}

/// The field Find in Chat types in, over the chat's corner as Safari's is over a page's.
struct OrbitAskFindBar: View {
    // MARK: - Variables

    @Bindable var finder: OrbitAskFinder

    @FocusState private var isFocused: Bool

    // MARK: - Body

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Find in Chat", text: $finder.words)
                .textFieldStyle(.plain)
                .focused($isFocused)
                .frame(minWidth: 120, maxWidth: 170)
                .onSubmit { finder.move(by: -1) }
                .onKeyPress(.return, phases: .down) { press in
                    guard press.modifiers.contains(.shift) else { return .ignored }
                    finder.move(by: 1)
                    return .handled
                }
            if !finder.words.isEmpty {
                Text(verbatim: finder.places.isEmpty ? "0" : "\(finder.position + 1)/\(finder.places.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Button("Previous", systemImage: "chevron.up") { finder.move(by: -1) }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(finder.places.isEmpty)
            Button("Next", systemImage: "chevron.down") { finder.move(by: 1) }
                .keyboardShortcut("g")
                .disabled(finder.places.isEmpty)
            Button("Done", systemImage: "xmark", action: finder.close)
                .keyboardShortcut(.cancelAction)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .padding(.horizontal, 12)
        .frame(height: OrbitAskStepMetrics.rowHeight + 10)
        #if os(macOS)
            .orbitGlassSurface(in: Capsule(), interactive: true)
        #else
            .glassEffect(.regular.interactive(), in: .capsule)
        #endif
        // The field is there to focus only once it is laid out. Asked sooner, the system takes another field.
        .task {
            try? await Task.sleep(for: .milliseconds(50))
            isFocused = true
        }
        .accessibilityIdentifier("orbit-ask-find")
    }
}

/// Opens Find in Chat with ⌘F, and looks again as the words or the chat change.
struct OrbitAskFinding: ViewModifier {
    // MARK: - Variables

    let finder: OrbitAskFinder
    let thread: BrowserAskThread
    let ask: AskSessionStore
    /// Whether ⌘F means this chat, rather than the page beside it.
    var isEnabled = true

    // MARK: - Body

    func body(content: Content) -> some View {
        content
            .background {
                Button("Find in Chat") { finder.isShown = true }
                    .keyboardShortcut("f")
                    .disabled(!isEnabled || thread.turns.isEmpty)
                    .opacity(0)
                    .accessibilityHidden(true)
            }
            .onChange(of: finder.words) { _, words in
                if words.isEmpty || !finder.isShown {
                    finder.look(in: thread.turns) { ask.links(of: $0, in: thread) }
                } else {
                    finder.scheduleLook(in: thread.turns) { ask.links(of: $0, in: thread) }
                }
            }
            .onChange(of: finder.isShown) {
                finder.look(in: thread.turns) { ask.links(of: $0, in: thread) }
            }
            .onChange(of: thread.turns.count) {
                finder.look(in: thread.turns) { ask.links(of: $0, in: thread) }
            }
            .onChange(of: thread.turns.last?.state.isRunning == true) {
                finder.look(in: thread.turns) { ask.links(of: $0, in: thread) }
            }
            .onDisappear { finder.cancelPendingLook() }
    }
}
