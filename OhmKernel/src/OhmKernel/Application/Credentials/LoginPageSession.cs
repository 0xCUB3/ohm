using System.Security.Cryptography;

using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// The native host's per-window sign-in session. Only redacted offers leave it
/// for presentation. Call Clear on loss of visibility, Space access, extension
/// takeover, inspection or agent input. Navigation dismisses fills and may
/// retain a submission while the same page and origin finish signing in.
internal sealed partial class LoginPageSession(OhmApp app, LoginVault vault, Guid windowId) : IDisposable {
    #region Static Variables

    private static readonly TimeSpan FillLifetime = TimeSpan.FromSeconds(45);

    #endregion

    #region Variables

    private FillRequest? fill;
    private GenerationRequest? generation;
    private Submission? submission;
    private RememberedUsername? rememberedUsername;
    private (Guid PageId, Guid LoginId)? lastFilled;
    private Timer? expiry;
    private bool disposed;

    internal bool HasSaveOffer {
        get {
            lock (app.Gate) return submission?.Offer is not null;
        }
    }

    #endregion

    #region Actions - Fill

    internal LoginVaultStatus OfferFill(LoginPageContext context, LoginFormTarget form, CredentialFormFacts facts,
        out LoginFillOffer? offer, CancellationToken cancellation = default) {
        offer = null;
        lock (app.Gate) {
            DismissFill();
            if (!context.HasTrustedInput || !ValidForm(form) || Scope(context, CredentialUse.Fill) is not { } scope)
                return LoginVaultStatus.NoOffer;
            var now = app.Clock.Now;
            var reading = new LoginPageForm(facts, scope.Origin, Seconds(now));
            if (reading.GenerationFields() is { } targets)
                return OfferGeneration(context, form, scope, targets, now, out offer);
            var codeFields = reading.CodeFields();
            var fields = codeFields is null ? reading.FillFields() : new LoginFillFields(null, -1, CodeFields: codeFields);
            if (fields is null) return LoginVaultStatus.NoOffer;
            var ownerOrder = scope.Owners.Select((owner, index) => (owner, index)).ToDictionary(item => item.owner, item => item.index);
            var accounts = new SortedSet<LoginVaultEntry>(
                Comparer<LoginVaultEntry>.Create((first, second) => {
                    if (codeFields is not null && lastFilled is { } last && last.PageId == context.PageId) {
                        int preferred = (second.Version.Id == last.LoginId).CompareTo(first.Version.Id == last.LoginId);
                        if (preferred != 0) return preferred;
                    }
                    return CompareAccounts(first, second, ownerOrder);
                }));
            var status = vault.Visit(scope.Owners, entry => {
                if (codeFields is null && accounts.Count == CredentialRecord.MaximumRecords && accounts.Max is { } last
                    && ownerOrder[entry.Version.Owner] > ownerOrder[last.Version.Owner]) return false;
                if (entry.Descriptor is { } descriptor && descriptor.Fills(scope.Origin)
                    && (codeFields is null || CodeSetup(descriptor) is { } setup && CodeFits(setup, codeFields, facts))) {
                    accounts.Add(entry);
                    if (accounts.Count > CredentialRecord.MaximumRecords && accounts.Max is { } excess) accounts.Remove(excess);
                }
                return true;
            }, cancellation);
            if (status != LoginVaultStatus.Success) return status;
            if (accounts.Count == 0) return LoginVaultStatus.NoOffer;

            var choices = new Dictionary<Guid, LoginVaultRevision>();
            var suggestions = new List<LoginSuggestion>();
            foreach (var account in accounts) {
                // Only authenticated descriptors were entered in the ordered set.
                var descriptor = account.Descriptor!;
                var handle = Guid.NewGuid();
                choices.Add(handle, account.Version);
                suggestions.Add(new(handle, descriptor.DisplayName ?? scope.Origin.Spelling, AccountHint(descriptor.Username)));
            }
            fill = new(scope, context.PageId, context.Frame.Id, form, fields, choices, now);
            offer = new(scope.Origin.Spelling, suggestions.AsReadOnly()) {
                SpaceLabel = scope.SpaceLabel,
                FillsCode = codeFields is not null,
            };
            return LoginVaultStatus.Success;
        }
    }

