using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The notice for a feature Windows' shell reports the engine would have
/// shown, numbered `Feature` in the shell's `UnavailableFeature` order: the
/// notice for that feature, or the general one for a number a newer shell
/// sends before Ohm has words for it, as the Mac's
/// `ChromiumUnavailableFeatureNotice.fallback` does.
public sealed record UnavailableFeatureNotice(int Feature) : StandaloneQuery<ChosenNotice> {
    #region Actions - Answering

    internal override ChosenNotice Answer(StandaloneContext context) => new(ToastNotice.ForShellFeature(Feature));

    #endregion
}
