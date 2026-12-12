namespace OhmKernel.Contracts;

/// Ohm's Ask commands. None takes default keys yet: the Edit menu holds
/// Command-J for Jump to Selection, and the person can bind any of them.
public sealed partial class ShortcutCommand {
    #region Static Variables

    public static readonly ShortcutCommand ToggleAskPanel = new(Kinds.ToggleAskPanel, name: "toggleAskPanel",
        ShortcutSection.View, title: "Show or Hide Ask", symbol: "bubble.left.and.text.bubble.right",
        menuTitle: "Toggle Ask", searchTerms: "Ask AI assistant chat panel Claude Codex",
        supportedOn: platform => platform.OffersAsk, availableWhen: ShowingSpace,
        perform: run => run.Request(new ToggleAskPanel()));

    public static readonly ShortcutCommand OpenAsk = new(Kinds.OpenAsk, name: "openAsk", ShortcutSection.View,
        title: "Open Ask", symbol: "bubble.left.and.text.bubble.right.fill",
        searchTerms: "Ask AI assistant chat threads projects workbench", supportedOn: platform => platform.OffersAsk,
        availableWhen: ShowingSpace, perform: run => run.Request(new OpenAsk()));

    public static readonly ShortcutCommand AskAboutPage = new(Kinds.AskAboutPage, name: "askAboutPage",
        ShortcutSection.View, title: "Ask About This Page", symbol: "text.bubble",
        searchTerms: "Ask AI assistant summarize explain page", supportedOn: platform => platform.OffersAsk,
        actsOnPage: true, availableWhen: (_, page) => page?.HasDocument ?? false,
        perform: run => run.Request(new AskAboutPage()));

    #endregion
}
