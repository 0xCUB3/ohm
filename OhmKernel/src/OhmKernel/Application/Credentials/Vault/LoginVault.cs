using System.Security.Cryptography;

using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// A profile-local SQLite file. Each operation unwraps the key for one
/// transaction. An immediate transaction serializes revision checks across
/// connections and processes.
internal sealed partial class LoginVault {
    #region Static Variables

    internal const string FileName = "login-vault.sqlite";
    internal const int MaximumWrappedKeyBytes = 16 * 1024;
    internal const int MaximumRecordsPerSpace = 4_096;
    internal const int FileVersion = 1;
    private const int UserDpapi = 1;

    #endregion

    #region Variables

    private readonly string path;
    private readonly ILoginVaultProtection protection;

    #endregion

    #region Constructors

    internal LoginVault(string profileRoot, ILoginVaultProtection protection) {
        if (!Path.IsPathFullyQualified(profileRoot)) throw new ArgumentException("The vault needs a host-owned profile root.");
        path = Path.Combine(Path.GetFullPath(profileRoot), FileName);
        this.protection = protection;
    }

    #endregion

    #region Actions - Inventory

    internal LoginVaultInventory Inventory(IReadOnlyList<Guid> owners, CancellationToken cancellation = default) {
        var entries = new List<LoginVaultEntry>();
        var status = Visit(owners, entry => {
            entries.Add(entry);
            return true;
        }, cancellation);
        return new(status, status == LoginVaultStatus.Success ? entries.AsReadOnly() : []);
    }

    /// Walks the selected owners in order, without keeping a plaintext index.
    /// A descriptor-less entry marks a row that could not be authenticated or read.
    internal LoginVaultStatus Visit(IReadOnlyList<Guid> owners, Func<LoginVaultEntry, bool> visit,
        CancellationToken cancellation) =>
        Access(write: false, create: false, ifMissing: LoginVaultStatus.Success, cancellation,
            (database, cipher) => Visit(database, cipher, owners, visit, cancellation));

    /// Visits authenticated records with a borrowed password. Null descriptors mark damaged rows.
    internal LoginVaultStatus VisitLogins(IReadOnlyList<Guid> owners, VisitLogin visit, CancellationToken cancellation = default) =>
        Access(write: false, create: false, ifMissing: LoginVaultStatus.Success, cancellation, (database, cipher) =>
            VisitRows(database, owners, row => {
                var status = cipher.OpenLogin(row, (descriptor, password) => {
                    visit(row.Version, descriptor, password);
                    return LoginVaultStatus.Success;
                });
                if (status != LoginVaultStatus.Success) visit(row.Version, null, []);
                return true;
            }, cancellation));

    internal LoginVaultStatus Read(LoginVaultRevision version, OpenLogin consume, CancellationToken cancellation = default) {
        if (!ValidRevision(version)) return LoginVaultStatus.BadRecord;
        return Access(write: false, create: false, ifMissing: LoginVaultStatus.StaleRevision, cancellation, (database, cipher) =>
            database.ReadLoginRow(version.Id) is { } row && row.Version == version
                ? cipher.OpenLogin(row, consume) : LoginVaultStatus.StaleRevision);
    }

    private static LoginVaultStatus Visit(SqliteConnection database, LoginVaultCipher cipher, IReadOnlyList<Guid> owners,
        Func<LoginVaultEntry, bool> visit, CancellationToken cancellation) => VisitRows(database, owners, row => {
            LoginVaultDescriptor? readable = null;
            _ = cipher.OpenLogin(row, (descriptor, _) => {
                readable = descriptor;
                return LoginVaultStatus.Success;
            });
            return visit(new(row.Version, readable));
        }, cancellation);

    private static LoginVaultStatus VisitRows(SqliteConnection database, IReadOnlyList<Guid> owners,
        Func<LoginVaultRow, bool> visit, CancellationToken cancellation) {
        foreach (var owner in owners) {
            int count = 0;
            bool finished = database.VisitLoginRows(owner, row => {
                cancellation.ThrowIfCancellationRequested();
                return ++count <= MaximumRecordsPerSpace && visit(row);
            });
            if (!finished) return count > MaximumRecordsPerSpace ? LoginVaultStatus.Unavailable : LoginVaultStatus.Success;
        }
        return LoginVaultStatus.Success;
    }

    #endregion

    #region Mutators

    internal LoginVaultWrite Create(Guid owner, LoginVaultDescriptor descriptor, ReadOnlyMemory<byte> password,
        CancellationToken cancellation = default) =>
        Create(owner, descriptor, password, [], cancellation);

