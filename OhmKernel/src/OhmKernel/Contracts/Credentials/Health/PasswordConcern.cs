namespace OhmKernel.Contracts;

/// What a `PasswordHealth` question finds wrong with a saved password, with
/// what the person is told. A concern travels as its index in `All`, so `All`
/// is append-only.
public sealed class PasswordConcern {
    #region Types

    private readonly record struct HealthFacts(CredentialOrigin Origin, bool IsWeak, bool IsReused);

    #endregion

    #region Static Variables

    /// Another saved password has the same password.
    public static readonly PasswordConcern Reused = new(name: "reused", title: "Reused",
        message: "This password is also used for other accounts.", applies: facts => facts.IsReused);
    /// The password is easy to guess (see `CheckedCredential.HasWeakPassword`).
    public static readonly PasswordConcern Weak = new(name: "weak", title: "Weak", message: "This password is easy to guess.",
        applies: facts => facts.IsWeak);
    /// The password is saved for a site served over plain HTTP from another
    /// device, so it crosses the network unencrypted.
    public static readonly PasswordConcern InsecureSite = new(name: "insecureSite", title: "No HTTPS",
        message: "This website doesn’t use an encrypted connection.", applies: facts => !facts.Origin.IsSecure);

    public static IReadOnlyList<PasswordConcern> All { get; } = [Reused, Weak, InsecureSite];

    #endregion

    #region Variables

    public string Name { get; }

    /// What a list of passwords calls the concern, in a word or two.
    [Localized]
    public string Title { get; }

    /// What the person is told.
    [Localized]
    public string Message { get; }

    private readonly Func<HealthFacts, bool> applies;

    #endregion

    #region Constructors

    private PasswordConcern(string name, string title, string message, Func<HealthFacts, bool> applies) {
        Name = name;
        Title = title;
        Message = message;
        this.applies = applies;
    }

    #endregion

    #region Actions - Lookup

    public static PasswordConcern? Named(string? name) => All.FirstOrDefault(concern => concern.Name == name);

    #endregion

    #region Actions - Checking

    /// The concerns that apply to `credential`, whose password the saved
    /// passwords `sharing` names share, in the order of `All`.
    internal static IReadOnlyList<PasswordConcern> Of(CheckedCredential credential, IReadOnlyList<Guid> sharing) =>
        Of(credential.Origin, credential.HasWeakPassword, sharing.Count > 0);

    internal static IReadOnlyList<PasswordConcern> Of(CredentialOrigin origin, bool isWeak, bool isReused) {
        var facts = new HealthFacts(origin, isWeak, isReused);
        return [.. All.Where(concern => concern.applies(facts))];
    }

    #endregion
}
