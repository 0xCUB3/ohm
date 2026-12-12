import { describe, it } from "node:test";
import { RuleTester } from "eslint";
import svelteParser from "svelte-eslint-parser";
import tseslint from "typescript-eslint";

import rule from "./class-regions.js";

RuleTester.describe = describe;
RuleTester.it = it;
RuleTester.itOnly = it.only;

const tsTester = new RuleTester({
    languageOptions: {
        parser: tseslint.parser,
    },
});

const svelteTester = new RuleTester({
    languageOptions: {
        parser: svelteParser,
        parserOptions: {
            parser: tseslint.parser,
        },
    },
});

// Verbatim example from .agents/skills/ohm-contribution/references/library-style.md
const libraryStyleExample = `/** The drag that resizes a window's sidebar, as the Mac's BrowserSidebarResizeHandle. */
export class SidebarResize {
    // #region Static Variables

    /** The narrowest and widest a sidebar gets, in pixels. */
    public static readonly widths = { minimum: 220, maximum: 420 } as const;

    // #endregion

    // #region Variables

    private readonly layout: WindowLayout;
    private origin = $state<number | null>(null);

    /** Whether the person is dragging the edge now. */
    public readonly isDragging = $derived(this.origin !== null);

    // #endregion

    // #region Constructors

    public constructor(layout: WindowLayout) {
        this.layout = layout;
    }

    // #endregion

    // #region Actions - Dragging

    /** Starts the drag where the pointer went down. */
    public begin(event: PointerEvent): void {
        this.origin = event.clientX - this.layout.sidebarWidth;
    }

    // #endregion
}`;

