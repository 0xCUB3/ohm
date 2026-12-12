// #region Types

/**
 * A Windows release a feed lists: what the settings show of it, what the
 * core decides on (its build, version and channel tag), and what the shell
 * downloads and checks (its installer's address, length and signature),
 * which never leaves the updater.
 */
export interface UpdateRelease {
    /** The title the feed gives the release card, if there is one. */
    readonly title: string | null;
    /** The version the release shows, cleaned as plain text for the settings. */
    readonly version: string;
    /** The short version as the feed spells it, which the core's gate reads before any display cleaning. */
    readonly shownVersion: string;
    /** The build number the core orders. */
    readonly build: bigint;
    /** The channel the feed tags the release with, or null for a release of every channel. */
    readonly tag: string | null;
    /** The installer's download address. */
    readonly url: string;
    /** The expected installer length in bytes. */
    readonly length: number;
    /** The installer's signature for the shell to verify. */
    readonly signature: string;
}

// #endregion

/**
 * A Sparkle feed as the Windows updater reads one, as the Mac's Sparkle
 * reads its own: the releases it lists for Windows, each with an installer
 * the shell can download and check. A feed that declares a document type is
 * refused before it is parsed, at most `maximumItems` items are walked, and
 * every field is bounded before anything reads it. Which release to offer,
 * its channel and whether it is newer, is the core's to decide
 * (`ChooseUpdateCandidate`) over every release walked, so releases that are
 * not eligible take no place another needs; what makes a release
 * installable stays here and with the shell, which checks the downloaded
 * installer's length and signature itself before running it.
 */
export class Appcast {
    // #region Static Variables

    /** The feed namespace that supplies release and enclosure metadata. */
    private static readonly sparkle = "http://www.andymatuschak.org/xml-namespaces/sparkle";

    /** The `sparkle:os` of an installer for Windows. */
    private static readonly windows = "windows";

    /** The most items walked in one feed, far beyond what a feed lists. */
    private static readonly maximumItems = 512;

    /** The longest version kept for display, far beyond any release's. */
    private static readonly maximumTextLength = 64;

    /**
     * The longest version spelling handed to the core's gate as the feed
     * wrote it; a release whose spelling is longer is dropped, since the gate
     * must read what the feed wrote, not a cut of it.
     */
    private static readonly maximumShownVersionLength = 256;

    /** The longest channel tag, build or length spelling read; a longer one drops its release. */
    private static readonly maximumFieldLength = 64;

    /** The longest installer address read; a longer one drops its release. */
    private static readonly maximumAddressLength = 2048;

    /** The longest signature read, beyond the 88 characters an Ed25519 signature takes; a longer one drops its release. */
    private static readonly maximumSignatureLength = 128;

    /**
     * A whole number as a feed must spell a build or a length: ASCII decimal
     * digits alone, around the white space XML formatting leaves, so no sign,
     * point, exponent, hexadecimal or binary spelling reads as one.
     */
    private static readonly wholeNumber = /^[ \t\r\n]*([0-9]{1,16})[ \t\r\n]*$/;

    /** The white space XML formatting leaves around a field. */
    private static readonly formatting = /^[ \t\r\n]+|[ \t\r\n]+$/g;

    /** A document type or entity declaration, which a feed never needs. */
    private static readonly declaration = /<!(DOCTYPE|ENTITY)/i;

    /**
     * Control, bidirectional formatting and line and paragraph separator
     * characters, which a feed's text must not carry into the settings.
     */
    private static readonly controlCharacters = /[\p{Cc}\u061C\u200E\u200F\u202A-\u202E\u2066-\u2069\u2028\u2029]/gu;

    // #endregion

    // #region Variables

    /** The feed after parsing and document checks. */
    private readonly document: Document;

    // #endregion

    // #region Constructors

    /** Reads the releases of a checked feed. */
    private constructor(document: Document) {
        this.document = document;
    }

