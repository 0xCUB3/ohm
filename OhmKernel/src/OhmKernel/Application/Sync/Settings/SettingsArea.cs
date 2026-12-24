using System.Text.Json.Nodes;

using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// Settings of one kind, as sync names them: how this device has them now, and
/// how it takes on what another set. Only what an area names ever syncs, so
/// nothing about what agents may do can, nor what is about this device alone:
/// its windows, downloads, keys, paths, page zoom and the engine it runs.
///
/// A setting is named while it differs from how it starts, so a device nobody
/// set up says nothing, and one the person puts back is removed.
internal abstract class SettingsArea(string prefix) {
    #region Static Variables

    /// The member that holds a setting that is one value.
    protected const string Is = "is";

    #endregion

    #region Variables

    /// How every name of the area begins, which names it too.
    public string Name { get; } = prefix;
    protected string Prefix => Name;

    #endregion

    #region Abstract Methods

    /// Whether the device can say what it has and take on another's: not
    /// before what keeps it is open.
    public abstract bool IsReady { get; }

    /// Puts each setting that differs from how it starts in `values`, but a
    /// name alone in `withheld` for one that must not leave. `isKept` says
    /// whether the devices hold a setting already, which then says outright
    /// what it is.
    public abstract void Read(Dictionary<string, JsonObject> values, HashSet<string> withheld, Func<string, bool> isKept);

    /// Takes on each setting `changed` names: what it is, or null for as it starts.
    public abstract IReadOnlyList<Change> Take(IReadOnlyDictionary<string, JsonObject?> changed);

    #endregion

    #region Actions - Naming

    /// Whether the area has the setting `name` on this device.
    public virtual bool Owns(string name) => name.StartsWith(Prefix, StringComparison.Ordinal);

    protected static JsonObject One(JsonNode? value) => new() { [Is] = value?.DeepClone() };

    #endregion
}
