import type { Attachment } from "svelte/attachments";

import type { AuthenticationCredential } from "@ohm/contracts";

import { PromptForm } from "./PromptForm";

/**
 * The fields of one prompt on the window's question sheet: a script's text
 * field, or a sign-in's user name and password, as the Mac's alert holds an
 * `NSTextField` and an `NSSecureTextField` (`BrowserDialogPresenter.swift:76-78,177-182`).
 * What the person types stays in the fields themselves: the form holds the
 * fields while they are on screen, reads them once at the moment of pressing,
 * and empties and lets go of them then, when they leave the screen, and when
 * their prompt leaves the window's queue for any reason, so no copy of a
 * typed value outlives the one answer it rides in.
 */
export class SheetFields extends PromptForm {
    // #region Variables

    private text: HTMLInputElement | null;
    private username: HTMLInputElement | null;
    private password: HTMLInputElement | null;

    // #endregion

    // #region Constructors

    public constructor() {
        super();
        this.text = null;
        this.username = null;
        this.password = null;
    }

    // #endregion

    // #region Actions - Fields

    /** Holds the script's text field while it shows, which starts with `defaultText`, what the page put in it. */
    public textField(defaultText: string): Attachment<HTMLInputElement> {
        return (input) => {
            this.text = input;
            input.value = defaultText;
            return () => this.forget(input);
        };
    }

    /** Holds the sign-in's user name field while it shows. */
    public usernameField(): Attachment<HTMLInputElement> {
        return (input) => {
            this.username = input;
            return () => this.forget(input);
        };
    }

    /** Holds the sign-in's password field while it shows. */
    public passwordField(): Attachment<HTMLInputElement> {
        return (input) => {
            this.password = input;
            return () => this.forget(input);
        };
    }

    // #endregion

    // #region Actions - Reading

    public override takeText(): string {
        const text = this.text?.value ?? "";
        this.clear();
        return text;
    }

    public override takeCredential(): AuthenticationCredential {
        const credential = { username: this.username?.value ?? "", password: this.password?.value ?? "" };
        this.clear();
        return credential;
    }

    public clear(): void {
        for (const field of [this.text, this.username, this.password]) {
            if (field) field.value = "";
        }
        this.text = null;
        this.username = null;
        this.password = null;
    }

    /** `input` left the screen: it is emptied, and the form lets go of it. */
    private forget(input: HTMLInputElement): void {
        input.value = "";
        if (this.text === input) this.text = null;
        if (this.username === input) this.username = null;
        if (this.password === input) this.password = null;
    }

    // #endregion
}