tsTester.run("ohm/class-regions (TypeScript)", rule, {
    valid: [
        {
            name: "library-style.md SidebarResize example verbatim",
            code: libraryStyleExample,
        },
        {
            name: "empty class body needs no regions",
            code: `export class WireFormatError extends Error {}`,
        },
        {
            name: "file-level Types region before class with all ordered sections and multiple Actions",
            code: `// #region Types

export interface Sample {
    readonly count: number;
}

type Label = string;

enum Kind {
    First,
}

// #endregion

export abstract class Widget {
    // #region Static Variables

    public static readonly defaultLabel: Label = "default";

    public static get sharedKind(): Kind {
        return Kind.First;
    }

    // #endregion

    // #region Variables

    private count: number;

    public get label(): Label {
        return Widget.defaultLabel;
    }

    public set label(value: Label) {
        void value;
    }

    // #endregion

    // #region Constructors

    public constructor(sample: Sample) {
        this.count = sample.count;
    }

    // #endregion

    // #region Abstract Methods

    public abstract render(): void;

    // #endregion

    // #region Actions - Creation

    public static create(sample: Sample): Sample {
        return sample;
    }

    // #endregion

    // #region Actions - Lifecycle

    public dispose(): void {
        this.count = 0;
    }

    // #endregion

    // #region Mutators

    public getCount(): number {
        return this.count;
    }

    public setCount(next: number): void {
        this.count = next;
    }

    // #endregion
}`,
        },
        {
            name: "comments inside method bodies are ignored",
            code: `export class Counter {
    // #region Actions - Counting

    public count(): number {
        // #region not a class region
        return 1;
        // #endregion
    }

    // #endregion
}`,
        },
    ],
    invalid: [
        {
            name: "a field that holds a function",
            code: `export class Handlers {
    // #region Variables

    private count = 0;
    public readonly begin = (event: PointerEvent): void => {
        this.count = event.clientX;
    };
    public static readonly make = function (): Handlers {
        return new Handlers();
    };

    // #endregion
}`,
            errors: [{ messageId: "functionField" }, { messageId: "functionField" }, { messageId: "wrongRegion" }],
        },
        {
            name: "members outside any region",
            code: `export class Unsectioned {
    public value = 1;
    public run(): void {}
}`,
            errors: [{ messageId: "memberOutsideRegion" }, { messageId: "memberOutsideRegion" }],
        },
        {
            name: "invalid region name and empty purpose in Actions",
            code: `export class BadNames {
    // #region Helpers

    public value = 1;

    // #endregion

    // #region Actions -

    public run(): void {}

    // #endregion
}`,
            errors: [{ messageId: "invalidRegionName" }, { messageId: "invalidRegionName" }],
        },
        {
            name: "regions out of order",
            code: `export class WrongOrder {
    // #region Constructors

    public constructor() {}

    // #endregion

    // #region Variables

    private value = 1;

    // #endregion
}`,
            errors: [{ messageId: "regionOrder" }],
        },
        {
            name: "duplicate region name",
            code: `export class Duplicate {
    // #region Actions - Work

    public first(): void {}

    // #endregion

    // #region Actions - Work

    public second(): void {}

    // #endregion
}`,
            errors: [{ messageId: "duplicateRegion" }],
        },
        {
            name: "empty region",
            code: `export class EmptySection {
    // #region Variables

    // #endregion

    // #region Constructors

    public constructor() {}

    // #endregion
}`,
            errors: [{ messageId: "emptyRegion" }],
        },
        {
            name: "unclosed region",
            code: `export class Unclosed {
    // #region Variables

    private value = 1;
}`,
            errors: [{ messageId: "unclosedRegion" }],
        },
        {
            name: "unmatched endregion",
            code: `export class StrayEnd {
    // #region Variables

    private value = 1;

    // #endregion

    // #endregion
}`,
            errors: [{ messageId: "unmatchedEndRegion" }],
        },
        {
            name: "nested region",
            code: `export class Nested {
    // #region Variables

    private value = 1;

    // #region Constructors

    public constructor() {}

    // #endregion
}`,
            errors: [{ messageId: "nestedRegion" }],
        },
        {
            name: "wrong region for static method, accessor, constructor, and abstract method",
            code: `export abstract class Misplaced {
    // #region Static Variables

    public static make(): void {}

    // #endregion

    // #region Variables

    public constructor() {}

    // #endregion

    // #region Constructors

    public get size(): number {
        return 0;
    }

    // #endregion

    // #region Actions - Rendering

    public abstract paint(): void;

    // #endregion
}`,
            errors: [
                { messageId: "wrongRegion" },
                { messageId: "wrongRegion" },
                { messageId: "wrongRegion" },
                { messageId: "wrongRegion" },
            ],
        },
        {
            name: "missing blank lines around region markers",
            code: `export class TightLines {
    // #region Variables
    private value = 1;
    // #endregion
}`,
            errors: [{ messageId: "missingBlankAfterRegion" }, { messageId: "missingBlankBeforeEndRegion" }],
        },
        {
            name: "invalid top-level region name",
            code: `// #region Constants

export type Id = string;

// #endregion`,
            errors: [{ messageId: "invalidTopLevelRegion" }],
        },
        {
            name: "Types region after class",
            code: `export class First {}

// #region Types

export interface After {
    readonly id: string;
}

// #endregion`,
            errors: [{ messageId: "typesRegionAfterClass" }],
        },
        {
            name: "non-type statement inside Types region",
            code: `// #region Types

export const value = 1;

// #endregion`,
            errors: [{ messageId: "invalidTypesRegionMember" }],
        },
    ],
});

svelteTester.run("ohm/class-regions (Svelte)", rule, {
    valid: [
        {
            filename: "Widget.svelte",
            code: `<script lang="ts">
    class Local {
        // #region Variables

        public count = 0;

        // #endregion
    }
    const local = new Local();
</script>
<div>{local.count}</div>`,
        },
    ],
    invalid: [
        {
            filename: "Widget.svelte",
            code: `<script lang="ts">
    class Local {
        public count = 0;
    }
    const local = new Local();
</script>
<div>{local.count}</div>`,
            errors: [{ messageId: "memberOutsideRegion" }],
        },
    ],
});
