namespace OhmKernel.Contracts;

/// What a page's HTTP authentication session does for one password challenge:
/// whether it answers with a stored credential, whether an earlier stored
/// attempt was rejected and whether the prompt may offer saving.
public sealed record HttpAuthenticationDecision(
    bool UsesStoredCredential,
    bool StoredCredentialRejected,
    bool AllowsSaving);
