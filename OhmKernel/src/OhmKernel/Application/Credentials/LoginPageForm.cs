using System.Text;
using System.Text.Unicode;

using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// Reads one visible main-frame form using the shared credential classifier.
internal sealed class LoginPageForm(CredentialFormFacts facts, CredentialOrigin origin, double now) {
    #region Static Variables

    private const int MaximumFields = 40;

    #endregion

    #region Actions - Reading

    internal LoginFillFields? FillFields() {
        if (!HasFocusedField()) return null;
        var decision = Decide();
        if (decision.Action != CredentialCaptureAction.OfferFill || decision.PasswordKind is not { } kind
            || !CredentialFillSource.Saved.Offers(kind)) return null;
        int? username = SignInForm.FieldAt(facts.Fields, decision.Form.Username)?.IsVisible == true ? decision.Form.Username : null;
        if (username is null && decision.Form.CurrentPassword is null) return null;
        return new(username, decision.Form.CurrentPassword ?? -1);
    }

    internal OneTimeCodeFields? CodeFields() => HasFocusedField() ? Decide().CodeFields : null;

    internal LoginGenerationFields? GenerationFields() {
        var focused = facts.FocusedField;
        if (!HasFocusedField()) return null;
        var decision = Decide();
        var fields = decision.Form.NewPasswords;
        if (decision.Action != CredentialCaptureAction.OfferFill || decision.PasswordKind != CredentialPasswordKind.New
            || focused is not { } index || !fields.Contains(index)) return null;
        return new([.. fields.Select(position => {
            var field = facts.Fields[position];
            return new PasswordRequirements(field.MinLength, field.MaxLength, field.PasswordRules);
        })], fields);
    }

    private bool HasFocusedField() =>
        Describes(CredentialCaptureEvent.Focus) && facts.HasFormId && facts.HasFillTarget && HasValidFields()
        && SignInForm.FieldAt(facts.Fields, facts.FocusedField)?.IsVisible == true;

    internal CredentialCaptureDecision Submitted(CredentialUsernameHint? hint) =>
        HasValidFields() && facts.HasFormId
        && (Describes(CredentialCaptureEvent.Submit) || Describes(CredentialCaptureEvent.Username))
            ? Decide(hint: hint) : CredentialCaptureDecision.For(CredentialCaptureAction.Ignore);

    internal static string? Username(ReadOnlySpan<byte> value) {
        if (value.Length is 0 or > CredentialRecord.MaximumUsernameLength * 3 || !Utf8.IsValid(value)) return null;
        string username = Encoding.UTF8.GetString(value).Trim();
        return username.Length is > 0 and <= CredentialRecord.MaximumUsernameLength ? username : null;
    }

    internal bool ShowsSignIn(CredentialPendingCandidate pending) =>
        Describes(CredentialCaptureEvent.DocumentState)
        && Decide(pending).Action == CredentialCaptureAction.OfferSave;

    private bool Describes(CredentialCaptureEvent kind) =>
        facts.Event == kind && facts.IsMainFrame && facts.FrameOrigin == origin && facts.TopLevelOrigin == origin;

    private bool HasValidFields() =>
        facts.Fields.Count is > 0 and <= MaximumFields && !facts.Fields.Where((field, position) => field.Index != position).Any();

    private CredentialCaptureDecision Decide(CredentialPendingCandidate? pending = null, CredentialUsernameHint? hint = null) =>
        facts.Event.Decide(facts, hint, pending, now);

    #endregion
}
