using System.Collections.Immutable;
using System.Text.Json;
using System.Text.Json.Nodes;

using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// A profile's extensions as the device store keeps them: one JSON document
/// with the engines that reported and each extension, its choices and its
/// place in each engine. An extension it cannot read is left out, and the
/// engines that keep it report it again; a document it cannot read at all
/// reads as no library.
internal static class ExtensionLibraryDocument {
    #region Static Variables

    private const string MetKey = "met";
    private const string ExtensionsKey = "extensions";
    private const string IdKey = "id";
    private const string NameKey = "name";
    private const string VersionKey = "version";
    private const string DescriptionKey = "description";
    private const string EnabledKey = "enabled";
    private const string ChangeableKey = "changeable";
    private const string PermissionsKey = "permissions";
    private const string StoreKey = "store";
    private const string OptionsKey = "options";
    private const string PinnedKey = "pinned";
    private const string SitesKey = "sites";
    private const string RemovedKey = "removed";
    private const string PackageKey = "package";
    private const string PlacesKey = "places";
    private const string EngineKey = "engine";
    private const string StateKey = "state";

    #endregion

    #region Actions - Reading

    /// The library `document` holds, or null when it does not read.
    public static ExtensionLibrary? Read(string? document) {
        if (document is null) return null;
        try {
            if (JsonNode.Parse(document, documentOptions: JsonDepth.Preferences.Options) is not JsonObject value) return null;
            var extensions = Objects(value[ExtensionsKey]).Select(Extension).OfType<LibraryExtension>().DistinctBy(kept => kept.Id);
            return new([.. extensions], [.. Texts(value[MetKey]).Select(EngineKind.Named).OfType<EngineKind>()]);
        } catch (JsonException) {
            return null;
        } catch (InvalidOperationException) {
            return null;
        }
    }

    private static LibraryExtension? Extension(JsonObject value) =>
        Text(value[IdKey]) is { Length: > 0 } id && Text(value[VersionKey]) is { } version
            ? new(new InstalledExtension(id, Text(value[NameKey]) ?? id, version, Text(value[DescriptionKey]) ?? "", IsTrue(value[EnabledKey]),
                    IsTrue(value[ChangeableKey]), [.. Texts(value[PermissionsKey])], IsTrue(value[StoreKey]), Text(value[OptionsKey]),
                    IsTrue(value[PinnedKey]), Access(value[SitesKey]), UnavailableEngines: []),
                IsTrue(value[RemovedKey]), Text(value[PackageKey]), [.. Objects(value[PlacesKey]).Select(Place).OfType<ExtensionPlace>()])
            : null;

    private static ExtensionPlace? Place(JsonObject value) =>
        EngineKind.Named(Text(value[EngineKey])) is { } engine && Enum.TryParse<ExtensionPlaceState>(Text(value[StateKey]), out var state)
            ? new(engine, state, Text(value[VersionKey]) ?? "", IsTrue(value[EnabledKey]), IsTrue(value[PinnedKey]), Access(value[SitesKey]))
            : null;

    /// The site access `node` holds: null for an extension that asks for no
    /// site, true for every site it asks for, and otherwise its sites.
    private static ExtensionSiteAccess? Access(JsonNode? node) => node switch {
        JsonArray => new ExtensionSiteAccess(OnlyOnSites: true, [.. Texts(node)]).Canonical(),
        null => null,
        _ => ExtensionSiteAccess.Everywhere
    };

    #endregion

    #region Actions - Writing

    /// `library` as its one document.
    public static string Write(ExtensionLibrary library) {
        ArgumentNullException.ThrowIfNull(library);
        return new JsonObject {
            [MetKey] = Array(library.Met.Select(engine => engine.Name).Order(StringComparer.Ordinal)),
            [ExtensionsKey] = new JsonArray([.. library.Extensions.Select(kept => (JsonNode)new JsonObject {
                [IdKey] = kept.Id,
                [NameKey] = kept.Extension.Name,
                [VersionKey] = kept.Extension.Version,
                [DescriptionKey] = kept.Extension.Description,
                [EnabledKey] = kept.Extension.Enabled,
                [ChangeableKey] = kept.Extension.Changeable,
                [PermissionsKey] = Array(kept.Extension.Permissions),
                [StoreKey] = kept.Extension.FromWebStore,
                [OptionsKey] = kept.Extension.OptionsUrl,
                [PinnedKey] = kept.Extension.Pinned,
                [SitesKey] = Access(kept.Extension.SiteAccess),
                [RemovedKey] = kept.IsRemoved,
                [PackageKey] = kept.Package,
                [PlacesKey] = new JsonArray([.. kept.Places.Select(place => (JsonNode)new JsonObject {
                    [EngineKey] = place.Engine.Name,
                    [StateKey] = place.State.ToString(),
                    [VersionKey] = place.Version,
                    [EnabledKey] = place.Enabled,
                    [PinnedKey] = place.Pinned,
                    [SitesKey] = Access(place.SiteAccess)
                })])
            })])
        }.ToJsonString();
    }

    private static JsonNode? Access(ExtensionSiteAccess? access) =>
        access is null ? null : access.OnlyOnSites ? Array(access.Sites) : JsonValue.Create(true);

    private static JsonArray Array(IEnumerable<string> texts) => new([.. texts.Select(text => (JsonNode)JsonValue.Create(text))]);

    #endregion

    #region Actions - Support

    private static IEnumerable<JsonObject> Objects(JsonNode? node) => (node as JsonArray ?? []).OfType<JsonObject>();

    private static IEnumerable<string> Texts(JsonNode? node) => (node as JsonArray ?? []).Select(Text).OfType<string>();

    private static string? Text(JsonNode? node) => node is JsonValue value && value.TryGetValue<string>(out var text) ? text : null;

    private static bool IsTrue(JsonNode? node) => node is JsonValue value && value.TryGetValue<bool>(out bool flag) && flag;

    #endregion
}