    /// Commits a first page save only while no login for the canonical origin
    /// names this account in the Space's group. The check and insert share a transaction.
    internal LoginVaultWrite Create(Guid owner, LoginVaultDescriptor descriptor, ReadOnlyMemory<byte> password,
        IReadOnlyList<Guid> checkOwners, CancellationToken cancellation) {
        if (owner == Guid.Empty || !descriptor.IsValid || !LoginVaultCipher.ValidPassword(password.Span))
            return new(LoginVaultStatus.BadRecord);
        var created = new LoginVaultRevision(Guid.NewGuid(), owner, 1);
        var status = Access(write: true, create: true, ifMissing: LoginVaultStatus.Unavailable, cancellation, (database, cipher) => {
            bool match = false;
            var scanned = Visit(database, cipher, checkOwners, entry => !(match = Matches(entry, descriptor)), cancellation);
            if (scanned != LoginVaultStatus.Success) return scanned;
            if (match || database.ReadLoginRow(created.Id) is not null) return LoginVaultStatus.StaleRevision;
            if (!database.CanAddLogin(owner)) return LoginVaultStatus.Unavailable;
            database.AddLogin(created, cipher.SealLogin(created, descriptor, password.Span));
            return LoginVaultStatus.Success;
        });
        return new(status, status == LoginVaultStatus.Success ? created : null);
    }

    internal static bool Matches(LoginVaultEntry entry, LoginVaultDescriptor candidate) =>
        entry.Descriptor is { } saved && (candidate.HttpAuthentication is { } authentication
            ? saved.MatchesProtectionSpace(candidate.Origin, authentication)
                && string.Equals(candidate.Username, saved.Username, StringComparison.Ordinal)
            : (saved.Fills(candidate.Origin) || candidate.Sites.Any(saved.Fills))
                && MatchesAccount(candidate.Username, saved.Account(entry.Version.Id)));

    private static bool MatchesAccount(string username, CredentialRecord record) =>
        username.Length > 0 && CredentialRecord.Matching(username, [record]) is not null;

    internal LoginVaultWrite Update(LoginVaultRevision expected, LoginVaultDescriptor descriptor, ReadOnlyMemory<byte> password,
        CancellationToken cancellation = default) {
        if (!descriptor.IsValid || !LoginVaultCipher.ValidPassword(password.Span)) return new(LoginVaultStatus.BadRecord);
        return Replace(expected, expected.Owner, (database, cipher, next, saved) =>
            database.ReplaceLogin(next, cipher.SealLogin(next, descriptor with { LastUsedAt = saved.LastUsedAt }, password.Span)),
            cancellation);
    }

    /// Records use at the delivered revision without invalidating an open editor.
    internal LoginVaultStatus RecordFill(LoginVaultRevision expected, CredentialOrigin origin, double usedAt) {
        if (!ValidRevision(expected) || !double.IsFinite(usedAt))
            return LoginVaultStatus.BadRecord;
        return Access(write: true, create: false, ifMissing: LoginVaultStatus.StaleRevision, default, (database, cipher) => {
            if (database.ReadLoginRow(expected.Id) is not { } row || row.Version != expected) return LoginVaultStatus.StaleRevision;
            return cipher.OpenLogin(row, (descriptor, password) => {
                if (!descriptor.Fills(origin)) return LoginVaultStatus.StaleRevision;
                if (descriptor.LastUsedAt is { } last && last >= usedAt) return LoginVaultStatus.Success;
                database.ReplaceLogin(expected, cipher.SealLogin(expected, descriptor with { LastUsedAt = usedAt }, password));
                return LoginVaultStatus.Success;
            });
        });
    }

    internal LoginVaultWrite Move(LoginVaultRevision expected, Guid destination, CancellationToken cancellation = default) =>
        Replace(expected, destination, replace: null, cancellation);

    internal LoginVaultStatus Edit(LoginVaultRevision expected, IReadOnlyList<Guid> owners, EditLogin edit,
        ReadOnlyMemory<byte> password) {
        if (!ValidRevision(expected) || expected.Revision == long.MaxValue || !LoginVaultCipher.ValidPassword(password.Span))
            return LoginVaultStatus.BadRecord;
        return Access(write: true, create: false, ifMissing: LoginVaultStatus.StaleRevision, default, (database, cipher) => {
            if (database.ReadLoginRow(expected.Id) is not { } row || row.Version != expected) return LoginVaultStatus.StaleRevision;
            return cipher.OpenLogin(row, (descriptor, previous) => {
                var edited = edit(descriptor, previous);
                if (!edited.IsValid) return LoginVaultStatus.BadRecord;
                CredentialOrigin[] sites = [edited.Origin, .. edited.Sites];
                if (edited.HttpAuthentication is null && MatchesAccount(edited.Username, descriptor.Account(expected.Id)))
                    sites = [.. sites.Where(site => !descriptor.Fills(site))];
                if ((edited.HttpAuthentication is not null || edited.Username.Length > 0) && sites.Length > 0) {
                    bool match = false;
                    var status = Visit(database, cipher, owners, entry => !(match = entry.Version.Id != expected.Id
                        && entry.Descriptor is { } saved && (edited.HttpAuthentication is not null
                            ? Matches(entry, edited)
                            : sites.Any(saved.Fills) && MatchesAccount(edited.Username, saved.Account(entry.Version.Id)))), default);
                    if (status != LoginVaultStatus.Success) return status;
                    if (match) return LoginVaultStatus.StaleRevision;
                }
                var next = expected with { Revision = expected.Revision + 1 };
                database.ReplaceLogin(next, cipher.SealLogin(next, edited, password.Span));
                return LoginVaultStatus.Success;
            });
        });
    }

