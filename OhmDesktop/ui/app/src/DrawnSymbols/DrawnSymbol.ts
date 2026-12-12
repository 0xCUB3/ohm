import type { Attachment } from "svelte/attachments";

// #region Types

/** One shape of a drawn symbol: the SVG element it is, and its attributes, in the order the element takes them. */
interface DrawnShape {
    readonly tag: string;
    readonly attributes: Readonly<Record<string, string>>;
}

// #endregion

/**
 * The SF Symbols the interface draws to their own shapes, where an outline
 * icon would lose a fill, badge, or other distinction. Each uses a 12-unit
 * grid scaled to the symbol's point size.
 */
export class DrawnSymbol {
    // #region Static Variables

    private static readonly namespace = "http://www.w3.org/2000/svg";

    public static readonly lockFill = new DrawnSymbol("lock.fill", {}, [
        {
            tag: "path",
            attributes: {
                d: "M3.72 5V3.15a2.28 2.28 0 0 1 4.56 0V5",
                fill: "none",
                stroke: "currentColor",
                "stroke-width": "1.25",
            },
        },
        {
            tag: "rect",
            attributes: { x: "1.75", y: "4.95", width: "8.5", height: "6.8", rx: "1.25", fill: "currentColor" },
        },
    ]);

    public static readonly lockOpenFill = new DrawnSymbol("lock.open.fill", {}, [
        {
            tag: "path",
            attributes: {
                d: "M6.95 5V3.15a2.28 2.28 0 0 1 4.56 0v1.1",
                fill: "none",
                stroke: "currentColor",
                "stroke-width": "1.25",
                "stroke-linecap": "round",
            },
        },
        {
            tag: "rect",
            attributes: { x: "0.5", y: "4.95", width: "8.5", height: "6.8", rx: "1.25", fill: "currentColor" },
        },
    ]);

    private static readonly cloudSyncOutline =
        "M3.5 9H2.9a2.3 2.3 0 0 1-.4-4.6 3.4 3.4 0 0 1 6.5-.1 2.4 2.4 0 0 1 1.8 4M8.8 6.4v2.2H6.6m1.9-.3a2 2 0 1 0 .2 2.1";
    private static readonly personKeyOutline =
        "M6.5 3a2.1 2.1 0 1 1-4.2 0 2.1 2.1 0 0 1 4.2 0ZM.8 10V9a2.2 2.2 0 0 1 2.2-2.2h1.5M11 6a1.5 1.5 0 1 1-3 0 1.5 1.5 0 0 1 3 0ZM8.5 7.2 5 10.7V9h1.4V7.8";

    public static readonly sliders = new DrawnSymbol(
        "slider.horizontal.3",
        { fill: "none", stroke: "currentColor", "stroke-width": "1", "stroke-linecap": "round" },
        [
            {
                tag: "path",
                attributes: { d: "M0.5 2.25H6M9.5 2.25H11.5M0.5 5.75H1.5M5 5.75H11.5M0.5 9.5H6M9.5 9.5H11.5" },
            },
            { tag: "circle", attributes: { cx: "7.75", cy: "2.25", r: "1.25" } },
            { tag: "circle", attributes: { cx: "3.25", cy: "5.75", r: "1.25" } },
            { tag: "circle", attributes: { cx: "7.75", cy: "9.5", r: "1.25" } },
        ],
    );

