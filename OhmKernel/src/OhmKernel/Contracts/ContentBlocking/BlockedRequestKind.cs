using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// What a network request fetches, for ad-block diagnostic explanations.
/// Travels as its index in `All`, so `All` is append-only.
public sealed class BlockedRequestKind {
    #region Static Variables

    public static readonly BlockedRequestKind Document = new(name: "document", ContentFilter.RequestKind.Document);
    public static readonly BlockedRequestKind Subdocument = new(name: "subdocument", ContentFilter.RequestKind.Subdocument);
    public static readonly BlockedRequestKind Script = new(name: "script", ContentFilter.RequestKind.Script);
    public static readonly BlockedRequestKind Stylesheet = new(name: "stylesheet", ContentFilter.RequestKind.Stylesheet);
    public static readonly BlockedRequestKind Image = new(name: "image", ContentFilter.RequestKind.Image);
    public static readonly BlockedRequestKind Font = new(name: "font", ContentFilter.RequestKind.Font);
    public static readonly BlockedRequestKind Media = new(name: "media", ContentFilter.RequestKind.Media);
    public static readonly BlockedRequestKind XmlHttpRequest = new(name: "xmlhttprequest", ContentFilter.RequestKind.XmlHttpRequest);
    public static readonly BlockedRequestKind WebSocket = new(name: "websocket", ContentFilter.RequestKind.WebSocket);
    public static readonly BlockedRequestKind Ping = new(name: "ping", ContentFilter.RequestKind.Ping);
    public static readonly BlockedRequestKind Object = new(name: "object", ContentFilter.RequestKind.Object);
    public static readonly BlockedRequestKind Other = new(name: "other", ContentFilter.RequestKind.Other);

    public static IReadOnlyList<BlockedRequestKind> All { get; } = [
        Document, Subdocument, Script, Stylesheet, Image, Font, Media, XmlHttpRequest, WebSocket, Ping, Object, Other
    ];

    #endregion

    #region Variables

    public string Name { get; }

    internal ContentFilter.RequestKind RequestKind { get; }

    #endregion

    #region Constructors

    private BlockedRequestKind(string name, ContentFilter.RequestKind requestKind) {
        Name = name;
        RequestKind = requestKind;
    }

    #endregion

    #region Actions - Lookup

    public static BlockedRequestKind? Named(string? name) => All.FirstOrDefault(kind => kind.Name == name);

    #endregion
}
