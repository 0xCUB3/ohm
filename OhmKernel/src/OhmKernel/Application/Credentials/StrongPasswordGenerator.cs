using System.Security.Cryptography;

using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// Draws a shared password recipe with the system's cryptographic random source.
/// The caller owns the resulting bytes and can pass them directly to a native sink.
internal static class StrongPasswordGenerator {
    #region Static Variables

    private const int MaximumAttempts = 64;
    private const int MinimumOfferBits = 40;

    #endregion

    #region Actions - Generation

    /// Counts only character draws, excluding the shuffle and fixed separators.
    /// A run limit can take one choice away from any draw.
    internal static bool MeetsOfferStrength(StrongPasswordRecipe recipe) {
        int runExclusion = recipe.MaxConsecutive > 0 ? 1 : 0;
        int bodyLength = recipe.Segments * recipe.SegmentLength;
        int poolSize = recipe.Groups.SelectMany(group => group).Distinct().Count();
        double bits = (bodyLength - recipe.Required.Count) * Math.Log2(Math.Max(1, poolSize - runExclusion));
        foreach (string required in recipe.Required)
            bits += Math.Log2(Math.Max(1, required.Distinct().Count() - runExclusion));
        return bits >= MinimumOfferBits;
    }

    internal static bool Draw(StrongPasswordRecipe recipe, Span<byte> destination) {
        int length = recipe.Segments * recipe.SegmentLength;
        if (length is < 1 or > StrongPasswordRecipe.MaximumLength || destination.Length < recipe.Length
            || recipe.Required.Count > length) return false;

        string pool = string.Concat(recipe.Groups);
        if (pool.Length == 0 || recipe.Required.Any(group => group.Length == 0)) return false;
        Span<int> positions = stackalloc int[length];
        for (int index = 0; index < length; index++) positions[index] = index;
        var pools = new string[length];

        Span<byte> body = stackalloc byte[length];
        try {
            for (int attempt = 0; attempt < MaximumAttempts; attempt++) {
                RandomNumberGenerator.Shuffle(positions);
                Array.Fill(pools, pool);
                for (int index = 0; index < recipe.Required.Count; index++) pools[positions[index]] = recipe.Required[index];
                if (!DrawBody(pools, recipe.MaxConsecutive, body)) continue;
                int offset = 0;
                for (int segment = 0; segment < recipe.Segments; segment++) {
                    if (segment > 0) {
                        foreach (char separator in recipe.Separator) destination[offset++] = (byte)separator;
                    }
                    body.Slice(segment * recipe.SegmentLength, recipe.SegmentLength).CopyTo(destination[offset..]);
                    offset += recipe.SegmentLength;
                }
                return true;
            }
            return false;
        } finally {
            CryptographicOperations.ZeroMemory(body);
        }
    }

    private static bool DrawBody(string[] pools, int maxConsecutive, Span<byte> body) {
        int run = 0;
        char previous = default;
        for (int index = 0; index < pools.Length; index++) {
            string pool = pools[index];
            bool limitsRun = maxConsecutive > 0 && run >= maxConsecutive;
            if (limitsRun && pool.All(character => character == previous)) return false;
            char next;
            do {
                next = pool[RandomNumberGenerator.GetInt32(pool.Length)];
            } while (limitsRun && next == previous);
            body[index] = (byte)next;
            run = next == previous ? run + 1 : 1;
            previous = next;
        }
        return true;
    }

    #endregion
}
