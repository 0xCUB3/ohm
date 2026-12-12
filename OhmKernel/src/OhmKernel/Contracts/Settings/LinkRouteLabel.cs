namespace OhmKernel.Contracts;

/// The words the link routing form shows and announces.
/// A label travels as its index in `All`, so `All` is append-only.
public sealed class LinkRouteLabel {
    #region Static Variables

    /// The switch that turns a route on in the desktop form.
    public static readonly LinkRouteLabel EnableRoute = new(name: "enableRoute", text: "Enable route");

    /// The desktop row that sets how a route matches an address.
    public static readonly LinkRouteLabel Url = new(name: "url", text: "URL");

    /// The route's destination row.
    public static readonly LinkRouteLabel OpenInSpace = new(name: "openInSpace", text: "Open in Space");

    /// The label for the route's action controls.
    public static readonly LinkRouteLabel RouteActions = new(name: "routeActions", text: "Route actions");

    /// The desktop button that gives a route earlier priority.
    public static readonly LinkRouteLabel MoveRouteUp = new(name: "moveRouteUp", text: "Move route up");

    /// The desktop button that gives a route later priority.
    public static readonly LinkRouteLabel MoveRouteDown = new(name: "moveRouteDown", text: "Move route down");

    /// The accessible name of the desktop button that removes a route.
    public static readonly LinkRouteLabel DeleteRoute = new(name: "deleteRoute", text: "Delete route");

    /// Shown when there are no link routes.
    public static readonly LinkRouteLabel NoRoutes = new(name: "noRoutes", text: "No routes yet.");

    /// The button that adds a link route.
    public static readonly LinkRouteLabel NewRoute = new(name: "newRoute", text: "New Route");

    /// The switch that also applies a route to links followed in Ohm.
    public static readonly LinkRouteLabel IncludeInternalLinks = new(name: "includeInternalLinks", text: "Include internal links");

    public static IReadOnlyList<LinkRouteLabel> All { get; } = [
        EnableRoute, Url, OpenInSpace, RouteActions, MoveRouteUp,
        MoveRouteDown, DeleteRoute, NoRoutes, NewRoute, IncludeInternalLinks
    ];

    #endregion

    #region Variables

    public string Name { get; }

    /// The English words, which are also their catalog key.
    [Localized(AllowsFormat = true)]
    public string Text { get; }

    #endregion

    #region Constructors

    private LinkRouteLabel(string name, string text) {
        Name = name;
        Text = text;
    }

    #endregion

    #region Actions - Lookup

    public static LinkRouteLabel? Named(string? name) => All.FirstOrDefault(label => label.Name == name);

    #endregion
}
