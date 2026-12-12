using OhmKernel.Contracts;
using OhmKernel.Domain;

namespace OhmKernel.Application;

#region Types

/// A choice the native host can present to the interface. The handle is
/// ephemeral and an account hint never contains the full username.
public sealed record LoginSuggestion(Guid Handle, string Label, string AccountHint);

/// The choices for one field offer at its canonical origin.
public sealed record LoginFillOffer(string Origin, IReadOnlyList<LoginSuggestion> Suggestions) {
    #region Variables

    internal string SpaceLabel { get; init; } = "";
    internal bool GeneratesPassword { get; init; }
    internal bool FillsCode { get; init; }

    #endregion
}

/// A submitted login that the person may choose to save or update.
public sealed record LoginSaveOffer(Guid Handle, string Origin, string AccountHint, Guid SpaceId, string SpaceLabel, bool Updates);

/// Facts the native host attests from the live engine and application window.
/// A frame ID must identify a specific document. The credential channel is
/// private only with native routing installed and no agent or privileged
/// inspection active. Trusted input and Space grants come from the host.
internal sealed record LoginPageContext(Guid WindowId, Guid PageId, ContentFrame Frame, bool IsForeground,
    bool HasPrivateCredentialChannel, bool PasswordsHandledElsewhere, bool HasTrustedInput,
    IReadOnlySet<SpaceAccessAssignment> NativeSpaceGrants);

internal sealed record LoginFormTarget(string FormId, int ReadingId);

internal sealed record LoginFillFields(int? Username, int Password, IReadOnlyList<int>? GeneratedFields = null,
    OneTimeCodeFields? CodeFields = null);

internal sealed record LoginGenerationFields(IReadOnlyList<PasswordRequirements> Requirements, IReadOnlyList<int> Fields);

/// Supplies a value from the authenticated native submission's current reading.
internal delegate ReadOnlySpan<byte> SubmittedLoginValue(int field);

/// Delivers a selected login directly to the page. The host rechecks document,
/// origin, reading and live fields before writing. The caller may use the
/// password only during the call and must never forward it to the interface.
internal delegate LoginVaultStatus LoginFillSink(LoginPageContext page, LoginFormTarget form, LoginFillFields fields,
    string username, ReadOnlySpan<byte> password, LoginVaultRevision? deliveredRevision);

#endregion
