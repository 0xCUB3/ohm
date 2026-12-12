import type { AuthenticationCredential } from "@ohm/contracts";

/**
 * What the person entered or chose for one waiting prompt, read at the
 * moment they press, as the Mac reads its alert's fields only when it
 * answers (`BrowserDialogPresenter.swift:85,214-216`): the text of a
 * script's field, a sign-in's user name and password, whether a site's
 * permission is remembered, and the access and copies an install review
 * chose. Each form answers what it holds and nothing for the rest, since
 * the core sends each kind of prompt only the moves its own surface takes.
 * Reading a typed field empties it, so a value lives in the form's own
 * fields and the one answer it sends, and nowhere else.
 */
export abstract class PromptForm {
    // #region Variables

    /** Whether the person chose to remember a permission's answer in its Space. */
    public get remembers(): boolean {
        return false;
    }

    /** Whether an install review keeps the extension's site access back until the person grants it. */
    public get withholdsSiteAccess(): boolean {
        return false;
    }

    /** The other Spaces an install review chose to install copies in. */
    public get copySpaceIds(): readonly string[] {
        return [];
    }

    // #endregion

    // #region Abstract Methods

    /** Empties every field the form holds and lets go of them, as its prompt leaves however it leaves. */
    public abstract clear(): void;

    // #endregion

    // #region Actions - Reading

    /** The text the script's field holds now, which empties it. */
    public takeText(): string {
        return "";
    }

    /** The user name and password the sign-in's fields hold now, which empties them. */
    public takeCredential(): AuthenticationCredential {
        return { username: "", password: "" };
    }

    // #endregion
}