    internal LoginVaultStatus Move(IReadOnlyList<LoginVaultRevision> revisions, Guid destination) {
        if (destination == Guid.Empty || !ValidSelection(revisions)) return LoginVaultStatus.BadRecord;
        return Access(write: true, create: false, ifMissing: LoginVaultStatus.StaleRevision, default, (database, cipher) => {
            var updates = new List<(LoginVaultRevision Version, byte[] Envelope)>();
            foreach (var expected in revisions) {
                if (database.ReadLoginRow(expected.Id) is not { } row || row.Version != expected) return LoginVaultStatus.StaleRevision;
                if (expected.Owner == destination) continue;
                if (expected.Revision == long.MaxValue) return LoginVaultStatus.BadRecord;
                var next = expected with { Owner = destination, Revision = expected.Revision + 1 };
                var status = cipher.OpenLogin(row, (descriptor, password) => {
                    updates.Add((next, cipher.SealLogin(next, descriptor, password)));
                    return LoginVaultStatus.Success;
                });
                if (status != LoginVaultStatus.Success) return status;
            }
            if (!database.CanAddLogin(destination, updates.Count)) return LoginVaultStatus.Unavailable;
            foreach (var (version, envelope) in updates) database.ReplaceLogin(version, envelope);
            return LoginVaultStatus.Success;
        });
    }

    internal LoginVaultStatus Remove(IReadOnlyList<LoginVaultRevision> revisions) {
        if (!ValidSelection(revisions)) return LoginVaultStatus.BadRecord;
        return Access(write: true, create: false, ifMissing: LoginVaultStatus.StaleRevision, default, (database, _) => {
            if (revisions.Any(expected => database.ReadLoginRow(expected.Id)?.Version != expected)) return LoginVaultStatus.StaleRevision;
            foreach (var revision in revisions) database.RemoveLogin(revision.Id);
            return LoginVaultStatus.Success;
        });
    }

    /// Rechecks the row envelopes under the same transaction that removes them.
    internal LoginVaultStatus RemoveUnreadable(IReadOnlyList<Guid> owners) =>
        Access(write: true, create: false, ifMissing: LoginVaultStatus.Success, default, (database, cipher) => {
            var damaged = new List<Guid>();
            var status = VisitRows(database, owners, row => {
                if (cipher.OpenLogin(row, (_, _) => LoginVaultStatus.Success) != LoginVaultStatus.Success)
                    damaged.Add(row.Version.Id);
                return true;
            }, default);
            if (status != LoginVaultStatus.Success) return status;
            foreach (var id in damaged) database.RemoveLogin(id);
            return LoginVaultStatus.Success;
        });

    private static bool ValidSelection(IReadOnlyList<LoginVaultRevision> revisions) =>
        revisions.Count > 0 && revisions.All(ValidRevision) && revisions.Select(version => version.Id).Distinct().Count() == revisions.Count;

    private LoginVaultWrite Replace(LoginVaultRevision expected, Guid owner,
        Action<SqliteConnection, LoginVaultCipher, LoginVaultRevision, LoginVaultDescriptor>? replace, CancellationToken cancellation) {
        if (!ValidRevision(expected) || owner == Guid.Empty || expected.Revision == long.MaxValue)
            return new(LoginVaultStatus.BadRecord);
        var next = expected with { Owner = owner, Revision = expected.Revision + 1 };
        var status = Access(write: true, create: false, ifMissing: LoginVaultStatus.StaleRevision, cancellation, (database, cipher) => {
            if (database.ReadLoginRow(expected.Id) is not { } row || row.Version != expected) return LoginVaultStatus.StaleRevision;
            if (owner != expected.Owner && !database.CanAddLogin(owner)) return LoginVaultStatus.Unavailable;
            return cipher.OpenLogin(row, (descriptor, password) => {
                if (replace is null) database.ReplaceLogin(next, cipher.SealLogin(next, descriptor, password));
                else replace(database, cipher, next, descriptor);
                return LoginVaultStatus.Success;
            });
        });
        return new(status, status == LoginVaultStatus.Success ? next : null);
    }

