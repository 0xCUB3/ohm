import { describe, it } from "node:test";
import { RuleTester } from "eslint";
import tseslint from "typescript-eslint";

import rule from "./no-closure-tables.js";

RuleTester.describe = describe;
RuleTester.it = it;
RuleTester.itOnly = it.only;

const tester = new RuleTester({
    languageOptions: {
        parser: tseslint.parser,
    },
});

tester.run("ohm/no-closure-tables", rule, {
    valid: [
        {
            name: "a fixed set whose members are constructed with their behavior",
            code: `export class DownloadDestination {
    public static readonly open = new DownloadDestination("open", (shell: Shell, id: string): void => shell.open(id));
    public static readonly all = [DownloadDestination.open];
    private constructor(
        public readonly name: string,
        private readonly perform: (shell: Shell, id: string) => void,
    ) {}
}`,
        },
        {
            name: "plain data on a class",
            code: `export class Widths {
    public static readonly limits = { minimum: 220, maximum: 420 } as const;
    private readonly names: readonly string[] = ["a", "b"];
}`,
        },
        {
            name: "a table of objects, each of which carries its own behavior",
            code: `export class RowViews {
    private static readonly byKind = { 0: RowView.archive, 1: RowView.history };
}`,
        },
        {
            name: "an object of functions passed as an argument, not kept",
            code: `export class Reader {
    public read(): void {
        this.source.subscribe({ next: (value: number): void => this.take(value) });
    }
}`,
        },
    ],
    invalid: [
        {
            name: "a field initialized with a table of functions",
            code: `export class Downloads {
    private readonly handlers = {
        retry: (id: string): void => this.retry(id),
        cancel: (id: string): void => this.cancel(id),
    };
}`,
            errors: [{ messageId: "closureTable" }],
        },
        {
            name: "a static table keyed by kind",
            code: `export class Downloads {
    private static readonly byKind: Record<number, () => void> = { [Kinds.Open]: () => undefined };
}`,
            errors: [{ messageId: "closureTable" }],
        },
        {
            name: "a table assigned in the constructor",
            code: `export class Downloads {
    private readonly handlers: Record<number, (id: string) => void>;
    public constructor() {
        this.handlers = {
            [Kinds.Retry]: (id) => this.retry(id),
        };
    }
}`,
            errors: [{ messageId: "closureTable" }],
        },
        {
            name: "an array of functions, and a table with a method",
            code: `export class Steps {
    private readonly steps = [(): number => 1, (): number => 2];
    private readonly pages = { first: { build(): number { return 1; } } } as const;
}`,
            errors: [{ messageId: "closureTable" }, { messageId: "closureTable" }],
        },
    ],
});
