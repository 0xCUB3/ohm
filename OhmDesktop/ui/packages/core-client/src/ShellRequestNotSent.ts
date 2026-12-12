import type { ShellRequest } from "./ShellRequest";

/** The WebUI bridge could not send the request to the browser process. */
export class ShellRequestNotSent extends Error {
    // #region Constructors

    /** Identifies the unsent request and preserves a bridge error when one is available. */
    public constructor(request: ShellRequest, cause?: unknown) {
        super(`Ohm’s Chromium shell bridge could not send ${request.name}.`, { cause });
        this.name = "ShellRequestNotSent";
    }

    // #endregion
}