    /// Explicit removal also works for an unreadable record after the caller
    /// has presented it for recovery. There is no automatic deletion.
    internal LoginVaultStatus Delete(LoginVaultRevision expected, CancellationToken cancellation = default) {
        if (!ValidRevision(expected)) return LoginVaultStatus.BadRecord;
        return Access(write: true, create: false, ifMissing: LoginVaultStatus.StaleRevision, cancellation, (database, _) => {
            if (database.ReadLoginRow(expected.Id)?.Version != expected) return LoginVaultStatus.StaleRevision;
            database.RemoveLogin(expected.Id);
            return LoginVaultStatus.Success;
        });
    }

    private static bool ValidRevision(LoginVaultRevision version) =>
        version.Id != Guid.Empty && version.Owner != Guid.Empty && version.Revision > 0;

    #endregion

    #region Actions - Opening

    private LoginVaultStatus Access(bool write, bool create, LoginVaultStatus ifMissing, CancellationToken cancellation,
        Func<SqliteConnection, LoginVaultCipher, LoginVaultStatus> body) {
        if (cancellation.IsCancellationRequested) return LoginVaultStatus.Cancelled;
        if (!protection.IsAvailable || !AesGcm.IsSupported) return LoginVaultStatus.Unavailable;
        try {
            var attributes = Attributes();
            if (attributes is null && !create) return ifMissing;
            if ((attributes & (FileAttributes.Directory | FileAttributes.ReparsePoint)) is { } flags && flags != 0)
                return LoginVaultStatus.Unavailable;
            using var database = SqliteConnection.Open(path, Sqlite.OpenReadWrite | (create ? Sqlite.OpenCreate : 0));
            database.Execute("PRAGMA trusted_schema = OFF; PRAGMA synchronous = FULL;");
            LoginVaultStatus status = LoginVaultStatus.Unavailable;
            database.InTransaction(() => {
                cancellation.ThrowIfCancellationRequested();
                status = Open(database, create, ifMissing, body);
                // On a cancelled write SQLite rolls back both schema and rows.
                if (write) cancellation.ThrowIfCancellationRequested();
            });
            return status;
        } catch (OperationCanceledException) when (cancellation.IsCancellationRequested) {
            return LoginVaultStatus.Cancelled;
        } catch (StorageException failure) {
            return failure.Reason == StorageFailure.Damaged ? LoginVaultStatus.BadRecord : LoginVaultStatus.Unavailable;
        } catch (Exception failure) when (failure is CryptographicException or DllNotFoundException or EntryPointNotFoundException
            or IOException or UnauthorizedAccessException) {
            return LoginVaultStatus.Unavailable;
        }
    }

    private FileAttributes? Attributes() {
        try {
            return File.GetAttributes(path);
        } catch (FileNotFoundException) {
            return null;
        }
    }

    private LoginVaultStatus Open(SqliteConnection database, bool create, LoginVaultStatus ifMissing,
        Func<SqliteConnection, LoginVaultCipher, LoginVaultStatus> body) {
        Span<byte> key = stackalloc byte[LoginVaultCipher.KeyBytes];
        try {
            int version = database.ReadUserVersion();
            if (version == 0 && database.IsEmptyVaultFile()) {
                if (!create) return ifMissing;
                RandomNumberGenerator.Fill(key);
                var wrapped = protection.Wrap(key, out var protectedKey);
                if (wrapped != LoginVaultStatus.Success) return wrapped;
                if (protectedKey.Length is 0 or > MaximumWrappedKeyBytes) return LoginVaultStatus.Unavailable;
                var id = Guid.NewGuid();
                using var newKey = new AesGcm(key, LoginVaultCipher.TagBytes);
                CryptographicOperations.ZeroMemory(key);
                var initialized = new LoginVaultCipher(newKey, id);
                database.CreateLoginVault(new(id, UserDpapi, protectedKey, initialized.SealKeyCheck(UserDpapi)));
                return body(database, initialized);
            }
            if (version != FileVersion) return LoginVaultStatus.Unavailable;
            if (database.ReadLoginVault() is not { } header || header.Id == Guid.Empty || header.WrappedKey.Length == 0)
                return LoginVaultStatus.BadRecord;
            if (header.Wrapping != UserDpapi) return LoginVaultStatus.Unavailable;
            var unwrapped = protection.Unwrap(header.WrappedKey, key);
            if (unwrapped != LoginVaultStatus.Success) return unwrapped;
            using var aes = new AesGcm(key, LoginVaultCipher.TagBytes);
            CryptographicOperations.ZeroMemory(key);
            var cipher = new LoginVaultCipher(aes, header.Id);
            return cipher.OpensKeyCheck(header) ? body(database, cipher) : LoginVaultStatus.BadRecord;
        } finally {
            CryptographicOperations.ZeroMemory(key);
        }
    }

    #endregion
}