    private static int CompareAccounts(LoginVaultEntry first, LoginVaultEntry second, IReadOnlyDictionary<Guid, int> ownerOrder) {
        int byOwner = ownerOrder[first.Version.Owner].CompareTo(ownerOrder[second.Version.Owner]);
        if (byOwner != 0) return byOwner;
        int byAccount = StringComparer.CurrentCultureIgnoreCase.Compare(first.Descriptor?.Username, second.Descriptor?.Username);
        return byAccount != 0 ? byAccount : first.Version.Id.CompareTo(second.Version.Id);
    }

    internal LoginVaultStatus Fill(LoginPageContext context, LoginFormTarget form, CredentialFormFacts facts, Guid handle,
        LoginFillSink deliver, CancellationToken cancellation = default) {
        lock (app.Gate) {
            if (generation is not null) return Generate(context, form, facts, handle, deliver, cancellation);
            var request = fill;
            fill = null;
            var now = app.Clock.Now;
            if (request is null || !context.HasTrustedInput || request.PageId != context.PageId
                || request.DocumentId != context.Frame.Id || request.Form != form || now < request.OfferedAt
                || now - request.OfferedAt > FillLifetime || !request.Choices.TryGetValue(handle, out var version)
                || Scope(context, CredentialUse.Fill) is not { } scope || !request.Scope.SameAssignment(scope)
                || !MatchesFillFields(request.Fields, new LoginPageForm(facts, scope.Origin, Seconds(now))))
                return LoginVaultStatus.StaleRevision;
            return vault.Read(version, (descriptor, password) => {
                cancellation.ThrowIfCancellationRequested();
                if (!descriptor.Fills(scope.Origin)) return LoginVaultStatus.NoOffer;
                if (request.Fields.CodeFields is { } fields) {
                    if (CodeSetup(descriptor) is not { } setup || !CodeFits(setup, fields, facts)) return LoginVaultStatus.NoOffer;
                    var plan = fields.Spread(setup.ReadingAt(Seconds(app.Clock.Now)).Code);
                    Span<byte> code = stackalloc byte[setup.Digits];
                    int offset = 0;
                    foreach (var entry in plan.Entries)
                        offset += System.Text.Encoding.ASCII.GetBytes(entry.Text, code[offset..]);
                    try {
                        return deliver(context, form, request.Fields, "", code, null);
                    } finally {
                        CryptographicOperations.ZeroMemory(code);
                    }
                }
                bool usernameStep = request.Fields.Password < 0;
                var status = deliver(context, form, request.Fields, descriptor.Username, usernameStep ? [] : password, version);
                if (status == LoginVaultStatus.Success && usernameStep)
                    rememberedUsername = new(scope, context.PageId, descriptor.Username, new(scope.Origin, scope.Origin, Seconds(now)));
                return status;
            }, cancellation);
        }
    }

    private static OneTimeCodeSetup? CodeSetup(LoginVaultDescriptor descriptor) =>
        descriptor.OneTimeCodeLink is { } link ? OneTimeCodeSetup.Read(link).Setup : null;

    private static bool CodeFits(OneTimeCodeSetup setup, OneTimeCodeFields fields, CredentialFormFacts facts) =>
        fields.Fields.Count == 1
            ? (facts.Fields[fields.Fields[0]].MaxLength ?? int.MaxValue) >= setup.Digits
            : fields.Fields.Count == setup.Digits;

    private static bool MatchesFillFields(LoginFillFields original, LoginPageForm current) =>
        original.CodeFields is { } fields
            ? current.CodeFields()?.Fields.SequenceEqual(fields.Fields) == true
            : current.FillFields() == original;

