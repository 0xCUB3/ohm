using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Plans an HTTP Basic/Digest challenge from eligibility and attempt facts.
/// A stored credential is tried once on a secure origin before prompting.
/// A failure marks a matching attempted credential as rejected.
public sealed record HttpAuthenticationChallengePlan(
    bool AllowsCredentialSaving,
    bool IsSecureOrigin,
    int PreviousFailureCount,
    bool HasStoredCredential,
    bool AttemptedSameProtectionSpace) : StandaloneQuery<HttpAuthenticationDecision> {
    #region Actions - Answering

    internal override HttpAuthenticationDecision Answer(StandaloneContext context) {
        var rejected = PreviousFailureCount > 0 && AttemptedSameProtectionSpace;
        var usesStored = AllowsCredentialSaving && PreviousFailureCount == 0 && IsSecureOrigin && HasStoredCredential;
        var allowsSaving = AllowsCredentialSaving && IsSecureOrigin;
        return new(usesStored, rejected, allowsSaving);
    }

    #endregion
}
