using OhmKernel.Application;

namespace OhmKernel.Contracts;

#region Exports

/// The save flow cannot revoke an export when a protected Space locks.
public sealed record ProtectedSpaceExportUnavailable : Rejection {
    #region Variables

    [Localized]
    public string Message => "Ohm can’t export browser data or bookmarks while a Space is protected.";

    #endregion
}

#endregion

#region Archives

/// The Ohm browser-data file holds something Ohm would not keep. Nothing was imported.
public sealed record ArchiveInvalid : Rejection {
    #region Variables

    /// What the person is told.
    [Localized]
    public string Message => "This file does not contain valid Ohm browser data.";

    #endregion
}

/// The Ohm browser-data file is larger than an import reads. Nothing was imported.
public sealed record ArchiveTooLarge : Rejection {
    #region Variables

    /// What the person is told.
    [Localized]
    public string Message => $"This file is larger than Ohm’s {BrowserDataFile.MaximumMegabytes} MB import limit.";

    #endregion
}

/// The file is not Ohm browser data. Nothing was imported.
public sealed record NotAnArchive : Rejection {
    #region Variables

    /// What the person is told.
    [Localized]
    public string Message => "This is not a Ohm browser-data file.";

    #endregion
}

/// The Ohm browser-data file is of `Version`, a format this build cannot read.
public sealed record UnsupportedArchiveVersion(int Version) : Rejection {
    #region Variables

    /// What the person is told.
    [Localized(Argument = nameof(Version))]
    public string Message => "This Ohm browser-data version (%lld) is not supported.";

    #endregion
}

#endregion

#region Bookmarks

/// The browser's bookmarks hold no web page Ohm can open. Nothing was imported.
public sealed record BookmarksHaveNoLinks : Rejection {
    #region Variables

    /// What the person is told.
    [Localized]
    public string Message => "This file does not contain any HTTP or HTTPS bookmarks Ohm can import.";

    #endregion
}

/// The browser's bookmarks hold more folders, nesting, tabs or Spaces than Ohm keeps. Nothing was imported.
public sealed record BookmarksOverLimits : Rejection {
    #region Variables

    /// What the person is told.
    [Localized]
    public string Message => "This bookmark file exceeds Ohm’s folder, depth, tab, or Space limits.";

    #endregion
}

/// The browser's bookmark file is larger than an import reads. Nothing was imported.
public sealed record BookmarksTooLarge : Rejection {
    #region Variables

    /// What the person is told.
    [Localized]
    public string Message => $"This bookmark file is larger than Ohm’s {BookmarkFile.MaximumMegabytes} MB import limit.";

    #endregion
}

/// The browser's bookmark file holds nothing Ohm recognizes as bookmarks. Nothing was imported.
public sealed record BookmarksUnrecognized : Rejection {
    #region Variables

    /// What the person is told.
    [Localized]
    public string Message => "Ohm could not recognize this browser’s bookmark data.";

    #endregion
}

#endregion

#region Files

/// The file could not be read. Nothing was imported.
public sealed record FileUnreadable : Rejection {
    #region Variables

    /// What the person is told.
    [Localized]
    public string Message => "Ohm could not read this file.";

    #endregion
}

#endregion

#region Sessions

/// The Chromium session is encrypted with its profile's key, which only that browser holds. Nothing was imported.
public sealed record SessionEncrypted : Rejection {
    #region Variables

    /// What the person is told.
    [Localized]
    public string Message => "This Chromium session is profile-encrypted and cannot be safely imported outside its source browser.";

    #endregion
}

/// The browser's session holds no web page Ohm can open. Nothing was imported.
public sealed record SessionHasNoTabs : Rejection {
    #region Variables

    /// What the person is told.
    [Localized]
    public string Message => "This session has no HTTP or HTTPS tabs Ohm can import.";

    #endregion
}

/// The browser's session holds more Spaces, tabs, folders or text than a Space keeps. Nothing was imported.
public sealed record SessionOverLimits : Rejection {
    #region Variables

    /// What the person is told.
    [Localized]
    public string Message => "This session exceeds Ohm’s Space, tab, folder, or text limits.";

    #endregion
}

/// The browser's session file is larger than an import reads. Nothing was imported.
public sealed record SessionTooLarge : Rejection {
    #region Variables

    /// What the person is told.
    [Localized]
    public string Message => $"This session file is larger than Ohm’s {InstalledBrowser.MaximumSessionMegabytes} MB import limit.";

    #endregion
}

/// The browser's session file holds nothing Ohm recognizes as its tabs. Nothing was imported.
public sealed record SessionUnrecognized : Rejection {
    #region Variables

    /// What the person is told.
    [Localized]
    public string Message => "Ohm could not recognize this browser’s tab-session data.";

    #endregion
}

#endregion
