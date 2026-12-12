using System.Security.Cryptography;
using System.Text;

using OhmKernel.Contracts;

namespace OhmKernel.Application;

internal sealed partial class LoginVault {
    #region Mutators

    /// Checks the reviewed inventory and seals every replacement before any row changes.
    internal LoginVaultStatus Import(Guid owner, IReadOnlyList<LoginVaultRevision> inventory,
        IReadOnlyList<LoginImportChange> changes, double now) {
        var missing = inventory.Count == 0 ? LoginVaultStatus.Success : LoginVaultStatus.StaleRevision;
        return Access(write: changes.Count > 0, create: changes.Count > 0, ifMissing: missing, default, Apply);

        LoginVaultStatus Apply(SqliteConnection database, LoginVaultCipher cipher) {
            var expected = inventory.ToDictionary(row => row.Id);
            int matching = 0;
            bool stale = false;
            var status = VisitRows(database, [owner], row => {
                stale = !expected.TryGetValue(row.Version.Id, out var version) || version != row.Version;
                if (!stale) matching++;
                return !stale;
            }, default);
            if (status != LoginVaultStatus.Success) return status;
            if (stale || matching != expected.Count) return LoginVaultStatus.StaleRevision;
            if (!database.CanAddLogin(owner, changes.Count(change => change.Existing is null))) return LoginVaultStatus.Unavailable;

            var sealedRows = new List<(LoginVaultRevision Version, byte[] Envelope, bool IsNew)>();
            foreach (var change in changes) {
                var candidate = change.Candidate;
                byte[] password = Encoding.UTF8.GetBytes(candidate.Password);
                try {
                    if (change.Existing is not { } id) {
                        var descriptor = new LoginVaultDescriptor(change.Origin, candidate.Username, candidate.DisplayName, now, now, null, now);
                        if (!Seal(new(Guid.NewGuid(), owner, 1), descriptor, isNew: true)) return LoginVaultStatus.BadRecord;
                        continue;
                    }
                    if (!expected.TryGetValue(id, out var version)
                        || database.ReadLoginRow(id) is not { Version.Revision: < long.MaxValue } row || row.Version != version)
                        return LoginVaultStatus.StaleRevision;
                    var next = row.Version with { Revision = row.Version.Revision + 1 };
                    var replaced = cipher.OpenLogin(row, (saved, previous) => Seal(next, saved with {
                        Username = candidate.Username,
                        DisplayName = candidate.DisplayName ?? saved.DisplayName,
                        UpdatedAt = now,
                        PasswordChangedAt = previous.SequenceEqual(password) ? saved.PasswordChangedAt ?? saved.UpdatedAt : now,
                    }, isNew: false) ? LoginVaultStatus.Success : LoginVaultStatus.BadRecord);
                    if (replaced != LoginVaultStatus.Success) return replaced;
                } finally {
                    CryptographicOperations.ZeroMemory(password);
                }

                bool Seal(LoginVaultRevision version, LoginVaultDescriptor descriptor, bool isNew) {
                    var notes = candidate.Note;
                    if (notes?.Length > LoginVaultDescriptor.MaximumNotesLength) {
                        int end = LoginVaultDescriptor.MaximumNotesLength;
                        notes = notes[..(char.IsHighSurrogate(notes[end - 1]) ? end - 1 : end)];
                    }
                    descriptor = descriptor with {
                        Notes = notes ?? descriptor.Notes,
                        OneTimeCodeLink = candidate.OneTimeCodeLink ?? descriptor.OneTimeCodeLink,
                    };
                    if (!descriptor.IsValid || !LoginVaultCipher.ValidPassword(password)) return false;
                    var envelope = cipher.SealLogin(version, descriptor, password);
                    if (envelope.Length > LoginVaultCipher.MaximumEnvelopeBytes) return false;
                    sealedRows.Add((version, envelope, isNew));
                    return true;
                }
            }
            foreach (var (version, envelope, isNew) in sealedRows) {
                if (isNew) database.AddLogin(version, envelope);
                else database.ReplaceLogin(version, envelope);
            }
            return LoginVaultStatus.Success;
        }
    }

    #endregion
}
