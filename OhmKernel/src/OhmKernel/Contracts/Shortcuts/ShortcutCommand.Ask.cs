using static OhmKernel.Contracts.ShortcutModifiers;

namespace OhmKernel.Contracts;

/// Ohm's Ask commands. Desktop gives all three yielding defaults on the A key
/// so persisted custom chords keep their keys; Ask About This Page binds
/// Command-J on iPad, which jumps to the selection in Safari on the Mac.
public sealed partial class ShortcutCommand {
    #region Static Variables

    public static readonly ShortcutCommand ToggleAskPanel = new(Kinds.ToggleAskPanel, name: "toggleAskPanel",
        ShortcutSection.View, title: "Show or Hide Ask", symbol: "bubble.left.and.text.bubble.right",
        shortcuts: [new(DevicePlatform.Desktop, Character("a", Command | Option), YieldsToOverrides: true)],
        menuTitle: "Toggle Ask", searchTerms: "Ask AI assistant chat panel Claude Codex",
        supportedOn: platform => platform.OffersAsk, availableWhen: ShowingSpace,
        perform: run => run.Request(new ToggleAskPanel()));

    public static readonly ShortcutCommand OpenAsk = new(Kinds.OpenAsk, name: "openAsk", ShortcutSection.View,
        title: "Open Ask", symbol: "bubble.left.and.text.bubble.right.fill",
        shortcuts: [new(DevicePlatform.Desktop, Character("a", Command | Shift), YieldsToOverrides: true)],
        searchTerms: "Ask AI assistant chat threads projects workbench", supportedOn: platform => platform.OffersAsk,
        availableWhen: ShowingSpace, perform: run => run.Request(new OpenAsk()));

    public static readonly ShortcutCommand AskAboutPage = new(Kinds.AskAboutPage, name: "askAboutPage",
        ShortcutSection.View, title: "Ask About This Page", symbol: "text.bubble",
        shortcuts: [
            new(DevicePlatform.Desktop, Character("a", Command | Control), YieldsToOverrides: true),
            new(DevicePlatform.Mobile, Character("j", Command), YieldsToOverrides: true)
        ],
        searchTerms: "Ask AI assistant summarize explain page", supportedOn: platform => platform.OffersAsk,
        actsOnPage: true, availableWhen: (_, page) => page?.HasDocument ?? false,
        perform: run => run.Request(new AskAboutPage()));

    #endregion
}
