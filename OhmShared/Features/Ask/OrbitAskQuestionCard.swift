import OhmCore
import SwiftUI

/// Self-contained native Liquid Glass question card shared by Mac, iPhone, and iPad.
struct OrbitAskQuestionCard: View {
    // MARK: - Static Variables

    private static let rowInset: CGFloat = 8
    #if os(macOS)
        private static let cornerRadius: CGFloat = 16
        private static let rowHeight: CGFloat = 32
        private static let stepHeight: CGFloat = 20
        private static let buttonLabelHeight: CGFloat? = nil
    #else
        private static let cornerRadius: CGFloat = 24
        private static let rowHeight: CGFloat = 44
        private static let stepHeight: CGFloat = 44
        private static let buttonLabelHeight: CGFloat? = 30
    #endif

    // MARK: - Variables

    let request: UserQuestionRequest
    var delivery: AskAnswerDelivery?
    var maxContentHeight: CGFloat = 340
    let onSubmit: ([UserQuestionAnswer]) -> Void
    let onCancel: () -> Void

    @Environment(\.ohmAccent) private var ohmAccent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var isWritingFocused: Bool
    @State private var position = 0
    @State private var picked: [Int: Set<Int>] = [:]
    @State private var words: [Int: String] = [:]
    @State private var writing: Set<Int> = []

    private var questions: [UserQuestionItem] { request.questions }
    private var current: UserQuestionItem { questions[position] }
    private var isSending: Bool { delivery == .sending }
    private var hasSteps: Bool { questions.count > 1 }
    private var isWriting: Bool { current.options.isEmpty || writing.contains(position) }
    private var otherRow: Int? { current.allowsOther && !current.options.isEmpty ? current.options.count : nil }
    private var motion: Animation? { OhmMotion.resolved(OhmMotion.micro, reduceMotion: reduceMotion) }
    private var nextOpen: Int? {
        (position + 1..<position + questions.count).map { $0 % questions.count }.first { !isAnswered($0) }
    }

