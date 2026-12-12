using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Whether a fill request may put a saved credential or a generated password
/// into a password field of this kind.
public sealed record CredentialFill(CredentialFillSource Source, CredentialPasswordKind PasswordKind)
    : Query<CredentialFillDecision> {
    #region Actions - Answering

    internal override CredentialFillDecision Answer(OhmApp app) {
        return new(Source.Offers(PasswordKind));
    }

    #endregion
}
