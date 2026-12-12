import type { DownloadFolder } from "@ohm/contracts";

/**
 * A folder a Space's downloads go to, as the desktop keeps it: its absolute
 * path, which the shell's folder dialog answers and its download destination
 * takes. The core keeps a `DownloadFolder` whose token it never reads; on the
 * desktop that token is the path's UTF-8 bytes, as the Mac's is the
 * security-scoped bookmark `BrowserPlatformDownloadPreferences` remembers.
 */
export class DownloadFolderPath {
    // #region Static Variables

    private static readonly encoder = new TextEncoder();
    private static readonly decoder = new TextDecoder();

    /** The separators between a path's folders, either of which the shell may answer. */
    private static readonly separators = /[\\/]+/;

    // #endregion

    // #region Variables

    /** The folder's absolute path. */
    public readonly path: string;

    /** The folder as the core keeps it: its own name, as Settings shows it, and its path as the token. */
    public get folder(): DownloadFolder {
        const name = this.path.split(DownloadFolderPath.separators).findLast((part) => part.length > 0) ?? this.path;
        return { name, token: DownloadFolderPath.encoder.encode(this.path) };
    }

    // #endregion

    // #region Constructors

    /** The folder at the absolute `path`. */
    public constructor(path: string) {
        this.path = path;
    }

    // #endregion

    // #region Actions - Reading

    /** The path of the folder `folder` the core keeps, or null for the Downloads folder. */
    public static of(folder: DownloadFolder | null | undefined): DownloadFolderPath | null {
        if (!folder || folder.token.length === 0) return null;
        return new DownloadFolderPath(DownloadFolderPath.decoder.decode(folder.token));
    }

    // #endregion
}
