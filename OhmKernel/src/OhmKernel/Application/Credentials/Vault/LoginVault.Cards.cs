using OhmKernel.Contracts;
using OhmKernel.Domain;

namespace OhmKernel.Application;

internal sealed partial class LoginVault {
    #region Actions - Cards

    internal LoginVaultStatus ReadCards(out IReadOnlyList<SavedCard> records) {
        var found = new List<SavedCard>();
        var status = Access(false, false, LoginVaultStatus.Success, default, (database, cipher) =>
            VisitCards(database, cipher, (card, revision) => {
                found.Add(SavedCard.Describe(card, revision));
                return true;
            }));
        records = status == LoginVaultStatus.Success ? found : [];
        return status;
    }

    internal LoginVaultStatus ReadCard(Guid id, long revision, out CardRecord? card) {
        CardRecord? found = null;
        var status = Access(false, false, LoginVaultStatus.StaleRevision, default, (database, cipher) => {
            if (database.ReadLoginRow(id) is not { } row || row.Version.Owner != Guid.Empty || row.Version.Revision != revision)
                return LoginVaultStatus.StaleRevision;
            found = cipher.OpenCard(row);
            return found is null ? LoginVaultStatus.BadRecord : LoginVaultStatus.Success;
        });
        card = found;
        return status;
    }

    internal bool CanOfferCard(CardRecord candidate) =>
        Access(false, false, LoginVaultStatus.Success, default, (database, cipher) =>
            VisitCards(database, cipher, (card, _) => card.Number != candidate.Number)) == LoginVaultStatus.Success;

    internal LoginVaultStatus SaveCard(CardRecord card, long revision, bool submitted = false) {
        if (CardNumber.Read(card.Number) is not { IsValid: true } number || card.Id == Guid.Empty
            || revision < 0 || revision == long.MaxValue)
            return LoginVaultStatus.BadRecord;
        try {
            card = (card with { Number = number.Digits, SecurityCode = null }).Validated();
        } catch (Rejected) {
            return LoginVaultStatus.BadRecord;
        }
        return Access(true, revision == 0, LoginVaultStatus.StaleRevision, default, (database, cipher) => {
            var existing = database.ReadLoginRow(card.Id);
            if (revision == 0 && existing is not null || revision != 0 && (existing is null
                    || existing.Version.Owner != Guid.Empty || existing.Version.Revision != revision))
                return LoginVaultStatus.StaleRevision;
            var previous = existing is null ? null : cipher.OpenCard(existing);
            if (existing is not null && previous is null) return LoginVaultStatus.BadRecord;
            if (card.BillingAddressId is { } billing && previous?.BillingAddressId != billing
                && (database.ReadLoginRow(billing) is not { } address || cipher.OpenAddress(address) is null))
                return LoginVaultStatus.StaleRevision;
            if (submitted) {
                var status = VisitCards(database, cipher, (entry, _) => entry.Number != card.Number);
                if (status != LoginVaultStatus.Success) return status;
            }
            var version = new LoginVaultRevision(card.Id, Guid.Empty, revision + 1);
            var envelope = cipher.SealCard(version, card);
            if (existing is null) {
                if (!database.CanAddLogin(Guid.Empty)) return LoginVaultStatus.Unavailable;
                database.AddVaultRow(version, LoginVaultRecordKind.Card, envelope);
            } else {
                database.ReplaceVaultRow(version, LoginVaultRecordKind.Card, envelope);
            }
            return LoginVaultStatus.Success;
        });
    }

    internal LoginVaultStatus RemoveCard(Guid id, long revision) =>
        Access(true, false, LoginVaultStatus.StaleRevision, default, (database, cipher) => {
            if (database.ReadLoginRow(id) is not { } row || row.Version.Owner != Guid.Empty || row.Version.Revision != revision)
                return LoginVaultStatus.StaleRevision;
            if (cipher.OpenCard(row) is null) return LoginVaultStatus.BadRecord;
            database.RemoveLogin(id);
            return LoginVaultStatus.Success;
        });

    private static LoginVaultStatus VisitCards(SqliteConnection database, LoginVaultCipher cipher,
        Func<CardRecord, long, bool> visit) {
        var status = LoginVaultStatus.Success;
        database.VisitAutofillRows(LoginVaultRecordKind.Card, row => {
            if (cipher.OpenCard(row) is not { } card) {
                status = LoginVaultStatus.BadRecord;
                return false;
            }
            if (visit(card, row.Version.Revision)) return true;
            status = LoginVaultStatus.NoOffer;
            return false;
        });
        return status;
    }

    #endregion
}
