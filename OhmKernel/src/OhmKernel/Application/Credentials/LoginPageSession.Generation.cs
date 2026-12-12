using System.Security.Cryptography;

using OhmKernel.Contracts;

namespace OhmKernel.Application;

internal sealed partial class LoginPageSession {
    #region Types

    private sealed record GenerationRequest(LoginPageScope Scope, Guid PageId, string DocumentId, LoginFormTarget Form,
        LoginGenerationFields Target, IReadOnlyDictionary<Guid, StrongPasswordRecipe> Choices, DateTimeOffset OfferedAt);

    #endregion

    #region Actions - Generation

    private LoginVaultStatus OfferGeneration(LoginPageContext context, LoginFormTarget form, LoginPageScope scope,
        LoginGenerationFields target, DateTimeOffset now, out LoginFillOffer? offer) {
        offer = null;
        if (OfferRecipe(target, PasswordStyle.Grouped) is not { } recipe) return LoginVaultStatus.NoOffer;
        var primary = Guid.NewGuid();
        var choices = new Dictionary<Guid, StrongPasswordRecipe> { [primary] = recipe };
        var suggestions = new List<LoginSuggestion> { new(primary, "Use Strong Password", "") };
        if (recipe.HasRandomAlternative && OfferRecipe(target, PasswordStyle.Random, requireSymbol: true) is { } random) {
            var alternative = Guid.NewGuid();
            choices.Add(alternative, random);
            suggestions.Add(new(alternative, "Random with Symbols", ""));
        }
        generation = new(scope, context.PageId, context.Frame.Id, form, target, choices, now);
        offer = new(scope.Origin.Spelling, suggestions.AsReadOnly()) { GeneratesPassword = true };
        return LoginVaultStatus.Success;
    }

    private static StrongPasswordRecipe? OfferRecipe(LoginGenerationFields target, PasswordStyle style, bool requireSymbol = false) {
        try {
            var recipe = PasswordRequirements.RecipeFor(target.Requirements, style);
            if (requireSymbol) {
                string symbols = new([.. recipe.Groups.SelectMany(group => group).Distinct().Where(character => !char.IsAsciiLetterOrDigit(character))]);
                if (symbols.Length == 0) return null;
                if (!recipe.Required.Any(group => group.All(symbols.Contains)))
                    recipe = recipe with { Required = [.. recipe.Required, symbols] };
            }
            int limit = Math.Min(recipe.SiteMaxLength ?? StrongPasswordRecipe.MaximumLength, StrongPasswordRecipe.MaximumLength);
            while (recipe.Required.Count > recipe.Segments * recipe.SegmentLength || !StrongPasswordGenerator.MeetsOfferStrength(recipe)) {
                if (recipe.Separator.Length > 0 || recipe.Length >= limit) return null;
                recipe = recipe with { SegmentLength = recipe.SegmentLength + 1 };
            }
            return recipe;
        } catch (Rejected) {
            return null;
        }
    }

    private LoginVaultStatus Generate(LoginPageContext context, LoginFormTarget form, CredentialFormFacts facts, Guid handle,
        LoginFillSink deliver, CancellationToken cancellation) {
        var request = generation!;
        generation = null;
        var now = app.Clock.Now;
        if (!context.HasTrustedInput || request.Form != form || now < request.OfferedAt || now - request.OfferedAt > FillLifetime
            || !request.Choices.TryGetValue(handle, out var recipe)
            || !IsCurrentTarget(context, request.Scope, request.PageId, request.DocumentId)
            || new LoginPageForm(facts, request.Scope.Origin, Seconds(now)).GenerationFields() is not { } target
            || !target.Requirements.SequenceEqual(request.Target.Requirements) || !target.Fields.SequenceEqual(request.Target.Fields))
            return LoginVaultStatus.StaleRevision;
        if (cancellation.IsCancellationRequested) return LoginVaultStatus.Cancelled;
        Span<byte> password = stackalloc byte[recipe.Length];
        try {
            if (!StrongPasswordGenerator.Draw(recipe, password)) return LoginVaultStatus.NoOffer;
            if (cancellation.IsCancellationRequested) return LoginVaultStatus.Cancelled;
            return deliver(context, form, new(null, -1, target.Fields), "", password, null);
        } finally {
            CryptographicOperations.ZeroMemory(password);
        }
    }

    #endregion
}