    // MARK: - Body

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if hasSteps || current.header != nil { header }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text(verbatim: current.question).font(.body.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        .padding(.horizontal, Self.rowInset)
                        .accessibilityAddTraits(.isHeader)
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(current.options.indices, id: \.self) { index in row(index, current.options[index]) }
                        if let other = otherRow { row(other, nil) }
                    }
                    if isWriting {
                        TextField("Write your own answer…", text: currentWords)
                            .textFieldStyle(.roundedBorder)
                            .focused($isWritingFocused)
                            .onSubmit(advance)
                            .submitLabel(nextOpen == nil ? .send : .next)
                            .padding(.horizontal, Self.rowInset).padding(.bottom, 3)
                            .transition(reduceMotion ? .opacity : OhmMotion.inPlaceTransition)
                            .accessibilityIdentifier("orbit-ask-question-field")
                    }
                }
                .id(position)
                .frame(maxWidth: .infinity, alignment: .leading)
                .disabled(isSending)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: maxContentHeight)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, -Self.rowInset)
            if delivery == .failed {
                Label("Could not send your answer. Try again.", systemImage: "exclamationmark.triangle")
                    .font(.subheadline).foregroundStyle(OhmStatusTone.danger.color)
            }
            footer
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(Surface(shape: RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)))
        .animation(motion, value: position)
        .animation(motion, value: isWriting)
        .animation(motion, value: delivery)
        .onKeyPress(phases: .down, action: handleKey)
        #if os(iOS)
            .sensoryFeedback(.selection, trigger: picked)
        #endif
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("orbit-ask-question")
    }

    // MARK: - Subviews

    private var header: some View {
        HStack(spacing: 8) {
            if let header = current.header {
                Text(verbatim: header).font(.caption.weight(.medium)).foregroundStyle(ohmAccent).lineLimit(1)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(ohmAccent.opacity(0.12), in: .capsule)
            }
            Spacer(minLength: 4)
            if hasSteps {
                HStack(spacing: 8) {
                    HStack(spacing: 4) {
                        ForEach(questions.indices, id: \.self) { index in
                            let isShown = index == position
                            Button {
                                position = index
                            } label: {
                                Capsule()
                                    .fill(
                                        isShown
                                            ? AnyShapeStyle(ohmAccent)
                                            : isAnswered(index)
                                                ? AnyShapeStyle(ohmAccent.opacity(0.4)) : AnyShapeStyle(.fill.secondary)
                                    )
                                    .frame(width: isShown ? 20 : 12, height: 5)
                                    .frame(height: Self.stepHeight).contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .help(questions[index].header ?? questions[index].question)
                            .accessibilityLabel("Question \(index + 1) of \(questions.count)")
                        }
                    }
                    Text(verbatim: "\(position + 1) / \(questions.count)")
                        .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary).accessibilityHidden(true)
                    HStack(spacing: 0) {
                        stepButton("Previous Question", systemImage: "chevron.left", to: position - 1)
                        stepButton("Next Question", systemImage: "chevron.right", to: position + 1)
                    }
                }
                .fixedSize()
                .disabled(isSending)
            }
        }
        .frame(minHeight: Self.stepHeight)
    }

    private func stepButton(_ title: LocalizedStringKey, systemImage: String, to index: Int) -> some View {
        Button(title, systemImage: systemImage) { position = index }
            .labelStyle(.iconOnly).font(.subheadline.weight(.semibold))
            .buttonStyle(.borderless)
            .frame(minWidth: Self.stepHeight, minHeight: Self.stepHeight).contentShape(.rect)
            .disabled(!questions.indices.contains(index))
            .help(title)
    }

    private func row(_ index: Int, _ option: UserQuestionOption?) -> some View {
        let isPicked = index == otherRow ? isWriting : picked[position, default: []].contains(index)
        return Button {
            pick(index)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                #if os(macOS)
                    Text(verbatim: "\(index + 1)")
                        .font(.caption.weight(.medium).monospaced()).foregroundStyle(.secondary)
                        .frame(width: 20, height: 18)
                        .background(.fill.tertiary, in: .rect(cornerRadius: 5, style: .continuous))
                        .accessibilityHidden(true)
                #endif
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(verbatim: option?.title ?? String(localized: "Something else…"))
                            .foregroundStyle(option == nil && !isPicked ? .secondary : .primary)
                        if option?.isRecommended == true {
                            Text("Recommended").font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(.fill.tertiary, in: .capsule).fixedSize()
                        }
                    }
                    if let description = option?.description {
                        Text(verbatim: description).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Image(
                    systemName: current.isMultiSelect
                        ? (isPicked ? "checkmark.square.fill" : "square")
                        : (isPicked ? "checkmark.circle.fill" : "circle")
                )
                .foregroundStyle(isPicked ? AnyShapeStyle(ohmAccent) : AnyShapeStyle(.tertiary))
                .contentTransition(.symbolEffect(.replace))
            }
            .multilineTextAlignment(.leading)
            .padding(.horizontal, Self.rowInset).padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: Self.rowHeight, alignment: .leading)
        }
        .buttonStyle(RowStyle(isPicked: isPicked))
        .simultaneousGesture(
            TapGesture(count: 2).onEnded {
                if !current.isMultiSelect, nextOpen == nil, isAnswered(position) { advance() }
            }
        )
        .accessibilityAddTraits(isPicked ? .isSelected : [])
        .accessibilityIdentifier("orbit-ask-question-option-\(index + 1)")
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if position > 0 {
                footerButton("Back") { position -= 1 }.accessibilityIdentifier("orbit-ask-question-back")
            }
            if isSending {
                OrbitQuietProgressRing(size: 12)
                Text("Sending…").font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            footerButton("Cancel", action: onCancel).accessibilityIdentifier("orbit-ask-question-cancel")
            footerButton(nextOpen == nil ? "Submit" : "Next", action: advance)
                .buttonStyle(.borderedProminent).disabled(!isAnswered(position))
                .accessibilityIdentifier("orbit-ask-question-continue")
        }
        .buttonStyle(.bordered)
        .disabled(isSending)
    }

    private func footerButton(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).frame(minHeight: Self.buttonLabelHeight) }
    }

    // MARK: - Actions

    private var currentWords: Binding<String> {
        Binding(
            get: { words[position] ?? "" },
            set: { value in
                words[position] = value
                writing.insert(position)
                if !current.isMultiSelect { picked[position] = [] }
            }
        )
    }

    private func customText(_ index: Int) -> String? {
        guard questions[index].options.isEmpty || writing.contains(index) else { return nil }
        let trimmed = (words[index] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func isAnswered(_ index: Int) -> Bool {
        !picked[index, default: []].isEmpty || customText(index) != nil
    }

    private func pick(_ row: Int) {
        if row == otherRow {
            if current.isMultiSelect, writing.contains(position) {
                writing.remove(position)
            } else {
                writing.insert(position)
                if !current.isMultiSelect { picked[position] = [] }
                isWritingFocused = true
            }
            return
        }
        guard current.options.indices.contains(row) else { return }
        if current.isMultiSelect {
            picked[position, default: []].formSymmetricDifference([row])
        } else {
            picked[position] = [row]
            writing.remove(position)
            if let next = nextOpen { position = next }
        }
    }

    private func advance() {
        guard isAnswered(position) else { return }
        if let next = nextOpen {
            position = next
            return
        }
        let answers = questions.indices.filter(isAnswered).map { index in
            let item = questions[index]
            return UserQuestionAnswer(
                questionID: item.id, header: item.header, question: item.question,
                selected: picked[index, default: []].sorted().map { item.options[$0].label },
                customText: customText(index))
        }
        onSubmit(answers)
    }

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        if press.key == .return, press.modifiers == .command {
            advance()
            return .handled
        }
        if press.key == .escape {
            if isWritingFocused, !current.options.isEmpty {
                writing.remove(position)
                isWritingFocused = false
            } else {
                onCancel()
            }
            return .handled
        }
        guard !isWritingFocused, press.modifiers.isSubset(of: .numericPad) else { return .ignored }
        switch press.key {
        case .leftArrow where position > 0: position -= 1
        case .rightArrow where position + 1 < questions.count: position += 1
        case .return: advance()
        default:
            guard let digit = Int(press.characters), (1...9).contains(digit) else { return .ignored }
            pick(digit - 1)
        }
        return .handled
    }
}

extension OrbitAskQuestionCard {
    private struct Surface: ViewModifier {
        let shape: RoundedRectangle
        func body(content: Content) -> some View {
            #if os(macOS)
                content.background {
                    Color.clear.orbitFloatingSurface(in: shape, prominence: nil)
                        .shadow(color: .black.opacity(0.1), radius: 12, y: 4)
                }
            #else
                content.glassEffect(.regular, in: shape)
            #endif
        }
    }

    private struct RowStyle: ButtonStyle {
        let isPicked: Bool
        @Environment(\.ohmAccent) private var ohmAccent
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var isHovered = false

        func makeBody(configuration: Configuration) -> some View {
            let shape = RoundedRectangle(cornerRadius: OrbitFlyout.rowRadius, style: .continuous)
            configuration.label
                .background(isHovered || configuration.isPressed ? OrbitFlyout.hoverFill : .clear, in: shape)
                .background(isPicked ? OrbitFlyout.selectionFill(accent: ohmAccent) : .clear, in: shape)
                .contentShape(shape)
                .onHover { hovering in
                    withAnimation(OhmMotion.resolved(OhmMotion.hoverFade, reduceMotion: reduceMotion)) {
                        isHovered = hovering
                    }
                }
        }
    }
}
