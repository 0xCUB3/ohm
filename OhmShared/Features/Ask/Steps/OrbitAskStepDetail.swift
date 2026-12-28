import OhmCore
import SwiftUI

/// What a step ran, changed or found, below its row: a command with what it printed, a diff, a file, a plan or links.
struct OrbitAskStepDetail: View {
    // MARK: - Variables

    let step: BrowserAskStep
    /// Nil when only why it failed is known.
    let work: AgentStepWork?
    let picture: String?
    let actions: OrbitAskStepActions

    @ScaledMetric(relativeTo: .footnote) private var size = OrbitAskStepMetrics.codeSize

    private var isFile: Bool { work?.firstLine != nil }

    // MARK: - Body

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let picture {
                OrbitAskPictureView(
                    name: step.pictureName(in: actions.folder) ?? "", source: picture, tallest: 260)
            }
            if let work {
                if let command = work.command { commandCard(command, work) }
                ForEach(work.changes, id: \.path) { change in changeCard(change) }
                if !work.plan.isEmpty { plan(work.plan) }
                if !work.links.isEmpty { links(work.links) }
                if work.command == nil, isFile, let output = work.output { fileCard(output, work) }
                if work.command == nil, !isFile, work.input != nil || work.output != nil { toolCard(work) }
            }
            if let failure = step.failure, work?.output == nil {
                Text(verbatim: failure)
                    .font(.orbitAsk(12.5, iOS: .footnote))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .padding(.leading, OrbitAskStepMetrics.iconWidth + 6)
            } else if work == nil, picture == nil {
                // Its Mac is away, or ran it before Ohm kept this.
                Text("Details aren’t available right now")
                    .font(.orbitAsk(12.5, iOS: .footnote))
                    .foregroundStyle(.tertiary)
                    .padding(.leading, OrbitAskStepMetrics.iconWidth + 6)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Actions - Cards

    private func commandCard(_ command: String, _ work: AgentStepWork) -> some View {
        OrbitAskTextCard {
            HStack(alignment: .top, spacing: 8) {
                Text(verbatim: "$")
                    .font(.system(size: size, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .frame(height: (size * 1.5).rounded())
                    .accessibilityHidden(true)
                OrbitAskFoldingText(
                    parts: OrbitCodeText.code(command, in: .named("sh"), size: size),
                    lineHeight: (size * 1.5).rounded())
                if let code = work.exitCode, code != 0 {
                    Text("exit \(code)")
                        .font(.system(size: size, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(height: (size * 1.5).rounded())
                }
                OrbitCopyButton(text: command)
            }
            .padding(.leading, 12)
            .padding(.trailing, 6)
            .padding(.vertical, 6)
        } content: {
            if let output = work.output, output.contains(where: { !$0.isWhitespace }) {
                printed(output, work)
            } else if !step.isActive {
                Text("No output")
                    .font(.system(size: size))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
            }
        }
    }

    private func printed(_ output: String, _ work: AgentStepWork) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if work.isOutputCut {
                Text("Earlier output not shown")
                    .font(.system(size: size))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 12)
                    .padding(.top, 7)
            }
            OrbitAskScrollingText(parts: OrbitCodeText.output(output, size: size), followsEnd: true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Output")
    }

    private func changeCard(_ change: AgentFileChange) -> some View {
        OrbitAskTextCard {
            HStack(spacing: 8) {
                fileName(change.path)
                switch change.kind {
                case .added: Text("New").foregroundStyle(.tertiary)
                case .deleted: Text("Deleted").foregroundStyle(.tertiary)
                case .changed: EmptyView()
                }
                Spacer(minLength: 8)
                OrbitAskLineCounts(lines: .init(added: change.additions, removed: change.deletions))
                OrbitCopyButton(text: change.patch)
            }
            .font(.orbitAsk(11.5, iOS: .caption))
            .padding(.leading, 12)
            .padding(.trailing, 6)
            .padding(.vertical, 6)
        } content: {
            if !change.patch.isEmpty {
                OrbitAskScrollingText(parts: OrbitCodeText.diff(change, size: size), hasMargins: true)
            }
        }
    }

    private func fileCard(_ text: String, _ work: AgentStepWork) -> some View {
        let path = step.detail ?? ""
        let first = work.firstLine ?? 1
        let last = first + max(0, text.split(separator: "\n", omittingEmptySubsequences: false).count - 1)
        return OrbitAskTextCard {
            HStack(spacing: 8) {
                fileName(path)
                Spacer(minLength: 8)
                Text(first == last ? "Line \(first)" : "Lines \(first)–\(last)")
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
                OrbitCopyButton(text: text)
            }
            .font(.orbitAsk(11.5, iOS: .caption))
            .padding(.leading, 12)
            .padding(.trailing, 6)
            .padding(.vertical, 6)
        } content: {
            OrbitAskScrollingText(
                parts: OrbitCodeText.code(text, in: .ofFile(path), size: size, firstLine: first), hasMargins: true)
        }
    }

    private func toolCard(_ work: AgentStepWork) -> some View {
        OrbitAskTextCard {
            if let input = work.input {
                // Other agents are asked in words.
                let isScript = step.toolName.hasSuffix("evaluate") || step.toolName.hasSuffix("repl")
                let isJSON = input.first == "{" || input.first == "["
                OrbitAskFoldingText(
                    parts: OrbitCodeText.code(input, in: .named(isJSON ? "json" : isScript ? "js" : nil), size: size),
                    lineHeight: (size * 1.5).rounded(), lines: 8
                )
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
            }
        } content: {
            if let output = work.output, !output.isEmpty {
                let isJSON = output.first == "{" || output.first == "["
                OrbitAskScrollingText(
                    parts: isJSON
                        ? OrbitCodeText.code(output, in: .named("json"), size: size)
                        : OrbitCodeText.output(output, size: size))
            }
        }
    }

    private func fileName(_ path: String) -> some View {
        Text(verbatim: actions.name(ofFile: path))
            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .help(path)
    }

    // MARK: - Actions - Lists

    private func plan(_ tasks: [AgentStepWork.Task]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(tasks.enumerated()), id: \.offset) { _, task in
                Label {
                    Text(BrowserAskRichParagraph.inlineMarkdown(task.text))
                        .strikethrough(task.state == .done, color: .secondary)
                        .foregroundStyle(task.state == .active ? .primary : .secondary)
                } icon: {
                    Image(
                        systemName: task.state == .done
                            ? "checkmark.circle.fill" : task.state == .active ? "circle.dotted" : "circle"
                    )
                    .foregroundStyle(task.state == .waiting ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.tint))
                    .accessibilityLabel(task.state == .done ? "Done" : task.state == .active ? "In Progress" : "To Do")
                }
            }
        }
        .font(OrbitAskStepMetrics.font)
        .padding(.leading, OrbitAskStepMetrics.iconWidth + 6)
    }

    private func links(_ links: [AgentStepWork.Link]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(links.enumerated()), id: \.offset) { _, link in
                Button {
                    if let url = URL(string: link.address), ["http", "https"].contains(url.scheme) {
                        actions.openLink(url)
                    }
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: link.title).foregroundStyle(.primary).lineLimit(1)
                            Text(verbatim: link.excerpt ?? URL(string: link.address)?.host() ?? link.address)
                                .font(.orbitAsk(12, iOS: .caption))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(link.address)
            }
        }
        .font(OrbitAskStepMetrics.font)
        .padding(.leading, OrbitAskStepMetrics.iconWidth + 6)
    }
}

/// Text that shows its first lines, and the rest when asked.
private struct OrbitAskFoldingText: View {
    // MARK: - Variables

    let parts: [NSAttributedString]
    let lineHeight: CGFloat
    var lines = 4

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isOpen = false
    @State private var height: CGFloat = 0

    private var folded: CGFloat { lineHeight * CGFloat(lines) }
    private var isLong: Bool { height > folded + 1 }

    // MARK: - Body

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            OrbitAskText(parts: parts)
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { height = $0 }
                .frame(height: isLong && !isOpen ? folded : nil, alignment: .top)
                .clipped()
            if isLong {
                Button(isOpen ? "Show Less" : "Show More") {
                    withAnimation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion)) { isOpen.toggle() }
                }
                .buttonStyle(.plain)
                .font(.orbitAsk(11.5, weight: .medium, iOS: .caption))
                .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
