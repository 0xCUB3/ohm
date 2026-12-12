using OhmKernel.Contracts;

namespace OhmKernel.Domain;

/// Binds ranked rows and offers to the origin and text from which the palette answered.
internal sealed class PaletteProjection(PaletteOrigin origin, DevicePlatform platform, PaletteContext context, string text) {
    #region Variables

    /// Occurrences of each subject across the ordered answer.
    private readonly Dictionary<string, int> occurrences = new(StringComparer.Ordinal);

    /// The ordinal among all displayed rows.
    private int ordinal;

    #endregion

    #region Actions - Rows

    /// Projects each group and its rows in ranking order.
    internal IReadOnlyList<PaletteRankedGroup> Groups(IReadOnlyList<PaletteGroup> groups) =>
        [.. groups.Select(group => new PaletteRankedGroup(group.Section, [.. group.Rows.Select(row => Row(group.Section, row))]))];

    /// Gives a row its key choices, identity, and any forget operation.
    private PaletteRankedRow Row(PaletteSection section, PaletteRow row) {
        var destination = context.Destination(row);
        var (primary, alternates) = row.Kind.Activation.Project(this, row, Memory(row, destination));
        var forget = ordinal++ == 0 ? null : Forget(row, destination);
        bool prominent = row.Kind.IsPrimary || section == PaletteSection.TopHit;
        return new(Id(row), row, primary, alternates, forget, prominent, section == PaletteSection.Results);
    }

    /// A stable key based on the result's subject, with an occurrence for duplicate subjects.
    private string Id(PaletteRow row) {
        string subject = row.Kind.Subject(row);
        string key = $"{row.Kind.Name}:{subject.Length}:{subject}";
        int occurrence = occurrences.GetValueOrDefault(key);
        occurrences[key] = occurrence + 1;
        return $"{key}:{occurrence}";
    }

    /// Builds a memory intent using the same destination the ranker scored.
    private RememberPalettePick? Memory(PaletteRow row, PaletteDestination? destination) {
        if (destination is null || context.Space is null || context.IsPrivate) return null;
        string? address = destination.Kind == PaletteDestinationKind.Address
            ? row.Address ?? (context.Space.Tabs.FirstOrDefault(tab => tab.Id == row.TabId) is { } tab
                ? tab.SavedAddress ?? tab.Url : null)
            : null;
        return new(origin, text, destination, address);
    }

    /// Offers removal for history or a learned match when the source permits it.
    private ForgetPalettePick? Forget(PaletteRow row, PaletteDestination? destination) {
        if (context.Space is null || context.IsPrivate) return null;
        string? history = row.Kind.ForgetsFromHistory ? row.Address : null;
        return history is not null || row.Reason == PaletteReason.Learned && destination is not null
            ? new(origin, destination, history) : null;
    }

    #endregion

    #region Actions - Moves

    /// Binds a core target to the current palette edit.
    internal CommitPalettePick Commit(PalettePickTarget target, RememberPalettePick? remember) =>
        new(origin, text, target, PaletteOpening.Here, remember);

    /// Gives an address every eligible opening, each with its own concrete move.
    internal (PaletteKeyChoice Primary, IReadOnlyList<PaletteKeyChoice> Alternates) Open(PaletteRow row, RememberPalettePick? remember) {
        var target = new PaletteAddressTarget(row.Address!, row.HttpFallback);
        var pick = Commit(target, remember);
        IReadOnlyList<PaletteKeyChoice> alternates = context.Space is not null
            ? [.. PaletteOpening.All.Where(opening => opening.IsAlternate(platform, origin)).Select(opening => opening.Choice(pick, target))]
            : [];
        return (PaletteOpening.Here.Choice(pick, target), alternates);
    }

    /// Binds a command move to the memory the host sends after executing it.
    internal PaletteCommandMove Command(PaletteRow row, RememberPalettePick? remember) => new(row.Command!, remember);

    /// Names the same Settings destination the catalog supplied.
    internal PaletteSettingsMove Settings(PaletteRow row, RememberPalettePick? remember) =>
        new(SettingsDestination.Named(row.SettingsPage)!, remember);

    /// Offers the platform's Space transition with the commit it will send.
    internal PaletteSpaceMove Space(PaletteRow row, RememberPalettePick? remember) {
        var space = row.SubjectId!.Value;
        return new(space, Commit(new PaletteSpaceTarget(space), remember));
    }

    /// Wraps a move whose activation offers no modifiers.
    internal static (PaletteKeyChoice Primary, IReadOnlyList<PaletteKeyChoice> Alternates) Primary(PaletteMove move) =>
        (new(ShortcutModifiers.None, PaletteOpening.Here, move), []);

    /// Offers a matching provider as a chip that clears the field and narrows the search.
    internal static PaletteProviderChip Chip(SearchProvider provider) =>
        new(provider, provider.Kind.RowTitle(provider.Title), Enter(provider, ""));

    /// Offers the provider with the text that remains after narrowing.
    internal static PaletteProviderMove Enter(SearchProvider provider, string remaining) =>
        new(provider, remaining, $"Press Tab to {provider.Kind.RowTitle(provider.Title)}", Field(provider, scope: null));

    /// Offers the scope with the text that remains after narrowing.
    internal static PaletteScopeMove Enter(PaletteScope scope, string remaining) =>
        new(scope, remaining, $"Search {scope.Title}", Field(provider: null, scope));

    /// Names the field and leave control both in a narrowing move and after it ranks.
    internal static PaletteFieldText Field(SearchProvider? provider, PaletteScope? scope) {
        if (provider is not null) {
            string leave = $"Stop searching {provider.Title}";
            return new($"{provider.Kind.RowTitle(provider.Title)}…", leave, leave);
        }
        if (scope is not null) return new($"Search {scope.Title}…", PaletteLabel.ShowAllResults.Text, $"Stop searching {scope.Title}");
        return new(PaletteLabel.Placeholder.Text, null, null);
    }

    #endregion
}
