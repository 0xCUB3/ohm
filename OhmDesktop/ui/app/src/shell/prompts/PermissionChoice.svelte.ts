import { PointerPress } from "../../core/PointerPress";
import { PromptForm } from "./PromptForm";

/**
 * Whether the answer to one waiting permission request is remembered in its
 * Space, the switch Site Controls' waiting item shows under the request
 * (`SiteControlsWaitingItem.swift:131-142`). It starts as the core says,
 * which is on, as the Mac's does (`SiteControlsModel.swift:86`), each new
 * request with its own, and goes out only as the person left it.
 */
export class PermissionChoice extends PromptForm {
    // #region Variables

    /** The in-progress press, kept only for this prompt. */
    public readonly gesture = new PointerPress();
    private remembering: boolean;

    public override get remembers(): boolean {
        return this.remembering;
    }

    public override set remembers(remembers: boolean) {
        this.remembering = remembers;
    }

    // #endregion

    // #region Constructors

    /** The choice for a request whose switch starts as `remembers`. */
    public constructor(remembers: boolean) {
        super();
        this.remembering = $state(remembers);
    }

    // #endregion

    // #region Actions - Reading

    /** A switch holds nothing the person typed, so nothing is emptied. */
    public clear(): void {}

    // #endregion
}
