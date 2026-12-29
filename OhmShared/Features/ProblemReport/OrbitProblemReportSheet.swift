import SwiftUI
import UniformTypeIdentifiers

/// Says what went wrong and hands the report on. It shows exactly what will leave Ohm, and nothing leaves by itself.
struct OrbitProblemReportSheet: View {
    // MARK: - Variables

    let draft: ProblemReportDraft
    /// Opens an address in Ohm, or answers false where the window can't.
    let open: (URL) -> Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var note = ""
    @State private var includesSiteHost = false
    @State private var includesScreenshot = false
    @State private var showsDetails = false
    @FocusState private var isWriting: Bool

    private var report: ProblemReport { draft.report(note: note, includesSiteHost: includesSiteHost) }
    private var screenshot: CGImage? { includesScreenshot ? draft.screenshot : nil }

    // MARK: - Body

    var body: some View {
        #if os(macOS)
            VStack(alignment: .leading, spacing: 0) {
                Text("Report a Problem").font(.headline).padding([.top, .horizontal], 20)
                form
                HStack {
                    Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                    Spacer()
                    shareButton
                    issueButton.keyboardShortcut(.defaultAction)
                }
                .padding([.bottom, .horizontal], 20)
                // A form too long for the sheet scrolls up to here.
                .padding(.top, 12)
            }
            .frame(width: 460)
            .frame(maxHeight: 640)
            .fixedSize(horizontal: false, vertical: true)
        #else
            NavigationStack {
                form
                    .navigationTitle("Report a Problem").navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    }
            }
        #endif
    }

    private var form: some View {
        Form {
            Section {
                TextField("What went wrong?", text: $note, prompt: Text("What went wrong?"), axis: .vertical)
                    .labelsHidden()
                    .lineLimit(3...8)
                    .focused($isWriting)
                    .task { isWriting = true }
            }
            if draft.siteHost != nil || draft.screenshot != nil {
                Section {
                    if let siteHost = draft.siteHost {
                        Toggle(isOn: $includesSiteHost) {
                            Text("Include Site Host")
                            Text(verbatim: siteHost)
                        }
                    }
                    if let picture = draft.screenshot {
                        Toggle("Include Screenshot", isOn: $includesScreenshot)
                        if includesScreenshot {
                            Image(decorative: picture, scale: 1).resizable().scaledToFit()
                                .frame(maxWidth: .infinity, maxHeight: 180)
                                .clipShape(.rect(cornerRadius: 8, style: .continuous))
                        }
                    }
                }
            }
            Section {
                DisclosureGroup(isExpanded: $showsDetails) {
                    Text(verbatim: report.markdownSummary())
                        .font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } label: {
                    Button {
                        showsDetails.toggle()
                    } label: {
                        Text("Included Details")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            } footer: {
                Text("GitHub issues are public. Leave out private details.")
            }
            #if !os(macOS)
                Section {
                    shareButton
                    issueButton
                }
            #endif
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private var shareButton: some View {
        let summary = report.markdownSummary()
        if let screenshot {
            ShareLink(items: [ProblemReportShareItem.text(summary), .picture(screenshot)]) { _ in
                SharePreview("Report a Problem")
            } label: {
                Label("Share…", systemImage: "square.and.arrow.up")
            }
        } else {
            ShareLink(item: summary, preview: SharePreview("Report a Problem")) {
                Label("Share…", systemImage: "square.and.arrow.up")
            }
        }
    }

    private var issueButton: some View {
        Button("Open GitHub Issue", systemImage: "arrow.up.forward.square", action: openIssue)
    }

    // MARK: - Actions

    /// GitHub takes no picture and only so much text from an address, so what it can't carry is left to paste.
    private func openIssue() {
        let report = self.report
        let url = report.githubIssueURL()
        if let png = screenshot?.ohmPNG {
            OrbitAskMarkdownView.copyImage(png)
            post(String(localized: "Screenshot copied. Paste it into the issue."))
        } else if !report.fitsInIssueURL {
            OrbitAskMarkdownView.copyString(report.markdownSummary())
            post(String(localized: "Report Copied"))
        }
        dismiss()
        if !open(url) { openURL(url) }
    }

    private func post(_ message: String) {
        BrowserNoticeCenter.shared.post(BrowserNotice(message: message, systemImage: "doc.on.doc"))
    }
}

/// One part of a shared report: its text, or the picture beside it.
private nonisolated enum ProblemReportShareItem: Transferable {
    case text(String)
    case picture(CGImage)

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation<Self>(exportedContentType: .png) { item in
            guard case .picture(let image) = item, let png = image.ohmPNG else { throw CocoaError(.fileReadUnknown) }
            return png
        }
        .suggestedFileName("Ohm Problem.png")
        .exportingCondition { if case .picture = $0 { true } else { false } }
        ProxyRepresentation<Self, String> { item in
            guard case .text(let text) = item else { throw CocoaError(.fileReadUnknown) }
            return text
        }
        .exportingCondition { if case .text = $0 { true } else { false } }
    }
}
