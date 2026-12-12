using System.Security.Cryptography;
using System.Text;

using OhmKernel.Contracts;

namespace OhmKernel.Application;

#region Types

internal sealed record LoginFileSpace(Guid Id, Guid Profile, string Name, string FileName);

internal sealed record LoginImportCandidate(int Row, string? Name, string Choice, bool ChangesPassword);

internal sealed record LoginImportAccount(string Website, string Username, IReadOnlyList<LoginImportCandidate> Candidates,
    bool HasSavedPassword, bool RequiresChoice, int? SuggestedRow, int RepeatedRows);

internal sealed record LoginImportIssue(int Row, string Message);

internal sealed record LoginImportPreview(Guid? Id, string Destination, string Format, IReadOnlyList<LoginImportAccount> Accounts,
    int ValidRows, IReadOnlyList<LoginImportIssue> Warnings, IReadOnlyList<LoginImportIssue> Rejections, string? Error);

[HoldsSecrets]
internal sealed record LoginImportChange(CredentialOrigin Origin, Guid? Existing, CredentialImportCandidate Candidate) {
    #region Actions - Presentation

    public override string ToString() => nameof(LoginImportChange);

    #endregion
}

internal sealed record LoginImportResult(int Imported, int Skipped, int Rejected, string? Error = null);

/// Borrows a password for native display. Index zero denotes the current password.
internal delegate LoginVaultStatus ShowImportPassword(int index, int importedCount, ReadOnlySpan<byte> password);

#endregion

/// A reviewed file is bound to one Space assignment and one vault inventory.
[HoldsSecrets]
internal sealed class LoginImportReview(LoginFileSpace space, CredentialImportPlan plan, IReadOnlyList<LoginVaultRevision> inventory) {
    #region Variables

    internal Guid Id { get; } = Guid.NewGuid();
    internal LoginFileSpace Space { get; } = space;
    internal IReadOnlyList<LoginVaultRevision> Inventory { get; } = inventory;

    #endregion

    #region Actions - Review

    public override string ToString() => nameof(LoginImportReview);

    internal static LoginImportReview Open(LoginFileSpace space, byte[] document, IReadOnlyList<ExistingCredential> existing,
        IReadOnlyList<LoginVaultRevision> inventory) {
        var file = CredentialFile.Read(document);
        var readings = file.Credentials.ToLookup(row => row.Username.Length <= CredentialRecord.MaximumUsernameLength
            && row.DisplayName?.Length is null or <= CredentialRecord.MaximumUsernameLength
            && Encoding.UTF8.GetByteCount(row.Password) <= LoginVaultCipher.MaximumPasswordBytes
            && row.OneTimeCodeLink?.Length is null or <= LoginVaultDescriptor.MaximumCodeLinkLength);
        var plan = CredentialImportPlan.For(file.Format, [.. readings[true]],
            [.. file.Rejections, .. readings[false].Select(row => new CredentialRowRejection(row.RowNumber, CredentialRowFlaw.MalformedRow))],
            existing);
        return new(space, plan, inventory);
    }

    internal LoginImportPreview Preview() => new(Id, Space.Name, plan.Format.Title,
        [.. plan.Groups.Select(group => new LoginImportAccount(group.Origin.Spelling, group.Username,
            [.. group.Candidates.Select((candidate, index) => new LoginImportCandidate(candidate.RowNumber, candidate.DisplayName,
                group.Candidates.Count == 1 ? "Use imported password" : FormattableString.Invariant($"Use imported password {index + 1}"),
                candidate.Effect.ChangesPasswords))],
            group.ExistingId is not null, group.RequiresChoice, group.SuggestedRow, group.CollapsedDuplicateRowCount))],
        plan.ValidRowCount, [.. plan.Warnings.Select(row => new LoginImportIssue(row.RowNumber, row.Caution.Message))],
        [.. plan.Rejections.Select(row => new LoginImportIssue(row.RowNumber, row.Flaw.Message))], null);

    internal LoginVaultStatus Compare(LoginVault vault, int accountRow, ShowImportPassword show) {
        var group = plan.Groups.FirstOrDefault(group => group.Candidates[0].RowNumber == accountRow);
        if (group is null) return LoginVaultStatus.NoOffer;
        int count = group.Candidates.Count;
        if (group.ExistingId is { } existingId) {
            var revision = Inventory.Single(record => record.Id == existingId);
            var status = vault.Read(revision, (_, password) => show(0, count, password));
            if (status != LoginVaultStatus.Success) return status;
        }
        for (int index = 0; index < count; index++) {
            byte[] password = Encoding.UTF8.GetBytes(group.Candidates[index].Password);
            try {
                var status = show(index + 1, count, password);
                if (status != LoginVaultStatus.Success) return status;
            } finally {
                CryptographicOperations.ZeroMemory(password);
            }
        }
        return LoginVaultStatus.Success;
    }

    internal LoginImportResult? Apply(LoginVault vault, IReadOnlyList<int> rows, double now) {
        var selected = rows.ToHashSet();
        var changes = new List<LoginImportChange>();
        foreach (var group in plan.Groups) {
            var choices = group.Candidates.Where(candidate => selected.Remove(candidate.RowNumber)).ToArray();
            if (choices.Length > 1) return null;
            if (choices is [var choice] && choice.Effect.ChangesPasswords)
                changes.Add(new(group.Origin, group.ExistingId, choice));
        }
        if (selected.Count != 0 || rows.Count != rows.Distinct().Count()) return null;
        var status = vault.Import(Space.Id, Inventory, changes, now);
        if (status == LoginVaultStatus.StaleRevision)
            return new(0, 0, 0, "This Space’s saved passwords changed during review. Choose the file again to refresh conflicts.");
        if (status != LoginVaultStatus.Success)
            return new(0, 0, 0, "Ohm couldn’t import these passwords. This Space’s passwords are unchanged.");
        return new(changes.Count, plan.ValidRowCount - changes.Count, plan.Rejections.Count);
    }

    #endregion
}
