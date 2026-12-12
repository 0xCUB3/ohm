namespace OhmKernel.Contracts;

/// The notice the window shows, as `UnavailableFeatureNotice` chooses it.
/// `Notice`: the notice, with its words and symbol.
public sealed record ChosenNotice(ToastNotice Notice);
