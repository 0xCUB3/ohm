using System.Text.Json;
using System.Text.Json.Serialization;

using OhmKernel.Application;
using OhmKernel.Contracts;

namespace OhmKernel.Native;

#region Types

internal sealed record HostedLoginChoice(Guid Handle, string Label, string? Detail);
internal sealed record HostedLoginOffer(string Title, string Origin, LoginFieldRect? Field,
    IReadOnlyList<HostedLoginChoice> Choices, string? DismissLabel, HostedLoginChoice? NotNow = null,
    HostedLoginChoice? Never = null, HostedLoginChoice? Reoffer = null, bool IsAddress = false, string? Footnote = null, bool IsCard = false);

#endregion

/// Owns the observations needed to recheck the current redacted prompt when the
/// native window answers it. Only a report being processed may contain values.
internal sealed class HostedLoginWindow(Guid windowId, LoginPageSession session, LoginManagement management,
    HostedAddressSession? addresses, HostedCardSession? cards, HostedHttpAuthentication httpAuthentication) : IDisposable {
    #region Variables

    private Observation? fill;
    private Observation? save;
    private bool answerChangedOffer;

    internal LoginManagement Management { get; } = management;
    internal HostedAddressSession? Addresses { get; } = addresses;
    internal HostedCardSession? Cards { get; } = cards;
    internal HostedHttpAuthentication HttpAuthentication { get; } = httpAuthentication;
    internal Guid WindowId { get; } = windowId;
    internal HostedLoginOffer? Offer { get; private set; }
    internal ulong OfferRevision { get; private set; }
    internal string HeldFormId => fill?.Target?.FormId ?? "";
    internal string Key { get; private set; } = "";
    private bool ShowsAutofillSave => save is not null && (Offer?.IsAddress == true || Offer?.IsCard == true);

    #endregion

    #region Actions - Observations

    internal bool Recheck(LoginPageContext context) {
        Key = "";
        bool changed = TakeAnswerChange();
        if (save is { } saved && ShowsAutofillSave) {
            if (KeepsAutofillSave(context)) return changed;
            ForgetOffers();
            if (saved.Matches(context)) OfferAutofillSave(context, saved.Facts);
            return true;
        }
        if (session.IsCurrent(context)
            && (Offer?.IsAddress != true || Addresses?.IsCurrent(context) == true)
            && (Offer?.IsCard != true || Cards?.IsCurrent(context) == true))
            return changed;
        Clear();
        return true;
    }

    private bool TakeAnswerChange() {
        bool changed = answerChangedOffer;
        answerChangedOffer = false;
        return changed;
    }

    internal bool Observe(LoginPageContext context, JsonElement body, ReadOnlyMemory<byte> json) {
        Key = "";
        if (body.ValueKind != JsonValueKind.Object) return false;
        var report = new LoginPageReport(body, json);
        if (!report.IsKnownVersion) return false;
        if (report.EventName == "fieldGeometry" && fill is { } field && field.Matches(context) && field.Target?.FormId == report.FormId
            && Offer is { Field: not null } anchored && report.FieldRect is { } rect) {
            Offer = anchored with { Field = rect };
            return true;
        }
        if (report.EventName == "key" && report.Key == "dismiss" && report.IsTrusted
            && fill is { } old && old.Matches(context) && old.Target?.FormId == report.FormId) {
            session.DismissFill();
            Addresses?.DismissFill();
            Cards?.DismissFill();
            fill = null;
            Offer = null;
            return true;
        }
        if (report.EventName == "key" && report.IsTrusted && fill is { } held && held.Matches(context)
            && held.Target?.FormId == report.FormId && report.Key is "up" or "down" or "choose") {
            if (report.Key == "choose" && !context.HasTrustedInput) return false;
            Key = report.Key;
            return true;
        }
        if (report.Facts(context.Frame) is not { } facts) return false;
        context = context with { HasTrustedInput = report.IsTrusted && context.HasTrustedInput };
        if ((facts.Event == CredentialCaptureEvent.Submit || facts.Event == CredentialCaptureEvent.Username)
            && report.Target is { } submitted) {
            bool loginCaptured = report.Capture(session, context, submitted, facts) == LoginVaultStatus.Success;
            bool cardCaptured = Cards?.Capture(context, facts, report) == true;
            bool addressCaptured = Addresses?.Capture(context, facts, report) == true;
            if (KeepsAutofillSave(context)) return false;
            if (cardCaptured || addressCaptured) return OfferAutofillSave(context, facts);
            if (!loginCaptured) return false;
            ForgetOffers();
            return true;
        }
        if (facts.Event == CredentialCaptureEvent.DocumentState) return OfferSave(context, facts);
        if (facts.Event == CredentialCaptureEvent.Focus && report.Target is { } target) return OfferFill(context, facts, report, target);
        return false;
    }

    private bool OfferFill(LoginPageContext context, CredentialFormFacts facts, LoginPageReport report, LoginFormTarget target) {
        if (save is not null) return false;
        bool hadFill = fill is not null;
        session.DismissFill();
        Addresses?.DismissFill();
        Cards?.DismissFill();
        ForgetOffers();
        if (report.FieldRect is not { } rect) return hadFill;
        if (session.OfferFill(context, target, facts, out var accounts) != LoginVaultStatus.Success || accounts is null) {
            if (Cards?.OfferFill(context, target, facts) is { Count: > 0 } cards) {
                fill = new(context.PageId, context.Frame.Id, facts, target);
                Offer = new("Ohm payment cards", facts.TopLevelOrigin.Spelling, rect,
                    cards.Select(card => new HostedLoginChoice(card.Handle, card.Label, card.Detail)).ToArray(), null, IsCard: true);
                OfferRevision++;
                return true;
            }
            if (Addresses?.OfferFill(context, target, facts) is not { Count: > 0 } choices) return hadFill;
            fill = new(context.PageId, context.Frame.Id, facts, target);
            Offer = new("Addresses", facts.TopLevelOrigin.Spelling, rect,
                choices.Select(choice => new HostedLoginChoice(choice.Handle, choice.Label, null)).ToArray(), null, IsAddress: true);
            OfferRevision++;
            return true;
        }
        fill = new(context.PageId, context.Frame.Id, facts, target);
        string title = accounts.FillsCode ? "Ohm one-time codes"
            : accounts.GeneratesPassword ? $"Strong Password for {accounts.Origin}" : $"Passwords in {accounts.SpaceLabel}";
        Offer = new(title, accounts.Origin, rect, accounts.Suggestions.Select(account =>
            new HostedLoginChoice(account.Handle, account.Label, accounts.GeneratesPassword ? null : account.AccountHint)).ToArray(), null);
        OfferRevision++;
        return true;
    }

    private bool OfferSave(LoginPageContext context, CredentialFormFacts facts) {
        if (KeepsAutofillSave(context)) return false;
        bool removedAutofillSave = ShowsAutofillSave;
        if (removedAutofillSave) ForgetOffers();
        if (session.HoldsSave(context)) {
            if (Offer?.Reoffer is not null && save?.Matches(context) == true) return false;
            PresentHeldSave(context, facts);
            return true;
        }
        if (session.OfferSave(context, facts, out var account) != LoginVaultStatus.Success || account is null) {
            if (!session.HasSaveOffer && OfferAutofillSave(context, facts)) return true;
            if (save is null || session.HasSaveOffer) return removedAutofillSave;
            ForgetOffers();
            return true;
        }
        PresentSave(context, facts, account);
        return true;
    }

    private bool KeepsAutofillSave(LoginPageContext context) =>
        save?.Matches(context) == true && Offer?.Choices.FirstOrDefault() is { } primary
        && (Offer.IsCard && Cards?.HasSaveOffer(context, primary.Handle) == true
            || Offer.IsAddress && Addresses?.HasSaveOffer(context, primary.Handle) == true);

    private bool OfferAutofillSave(LoginPageContext context, CredentialFormFacts facts) =>
        OfferCardSave(context, facts) || OfferAddressSave(context, facts);

    private bool OfferCardSave(LoginPageContext context, CredentialFormFacts facts) {
        if (Cards?.SaveOffer(context) is not { } card || Offer?.Choices.FirstOrDefault()?.Handle == card.Handle) return false;
        fill = null;
        save = new(context.PageId, context.Frame.Id, facts, null);
        Offer = new("Save card?", facts.TopLevelOrigin.Spelling, null, [new(card.Handle, card.Label, card.Detail)],
            DismissLabel: null, NotNow: new(Guid.NewGuid(), "Not Now", null), IsCard: true, Footnote: "Shared with all Spaces");
        OfferRevision++;
        return true;
    }

    private bool OfferAddressSave(LoginPageContext context, CredentialFormFacts facts) {
        if (Addresses?.SaveOffer(context) is not { } handle || Offer?.Choices.FirstOrDefault()?.Handle == handle) return false;
        fill = null;
        save = new(context.PageId, context.Frame.Id, facts, null);
        Offer = new("Save address?", facts.TopLevelOrigin.Spelling, null, [new(handle, "Save", null)],
            DismissLabel: null, NotNow: new(Guid.NewGuid(), "Not Now", null), IsAddress: true, Footnote: "Shared with all Spaces");
        OfferRevision++;
        return true;
    }

    private void PresentSave(LoginPageContext context, CredentialFormFacts facts, LoginSaveOffer account) {
        fill = null;
        save = new(context.PageId, context.Frame.Id, facts, null);
        string action = account.Updates ? "Update" : "Save";
        Offer = new($"{action} password?", account.Origin, null, [new(account.Handle, $"{action} in {account.SpaceLabel}", account.AccountHint)],
            DismissLabel: null, NotNow: new(Guid.NewGuid(), "Not Now", null), Never: new(Guid.NewGuid(), "Never for This Site", null));
        OfferRevision++;
    }

    private void PresentHeldSave(LoginPageContext context, CredentialFormFacts facts) {
        fill = null;
        save = new(context.PageId, context.Frame.Id, facts, null);
        Offer = new("", "", null, [], null, Reoffer: new(Guid.NewGuid(), "Save Password", null));
        OfferRevision++;
    }

    #endregion

    #region Actions - Answering

    internal LoginVaultStatus Choose(LoginPageContext context, Guid handle, LoginFillSink sink, AddressFillSink? addressSink,
        bool cardVerified) {
        if (Offer is not { } shown || !context.HasTrustedInput) return LoginVaultStatus.StaleRevision;
        answerChangedOffer = true;
        var currentFill = fill;
        var currentSave = save;
        ForgetOffers();
        if (shown.IsCard && Cards is { } cards) {
            if (currentFill?.Matches(context) == true && addressSink is not null)
                return cards.Fill(context, handle, cardVerified, addressSink);
            if (currentSave?.Matches(context) != true || shown.Choices.FirstOrDefault() is not { } card)
                return LoginVaultStatus.StaleRevision;
            var status = shown.NotNow?.Handle == handle ? cards.Save(context, card.Handle, dismiss: true)
                : cards.Save(context, handle, dismiss: false);
            if (status == LoginVaultStatus.Success) OfferAutofillSave(context, currentSave.Facts);
            return status;
        }
        if (shown.IsAddress && Addresses is { } addresses) {
            if (currentFill?.Matches(context) == true && addressSink is not null) return addresses.Fill(context, handle, addressSink);
            if (currentSave?.Matches(context) != true || shown.Choices.FirstOrDefault() is not { } address)
                return LoginVaultStatus.StaleRevision;
            var status = shown.NotNow?.Handle == handle ? addresses.Save(context, address.Handle, dismiss: true)
                : addresses.Save(context, handle, dismiss: false);
            if (status == LoginVaultStatus.Success) OfferAutofillSave(context, currentSave.Facts);
            return status;
        }
        if (currentFill is { Target: { } target } && currentFill.Matches(context))
            return session.Fill(context, target, currentFill.Facts, handle, sink);
        if (currentSave is null || !currentSave.Matches(context)) return LoginVaultStatus.StaleRevision;
        if (shown.Reoffer?.Handle == handle) {
            var status = session.ReofferSave(context, currentSave.Facts, out var account);
            if (account is not null) PresentSave(context, currentSave.Facts, account);
            return status;
        }
        if (shown.Choices.FirstOrDefault() is not { } primary) return LoginVaultStatus.StaleRevision;
        if (shown.NotNow?.Handle == handle) {
            var status = session.HoldSave(context, primary.Handle);
            if (status == LoginVaultStatus.Success) PresentHeldSave(context, currentSave.Facts);
            return status;
        }
        return shown.Never?.Handle == handle ? session.NeverSave(context, primary.Handle) : session.Save(context, currentSave.Facts, handle);
    }

    internal LoginVaultStatus ConfirmFill(LoginPageContext context, LoginVaultRevision version) =>
        session.ConfirmFill(context, version);

    #endregion

    #region Mutators

    internal void NavigationStarted() {
        answerChangedOffer = false;
        session.NavigationStarted();
        Addresses?.DismissFill();
        Cards?.DismissFill();
        ForgetOffers();
    }

    internal void Clear() {
        answerChangedOffer = false;
        session.Clear();
        Addresses?.Clear();
        Cards?.Clear();
        ForgetOffers();
    }

    public void Dispose() {
        HttpAuthentication.Dispose();
        session.Dispose();
        Addresses?.Clear();
        Cards?.Clear();
        ForgetOffers();
    }

    private void ForgetOffers() {
        fill = null;
        save = null;
        Offer = null;
    }

    #endregion

    #region Types

    private sealed record Observation(Guid PageId, string DocumentId, CredentialFormFacts Facts, LoginFormTarget? Target) {
        #region Actions - Scope

        internal bool Matches(LoginPageContext context) => context.PageId == PageId && context.Frame.Id == DocumentId;

        #endregion
    }

    #endregion
}

[JsonSourceGenerationOptions(PropertyNamingPolicy = JsonKnownNamingPolicy.CamelCase)]
[JsonSerializable(typeof(HostedLoginOffer))]
internal sealed partial class HostedLoginJson : JsonSerializerContext;
