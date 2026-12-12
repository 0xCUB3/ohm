using OhmKernel.Contracts;

namespace OhmKernel.Application;

#region Types

internal sealed record CardChoice(Guid Handle, string Label, string Detail);

#endregion

/// Payment cards are shared across regular Spaces. Only the native panel can see
/// a card after verification, and a verified fill is bound to one field and document.
internal sealed class HostedCardSession(OhmApp app, LoginVault vault, Guid windowId, LoginManagement settings) {
    #region Variables

    private FillRequest? fill;
    private SaveRequest? save;
    private Timer? saveExpiry;

    #endregion

    #region Actions - Settings

    internal LoginVaultStatus List(string search, out IReadOnlyList<SavedCard> cards, out IReadOnlyList<SavedAddress> addresses) {
        lock (app.Gate) {
            cards = [];
            addresses = [];
            if (!settings.ShowsSettings()) return LoginVaultStatus.NoOffer;
            var status = vault.ReadCards(out var records);
            if (status != LoginVaultStatus.Success) return status;
            status = vault.ReadAddresses(out addresses);
            if (status != LoginVaultStatus.Success) return status;
            var words = search.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);
            cards = [.. records.Where(card => card.Matches(words)).OrderBy(card => card.Title, StringComparer.CurrentCultureIgnoreCase)
                .ThenBy(card => card.LastFour, StringComparer.Ordinal)];
            return LoginVaultStatus.Success;
        }
    }

    internal LoginVaultStatus Read(Guid id, long revision, out CardRecord? card) {
        lock (app.Gate) {
            card = null;
            return settings.ShowsSettings() ? vault.ReadCard(id, revision, out card) : LoginVaultStatus.NoOffer;
        }
    }

    internal LoginVaultStatus Save(CardRecord card, long revision) {
        lock (app.Gate) {
            return settings.ShowsSettings() ? vault.SaveCard(card, revision) : LoginVaultStatus.NoOffer;
        }
    }

    internal LoginVaultStatus Delete(Guid id, long revision) {
        lock (app.Gate) {
            return settings.ShowsSettings() ? vault.RemoveCard(id, revision) : LoginVaultStatus.NoOffer;
        }
    }

    #endregion

    #region Actions - Filling

    internal IReadOnlyList<CardChoice> OfferFill(LoginPageContext page, LoginFormTarget target, CredentialFormFacts facts) {
        lock (app.Gate) {
            fill = null;
            if (!page.HasTrustedInput || Scope(page, CredentialUse.Fill) is not { } scope || facts.FocusedField is not int focused
                || AutofillSection.Understand(facts.Fields, focused)?.Kind != AutofillSectionKind.Card
                || vault.ReadCards(out var cards) != LoginVaultStatus.Success)
                return [];
            var choices = cards.Select(card => new FillChoice(Guid.NewGuid(), card))
                .OrderBy(choice => choice.Card.Network, StringComparer.CurrentCultureIgnoreCase)
                .ThenBy(choice => choice.Card.LastFour, StringComparer.Ordinal).ToArray();
            if (choices.Length == 0) return [];
            fill = new(new(scope, page.PageId, page.Frame.Id), target, facts.Fields, focused, choices);
            return choices.Select(choice => new CardChoice(choice.Handle, choice.Card.Network,
                $"{choice.Card.Masked} · {choice.Card.Expiry}")).ToArray();
        }
    }

    internal LoginVaultStatus Fill(LoginPageContext page, Guid handle, bool verified, AddressFillSink sink) {
        lock (app.Gate) {
            var request = fill;
            fill = null;
            if (!verified || !page.HasTrustedInput || request is null || !request.Page.Matches(page, Scope(page, CredentialUse.Fill))
                || request.Choices.FirstOrDefault(choice => choice.Handle == handle) is not { } choice)
                return LoginVaultStatus.StaleRevision;
            var status = vault.ReadCard(choice.Card.Id, choice.Card.Revision, out var card);
            if (status != LoginVaultStatus.Success || card is null) return status;
            var plan = new CardFill(request.Fields, request.Focused, card).AnswerWithoutApp(new(app.Clock.Now));
            return plan.Values.Count == 0 ? LoginVaultStatus.NoOffer : sink(request.Form, request.Focused, plan.Values);
        }
    }

    #endregion

    #region Actions - Saving a submitted card

    internal bool Capture(LoginPageContext page, CredentialFormFacts facts, LoginPageReport report) {
        lock (app.Gate) {
            if (!page.HasTrustedInput || facts.Submission?.SendsForm != true || Scope(page, CredentialUse.OfferSave) is not { } scope
                || report.CaptureCard(facts, new(app.Clock.Now)) is not { } card || !vault.CanOfferCard(card))
                return false;
            if (save is { } previous && previous.Page.Matches(page, scope) && previous.Card.Number == card.Number) return false;
            save = new(new(scope, page.PageId, page.Frame.Id), card with { Id = Guid.NewGuid() },
                new(scope.Origin, app.Clock.Now.ToUnixTimeMilliseconds() / 1000d), Guid.NewGuid());
            saveExpiry?.Dispose();
            Guid id = save.Card.Id;
            saveExpiry = new(_ => Expire(id), null, TimeSpan.FromSeconds(CredentialPendingCandidate.Lifetime),
                Timeout.InfiniteTimeSpan);
            fill = null;
            return true;
        }
    }

    internal CardChoice? SaveOffer(LoginPageContext page) {
        lock (app.Gate) {
            if (save is not { } current || !CanKeep(page, current)) {
                ClearSave();
                return null;
            }
            if (current.Page.DocumentId != page.Frame.Id) {
                current = current with { Page = current.Page with { DocumentId = page.Frame.Id }, Handle = Guid.NewGuid() };
                save = current;
            }
            return new(current.Handle, "Save", SavedCard.Describe(current.Card, 0).Detail);
        }
    }

    internal LoginVaultStatus Save(LoginPageContext page, Guid handle, bool dismiss) {
        lock (app.Gate) {
            var current = save;
            if (!page.HasTrustedInput || current?.Handle != handle
                || !current.Page.Matches(page, Scope(page, CredentialUse.OfferSave)) || !CanKeep(page, current))
                return LoginVaultStatus.StaleRevision;
            ClearSave();
            return dismiss ? LoginVaultStatus.Success : vault.SaveCard(current.Card, 0, submitted: true);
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
        page.WindowId == windowId && LoginPageScope.Current(app, page, use) is { } scope
        && app.Device.OpenWindow(windowId)?.Tab(scope.SpaceId) == scope.TabId ? scope : null;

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
            if (save?.Card.Id == id) ClearSave();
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

    private sealed record FillChoice(Guid Handle, SavedCard Card);
    private sealed record FillRequest(Assignment Page, LoginFormTarget Form, IReadOnlyList<FormField> Fields, int Focused,
        IReadOnlyList<FillChoice> Choices);
    private sealed record SaveRequest(Assignment Page, CardRecord Card, CredentialPendingCandidate Pending, Guid Handle);

    #endregion
}
