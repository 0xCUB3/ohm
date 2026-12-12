import { SvelteSet } from "svelte/reactivity";

import { PromptForm } from "./PromptForm";

/**
 * What the person chose on one extension's install review before adding
 * it, as the Mac's `BrowserChromeWebStoreInstallView` keeps it: whether its
 * site access is held back, which starts as the package asks, and the other
 * Spaces its copies go to, which start as the review began with.
 */
export class ConsentChoice extends PromptForm {
    // #region Variables

    private withholding: boolean;
    private readonly copies: SvelteSet<string>;

    public override get withholdsSiteAccess(): boolean {
        return this.withholding;
    }

    public override set withholdsSiteAccess(withholds: boolean) {
        this.withholding = withholds;
    }

    public override get copySpaceIds(): readonly string[] {
        return [...this.copies];
    }

    // #endregion

    // #region Constructors

    /** The choice for a review whose access starts held back as `withholds`, with copies in `copySpaceIds`. */
    public constructor(withholds: boolean, copySpaceIds: readonly string[]) {
        super();
        this.withholding = $state(withholds);
        this.copies = new SvelteSet(copySpaceIds);
    }

    // #endregion

    // #region Actions - Copies

    /** Whether a copy goes to the Space `spaceId` names. */
    public copiesTo(spaceId: string): boolean {
        return this.copies.has(spaceId);
    }

    /** Sends a copy to the Space `spaceId` names, or takes it back. */
    public toggleCopy(spaceId: string): void {
        if (!this.copies.delete(spaceId)) this.copies.add(spaceId);
    }

    /** Choices hold nothing the person typed, so nothing is emptied. */
    public clear(): void {}

    // #endregion
}
