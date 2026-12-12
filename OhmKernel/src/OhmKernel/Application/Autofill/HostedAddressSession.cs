using OhmKernel.Contracts;

namespace OhmKernel.Application;

#region Types

internal sealed record AddressChoice(Guid Handle, string Label);

internal delegate LoginVaultStatus AddressFillSink(LoginFormTarget form, int focused, IReadOnlyList<AutofillValue> values);

#endregion

/// Profile-wide address capture and fill, bound to the same active page scope as logins.
internal sealed class HostedAddressSession(OhmApp app, LoginVault vault, Guid windowId, LoginManagement settings) {
    #region Variables

    private FillRequest? fill;
    private SaveRequest? save;
    private Timer? saveExpiry;

    #endregion

    #region Actions - Settings

    internal LoginVaultStatus List(string search, out IReadOnlyList<SavedAddress> addresses) {
        lock (app.Gate) {
            addresses = [];
            if (!settings.ShowsSettings()) return LoginVaultStatus.NoOffer;
            var status = vault.ReadAddresses(out var found);
            if (status == LoginVaultStatus.Success) addresses = AddressPresentation.Search(found, search);
            return status;
        }
    }

    internal LoginVaultStatus Save(AddressRecord address, long revision) {
        lock (app.Gate) {
            return settings.ShowsSettings() ? vault.SaveAddress(address, revision) : LoginVaultStatus.NoOffer;
        }
    }

    internal LoginVaultStatus Delete(Guid id, long revision) {
        lock (app.Gate) {
            return settings.ShowsSettings() ? vault.RemoveAddress(id, revision) : LoginVaultStatus.NoOffer;
        }
    }

    #endregion

    #region Actions - Filling

    internal IReadOnlyList<AddressChoice> OfferFill(LoginPageContext page, LoginFormTarget target, CredentialFormFacts facts) {
        lock (app.Gate) {
            if (!page.HasTrustedInput || Scope(page, CredentialUse.Fill) is not { } scope || facts.FocusedField is not int focused
                || AutofillSection.Understand(facts.Fields, focused)?.Kind != AutofillSectionKind.Address
                || vault.ReadAddresses(out var records) != LoginVaultStatus.Success)
                return [];
            var choices = AddressPresentation.Search(records, "").Where(entry =>
                    Plan(facts.Fields, focused, entry.Record).Count > 0)
                .Select(entry => new FillChoice(Guid.NewGuid(), entry.Record.Id, entry.Revision)).ToArray();
            if (choices.Length == 0) return [];
            fill = new(new(scope, page.PageId, page.Frame.Id), target, facts.Fields, focused, choices);
            // A label typed into Settings can itself contain an address. Keep
            // it in the native editor, along with all the other record fields.
            return choices.Select((choice, index) => new AddressChoice(choice.Handle, $"Address {index + 1}")).ToArray();
        }
    }

    internal LoginVaultStatus Fill(LoginPageContext page, Guid handle, AddressFillSink sink) {
        lock (app.Gate) {
            var current = fill;
            fill = null;
            if (!page.HasTrustedInput || current is null || !current.Page.Matches(page, Scope(page, CredentialUse.Fill))
                || current.Choices.FirstOrDefault(choice => choice.Handle == handle) is not { } choice)
                return LoginVaultStatus.StaleRevision;
            var status = vault.ReadAddress(choice.Id, choice.Revision, out var address);
            if (status != LoginVaultStatus.Success || address is null) return status;
            var values = Plan(current.Fields, current.Focused, address);
            return values.Count == 0 ? LoginVaultStatus.NoOffer : sink(current.Form, current.Focused, values);
        }
    }

    private IReadOnlyList<AutofillValue> Plan(IReadOnlyList<FormField> fields, int focused, AddressRecord address) =>
        new AddressFill(fields, focused, address).AnswerWithoutApp(new(app.Clock.Now)).Values;

    #endregion

    #region Actions - Saving a submitted address

