using System.Buffers.Text;
using System.Security.Cryptography;
using System.Text.Json;

using OhmKernel.Contracts;

namespace OhmKernel.Application;

#region Types

internal sealed record LoginFieldRect(double X, double Y, double Width, double Height);

#endregion

/// Adapts the isolated credential bridge's versioned JSON to the shared form
/// rules. Submitted values remain in the report and are decoded only on demand.
internal sealed class LoginPageReport(JsonElement message, ReadOnlyMemory<byte> body) {
    #region Static Variables

    internal const int MaximumBytes = 256 * 1024;
    private const int MaximumFields = 40;

    #endregion

    #region Variables

    internal bool IsKnownVersion => Integer(message, "version") == 2;
    internal bool IsTrusted => Boolean(message, "trusted") == true;
    internal string? EventName => String(message, "event");
    internal CredentialCaptureEvent? Event => CredentialCaptureEvent.Named(EventName);
    internal string? FormId => String(message, "formID");
    internal string? Key => String(message, "key");
    internal LoginFormTarget? Target => FormId is { Length: > 0 and <= 64 } form && Integer(message, "readingID") is > 0 and var reading
        ? new(form, reading) : null;

    internal LoginFieldRect? FieldRect {
        get {
            if (Boolean(message, "topViewport") != true || !message.TryGetProperty("fieldRect", out var rect)
                || rect.ValueKind != JsonValueKind.Object || Number(rect, "x") is not { } x || Number(rect, "y") is not { } y
                || Number(rect, "width") is not { } width || width <= 0 || Number(rect, "height") is not { } height || height <= 0)
                return null;
            return new(x, y, width, height);
        }
    }

    #endregion

    #region Actions - Reading

    internal CredentialFormFacts? Facts(ContentFrame frame) {
        if (Event is not { } captureEvent) return null;
        var fields = new List<FormField>();
        if (message.TryGetProperty("fields", out var array)) {
            if (array.ValueKind != JsonValueKind.Array || array.GetArrayLength() > MaximumFields) return null;
            foreach (var value in array.EnumerateArray()) {
                if (value.ValueKind != JsonValueKind.Object || Integer(value, "index") != fields.Count) return null;
                fields.Add(new(fields.Count, InputType(value), String(value, "autocomplete") ?? "", String(value, "name") ?? "",
                    String(value, "id") ?? "", String(value, "label") ?? "", String(value, "placeholder") ?? "",
                    Boolean(value, "visible") == true, Boolean(value, "hasValue") == true, Boolean(value, "entered") == true,
                    Integer(value, "minLength"), Integer(value, "maxLength"), String(value, "passwordRules"),
                    String(value, "inputMode") ?? "", Options(value)));
            }
        }
        var origin = new CredentialOrigin(frame.Protocol, frame.Host, frame.Port);
        return new(captureEvent, origin, origin, frame.IsMainFrame, Target is not null, fields.AsReadOnly(),
            Integer(message, "focusedField"), Submission(), FilledUsername: false, Boolean(message, "hasVisiblePasswordField"),
            HasFillTarget: Target is not null, FieldRectInTopViewport: FieldRect is not null);
    }

    internal LoginVaultStatus Capture(LoginPageSession session, LoginPageContext context, LoginFormTarget target, CredentialFormFacts facts) {
        if (!message.TryGetProperty("values", out var values) || values.ValueKind != JsonValueKind.Object)
            return LoginVaultStatus.NoOffer;
        var buffer = new byte[MaximumBytes];
        try {
            return session.Capture(context, target, facts, field => buffer.AsSpan(0, CopyValue(field, buffer)));
        } finally {
            CryptographicOperations.ZeroMemory(buffer);
        }
    }

    internal AddressRecord? CaptureAddress(CredentialFormFacts facts, StandaloneContext context) =>
        CaptureAutofill(facts, context, AutofillSectionKind.Address).Address;

