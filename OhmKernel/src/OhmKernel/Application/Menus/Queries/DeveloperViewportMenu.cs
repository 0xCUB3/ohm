using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The viewport choices for the page that opened BrowserDeveloperViewportMenu.
public sealed record DeveloperViewportMenu(Guid PageId, DeveloperViewportPreset Selected)
    : Query<MenuAnswer> {
    #region Actions - Answering

    internal override MenuAnswer Answer(OhmApp app) {
        if (!app.Device.Platform.SupportsDeveloperToolbar) return new([]);
        return new MenuBuilder().Add(DeveloperViewportPreset.All.Select(Row)).Build();
    }

    private MenuRow Row(DeveloperViewportPreset preset) {
        var size = preset.Size;
        string title = size is null ? preset.Title : $"{preset.Title} — {size.Width} × {size.Height}";
        return new MenuToggleRow(new MenuLiteralTitle(title), new SymbolMenuIcon(preset.Symbol),
            new DeveloperViewportChoice(PageId, preset), IsChecked: preset == Selected);
    }

    #endregion
}
