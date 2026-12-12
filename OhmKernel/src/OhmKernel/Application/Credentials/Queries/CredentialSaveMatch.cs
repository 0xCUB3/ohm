using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The most recent record for the same account as `Username`, compared after
/// canonical composition and ignoring case. Every record carries its username;
/// no password crosses.
public sealed record CredentialSaveMatch(string Username, IReadOnlyList<CredentialRecord> Records) : Query<CredentialChoice> {
    #region Actions - Answering

    internal override CredentialChoice Answer(OhmApp app) {
        return new(CredentialRecord.Matching(Username, Records)?.Id);
    }

    #endregion
}
