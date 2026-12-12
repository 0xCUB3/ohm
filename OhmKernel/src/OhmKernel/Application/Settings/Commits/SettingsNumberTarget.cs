using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// What a Settings slider sets: the core names it in the row's
/// `SettingsNumberControl`, and the platform sends it back as it came, with the
/// number the person picked, in `SetSettingsNumber`. Each case makes the
/// intent that sets its own number, so a page that sets another kind of
/// number adds a case.
[ContractUnion]
public abstract record SettingsNumberTarget {
    #region Abstract Methods

    /// The intent that sets this target to `value`, which it holds to its own
    /// range and step.
    internal abstract Intent Setting(double value);

    #endregion
}
