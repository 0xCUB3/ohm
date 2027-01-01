import SwiftUI

/// What an agent waits for, risen over the page's bar once the page is still. It approves in one tap only what it shows in
/// full, and says so only once the Mac took the answer.
struct VersoApprovalLip: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    /// Told whether it stands on the bar, which then doesn't tuck.
    var onRise: (_ isUp: Bool) -> Void = { _ in }
    @Environment(\.colorScheme) private var colorScheme
    @State private var shown: (approval: BrowserAskApproval, runID: UUID, since: ContinuousClock.Instant)?
    @GestureState private var pull: CGFloat = 0
    /// Ask where the lip may rise: over a page that nothing covers, outside Private Browsing.
    private var ask: AskSessionStore? {
        guard case .web = model.stage, model.offersAgents, model.presentation.bars == .full else { return nil }
        return model.presentation.modal == nil ? model.askStore : nil
    }

    // MARK: - Body

    var body: some View {
        let ask = ask
        let held = ask.flatMap { ask in shown.flatMap { VersoRequest($0.approval, of: $0.runID, in: ask) } }
        let request = held?.isAside == false ? held : nil
        let next = request == nil ? ask.flatMap { VersoRequest.waiting(in: $0).first { !$0.isAside } } : nil
        ZStack(alignment: .bottom) {
            if let ask, let request {
                ViewThatFits(in: .vertical) { ForEach([true, false], id: \.self) { card(request, ask, isWhole: $0) } }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(height: 260, alignment: .bottom).animation(OhmMotion.chrome, value: request?.id)
        .onChange(of: request != nil) { onRise(request != nil) }.onDisappear { onRise(false) }
        .onChange(of: ask == nil) { if ask == nil { shown = nil } }
        .task(id: next?.id) {
            while let page = model.selectedPage?.webView.scrollView, page.isDragging || page.isDecelerating {
                if (try? await Task.sleep(for: .milliseconds(350))) == nil { return }
            }
            if let next, !Task.isCancelled { shown = (next.approval, next.run.id, .now) }
        }
        .task(id: request?.standing) {
            if case .confirmed = request?.standing, (try? await Task.sleep(for: .seconds(5))) != nil { shown = nil }
        }
    }

    // MARK: - Actions

    private func card(_ request: VersoRequest, _ ask: AskSessionStore, isWhole: Bool) -> some View {
        let (run, approval) = (request.run, request.approval)
        let host = run.hostDeviceID == nil ? String(localized: "This Device") : ask.hostName(for: run.hostDeviceID)
        let places = [host, approval.site.isEmpty ? approval.app?.name : approval.site].compactMap(\.self)
        let approves = isWhole && approval.takesYesOrNo && approval.kind == .action && approval.fieldDiffs.isEmpty
        return VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: approval.summary).font(.subheadline.weight(.semibold))
            Text(verbatim: places.joined(separator: " • ")).foregroundStyle(.secondary)
            if let detail = approval.detail { Text(verbatim: detail).monospaced() }
            if case .failed(let problem) = request.standing { Text(verbatim: problem).foregroundStyle(.red) }
            HStack(spacing: 8) {
                switch request.standing {
                case .asking, .failed:
                    Button("Not Now") { act(request.notNow) }.buttonStyle(.bordered).tint(.primary)
                    Button(approves ? "Approve" : "Review") {
                        act { approves ? request.answer(allowed: true, in: ask) : model.open(run: run.id) }
                    }
                    .buttonStyle(.borderedProminent).foregroundStyle(colorScheme == .dark ? .black : .white)
                case .sending:
                    OrbitQuietProgressRing()
                    Text("Waiting for \(host)…")
                case .confirmed(let allowed):
                    Label(allowed ? "Approved" : "Not Approved", systemImage: allowed ? "checkmark" : "xmark")
                }
            }
            .buttonSizing(.flexible).buttonBorderShape(.capsule).controlSize(.large)
            .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 50)
        }
        .font(.footnote).lineLimit(isWhole ? nil : 2).fixedSize(horizontal: false, vertical: true)
        .padding(.top, 16).padding([.horizontal, .bottom], 14).frame(maxWidth: 420)
        .glassEffect(OrbitMobileTokens.barGlass(for: colorScheme, interactive: false), in: .rect(cornerRadius: 30))
        .offset(y: max(pull * 0.2, pull)).accessibilityElement(children: .contain)
        .gesture(
            DragGesture(coordinateSpace: .global).updating($pull) { drag, pull, _ in pull = drag.translation.height }
                .onEnded { if $0.translation.height > 34 { act(request.notNow) } })
    }

    /// A tap meant for the page can land on a lip that just rose, so for a moment it takes none.
    private func act(_ action: () -> Void) {
        if let shown, ContinuousClock.now - shown.since > .milliseconds(400) { action() }
    }
}
