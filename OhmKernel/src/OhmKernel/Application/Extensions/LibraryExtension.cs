using System.Collections.Immutable;

using OhmKernel.Contracts;

namespace OhmKernel.Application;

#region Types

/// How an engine stands with an extension of the library.
internal enum ExtensionPlaceState {
    /// The engine keeps a copy.
    Kept,
    /// The person removed the extension, and the engine still has its copy.
    Removing,
    /// The engine could not run this version.
    Refused
}

/// What an engine last said of its copy of an extension. An engine with no
/// place has none.
internal sealed record ExtensionPlace(EngineKind Engine, ExtensionPlaceState State, string Version, bool Enabled, bool Pinned,
    ExtensionSiteAccess? SiteAccess);

#endregion

/// One extension of an `ExtensionLibrary`: what the person chose for it, the
/// package any engine may install it from, and its place in each engine.
/// Once removed it stays only until each engine has removed its copy.
internal sealed record LibraryExtension(InstalledExtension Extension, bool IsRemoved, string? Package,
    ImmutableList<ExtensionPlace> Places) {
    #region Variables

    public string Id => Extension.Id;

    #endregion

    #region Constructors

    /// The extension `engine` keeps from before the library, as it stands
    /// there.
    public static LibraryExtension Adopting(EngineKind engine, InstalledExtension extension) =>
        new(extension, IsRemoved: false, Package: null, [Keeping(engine, extension)]);

    #endregion

    #region Actions - Places

    public ExtensionPlace? Place(EngineKind engine) => Places.Find(place => place.Engine == engine);

    /// Whether `engine` keeps a copy the person still wants.
    public bool IsKept(EngineKind engine) => Place(engine) is { State: ExtensionPlaceState.Kept };

    /// Whether `engine` could run the extension: it runs extensions, and has
    /// not refused this version.
    public bool RunsIn(Engine engine) => engine.Supports(EngineCapability.Extensions) && !Refuses(engine.Kind);

    /// Whether `engine` refused the version the library holds.
    public bool Refuses(EngineKind engine) =>
        Place(engine) is { State: ExtensionPlaceState.Refused, Version: var version } && version == Extension.Version;

    /// Whether the person wants the extension in `engine`, which has no copy
    /// and has not refused this version. One that is off is installed once it
    /// is turned on, so it never runs only to be turned off.
    public bool IsMissing(EngineKind engine) =>
        !IsRemoved && Extension.Enabled && Place(engine) is null or { State: ExtensionPlaceState.Refused } && !Refuses(engine);

    private static ExtensionPlace Keeping(EngineKind engine, InstalledExtension extension) =>
        new(engine, ExtensionPlaceState.Kept, extension.Version, extension.Enabled, extension.Pinned, extension.SiteAccess);

    private LibraryExtension Placing(ExtensionPlace place) {
        int index = Places.FindIndex(held => held.Engine == place.Engine);
        return this with { Places = index < 0 ? Places.Add(place) : Places.SetItem(index, place) };
    }

    /// This extension with no place in `engine`, or null once it was removed
    /// and no engine has a copy left.
    private LibraryExtension? Without(EngineKind engine) {
        var places = Places.RemoveAll(place => place.Engine == engine);
        return IsRemoved && places.IsEmpty ? null : this with { Places = places };
    }

    /// This extension once `engine` could not run it.
    public LibraryExtension Refusing(EngineKind engine) =>
        Placing(new(engine, ExtensionPlaceState.Refused, Extension.Version, Enabled: false, Pinned: false, SiteAccess: null));

    /// This extension once the person removed it, or null where no engine has
    /// a copy.
    public LibraryExtension? Removed() {
        ImmutableList<ExtensionPlace> places = [.. Places.Where(place => place.State != ExtensionPlaceState.Refused)
            .Select(place => place with { State = ExtensionPlaceState.Removing })];
        return places.IsEmpty ? null : this with { IsRemoved = true, Places = places };
    }

    #endregion

    #region Actions - Choices

    /// This extension with `change` made to it, or null where that leaves
    /// nothing of it.
    public LibraryExtension? Changed(ExtensionChange change) => change switch {
        ExtensionChange.Enable => this with { Extension = Extension with { Enabled = true } },
        ExtensionChange.Disable => this with { Extension = Extension with { Enabled = false } },
        ExtensionChange.Pin => this with { Extension = Extension with { Pinned = true } },
        ExtensionChange.Unpin => this with { Extension = Extension with { Pinned = false } },
        ExtensionChange.Remove => Removed(),
        _ => throw new ArgumentOutOfRangeException(nameof(change))
    };

    /// This extension allowed on the websites `access` names, where it asks
    /// for any.
    public LibraryExtension Allowing(ExtensionSiteAccess access) =>
        Extension.SiteAccess is null ? this : this with { Extension = Extension with { SiteAccess = access } };

    #endregion

    #region Actions - Hearing

    /// This extension once `engine` reported its copy as `reported`. A copy
    /// waiting to be removed changes nothing. A choice follows the engine only
    /// where the engine says something new that the core did not ask for,
    /// which is a change made on the engine's own page. Two copies that were
    /// there before the library knew both keep the narrower site access.
    public LibraryExtension Hearing(EngineKind engine, InstalledExtension reported, EngineKind? lead, ExtensionRequests asked) {
        var place = Place(engine);
        if (place is { State: ExtensionPlaceState.Removing }) return this;
        if (IsRemoved) return this with { Extension = reported, IsRemoved = false, Places = Places.Add(Keeping(engine, reported)) };
        InstalledExtension next;
        if (place is { State: ExtensionPlaceState.Kept }) {
            next = Extension with {
                Enabled = asked.Settles(ref asked.Enabled, place.Enabled, reported.Enabled) ? reported.Enabled : Extension.Enabled,
                Pinned = asked.Settles(ref asked.Pinned, place.Pinned, reported.Pinned) ? reported.Pinned : Extension.Pinned,
                SiteAccess = asked.Settles(ref asked.SiteAccess, place.SiteAccess, reported.SiteAccess)
                    ? reported.SiteAccess : Extension.SiteAccess
            };
        } else {
            next = asked.Install ? Extension : Extension with { SiteAccess = ExtensionSiteAccess.Met(Extension.SiteAccess, reported.SiteAccess) };
            asked.Install = false;
        }
        if (engine == lead || lead is null || !IsKept(lead))
            next = next with {
                Name = reported.Name,
                Version = reported.Version,
                Description = reported.Description,
                Permissions = reported.Permissions,
                OptionsUrl = reported.OptionsUrl,
                FromWebStore = reported.FromWebStore,
                Changeable = reported.Changeable,
                SiteAccess = reported.SiteAccess is null ? null : next.SiteAccess ?? reported.SiteAccess
            };
        return (this with { Extension = next }).Placing(Keeping(engine, reported));
    }

    /// This extension once `engine` reported no copy of it, or null once none
    /// is left of a removed one. `removedThere` says the person removed it on
    /// the engine's own page; otherwise the engine lost its copy.
    public LibraryExtension? Missing(EngineKind engine, bool removedThere) {
        if (Place(engine) is not { State: not ExtensionPlaceState.Refused } place) return this;
        bool removes = removedThere && place.State == ExtensionPlaceState.Kept;
        return removes ? Without(engine)?.Removed() : Without(engine);
    }

    /// `extension` as the library spells it.
    public static InstalledExtension Canonical(InstalledExtension extension) =>
        extension with { SiteAccess = extension.SiteAccess?.Canonical(), UnavailableEngines = [] };

    #endregion

    #region Actions - Equality

    public bool Equals(LibraryExtension? other) =>
        other is not null && IsRemoved == other.IsRemoved && Package == other.Package && Places.SequenceEqual(other.Places)
        && Extension with { Permissions = other.Extension.Permissions, UnavailableEngines = other.Extension.UnavailableEngines } == other.Extension
        && Extension.Permissions.SequenceEqual(other.Extension.Permissions, StringComparer.Ordinal);

    public override int GetHashCode() => HashCode.Combine(Id, Extension.Version, IsRemoved, Places.Count);

    #endregion
}
