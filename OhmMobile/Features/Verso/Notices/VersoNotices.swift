import SwiftUI

/// What a window says of its runs over whatever it shows: a banner for one that waits for a yes or no when not on a
/// web page (where the approval lip asks that). It also opens the run a notification or a link names.
struct VersoNotices: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// What was answered here, until its Mac says it took the answer.
    @State private var answered: (approval: BrowserAskApproval, runID: UUID)?
    /// The requests whose banner had its time. The lip and Agents still show them.
    @State private var passed: Set<UUID> = []
    /// Where the person was before the lock of the Space a requested run touches.
    @State private var originSpaceID: UUID?

    /// One surface for the window keeps a run viewed across the transition from chat to Drive.
    @State private var surfaceID = UUID()
    private var viewedRun: UUID? {
        guard model.isSceneActive, model.offersAgents else { return nil }
        if case .drive(let run) = model.stage { return model.canShow(run: run) ? run : nil }
        guard model.presentation.sheet == nil, case .chat(let run) = model.isWide ? model.agentsLeaf : model.stage,
            model.canShow(run: run)
        else { return nil }
        return run
    }

    private var isOnPage: Bool { if case .web = model.stage { true } else { false } }
    private var speaks: Bool {
        if case .drive = model.stage { return false }
        guard model.offersAgents, model.presentation.modal == nil else { return false }
        return model.selectedPage?.isInElementFullscreen != true
    }
    private var request: VersoRequest? {
        // The list of agents asks the same, with the same buttons.
        let agents = model.isWide ? model.agentsLeaf : model.stage
        guard speaks, !isOnPage, agents != .agents, let ask = model.askStore else { return nil }
        let sent = answered.flatMap { VersoRequest($0.approval, of: $0.runID, in: ask) }.map { [$0] } ?? []
        return (sent + VersoRequest.waiting(in: ask)).first {
            agents != .chat($0.run.id) && !$0.isAside && !passed.contains($0.id)
        }
    }

    // MARK: - Body

    var body: some View {
        let request = request
        ZStack {
            if let request, let ask = model.askStore {
                VersoBanner(model: model, ask: ask, request: request, answered: $answered, passed: $passed)
                    .id(request.id)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
        }
        // The safe area begins below the system's Dynamic Island.
        .padding(.top, 6).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(reduceMotion ? nil : OhmMotion.chrome, value: request?.id)
        .onChange(of: model.requestedRun, initial: true) { originSpaceID = model.openRequestedRun(from: originSpaceID) }
        .onChange(of: model.hasPreparedBrowser ? model.stage : nil) { last, _ in model.callOffRun(after: last) }
        .onChange(of: speaks && model.isSceneActive, initial: true) { setAsks($1) }
        .onChange(of: viewedRun, initial: true) { model.askStore?.setViewedThread($1, forSurface: surfaceID) }
        .onDisappear {
            model.askStore?.setViewedThread(nil, forSurface: surfaceID)
            setAsks(false)
        }
    }

    private func setAsks(_ asks: Bool) { MobileAgentRuns.current?.setAsks(asks, in: model.browser.windowID) }
}

/// One request. It offers Approve only where all there is to read fits, and not before it was there to be read.
private struct VersoBanner: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    let ask: AskSessionStore
    let request: VersoRequest
    @Binding var answered: (approval: BrowserAskApproval, runID: UUID)?
    @Binding var passed: Set<UUID>

    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var takesTouches = false

    // MARK: - Body

    var body: some View {
        ViewThatFits(in: .vertical) {
            if request.approval.takesYesOrNo, request.approval.fieldDiffs.isEmpty { card(approves: true) }
            card(approves: false)
        }
        .frame(maxWidth: 420, maxHeight: 280, alignment: .top).padding(.horizontal, 10)
        .allowsHitTesting(takesTouches)
        .gesture(DragGesture(minimumDistance: 12).onEnded { if $0.translation.height < -20 { request.notNow() } })
        .task { takesTouches = (try? await Task.sleep(for: .milliseconds(400))) != nil }
        .task(id: request.standing) {
            let isOver = if case .confirmed = request.standing { true } else { false }
            guard isOver || request.standing == .asking && !voiceOver else { return }
            guard (try? await Task.sleep(for: .seconds(isOver ? 2 : 8))) != nil else { return }
            (answered, passed) = (nil, passed.union([request.id]))
        }
        .accessibilityElement(children: .contain)
    }

    private func card(approves: Bool) -> some View {
        let (shown, lines) = (request.details, approves ? nil : 3)
        let host = request.run.hostDeviceID.map(ask.hostName)
        return VStack(alignment: .leading, spacing: 10) {
            Button {
                model.open(run: request.run.id)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: OrbitAgentInsight.title(request.run.title)).fontWeight(.semibold).lineLimit(1)
                    Text(verbatim: shown.summary).lineLimit(lines)
                    if let more = shown.detail { Text(verbatim: more).font(.footnote.monospaced()).lineLimit(lines) }
                    Text(verbatim: [host ?? "", shown.site].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(approves ? nil : 1)
                }
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
            }
            .buttonStyle(.plain)
            VersoRequestActions(model: model, ask: ask, request: request, surface: .banner(fits: approves)) {
                answered = (request.approval, request.run.id)
            }
            .buttonBorderShape(.capsule)
        }
        .font(.subheadline)
        .padding(14)
        .glassEffect(.regular, in: .rect(cornerRadius: 26, style: .continuous))
    }
}