    public static readonly all: readonly DrawnSymbol[] = [
        DrawnSymbol.lockFill,
        DrawnSymbol.lockOpenFill,
        DrawnSymbol.sliders,
        DrawnSymbol.outline(
            "character.bubble",
            "M2 1.5h8a1 1 0 0 1 1 1v5.3a1 1 0 0 1-1 1H5l-2.6 2v-2H2a1 1 0 0 1-1-1V2.5a1 1 0 0 1 1-1Zm2 5.4 2-3.7 2 3.7m-3.3-1.2h2.6",
        ),
        DrawnSymbol.filled(
            "flag.2.crossed.fill",
            "M1.2 1.6c2.5.9 3.5-.3 5 .2l.4 3.6c-1.6-.6-2.6.5-4.4-.1L4 10.8l-1 .4ZM10.8 1.6c-2.5.9-3.5-.3-5 .2l-.4 3.6c1.6-.6 2.6.5 4.4-.1L8 10.8l1 .4Z",
        ),
        DrawnSymbol.filled(
            "horn.fill",
            "M9.6.9 11 1.5c-.1 4.3-2.3 7.4-5.5 8.4-1.6.5-3 .3-4.5 1.1L.5 9.8l1.7-.9c-.4-.7-.6-1.7-.3-2.5 1.2 1.1 2.5.9 3.8.3C7.7 5.7 9 3.7 9.6.9Zm.4 1.3c-.5 1.9-1.2 3.2-2.2 4.2 1.4-.9 2.3-2.5 2.5-4Z",
        ),
        DrawnSymbol.outline(
            "rectangle.stack.badge.plus",
            "M2.5 1.4h7M1.7 3h8.6M6.1 10.4H1V4.7h10v1.1m-1.9.6v4.8M6.7 8.8h4.8",
        ),
        DrawnSymbol.outline("rectangle.stack.badge.minus", "M2.5 1.4h7M1.7 3h8.6M6.1 10.4H1V4.7h10v1.1M6.7 8.8h4.8"),
        DrawnSymbol.outline("rectangle.badge.minus", "M6.1 10H1V2h10v3.4M6.7 8.7h4.8"),
        DrawnSymbol.filled(
            "rectangle.inset.filled.and.person.filled",
            "M2 1.5h8a1.5 1.5 0 0 1 1.5 1.5v6a1.5 1.5 0 0 1-1.5 1.5H2A1.5 1.5 0 0 1 .5 9V3A1.5 1.5 0 0 1 2 1.5Zm0 .9a.6.6 0 0 0-.6.6v6a.6.6 0 0 0 .6.6h8a.6.6 0 0 0 .6-.6V3a.6.6 0 0 0-.6-.6ZM3.6 3.4a1.45 1.45 0 1 1 0 2.9 1.45 1.45 0 0 1 0-2.9ZM2.3 8.6v-.9a1.3 1.3 0 0 1 2.6 0v.9Zm3.8-4.5h3.5v4.5H6.1Z",
        ),
        DrawnSymbol.outline(
            "person.crop.circle.badge.exclamationmark",
            "M6.3 10.7A5 5 0 1 1 11 5.8M7.4 4.4a1.5 1.5 0 1 1-3 0 1.5 1.5 0 0 1 3 0ZM2.8 8.8A3.9 3.9 0 0 1 6.1 7m5.6 2a2.3 2.3 0 1 1-4.6 0 2.3 2.3 0 0 1 4.6 0ZM9.4 7.8V9m0 1h.01",
        ),
        DrawnSymbol.outline(
            "hand.raised.slash",
            "M1 1l10 10M3.2 3.2v2.4L2 4.8c-.8-.5-1.3.4-.7 1.1l2.6 3.7a4 4 0 0 0 5.4.7M5 3V1.6a.8.8 0 0 1 1.6 0v3m.8.8V2.2a.8.8 0 0 1 1.6 0V5m0-.9a.8.8 0 0 1 1.6 0v3.4",
        ),
        DrawnSymbol.outline(
            "wifi.exclamationmark",
            "M.6 4a8 8 0 0 1 10.8 0M2.2 5.8a5.7 5.7 0 0 1 5.6-1m-4 2.8A3.2 3.2 0 0 1 6 6.8M6 9.4h.01m3.2-3.5v2.3m0 1.8h.01",
        ),
        DrawnSymbol.outline("arrow.triangle.2.circlepath.icloud", DrawnSymbol.cloudSyncOutline),
        DrawnSymbol.outline("arrow.triangle.2.circlepath.icloud.fill", DrawnSymbol.cloudSyncOutline),
        DrawnSymbol.outline("person.badge.key", DrawnSymbol.personKeyOutline),
        DrawnSymbol.outline("person.badge.key.fill", DrawnSymbol.personKeyOutline),
        DrawnSymbol.filled(
            "rectangle.center.inset.filled",
            "M2 1.5h8a1.5 1.5 0 0 1 1.5 1.5v6a1.5 1.5 0 0 1-1.5 1.5H2A1.5 1.5 0 0 1 .5 9V3A1.5 1.5 0 0 1 2 1.5Zm0 .9a.6.6 0 0 0-.6.6v6a.6.6 0 0 0 .6.6h8a.6.6 0 0 0 .6-.6V3a.6.6 0 0 0-.6-.6ZM3 4h6v4H3Z",
        ),
        DrawnSymbol.filled("app.fill", "M3 1h6a2 2 0 0 1 2 2v6a2 2 0 0 1-2 2H3a2 2 0 0 1-2-2V3a2 2 0 0 1 2-2Z"),
        DrawnSymbol.filled("bookmark.fill", "M3 1h6a1 1 0 0 1 1 1v9L6 8.6 2 11V2a1 1 0 0 1 1-1Z"),
        DrawnSymbol.filled(
            "briefcase.fill",
            "M1 4h10v6a1 1 0 0 1-1 1H2a1 1 0 0 1-1-1ZM4 2h4v1H4ZM3 3a1 1 0 0 1 1-1h4a1 1 0 0 1 1 1v1H8V3H4v1H3Z",
        ),
        DrawnSymbol.filled(
            "folder.fill",
            "M1 3a1 1 0 0 1 1-1h3l1.5 1.4H10a1 1 0 0 1 1 1V9a1 1 0 0 1-1 1H2a1 1 0 0 1-1-1Z",
        ),
        DrawnSymbol.filled("doc.fill", "M3 1h4l3 3v6a1 1 0 0 1-1 1H3a1 1 0 0 1-1-1V2a1 1 0 0 1 1-1ZM7 1.6V4h2.4Z"),
        DrawnSymbol.filled(
            "doc.text.fill",
            "M3 1h4l3 3v6a1 1 0 0 1-1 1H3a1 1 0 0 1-1-1V2a1 1 0 0 1 1-1ZM7 1.6V4h2.4ZM4 5.5v.8h4v-.8Zm0 2.2v.8h4v-.8Z",
        ),
        DrawnSymbol.filled(
            "creditcard.fill",
            "M2 2h8a1 1 0 0 1 1 1v6a1 1 0 0 1-1 1H2a1 1 0 0 1-1-1V3a1 1 0 0 1 1-1ZM1 4.3v1.2h10V4.3ZM2.5 7v.8H5V7Z",
        ),
        DrawnSymbol.filled("house.fill", "M6 .9 11 5v.8H9.8v4a1 1 0 0 1-1 1H7V7.2H5v3.6H3.2a1 1 0 0 1-1-1v-4H1V5Z"),
        DrawnSymbol.filled(
            "pin.fill",
            "M4.1 1.2h3.8v1L7 3v2.6l2 1.7v.9H6.45v2.9L6 11.8l-.45-.7V8.2H3v-.9l2-1.7V3l-.9-.8Z",
        ),
        DrawnSymbol.filled(
            "rectangle.stack.fill",
            "M2.3 1.3h7.4v.9H2.3ZM1.4 3h9.2v.9H1.4ZM1.5 5h9a1 1 0 0 1 1 1v3.7a1 1 0 0 1-1 1h-9a1 1 0 0 1-1-1V6a1 1 0 0 1 1-1Z",
        ),
        DrawnSymbol.filled(
            "square.grid.2x2.fill",
            "M2 1h2.3a1 1 0 0 1 1 1v2.3a1 1 0 0 1-1 1H2a1 1 0 0 1-1-1V2a1 1 0 0 1 1-1Zm5.7 0H10a1 1 0 0 1 1 1v2.3a1 1 0 0 1-1 1H7.7a1 1 0 0 1-1-1V2a1 1 0 0 1 1-1ZM2 6.7h2.3a1 1 0 0 1 1 1V10a1 1 0 0 1-1 1H2a1 1 0 0 1-1-1V7.7a1 1 0 0 1 1-1Zm5.7 0H10a1 1 0 0 1 1 1V10a1 1 0 0 1-1 1H7.7a1 1 0 0 1-1-1V7.7a1 1 0 0 1 1-1Z",
        ),
        DrawnSymbol.filled(
            "eye.fill",
            "M.5 6C3 1.3 9 1.3 11.5 6 9 10.7 3 10.7.5 6ZM8.3 6a2.3 2.3 0 1 0-4.6 0 2.3 2.3 0 0 0 4.6 0Z",
        ),
        DrawnSymbol.filled("flag.fill", "M2 1h1v10H2ZM3 2c2-2 4 1 7-.3v5c-3 1.3-5-1.7-7 .3Z"),
        DrawnSymbol.filled(
            "hammer.fill",
            "M2.1 3.3 4.9.8l3.6 1.4 2.1 2.3-1.4 1.4-2-1.8L3.8 8l-.4 2.1L2 11.5l-1.5-1.5 1.4-1.4 1.6-.7 3.1-3.7-1.9-1.1-1.8 1Z",
        ),
        DrawnSymbol.filled(
            "key.fill",
            "M8.4.6a3.1 3.1 0 0 1 0 6.2c-.5 0-1-.1-1.4-.3l-1 1v1.3H4.6L3.3 10v1.2H.8V8.9l4.6-4.5A3.1 3.1 0 0 1 8.4.6Zm1.2 1.9a.9.9 0 1 0 0 1.8.9.9 0 0 0 0-1.8Z",
        ),
        DrawnSymbol.filled(
            "key.horizontal.fill",
            "M8.7 2.8a3.2 3.2 0 1 1 0 6.4A3.2 3.2 0 0 1 5.7 7H4.6L3.5 8.2 2.4 7.1 1.5 8H.6V5h5.1a3.2 3.2 0 0 1 3-2.2Zm1.2 2.3a.9.9 0 1 0 0 1.8.9.9 0 0 0 0-1.8Z",
        ),
        DrawnSymbol.filled(
            "lock.shield.fill",
            "M6 .6 11 2v3.6c0 2.5-2 4.6-5 5.8-3-1.2-5-3.3-5-5.8V2Zm-2 5v2.3h4V5.6h-.6V4.5a1.4 1.4 0 0 0-2.8 0v1.1Zm1.4 0V4.5a.6.6 0 0 1 1.2 0v1.1Z",
        ),
        DrawnSymbol.filled("shield.fill", "M6 .6 11 2v3.6c0 2.5-2 4.6-5 5.8-3-1.2-5-3.3-5-5.8V2Z"),
        DrawnSymbol.filled(
            "exclamationmark.shield.fill",
            "M6 .6 11 2v3.6c0 2.5-2 4.6-5 5.8-3-1.2-5-3.3-5-5.8V2ZM5.5 3v3.5h1V3ZM6 7.3a.65.65 0 1 0 0 1.3.65.65 0 0 0 0-1.3Z",
        ),
        DrawnSymbol.filled(
            "exclamationmark.triangle.fill",
            "M5.2 1.4a.9.9 0 0 1 1.6 0l4.6 8.3a.9.9 0 0 1-.8 1.3H1.4a.9.9 0 0 1-.8-1.3ZM5.5 4v3.5h1V4ZM6 8.4a.6.6 0 1 0 0 1.2.6.6 0 0 0 0-1.2Z",
        ),
        DrawnSymbol.filled(
            "paintpalette.fill",
            "M6.5 1c2.7 0 5 2.1 5 4.4 0 1.5-1 2.2-2.2 2.2h-1c-.8 0-1.1.6-.8 1.2.6 1.3-.3 2.1-1.7 2.1C3 10.9.7 8.8.7 6S3.2 1 6.5 1Zm-3 3a.8.8 0 1 0 0 1.6.8.8 0 0 0 0-1.6Zm2.6-1.5a.8.8 0 1 0 0 1.6.8.8 0 0 0 0-1.6Zm2.8 1.2a.8.8 0 1 0 0 1.6.8.8 0 0 0 0-1.6Z",
        ),
        DrawnSymbol.filled(
            "hand.raised.fill",
            "M3.1 6V2.3a.6.6 0 0 1 1.2 0v3h.6V1.4a.6.6 0 0 1 1.2 0v3.9h.6V1.7a.6.6 0 0 1 1.2 0v3.6h.6V2.8a.6.6 0 0 1 1.2 0v4.4a4 4 0 0 1-7.3 2.3L.9 7.4c-.5-.7.4-1.5 1-.9l1.2 1Z",
        ),
        DrawnSymbol.filled(
            "puzzlepiece.extension.fill",
            "M2 3h2.5a1.5 1.5 0 1 1 3 0H10v2.4a1.5 1.5 0 1 1 0 3V11H7.5a1.5 1.5 0 1 0-3 0H2V8.5a1.5 1.5 0 1 0 0-3Z",
        ),
        DrawnSymbol.filled(
            "gearshape.fill",
            "m5 1-.4 1.4-.8.4-1.4-.5-1.1 1.8 1 1v1.8l-1 1 1.1 1.8 1.4-.5.8.4L5 11h2l.4-1.4.8-.4 1.4.5 1.1-1.8-1-1V5.1l1-1-1.1-1.8-1.4.5-.8-.4L7 1Zm1 3.2a1.8 1.8 0 1 1 0 3.6 1.8 1.8 0 0 1 0-3.6Z",
        ),
        DrawnSymbol.filled(
            "xmark.octagon.fill",
            "M3.7.8h4.6l2.9 2.9v4.6l-2.9 2.9H3.7L.8 8.3V3.7ZM3.8 3.1l-.7.7L5.3 6 3.1 8.2l.7.7L6 6.7l2.2 2.2.7-.7L6.7 6l2.2-2.2-.7-.7L6 5.3Z",
        ),
        DrawnSymbol.circleFill(
            "info.circle.fill",
            "M5.45 5.1h1.1v3.6h-1.1ZM6 3.2a.65.65 0 1 0 0 1.3.65.65 0 0 0 0-1.3Z",
        ),
        DrawnSymbol.circleFill("checkmark.circle.fill", "m3.1 5.8.8-.8 1.4 1.4L8 3.7l.8.8L5.3 8Z"),
        DrawnSymbol.circleFill(
            "xmark.circle.fill",
            "m3.4 4.2.8-.8L6 5.2l1.8-1.8.8.8L6.8 6l1.8 1.8-.8.8L6 6.8 4.2 8.6l-.8-.8L5.2 6Z",
        ),
        DrawnSymbol.circleFill("minus.circle.fill", "M3 5.45h6v1.1H3Z"),
        DrawnSymbol.circleFill("arrow.down.circle.fill", "M5.45 3h1.1v4.1l1.6-1.6.8.8L6 9.2 3.1 6.3l.8-.8 1.55 1.6Z"),
        DrawnSymbol.circleFill("arrow.right.circle.fill", "M3 5.45h4.1L5.5 3.9l.8-.8L9.2 6 6.3 8.9l-.8-.8 1.6-1.55H3Z"),
        DrawnSymbol.circleFill(
            "arrow.clockwise.circle.fill",
            "M8.5 3.2v2.7H5.8V5h1.5a2 2 0 1 0 .1 2l.9.3A3 3 0 1 1 7.6 4V3.2Z",
        ),
        DrawnSymbol.circleFill(
            "exclamationmark.circle.fill",
            "M5.5 3.2v3.5h1V3.2ZM6 7.6a.6.6 0 1 0 0 1.2.6.6 0 0 0 0-1.2Z",
        ),
        DrawnSymbol.circleFill("v.circle.fill", "M3.1 3.8h1.2L6 7.4l1.7-3.6h1.2L6.5 8.9h-1Z"),
        DrawnSymbol.outline(
            "arrow.clockwise.circle",
            "M11 6a5 5 0 1 1-10 0 5 5 0 0 1 10 0ZM8.4 3.4v2.1H6.3m1.9-.2a2.3 2.3 0 1 0 .1 2",
        ),
        DrawnSymbol.outline(
            "line.3.horizontal.decrease.circle",
            "M11 6a5 5 0 1 1-10 0 5 5 0 0 1 10 0ZM3.5 4.4h5M4.4 6h3.2M5.3 7.6h1.4",
        ),
        DrawnSymbol.outline(
            "arrow.down.app",
            "M3 5H2.5A1.5 1.5 0 0 0 1 6.5v3A1.5 1.5 0 0 0 2.5 11h7A1.5 1.5 0 0 0 11 9.5v-3A1.5 1.5 0 0 0 9.5 5H9M6 1v7M4.2 6.3 6 8l1.8-1.7",
        ),
        DrawnSymbol.outline(
            "clock.badge.checkmark",
            "M6.1 10.7a4.9 4.9 0 1 1 4.6-4.9M5.8 3.1V6l1.5.9m3.9 2.2a2 2 0 1 1-4 0 2 2 0 0 1 4 0ZM8.3 9.1l.6.6 1.2-1.2",
        ),
        DrawnSymbol.outline("key.slash", "m1 1 10 10M5.3 5.3 1 9.6V11h1.8v-1.3h1.5L7 7M6 2.7a2.8 2.8 0 1 1 3.3 3.5"),
        DrawnSymbol.outline("bookmark.slash", "M1 1l10 10M3 3v8l3-2 2.5 1.7M5 1h3a1 1 0 0 1 1 1v5"),
        DrawnSymbol.outline(
            "rectangle.split.2x1.slash",
            "M1 1l10 10M1 4v4.5A1.5 1.5 0 0 0 2.5 10h5M4 2h5.5A1.5 1.5 0 0 1 11 3.5V8M6 2v1.5m0 4V10",
        ),
        DrawnSymbol.outline(
            "externaldrive.badge.exclamationmark",
            "M6 10.5H2a1 1 0 0 1-1-1V7l2-4.5h6l1.3 2.9M1 7h5m-2.8 1.8h.2m8 .3a2 2 0 1 1-4 0 2 2 0 0 1 4 0ZM9.4 8v1m0 1h.01",
        ),
        DrawnSymbol.outline("rectangle.on.rectangle.angled", "m2 7.2 1.7-5.6 6.7 2-1.7 5.7ZM2 4.6H.8V11h7V10"),
        DrawnSymbol.outline("rectangle.portrait.on.rectangle.portrait", "M6 3V1H1v7h2m1-4h6v7H4Z"),
        DrawnSymbol.outline("macwindow.on.rectangle", "M1 2h7v7H1ZM1 4h7m2 1h1v6H4v-.5"),
        DrawnSymbol.outline("macwindow.badge.plus", "M6 10H1V2h10v3M1 4h10m-1.8 2v5M6.7 8.5h5"),
        DrawnSymbol.outline(
            "camera.viewfinder",
            "M1 4V1h3m4 0h3v3m0 4v3H8m-4 0H1V8m2-4h1.5l.5-1h2l.5 1H9v4H3Zm4.6 2a1.6 1.6 0 1 1-3.2 0 1.6 1.6 0 0 1 3.2 0Z",
        ),
        DrawnSymbol.filled(
            "rectangle.inset.filled",
            "M2 1.5h8a1.5 1.5 0 0 1 1.5 1.5v6a1.5 1.5 0 0 1-1.5 1.5H2A1.5 1.5 0 0 1 .5 9V3A1.5 1.5 0 0 1 2 1.5Zm0 .9a.6.6 0 0 0-.6.6v6a.6.6 0 0 0 .6.6h8a.6.6 0 0 0 .6-.6V3a.6.6 0 0 0-.6-.6ZM2.4 3.4h7.2v5.2H2.4Z",
        ),
        DrawnSymbol.outline("e.circle", "M11 6a5 5 0 1 1-10 0 5 5 0 0 1 10 0ZM7.8 3.6H4.5v4.8h3.3M4.5 6h2.6"),
        DrawnSymbol.outline(
            "o.circle",
            "M11 6a5 5 0 1 1-10 0 5 5 0 0 1 10 0ZM6 3.6c-1.3 0-2 1-2 2.4s.7 2.4 2 2.4 2-1 2-2.4-.7-2.4-2-2.4Z",
        ),
        DrawnSymbol.outline(
            "lock.trianglebadge.exclamationmark",
            "M5 10H1V5h6M2 5V3a2 2 0 0 1 4 0v2m2.7.8 2.8 4.8H5.9Zm0 1.6v1.1m0 1h.01",
        ),
        DrawnSymbol.filled(
            "lock.trianglebadge.exclamationmark.fill",
            "M2 4.8V3.1a2 2 0 0 1 4 0v1.7h1.7L5 10.1H1.3V4.8Zm1 0h2V3.1a1 1 0 0 0-2 0ZM8.8 5.4l3 5.5h-6Zm-.4 2v1.4h.8V7.4Zm0 2.1v.8h.8v-.8Z",
        ),
        DrawnSymbol.filled(
            "exclamationmark.lock.fill",
            "M3.2 4.7V3.5a2.8 2.8 0 0 1 5.6 0v1.2h.8a1 1 0 0 1 1 1v4.5a1 1 0 0 1-1 1H2.4a1 1 0 0 1-1-1V5.7a1 1 0 0 1 1-1Zm1.1 0h3.4V3.5a1.7 1.7 0 0 0-3.4 0ZM5.5 6v2.3h1V6Zm0 3.1v1h1v-1Z",
        ),
        DrawnSymbol.outline(
            "laurel.leading",
            "M8 11C3 9 2 5 4 1M5.1 8.9 2.5 8M4 6.8 1.9 5.6M3.6 4.7 2.9 2.8m1.5 2.4L6.1 4M4.8 7.4 6.4 6.3m-.3 3.2 1.7-.7",
        ),
        DrawnSymbol.outline(
            "laurel.trailing",
            "M4 11c5-2 6-6 4-10m-1.1 7.9L9.5 8M8 6.8l2.1-1.2m-1.7-.9.7-1.9M7.6 5.2 5.9 4m1.3 3.4L5.6 6.3m.3 3.2-1.7-.7",
        ),
        DrawnSymbol.outline(
            "fossil.shell.fill",
            "M10.9 6.2a4.9 4.9 0 1 1-9.8 0 4.9 4.9 0 0 1 9.8 0ZM9 6a3 3 0 0 0-6 0 2 2 0 0 0 4 0 1 1 0 0 0-2 0m4.3 3.4L11 11",
        ),
    ];

