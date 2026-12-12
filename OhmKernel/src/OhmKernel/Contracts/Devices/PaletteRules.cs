namespace OhmKernel.Contracts;

/// What the command palette accepts and where it opens addresses.
internal sealed class PaletteRules {
    #region Variables

    /// Whether the palette offers the address a person copied when it opens,
    /// which a person turns on or off, where the platform reads its
    /// pasteboard as the palette opens. The core's own rule, which no
    /// platform reads.
    internal bool SupportsPasteAndGo { get; }

    /// The Mac offers Quick Window in BrowserRootCommandPaletteLayer.swift:44.
    /// Mobile has only here and tabs in MobileBrowserCommandPaletteLayer.swift:42.
    /// Windows offers only tab and split alternates in palette-model.ts:220–224.
    internal bool OffersQuickWindowOpening { get; }

    /// The Mac offers Split View in BrowserRootCommandPaletteLayer.swift:44.
    /// Mobile has only here and tabs in MobileBrowserCommandPaletteLayer.swift:42.
    /// Windows offers split with a source tab in palette-model.ts:223.
    internal bool OffersSplitOpening { get; }

    /// Whether the host offers a foreground or background alternate without a source tab.
    internal bool OffersTabOpeningWithoutSource { get; }

    /// Whether the host's Settings presenter can open the expanded Appearance page directly.
    internal bool OffersExpandedAppearanceSettings { get; }

    #endregion

    #region Constructors

    /// Sets the rules for one platform.
    internal PaletteRules(bool supportsPasteAndGo, bool offersQuickWindowOpening, bool offersSplitOpening,
        bool offersTabOpeningWithoutSource = false, bool offersExpandedAppearanceSettings = false) {
        SupportsPasteAndGo = supportsPasteAndGo;
        OffersQuickWindowOpening = offersQuickWindowOpening;
        OffersSplitOpening = offersSplitOpening;
        OffersTabOpeningWithoutSource = offersTabOpeningWithoutSource;
        OffersExpandedAppearanceSettings = offersExpandedAppearanceSettings;
    }

    #endregion
}
