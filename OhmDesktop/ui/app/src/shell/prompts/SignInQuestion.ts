import type { SignInPrompt } from "@ohm/contracts";

import { QuestionDetail } from "../questions/QuestionDetail";
import { PromptQuestion } from "./PromptQuestion";
import type { SheetFields } from "./SheetFields";
import SignInFields from "./SignInFields.svelte";
import type { WindowPrompts } from "./WindowPrompts.svelte";

/**
 * A server's request for a user name and password (`SignInPrompt`), as the
 * Mac's `presentHTTPAuthentication` asks it: a user name field, which takes
 * the keyboard first, and a password field, both named as the core names
 * them and starting empty (`BrowserDialogPresenter.swift:163-205`).
 */
export class SignInQuestion extends PromptQuestion {
    // #region Variables

    private readonly usernameLabel: string;
    private readonly passwordLabel: string;

    public get fields(): QuestionDetail {
        return QuestionDetail.of(SignInFields, {
            fields: this.form,
            usernameLabel: this.usernameLabel,
            passwordLabel: this.passwordLabel,
        });
    }

    // #endregion

    // #region Constructors

    public constructor(prompts: WindowPrompts, promptId: string, surface: SignInPrompt, form: SheetFields) {
        super(prompts, promptId, surface.display, form);
        this.usernameLabel = surface.usernameLabel;
        this.passwordLabel = surface.passwordLabel;
    }

    // #endregion
}
