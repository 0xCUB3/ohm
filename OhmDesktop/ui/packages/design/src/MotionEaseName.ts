import { type DesignMotionEase, type DesignMotionEaseVisitor, visitDesignMotionEase } from "@ohm/contracts";

// #region Types

enum EaseKeyword {
    EaseIn = "easeIn",
    EaseOut = "easeOut",
    EaseInOut = "easeInOut",
}

/** A named timing curve keyword accepted by the desktop interface's motion timings. */
export type MotionEaseKeyword = `${EaseKeyword}`;

// #endregion

/** Resolves the core's `DesignMotionEase` to the keyword string the desktop interface's timing curves read. */
export class MotionEaseName implements DesignMotionEaseVisitor<MotionEaseKeyword> {
    // #region Static Variables

    private static readonly shared = new MotionEaseName();

    // #endregion

    // #region Constructors

    private constructor() {}

    // #endregion

    // #region Actions - Resolving

    /** The keyword string for `ease`. */
    public static of(ease: DesignMotionEase): MotionEaseKeyword {
        return visitDesignMotionEase(ease, MotionEaseName.shared);
    }

    /** The ease-in keyword. */
    public easeIn(): MotionEaseKeyword {
        return EaseKeyword.EaseIn;
    }

    /** The ease-out keyword. */
    public easeOut(): MotionEaseKeyword {
        return EaseKeyword.EaseOut;
    }

    /** The ease-in-out keyword. */
    public easeInOut(): MotionEaseKeyword {
        return EaseKeyword.EaseInOut;
    }

    // #endregion
}
