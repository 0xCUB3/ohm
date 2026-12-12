import type { LoginPrompts } from "./LoginPrompts.svelte";

/** The arrow and Return actions the isolated credential bridge sends while its field keeps focus. */
export class LoginPromptKey {
    // #region Static Variables

    public static readonly up = new LoginPromptKey("up", (prompt) => prompt.step(-1));
    public static readonly down = new LoginPromptKey("down", (prompt) => prompt.step(1));
    public static readonly choose = new LoginPromptKey("choose", (prompt) => prompt.chooseSelected());
    public static readonly all = [LoginPromptKey.up, LoginPromptKey.down, LoginPromptKey.choose];

    // #endregion

    // #region Variables

    private readonly name: string;
    public readonly act: (prompt: LoginPrompts) => void;

    // #endregion

    // #region Constructors

    private constructor(name: string, act: (prompt: LoginPrompts) => void) {
        this.name = name;
        this.act = act;
    }

    // #endregion

    // #region Actions - Lookup

    public static named(name: string): LoginPromptKey | undefined {
        return this.all.find((key) => key.name === name);
    }

    // #endregion
}