    /// Records use only after the host confirms the login reached the same live document.
    internal LoginVaultStatus ConfirmFill(LoginPageContext context, LoginVaultRevision version) {
        lock (app.Gate) {
            if (Scope(context, CredentialUse.Fill) is not { } scope || !scope.Owners.Contains(version.Owner))
                return LoginVaultStatus.StaleRevision;
            var status = vault.RecordFill(version, scope.Origin, Seconds(app.Clock.Now));
            if (status == LoginVaultStatus.Success) lastFilled = (context.PageId, version.Id);
            return status;
        }
    }

    #endregion

    #region Actions - Saving

    internal LoginVaultStatus Capture(LoginPageContext context, LoginFormTarget form, CredentialFormFacts facts,
        SubmittedLoginValue value, CancellationToken cancellation = default) {
        lock (app.Gate) {
            if (cancellation.IsCancellationRequested) return LoginVaultStatus.Cancelled;
            if (!context.HasTrustedInput || !ValidForm(form) || Scope(context, CredentialUse.OfferSave) is not { } scope)
                return LoginVaultStatus.NoOffer;
            double now = Seconds(app.Clock.Now);
            var hint = UsernameHint(context, scope, now);
            var decision = new LoginPageForm(facts, scope.Origin, now).Submitted(hint?.Hint);
            var formReading = decision.Form;
            if (decision.Action == CredentialCaptureAction.RememberUsername && formReading.Username is { } accountField) {
                rememberedUsername = LoginPageForm.Username(value(accountField)) is { } account
                    ? new(scope, context.PageId, account, new(scope.Origin, scope.Origin, now)) : null;
                return LoginVaultStatus.Success;
            }

            if (decision.ClearsUsernameHint) rememberedUsername = null;
            if (decision.Action != CredentialCaptureAction.CaptureCandidate || formReading.KeptPassword is not { } field)
                return LoginVaultStatus.NoOffer;

            LoginVaultEntry? matchedByPassword = null;
            string? username = null;
            if (decision.UsernameSource == CredentialUsernameSource.Explicit && formReading.Username is { } index)
                username = LoginPageForm.Username(value(index));
            if (decision.UsernameSource == CredentialUsernameSource.Hint)
                username = hint?.Username;
            if (decision.UsernameSource == CredentialUsernameSource.CurrentPassword && formReading.CurrentPassword is { } currentField) {
                var currentPassword = value(currentField).ToArray();
                try {
                    if (!LoginVaultCipher.ValidPassword(currentPassword)) return LoginVaultStatus.BadRecord;
                    var status = MatchCurrentPassword(scope, currentPassword, cancellation, out matchedByPassword);
                    if (status != LoginVaultStatus.Success) return status;
                    if (matchedByPassword is null) {
                        ClearSubmission();
                        return LoginVaultStatus.NoOffer;
                    }
                    username = matchedByPassword?.Descriptor?.Username;
                } finally {
                    CryptographicOperations.ZeroMemory(currentPassword);
                }
            }
            if (username is null) return LoginVaultStatus.NoOffer;
            var descriptor = new LoginVaultDescriptor(scope.Origin, username, null, now, now, null, now);
            var password = value(field);
            if (!LoginVaultCipher.ValidPassword(password)) return LoginVaultStatus.BadRecord;
            var captured = new Submission(scope, context.PageId, descriptor, password.ToArray(), matchedByPassword?.Version);
            foreach (var confirmation in formReading.NewPasswords) {
                if (confirmation == field) continue;
                if (CryptographicOperations.FixedTimeEquals(captured.Password, value(confirmation))) continue;
                CryptographicOperations.ZeroMemory(captured.Password);
                ClearSubmission();
                return LoginVaultStatus.NoOffer;
            }
            ClearSubmission();
            rememberedUsername = null;
            DismissFill();
            submission = captured;
            ScheduleExpiry(captured);
            return LoginVaultStatus.Success;
        }
    }