    // #endregion

    // #region Variables

    /** The SF Symbol's name, as the core's data names it. */
    public readonly name: string;

    /** What the symbol's `<svg>` wears beyond its frame, such as the sliders' stroke. */
    public readonly attributes: Readonly<Record<string, string>>;

    private readonly shapes: readonly DrawnShape[];

    /** Draws the symbol's shapes into its `<svg>`, and takes them away again. */
    public readonly draw: Attachment<SVGSVGElement>;

    // #endregion

    // #region Constructors

    private constructor(name: string, attributes: Readonly<Record<string, string>>, shapes: readonly DrawnShape[]) {
        this.name = name;
        this.attributes = attributes;
        this.shapes = shapes;
        this.draw = (svg): (() => void) => this.drawInto(svg);
    }

    // #endregion

    // #region Actions - Drawing

    private static filled(name: string, d: string): DrawnSymbol {
        return new DrawnSymbol(name, { fill: "currentColor", "fill-rule": "evenodd" }, [
            { tag: "path", attributes: { d } },
        ]);
    }

    private static circleFill(name: string, cutout: string): DrawnSymbol {
        return DrawnSymbol.filled(name, `M11.4 6a5.4 5.4 0 1 1-10.8 0 5.4 5.4 0 0 1 10.8 0Z ${cutout}`);
    }

    private static outline(name: string, d: string): DrawnSymbol {
        return new DrawnSymbol(
            name,
            { fill: "none", stroke: "currentColor", "stroke-linecap": "round", "stroke-linejoin": "round" },
            [{ tag: "path", attributes: { d } }],
        );
    }

    /** The drawn symbol named `name`, or null for a name the interface draws from its icons. */
    public static named(name: string | null | undefined): DrawnSymbol | null {
        return DrawnSymbol.all.find((symbol) => symbol.name === name) ?? null;
    }

    /** Puts the symbol's shapes in `svg`, answering what takes them out. */
    private drawInto(svg: SVGSVGElement): () => void {
        const drawn = this.shapes.map((shape) => {
            const element = document.createElementNS(DrawnSymbol.namespace, shape.tag);
            for (const [name, value] of Object.entries(shape.attributes)) element.setAttribute(name, value);
            svg.append(element);
            return element;
        });
        return (): void => {
            for (const element of drawn) element.remove();
        };
    }

    // #endregion
}
