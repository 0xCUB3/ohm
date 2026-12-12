using OhmKernel.Contracts;

namespace OhmKernel.Application;

internal sealed record SavedAddress(AddressRecord Record, long Revision);

internal sealed partial class LoginVault {
    #region Actions - Addresses

    // The empty owner reserves a profile-wide namespace that no Space may own.
    internal LoginVaultStatus ReadAddresses(out IReadOnlyList<SavedAddress> records) {
        var found = new List<SavedAddress>();
        var status = Access(false, false, LoginVaultStatus.Success, default, (database, cipher) =>
            VisitAddresses(database, cipher, address => { found.Add(address); return true; }));
        records = status == LoginVaultStatus.Success ? found : [];
        return status;
    }

    internal LoginVaultStatus ReadAddress(Guid id, long revision, out AddressRecord? address) {
        AddressRecord? found = null;
        var status = Access(false, false, LoginVaultStatus.StaleRevision, default, (database, cipher) => {
            if (database.ReadLoginRow(id) is not { } row || row.Version.Owner != Guid.Empty || row.Version.Revision != revision)
                return LoginVaultStatus.StaleRevision;
            found = cipher.OpenAddress(row);
            return found is null ? LoginVaultStatus.BadRecord : LoginVaultStatus.Success;
        });
        address = found;
        return status;
    }

    internal LoginVaultStatus SaveAddress(AddressRecord address, long revision, bool submitted = false) {
        try {
            address = (address with {
                StreetLines = address.Lines,
                Country = address.Country.ToUpperInvariant()
            }).Validated();
        } catch (Rejected) {
            return LoginVaultStatus.BadRecord;
        }
        if (address.Id == Guid.Empty || revision < 0 || revision == long.MaxValue) return LoginVaultStatus.BadRecord;
        return Access(true, revision == 0, LoginVaultStatus.StaleRevision, default, (database, cipher) => {
            var existing = database.ReadLoginRow(address.Id);
            if (revision == 0 && existing is not null || revision != 0 && (existing is null
                    || existing.Version.Owner != Guid.Empty || existing.Version.Revision != revision))
                return LoginVaultStatus.StaleRevision;
            if (existing is not null && cipher.OpenAddress(existing) is null) return LoginVaultStatus.BadRecord;
            if (submitted) {
                var status = VisitAddresses(database, cipher, entry => !AddressPresentation.SameLocation(entry.Record, address));
                if (status != LoginVaultStatus.Success) return status;
            }
            var version = new LoginVaultRevision(address.Id, Guid.Empty, revision + 1);
            var envelope = cipher.SealAddress(version, address);
            if (existing is null) {
                if (!database.CanAddLogin(Guid.Empty)) return LoginVaultStatus.Unavailable;
                database.AddVaultRow(version, LoginVaultRecordKind.Address, envelope);
            } else {
                database.ReplaceVaultRow(version, LoginVaultRecordKind.Address, envelope);
            }
            return LoginVaultStatus.Success;
        });
    }

    internal LoginVaultStatus RemoveAddress(Guid id, long revision) =>
        Access(true, false, LoginVaultStatus.StaleRevision, default, (database, cipher) => {
            if (database.ReadLoginRow(id) is not { } row || row.Version.Owner != Guid.Empty || row.Version.Revision != revision)
                return LoginVaultStatus.StaleRevision;
            if (cipher.OpenAddress(row) is null) return LoginVaultStatus.BadRecord;
            database.RemoveLogin(id);
            return LoginVaultStatus.Success;
        });

    private static LoginVaultStatus VisitAddresses(SqliteConnection database, LoginVaultCipher cipher, Func<SavedAddress, bool> visit) {
        var status = LoginVaultStatus.Success;
        database.VisitAutofillRows(LoginVaultRecordKind.Address, row => {
            if (cipher.OpenAddress(row) is not { } address) {
                status = LoginVaultStatus.BadRecord;
                return false;
            }
            if (visit(new(address, row.Version.Revision))) return true;
            status = LoginVaultStatus.NoOffer;
            return false;
        });
        return status;
    }

    #endregion
}