    internal LoginVaultStatus OfferSave(LoginPageContext context, CredentialFormFacts facts, out LoginSaveOffer? offer,
        CancellationToken cancellation = default) {
        offer = null;
        lock (app.Gate) {
            if (submission is not { } current) return LoginVaultStatus.NoOffer;
            if (!CurrentSubmission(context, current)) {
                ClearSubmission();
                return LoginVaultStatus.NoOffer;
            }
            var scope = current.Scope;
            if (!new LoginPageForm(facts, scope.Origin, Seconds(app.Clock.Now)).ShowsSignIn(current.Pending)) {
                current.Offer = null;
                return LoginVaultStatus.NoOffer;
            }
            if (current.IsHeld || current.Offer is { } shown && shown.DocumentId == context.Frame.Id) return LoginVaultStatus.NoOffer;
            var status = PlanSave(current, cancellation, out var update);
            if (status != LoginVaultStatus.Success) {
                ClearSubmission();
                return status;
            }
            var handle = Guid.NewGuid();
            current.Offer = new(handle, context.Frame.Id, update);
            var owner = update?.Version.Owner ?? scope.Owners[0];
            var spaceLabel = app.Workspace(scope.WorkspaceId).Current.KnownSpace(owner).Settings.Name;
            offer = new(handle, scope.Origin.Spelling, AccountHint(current.Descriptor.Username), owner, spaceLabel, update is not null);
            return LoginVaultStatus.Success;
        }
    }

    internal LoginVaultStatus Save(LoginPageContext context, CredentialFormFacts facts, Guid handle,
        CancellationToken cancellation = default) {
        lock (app.Gate) {
            if (submission is not { Offer: { } offer } current) return LoginVaultStatus.StaleRevision;
            try {
                if (!context.HasTrustedInput || offer.Handle != handle || offer.DocumentId != context.Frame.Id
                    || !CurrentSubmission(context, current)
                    || !new LoginPageForm(facts, current.Scope.Origin, Seconds(app.Clock.Now)).ShowsSignIn(current.Pending))
                    return LoginVaultStatus.StaleRevision;
                if (offer.Update is not { Descriptor: { } saved } existing)
                    return vault.Create(current.Scope.Owners[0], current.Descriptor, current.Password, current.Scope.Owners, cancellation).Status;
                double now = Seconds(app.Clock.Now);
                var updated = saved with { UpdatedAt = now, PasswordChangedAt = now };
                return vault.Update(existing.Version, updated, current.Password, cancellation).Status;
            } finally {
                ClearSubmission();
            }
        }
    }

    internal bool HoldsSave(LoginPageContext context) {
        lock (app.Gate) return submission is { IsHeld: true } current && CurrentSubmission(context, current);
    }

    internal LoginVaultStatus HoldSave(LoginPageContext context, Guid handle) {
        lock (app.Gate) {
            if (ConfirmedSave(context, handle) is not { } current) return LoginVaultStatus.StaleRevision;
            current.IsHeld = true;
            current.Offer = null;
            expiry?.Dispose();
            expiry = null;
            return LoginVaultStatus.Success;
        }
    }

    internal LoginVaultStatus ReofferSave(LoginPageContext context, CredentialFormFacts facts, out LoginSaveOffer? offer) {
        offer = null;
        lock (app.Gate) {
            if (!context.HasTrustedInput || submission is not { IsHeld: true } current || !CurrentSubmission(context, current))
                return LoginVaultStatus.StaleRevision;
            double now = Seconds(app.Clock.Now);
            var pending = new CredentialPendingCandidate(current.Scope.Origin, now);
            if (!new LoginPageForm(facts, current.Scope.Origin, now).ShowsSignIn(pending)) return LoginVaultStatus.NoOffer;
            current.IsHeld = false;
            current.Pending = pending;
            ScheduleExpiry(current);
            return OfferSave(context, facts, out offer);
        }
    }

    internal LoginVaultStatus NeverSave(LoginPageContext context, Guid handle) {
        lock (app.Gate) {
            if (ConfirmedSave(context, handle) is not { } current) return LoginVaultStatus.StaleRevision;
            var scope = current.Scope;
            var preferences = app.Workspace(scope.WorkspaceId).Current.KnownSpace(scope.SpaceId).Settings.CredentialPreferences;
            app.Send(new SetCredentialPreferences(scope.WorkspaceId, scope.SpaceId, preferences with {
                NeverSavedSites = [.. preferences.NeverSavedSites, scope.Origin]
            }));
            ClearSubmission();
            return LoginVaultStatus.Success;
        }
    }

