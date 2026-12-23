import SwiftUI

/// Ask in a tab of its own, or in one pane of a split.
struct OrbitMobileAskView: View {
    // MARK: - Static Variables

    private static let besideMinimumWidth: CGFloat = 720

    // MARK: - Variables

    let model: MobileBrowserRootModel
    var bottomOverlayInset: CGFloat = 0
    var onComposerFocus: (() -> Void)?

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var title: String { model.shownChat?.title ?? String(localized: "Ask") }
    private var canChat: Bool { model.presentation.conversation != nil && !model.pairedMacs.isEmpty }

    // MARK: - Body

    var body: some View {
        GeometryReader { proxy in
            let showsBeside = horizontalSizeClass == .regular && proxy.size.width >= Self.besideMinimumWidth
            if horizontalSizeClass == .regular {
                HStack(spacing: 0) {
                    if showsBeside, canChat {
                        OrbitMobileAskChatList(model: model, showsHeader: true)
                            .frame(width: min(320, proxy.size.width * 0.32))
                        Divider()
                    }
                    conversation
                        .safeAreaBar(edge: .top, spacing: 0) {
                            if canChat { header(showsChatsButton: !showsBeside) }
                        }
                }
            } else {
                NavigationStack {
                    conversation
                        .navigationTitle(title)
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { if canChat { OrbitMobileAskToolbar(model: model) } }
                }
            }
        }
        .onAppear(perform: model.resumeChat)
    }

    // MARK: - Actions - Subviews

    private var conversation: some View {
        OrbitMobileAskConversation(model: model)
            .safeAreaBar(edge: .bottom, spacing: 0) { if canChat { composer } }
    }

    /// The chat's own bar on iPad, where the toolbar above belongs to the
    /// browser.
    private func header(showsChatsButton: Bool) -> some View {
        HStack(spacing: 12) {
            if showsChatsButton {
                Button("Chats", systemImage: "list.bullet") { model.send(.present(.threads)) }
                    .frame(width: 44, height: 44)
                    .contentShape(.circle)
                    .glassEffect(.regular.interactive(), in: .circle)
            }
            Text(verbatim: title)
                .font(.headline)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: showsChatsButton ? .center : .leading)
            HStack(spacing: 0) {
                if showsChatsButton {
                    Button("New Chat", systemImage: "square.and.pencil") { model.startNewChat() }
                        .disabled(model.shownChat == nil)
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                }
                if let chat = model.shownChat {
                    Menu {
                        OrbitMobileAskChatMenu(
                            model: model, chat: chat, offersTakeOver: true, opensNext: !showsChatsButton)
                    } label: {
                        Label("More", systemImage: "ellipsis")
                            .frame(width: 44, height: 44)
                            .contentShape(.rect)
                    }
                }
            }
            .glassEffect(.regular.interactive(), in: .capsule)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
    }

    private var composer: some View {
        VStack(spacing: 8) {
            OrbitMobileAskOfflineNotice(model: model)
            if let ask = model.askStore, let id = model.presentation.threadID {
                OrbitAskQueuedFollowUpsStrip(ask: ask, threadID: id) { model.shownChat?.id == id }
            }
            OrbitMobileAskTabs(model: model)
            OrbitMobilePromptOptions(model: model)
            HStack(alignment: .bottom, spacing: 8) {
                OrbitMobilePromptField(model: model, followsPresentation: false)
                    .padding(.vertical, 13)
                OrbitMobilePromptButton(model: model)
                    .padding(.bottom, 9)
            }
            .padding(.leading, 16)
            .padding(.trailing, 9)
            .frame(minHeight: OrbitMobileTokens.iphoneCapsuleHeight)
            .glassEffect(.regular.interactive(), in: .rect(cornerRadius: OrbitMobileTokens.iphoneCapsuleHeight / 2))
            .simultaneousGesture(TapGesture().onEnded { onComposerFocus?() })
        }
        .frame(maxWidth: OrbitMobileAskConversation.readingWidth)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .padding(.bottom, bottomOverlayInset)
        .frame(maxWidth: .infinity)
    }
}
