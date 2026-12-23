namespace OhmKernel.Contracts;

/// Which websites a filter list applies on, as against the sites it names.
///
/// The device store spells it as its `Name`, so a name never changes. It
/// travels as its index in `All`, so `All` is append-only.
public sealed class FilterListReach {
    #region Static Variables

    public static readonly FilterListReach Everywhere = new(name: "everywhere", title: "All Websites");
    public static readonly FilterListReach Except = new(name: "except", title: "All Websites Except");
    public static readonly FilterListReach Only = new(name: "only", title: "Only These Websites");

    public static IReadOnlyList<FilterListReach> All { get; } = [Everywhere, Except, Only];

    #endregion

    #region Variables

    public string Name { get; }

    [Localized]
    public string Title { get; }

    #endregion

    #region Constructors

    private FilterListReach(string name, string title) {
        Name = name;
        Title = title;
    }

    #endregion

    #region Actions - Lookup

    public static FilterListReach? Named(string? name) => All.FirstOrDefault(reach => reach.Name == name);

    #endregion
}

/// Where a filter list applies: `Reach` of `Sites`, each a host that stands for
/// its subdomains too, or one ending in `.*` for every domain ending. With no
/// site named the list applies everywhere, whatever the reach.
public sealed record FilterListScope(FilterListReach Reach, IReadOnlyList<string> Sites) {
    #region Static Variables

    public static FilterListScope Everywhere { get; } = new(FilterListReach.Everywhere, []);

    #endregion

    #region Variables

    public IReadOnlyList<string> Sites {
        get;
        init => field = [.. value];
    } = [.. Sites];

    /// How the scope tells one compile of a list from another; empty for all.
    internal string Mark => Reach == FilterListReach.Everywhere ? "" : $"@{Reach.Name}={string.Join(',', Sites)}";

    #endregion

    #region Actions - Rules

    /// The scope with each site as a host alone, once.
    internal FilterListScope Normalized() {
        var hosts = Sites.Select(Host).OfType<string>().Distinct(StringComparer.Ordinal).Order(StringComparer.Ordinal).ToList();
        return Reach == FilterListReach.Everywhere || hosts.Count == 0 ? Everywhere : new(Reach, hosts);
    }

    private static string? Host(string site) {
        string host = site.Trim().ToLowerInvariant();
        if (host.IndexOf("://", StringComparison.Ordinal) is >= 0 and var scheme) host = host[(scheme + 3)..];
        host = host.Split('/', '?', '#', ':')[0].Trim('.');
        foreach (string prefix in (string[])["*.", "www."])
            if (host.StartsWith(prefix, StringComparison.Ordinal)) host = host[prefix.Length..];
        return host.Length > 0 && host.All(character => char.IsLetterOrDigit(character) || character is '.' or '-' or '*') ? host : null;
    }

    /// `rule`, one line of a list, as it applies within the scope, or null when
    /// it applies nowhere there.
    internal string? Scoped(string rule) {
        if (Reach == FilterListReach.Everywhere || rule.Length == 0 || rule[0] is '!' or '[') return rule;
        if (CosmeticSeparator(rule) is { } separator)
            return Narrowed(rule[..separator].Split(',', StringSplitOptions.RemoveEmptyEntries)) is { } sites
                ? string.Join(',', sites) + rule[separator..] : null;
        int options = OptionsStart(rule);
        var parts = options < 0 ? [] : rule[(options + 1)..].Split(',').ToList();
        int domain = parts.FindIndex(part => part.StartsWith("domain=", StringComparison.Ordinal) || part.StartsWith("from=", StringComparison.Ordinal));
        if (Narrowed(domain < 0 ? [] : parts[domain][(parts[domain].IndexOf('=') + 1)..].Split('|')) is not { } hosts) return null;
        string narrowed = "domain=" + string.Join('|', hosts);
        if (hosts.Count == 0) return rule;
        if (domain < 0) parts.Add(narrowed);
        else parts[domain] = narrowed;
        return (options < 0 ? rule : rule[..options]) + "$" + string.Join(',', parts);
    }

    /// The sites a rule for `domains`, those with `~` left out, applies on
    /// within the scope: none named means everywhere, and null means nowhere.
    private IReadOnlyList<string>? Narrowed(IReadOnlyList<string> domains) {
        var named = domains.Where(domain => domain[0] != '~').ToList();
        var left = domains.Where(domain => domain[0] == '~');
        if (Reach == FilterListReach.Only) {
            List<string> within = named.Count == 0 ? [.. Sites] : [
                .. named.Where(domain => Sites.Any(site => Within(domain, site))),
                .. Sites.Where(site => named.Any(domain => site != domain && Within(site, domain)))
            ];
            return within.Count == 0 ? null : [.. within, .. left];
        }
        var kept = named.Where(domain => !Sites.Any(site => Within(domain, site))).ToList();
        if (named.Count > 0 && kept.Count == 0) return null;
        return [.. kept, .. left, .. Sites.Where(site => kept.Count == 0 || kept.Any(domain => Within(site, domain))).Select(site => "~" + site)];
    }

    /// Whether `domain` is `site`, or part of it.
    private static bool Within(string domain, string site) => site.EndsWith(".*", StringComparison.Ordinal)
        ? domain == site || ("." + domain).Contains("." + site[..^1], StringComparison.Ordinal)
        : domain == site || domain.EndsWith("." + site, StringComparison.Ordinal);

    /// Where a hiding rule's sites end, or null for any other rule.
    private static int? CosmeticSeparator(string rule) {
        for (int index = rule.IndexOf('#'); index >= 0 && index < rule.Length - 1; index = rule.IndexOf('#', index + 1)) {
            int end = index + 1;
            while (end < rule.Length && rule[end] is '@' or '?' or '$' or '%') end++;
            if (end < rule.Length && rule[end] == '#') return index;
        }
        return null;
    }

    /// Where a blocking rule's options start, or -1 for none.
    private static int OptionsStart(string rule) {
        int at = rule.LastIndexOf('$');
        return at >= 0 && at < rule.Length - 1 && (char.IsAsciiLetterOrDigit(rule[at + 1]) || rule[at + 1] is '~' or '_')
            && !(rule.TrimStart('@') is ['/', ..] && rule[^1] == '/') ? at : -1;
    }

    #endregion

    #region Actions - Equality

    public bool Equals(FilterListScope? other) => other is not null && Reach == other.Reach && Sites.SequenceEqual(other.Sites);

    public override int GetHashCode() => HashCode.Combine(Reach.Name, Sites.Count);

    #endregion
}