    internal CardRecord? CaptureCard(CredentialFormFacts facts, StandaloneContext context) =>
        CaptureAutofill(facts, context, AutofillSectionKind.Card).Card;

    private AutofillProposal CaptureAutofill(CredentialFormFacts facts, StandaloneContext context, AutofillSectionKind kind) {
        var values = new List<AutofillValue>();
        var buffer = new byte[MaximumBytes];
        try {
            foreach (int index in AutofillSection.Read(facts.Fields).Where(section => section.Kind == kind)
                         .SelectMany(section => section.Fields).Where(field => field.Role != AutofillFieldRole.SecurityCode)
                         .Select(field => field.Field).Distinct()) {
                int count = CopyValue(index, buffer);
                if (count is > 0 and <= AddressRecord.MaximumTextLength * 4)
                    values.Add(new(index, System.Text.Encoding.UTF8.GetString(buffer, 0, count)));
            }
            return new AutofillCapture(facts.Fields, values).AnswerWithoutApp(context);
        } finally {
            CryptographicOperations.ZeroMemory(buffer);
        }
    }

    private static IReadOnlyList<FormOption> Options(JsonElement field) {
        if (!field.TryGetProperty("options", out var options) || options.ValueKind != JsonValueKind.Array) return [];
        return [.. options.EnumerateArray().Take(FormField.MaximumOptions)
            .Where(option => option.ValueKind == JsonValueKind.Object)
            .Select(option => new FormOption(String(option, "value") ?? "", String(option, "text") ?? ""))];
    }

    private int CopyValue(int field, Span<byte> destination) {
        Span<byte> key = stackalloc byte[11];
        if (!Utf8Formatter.TryFormat(field, key, out int length)) return 0;
        var reader = new Utf8JsonReader(body.Span);
        while (reader.Read()) {
            if (reader.TokenType != JsonTokenType.PropertyName || reader.CurrentDepth != 1
                || !reader.ValueTextEquals("values"u8)) continue;
            if (!reader.Read() || reader.TokenType != JsonTokenType.StartObject) return 0;
            while (reader.Read() && reader.TokenType == JsonTokenType.PropertyName) {
                bool matches = reader.ValueTextEquals(key[..length]);
                if (!reader.Read()) return 0;
                if (matches) return reader.TokenType == JsonTokenType.String ? reader.CopyString(destination) : 0;
                reader.Skip();
            }
            return 0;
        }
        return 0;
    }

    private FormSubmission? Submission() {
        if (!message.TryGetProperty("submission", out var submission) || submission.ValueKind != JsonValueKind.Object) return null;
        string? name = String(submission, "trigger");
        var trigger = SubmitTrigger.All.FirstOrDefault(value => value.Name == name);
        return trigger is null ? null : new(trigger, Boolean(submission, "inForm") == true, String(submission, "label") ?? "");
    }

    private static FormInputType InputType(JsonElement value) {
        string? name = String(value, "type");
        return FormInputType.All.FirstOrDefault(type => type.Name == name) ?? FormInputType.Other;
    }

    private static string? String(JsonElement value, string property) =>
        value.TryGetProperty(property, out var entry) && entry.ValueKind == JsonValueKind.String ? entry.GetString() : null;

    private static int? Integer(JsonElement value, string property) =>
        value.TryGetProperty(property, out var entry) && entry.ValueKind == JsonValueKind.Number && entry.TryGetInt32(out int number)
        ? number : null;

    private static double? Number(JsonElement value, string property) =>
        value.TryGetProperty(property, out var entry) && entry.ValueKind == JsonValueKind.Number
        && entry.TryGetDouble(out double number) && double.IsFinite(number) ? number : null;

    private static bool? Boolean(JsonElement value, string property) =>
        value.TryGetProperty(property, out var entry) && entry.ValueKind is JsonValueKind.True or JsonValueKind.False
        ? entry.GetBoolean() : null;

    #endregion
}