    private Submission? ConfirmedSave(LoginPageContext context, Guid handle) =>
        context.HasTrustedInput && submission is { Offer: { } offer } current && offer.Handle == handle
        && offer.DocumentId == context.Frame.Id && CurrentSubmission(context, current) ? current : null;

    private LoginVaultStatus PlanSave(Submission current, CancellationToken cancellation, out LoginVaultEntry? update) {
        update = null;
        var match = current.MatchedByPassword;
        if (match is null) {
            var status = MatchAccount(current.Scope, current.Descriptor, cancellation, out var account);
            if (status != LoginVaultStatus.Success) return status;
            match = account?.Version;
        }
        if (match is not { } version) return LoginVaultStatus.Success;

        CredentialStoredComparison? comparison = null;
        LoginVaultEntry? existing = null;
        var read = vault.Read(version, (descriptor, password) => {
            comparison = new(version.Id, CryptographicOperations.FixedTimeEquals(current.Password, password));
            existing = new(version, descriptor);
            return LoginVaultStatus.Success;
        }, cancellation);
        if (read != LoginVaultStatus.Success) return read;
        if (!CredentialSavePlan.For(version.Id, comparison).RequiresConfirmation) return LoginVaultStatus.NoOffer;
        update = existing;
        return LoginVaultStatus.Success;
    }

    private LoginVaultStatus MatchAccount(LoginPageScope scope, LoginVaultDescriptor candidate,
        CancellationToken cancellation, out LoginVaultEntry? match) {
        LoginVaultEntry? best = null;
        var status = vault.Visit(scope.Owners, entry => {
            if (!LoginVault.Matches(entry, candidate)) return true;
            var account = entry.Descriptor!.Account(entry.Version.Id);
            if (best?.Descriptor is not { } prior || prior.Account(best.Version.Id).IsLessRecentThan(account)) best = entry;
            return true;
        }, cancellation);
        match = best;
        return status;
    }

    private LoginVaultStatus MatchCurrentPassword(LoginPageScope scope, byte[] password, CancellationToken cancellation,
        out LoginVaultEntry? match) {
        LoginVaultEntry? sole = null;
        bool ambiguous = false;
        var status = vault.VisitLogins(scope.Owners, (version, descriptor, stored) => {
            if (ambiguous || descriptor?.Fills(scope.Origin) != true || !CryptographicOperations.FixedTimeEquals(stored, password))
                return;
            ambiguous = sole is not null;
            sole = new(version, descriptor);
        }, cancellation);
        // A redacted save offer cannot identify which account should change.
        match = ambiguous ? null : sole;
        return status;
    }

    private RememberedUsername? UsernameHint(LoginPageContext context, LoginPageScope scope, double now) {
        if (rememberedUsername is { } remembered && remembered.PageId == context.PageId
            && remembered.Scope.SameAssignment(scope) && remembered.Hint.Applies(scope.Origin, scope.Origin, now))
            return remembered;
        rememberedUsername = null;
        return null;
    }

    private bool CurrentSubmission(LoginPageContext context, Submission current) =>
        context.PageId == current.PageId && Scope(context, CredentialUse.OfferSave) is { } scope && current.Scope.SameAssignment(scope)
        && (current.IsHeld || current.Pending.SaveValidity(scope.Origin, Seconds(app.Clock.Now)) == CredentialSaveValidity.Accepted);

    #endregion

    #region Actions - Scope

    private LoginPageScope? Scope(LoginPageContext context, CredentialUse use) =>
        !disposed && context.WindowId == windowId ? LoginPageScope.Current(app, context, use) : null;

