extension SitePermission {
    /// Whether a website can be allowed ahead of time, which one the system
    /// asks about each time, or the app's settings start, never is.
    var canBeAllowed: Bool { !isAskedBySystem && !followsAppSettings }
}
