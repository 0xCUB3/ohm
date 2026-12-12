namespace OhmKernel.Contracts;

/// The share of a window's width each column of a split group takes, in
/// column order, summing to one.
public sealed record SplitColumnShares(Guid GroupId, IReadOnlyList<double> Shares) {
    #region Static Variables

    /// How far a stored share total may drift from one without re-normalizing.
    private const double UnityTolerance = 0.0001;

    #endregion

    #region Actions - Restoring

    /// The layout saved for this group, normalized to sum to one, or equal
    /// shares for `memberCount` when the saved count differs or is malformed.
    internal IReadOnlyList<double> Seeded(int memberCount) => Seeded(Shares, memberCount);

    /// `persisted` normalized for `memberCount` columns, or equal shares when
    /// absent, malformed or of another length, matching `BrowserSplitColumnLayout`.
    internal static IReadOnlyList<double> Seeded(IReadOnlyList<double>? persisted, int memberCount) {
        if (memberCount <= 0) return [];
        if (persisted is null || persisted.Count != memberCount) return Equal(memberCount);
        return Normalized(persisted);
    }

    /// Equal column shares for `memberCount` columns, or empty when none.
    internal static IReadOnlyList<double> Equal(int memberCount) =>
        memberCount > 0 ? [.. Enumerable.Repeat(1.0 / memberCount, memberCount)] : [];

    /// `fractions` scaled to sum to one, or equal shares when any entry is
    /// non-finite or not positive, matching `BrowserSplitColumnLayout`.
    internal static IReadOnlyList<double> Normalized(IReadOnlyList<double> fractions) {
        ArgumentNullException.ThrowIfNull(fractions);
        if (fractions.Count == 0) return [];
        if (fractions.Any(value => !double.IsFinite(value) || value <= 0)) return Equal(fractions.Count);
        double total = fractions.Sum();
        if (!double.IsFinite(total) || total <= 0) return Equal(fractions.Count);
        return [.. fractions.Select(value => value / total)];
    }

    /// Kept shares after making one equal share for a column inserted at
    /// `index`, scaling existing shares proportionately to make room, matching
    /// `BrowserSplitColumnLayout.fractionsInserting`.
    internal static IReadOnlyList<double> Inserting(IReadOnlyList<double> shares, int index) {
        ArgumentNullException.ThrowIfNull(shares);
        if (shares.Count == 0) return [1.0];
        var normalized = Normalized(shares);
        double newcomer = 1.0 / (normalized.Count + 1);
        List<double> result = [.. normalized.Select(value => value * (1.0 - newcomer))];
        result.Insert(Math.Clamp(index, 0, result.Count), newcomer);
        return result;
    }

    /// Maps this group's resized shares from `previous` column ids to `current`
    /// column ids in the same window: each arriving column takes `1 / current.Count`
    /// and surviving columns share the remaining width in proportion to their
    /// previous shares; a same-count reorder carries each tab's share with it;
    /// no surviving member or malformed stored shares seed equal.
    internal SplitColumnShares Reordered(IReadOnlyList<Guid> previous, IReadOnlyList<Guid> current) {
        ArgumentNullException.ThrowIfNull(previous);
        ArgumentNullException.ThrowIfNull(current);
        if (current.Count == 0) return this with { Shares = [] };
        if (previous.Count == 0 || previous.Count != Shares.Count || Accepted(Shares) is null)
            return this with { Shares = Equal(current.Count) };
        if (previous.SequenceEqual(current)) return this;
        var normalized = Normalized(Shares);
        var byTab = new Dictionary<Guid, double>(previous.Count);
        for (int index = 0; index < previous.Count; index++) byTab[previous[index]] = normalized[index];
        int survivors = current.Count(byTab.ContainsKey);
        if (survivors == 0) return this with { Shares = Equal(current.Count) };
        double arrival = 1.0 / current.Count;
        double survivorBudget = 1.0 - (double)(current.Count - survivors) / current.Count;
        double survivorSum = current.Where(byTab.ContainsKey).Sum(id => byTab[id]);
        double[] remapped = [.. current.Select(id =>
            byTab.TryGetValue(id, out double share) ? share / survivorSum * survivorBudget : arrival)];
        return this with { Shares = remapped };
    }

    /// Valid stored shares, normalized when they drift past tolerance, or null:
    /// there must be at least one and no more than a split holds, each a finite
    /// share greater than zero and at most the whole.
    internal static IReadOnlyList<double>? Accepted(IReadOnlyList<double> shares) {
        ArgumentNullException.ThrowIfNull(shares);
        if (shares.Count is 0 or > SplitGroupState.MaximumMembers
            || shares.Any(value => !double.IsFinite(value) || value <= 0 || value > 1)) return null;
        double total = shares.Sum();
        return Math.Abs(total - 1) <= UnityTolerance ? [.. shares] : [.. shares.Select(value => value / total)];
    }

    #endregion

    #region Actions - Equality

    public bool Equals(SplitColumnShares? other) => other is not null && GroupId == other.GroupId && Shares.SequenceEqual(other.Shares);

    public override int GetHashCode() => HashCode.Combine(GroupId, Shares.Count);

    #endregion
}