    // #endregion

    // #region Actions - Reading

    /**
     * The Windows releases `feed` lists, in its order, or null for an
     * unreadable feed. Declaration markers are refused before parsing.
     */
    public static releasesIn(feed: string): readonly UpdateRelease[] | null {
        if (Appcast.declaration.test(feed)) return null;
        const document = new DOMParser().parseFromString(feed, "application/xml");
        if (document.doctype || document.getElementsByTagName("parsererror").length) return null;
        if (!document.getElementsByTagName("rss").length) return null;
        return new Appcast(document).releases();
    }

    /** The releases of the first `maximumItems` items, each item read without listing every one. */
    private releases(): readonly UpdateRelease[] {
        const items = this.document.getElementsByTagName("item");
        const releases: UpdateRelease[] = [];
        for (let index = 0; index < Appcast.maximumItems; index += 1) {
            const item = items.item(index);
            if (!item) break;
            const release = this.release(item);
            if (release) releases.push(release);
        }
        return releases;
    }

    /**
     * The release `item` lists if it has a build, a displayable short
     * version, and an installer the shell can download and check.
     */
    private release(item: Element): UpdateRelease | null {
        const build = Appcast.number(this.sparkleRaw(item, "version"));
        const enclosure = item.getElementsByTagName("enclosure")[0];
        if (build === null || !enclosure) return null;
        if (enclosure.getAttributeNS(Appcast.sparkle, "os") !== Appcast.windows) return null;
        const url = Appcast.bounded(enclosure.getAttribute("url"), Appcast.maximumAddressLength);
        const signature = Appcast.bounded(
            enclosure.getAttributeNS(Appcast.sparkle, "edSignature"),
            Appcast.maximumSignatureLength,
        );
        const length = Appcast.number(enclosure.getAttribute("length"));
        if (!url || !signature || length === null || length <= 0) return null;
        const shownVersion = this.sparkleRaw(item, "shortVersionString");
        if (shownVersion === null || shownVersion.length > Appcast.maximumShownVersionLength) return null;
        const version = Appcast.text(shownVersion);
        if (version === null) return null;
        const tag = this.sparkleRaw(item, "channel");
        if (tag !== null && tag.length > Appcast.maximumFieldLength) return null;
        return {
            title: Appcast.text(item.getElementsByTagName("title")[0]?.textContent ?? ""),
            shownVersion,
            version,
            build: BigInt(build),
            tag: tag?.replace(Appcast.formatting, "") || null,
            url,
            length,
            signature,
        };
    }

    /**
     * The whole number `raw` spells (`wholeNumber`), within the range a
     * JavaScript number holds exactly, or null for any other spelling.
     */
    private static number(raw: string | null | undefined): number | null {
        const digits = Appcast.wholeNumber.exec(Appcast.bounded(raw, Appcast.maximumFieldLength) ?? "")?.[1];
        if (digits === undefined) return null;
        const value = Number(digits);
        return Number.isSafeInteger(value) ? value : null;
    }

    /** `raw` where it is at most `limit` characters long, or null. */
    private static bounded(raw: string | null | undefined, limit: number): string | null {
        return raw !== null && raw !== undefined && raw.length <= limit ? raw : null;
    }

    /** The text of `item`'s Sparkle element `name` exactly as the feed spells it, or null where it has none. */
    private sparkleRaw(item: Element, name: string): string | null {
        return item.getElementsByTagNameNS(Appcast.sparkle, name)[0]?.textContent ?? null;
    }

    /**
     * A feed's text as the settings may show it: without control,
     * bidirectional formatting or separator characters, trimmed, and cut to
     * `maximumTextLength` characters; null where nothing is left.
     */
    private static text(raw: string): string | null {
        const clean = raw.replace(Appcast.controlCharacters, "").trim();
        return clean ? Array.from(clean).slice(0, Appcast.maximumTextLength).join("") : null;
    }

    // #endregion
}