    /// Checks whether a host may keep its current prompt or captured submission.
    internal bool IsCurrent(LoginPageContext context) {
        lock (app.Gate) {
            if (rememberedUsername is not null && (Scope(context, CredentialUse.Fill) is not { } hintScope
                    || UsernameHint(context, hintScope, Seconds(app.Clock.Now)) is null))
                rememberedUsername = null;
            if (submission is { } candidate) return CurrentSubmission(context, candidate);
            if (generation is { } generated) return IsCurrentTarget(context, generated.Scope, generated.PageId, generated.DocumentId);
            if (fill is not { } request) return !disposed;
            return IsCurrentTarget(context, request.Scope, request.PageId, request.DocumentId);
        }
    }

    private bool IsCurrentTarget(LoginPageContext context, LoginPageScope expected, Guid pageId, string documentId) =>
        context.PageId == pageId && context.Frame.Id == documentId
        && Scope(context, CredentialUse.Fill) is { } scope && expected.SameAssignment(scope);

    private static bool ValidForm(LoginFormTarget target) =>
        !string.IsNullOrWhiteSpace(target.FormId) && target.ReadingId > 0;

    private static double Seconds(DateTimeOffset instant) => instant.ToUnixTimeMilliseconds() / 1000d;

    private static string AccountHint(string username) => username.Length > 2 && char.IsAsciiLetterOrDigit(username[0])
        ? $"{username[0]}••••" : "••••";

    #endregion

    #region Mutators

    internal void NavigationStarted() {
        lock (app.Gate) {
            DismissFill();
            if (submission is not null) submission.Offer = null;
        }
    }

    internal void DismissFill() {
        lock (app.Gate) {
            fill = null;
            generation = null;
        }
    }

    internal void Clear() {
        lock (app.Gate) {
            DismissFill();
            rememberedUsername = null;
            lastFilled = null;
            ClearSubmission();
        }
    }

    public void Dispose() {
        lock (app.Gate) {
            disposed = true;
            DismissFill();
            rememberedUsername = null;
            lastFilled = null;
            ClearSubmission();
        }
    }

    private void ScheduleExpiry(Submission captured) {
        var pending = captured.Pending;
        expiry?.Dispose();
        expiry = new Timer(_ => Expire(captured, pending), null, TimeSpan.FromSeconds(CredentialPendingCandidate.Lifetime),
            Timeout.InfiniteTimeSpan);
    }

    private void Expire(Submission captured, CredentialPendingCandidate pending) {
        lock (app.Gate) {
            if (ReferenceEquals(captured, submission) && !captured.IsHeld && ReferenceEquals(captured.Pending, pending))
                ClearSubmission();
        }
    }

    private void ClearSubmission() {
        if (submission is not null) CryptographicOperations.ZeroMemory(submission.Password);
        submission = null;
        expiry?.Dispose();
        expiry = null;
    }

    #endregion

    #region Types

    private sealed record FillRequest(LoginPageScope Scope, Guid PageId, string DocumentId, LoginFormTarget Form, LoginFillFields Fields,
        IReadOnlyDictionary<Guid, LoginVaultRevision> Choices, DateTimeOffset OfferedAt);

    private sealed record RememberedUsername(LoginPageScope Scope, Guid PageId, string Username, CredentialUsernameHint Hint);
    private sealed record SaveRequest(Guid Handle, string DocumentId, LoginVaultEntry? Update);

    private sealed class Submission(LoginPageScope scope, Guid pageId, LoginVaultDescriptor descriptor, byte[] password,
        LoginVaultRevision? matchedByPassword) {
        #region Variables

        internal LoginPageScope Scope { get; } = scope;
        internal Guid PageId { get; } = pageId;
        internal LoginVaultDescriptor Descriptor { get; } = descriptor;
        internal byte[] Password { get; } = password;
        internal CredentialPendingCandidate Pending { get; set; } = new(scope.Origin, descriptor.CreatedAt);
        internal bool IsHeld { get; set; }
        internal LoginVaultRevision? MatchedByPassword { get; } = matchedByPassword;
        internal SaveRequest? Offer { get; set; }

        #endregion
    }

    #endregion
}