    internal bool Capture(LoginPageContext page, CredentialFormFacts facts, LoginPageReport report) {
        lock (app.Gate) {
            if (!page.HasTrustedInput || facts.Submission?.SendsForm != true || Scope(page, CredentialUse.OfferSave) is not { } scope
                || report.CaptureAddress(facts, new(app.Clock.Now)) is not { } address
                || vault.ReadAddresses(out var records) != LoginVaultStatus.Success
                || records.Any(entry => AddressPresentation.SameLocation(entry.Record, address)))
                return false;
            if (save is { } previous && previous.Page.Matches(page, scope)
                && AddressPresentation.SameLocation(previous.Address, address)) return false;
            save = new(new(scope, page.PageId, page.Frame.Id), address with { Id = Guid.NewGuid(), Label = "Address" },
                new(scope.Origin, app.Clock.Now.ToUnixTimeMilliseconds() / 1000d), Guid.NewGuid());
            saveExpiry?.Dispose();
            Guid id = save.Address.Id;
            saveExpiry = new(_ => Expire(id), null, TimeSpan.FromSeconds(CredentialPendingCandidate.Lifetime),
                Timeout.InfiniteTimeSpan);
            fill = null;
            return true;
        }
    }

    internal Guid? SaveOffer(LoginPageContext page) {
        lock (app.Gate) {
            if (save is not { } current || !CanKeep(page, current)) {
                ClearSave();
                return null;
            }
            if (current.Page.DocumentId != page.Frame.Id) {
                current = current with { Page = current.Page with { DocumentId = page.Frame.Id }, Handle = Guid.NewGuid() };
                save = current;
            }
            return current.Handle;
        }
    }

    internal LoginVaultStatus Save(LoginPageContext page, Guid handle, bool dismiss) {
        lock (app.Gate) {
            var current = save;
            if (!page.HasTrustedInput || current?.Handle != handle
                || !current.Page.Matches(page, Scope(page, CredentialUse.OfferSave)) || !CanKeep(page, current))
                return LoginVaultStatus.StaleRevision;
            ClearSave();
            return dismiss ? LoginVaultStatus.Success : vault.SaveAddress(current.Address, 0, submitted: true);
        }
    }

    private bool CanKeep(LoginPageContext page, SaveRequest candidate) =>
        candidate.Page.PageId == page.PageId && Scope(page, CredentialUse.OfferSave) is { } scope
        && candidate.Page.Scope.SameAssignment(scope) && candidate.Pending.SaveValidity(scope.Origin,
            app.Clock.Now.ToUnixTimeMilliseconds() / 1000d) == CredentialSaveValidity.Accepted;

    #endregion

    #region Actions - Scope

    internal bool HasSaveOffer(LoginPageContext page, Guid handle) {
        lock (app.Gate) {
            return save is { } candidate && candidate.Handle == handle
                && candidate.Page.DocumentId == page.Frame.Id && CanKeep(page, candidate);
        }
    }

    internal bool IsCurrent(LoginPageContext page) {
        lock (app.Gate) {
            if (save is { } candidate) return candidate.Page.Matches(page, Scope(page, CredentialUse.OfferSave)) && CanKeep(page, candidate);
            return fill is not { } choice || choice.Page.Matches(page, Scope(page, CredentialUse.Fill));
        }
    }

    private LoginPageScope? Scope(LoginPageContext page, CredentialUse use) =>
        page.WindowId == windowId ? LoginPageScope.Current(app, page, use) : null;

    #endregion

    #region Mutators

    internal void DismissFill() {
        lock (app.Gate) fill = null;
    }

    internal void Clear() {
        lock (app.Gate) {
            fill = null;
            ClearSave();
        }
    }

    private void Expire(Guid id) {
        lock (app.Gate) {
            if (save?.Address.Id == id) ClearSave();
        }
    }

    private void ClearSave() {
        save = null;
        saveExpiry?.Dispose();
        saveExpiry = null;
    }

    #endregion

    #region Types

    private sealed record Assignment(LoginPageScope Scope, Guid PageId, string DocumentId) {
        #region Actions - Scope

        internal bool Matches(LoginPageContext page, LoginPageScope? current) =>
            current is not null && PageId == page.PageId && DocumentId == page.Frame.Id && Scope.SameAssignment(current);

        #endregion
    }

    private sealed record FillChoice(Guid Handle, Guid Id, long Revision);
    private sealed record FillRequest(Assignment Page, LoginFormTarget Form, IReadOnlyList<FormField> Fields, int Focused,
        IReadOnlyList<FillChoice> Choices);
    private sealed record SaveRequest(Assignment Page, AddressRecord Address, CredentialPendingCandidate Pending, Guid Handle);

    #endregion
}
