import assert from "node:assert/strict";
import { test } from "node:test";
import { fileURLToPath } from "node:url";
import { createServer } from "vite";

test("a lost move and refresh reply require a confirmed card order before another drop", async (context) => {
    const server = await createServer({
        root: fileURLToPath(new URL("../", import.meta.url)),
        server: { middlewareMode: true, watch: null, ws: false },
    });
    context.after(() => server.close());
    const { WindowSplitColumns } = await server.ssrLoadModule("/src/shell/WindowSplitColumns.ts");
    const { WindowNotices } = await server.ssrLoadModule("/src/WindowNotices.ts");
    const original = ["first", "second"];
    const committed = ["second", "first"];
    const shown = { spaceId: "space", splitGroupId: "group", tabIds: original };
    const state = {
        windows: new Map([["window", { workspaceId: "workspace", shownSpaceId: "space", cards: [shown] }]]),
        apply(changes) {
            shown.tabIds = changes[0].window.cards[0].tabIds;
        },
    };
    const deadlines = [];
    context.mock.method(AbortSignal, "timeout", () => {
        const clock = new AbortController();
        deadlines.push(clock);
        return clock.signal;
    });
    const loseReply = (signal) =>
        new Promise((_, reject) => signal.addEventListener("abort", () => reject(signal.reason)));
    const refresh = Promise.withResolvers();
    const moves = [];
    let reads = 0;
    const core = {
        state,
        async send(move, signal) {
            moves.push(move);
            if (moves.length === 1) return loseReply(signal);
        },
        async query(request, signal) {
            assert.equal(request.windowId, "window");
            return ++reads === 1 ? loseReply(signal) : refresh.promise;
        },
    };
    let notice;
    const unsubscribe = WindowNotices.shared.subscribe({
        show: (value) => (notice = value),
        dismiss: () => (notice = undefined),
    });
    context.after(unsubscribe);
    const split = new WindowSplitColumns({ state, core, windowId: "window", workspaceId: "workspace" });
    const move = () => split.move("space", { groupId: "group", tabIds: shown.tabIds }, shown.tabIds[0], 1);
    const first = move();
    deadlines[0].abort();
    await first;
    deadlines[1].abort();
    await new Promise((resolve) => setImmediate(resolve));
    assert.equal(notice?.announcesFailure, true);
    notice.action.perform();
    assert.equal(split.prepareMove(), false);
    await move();
    assert.equal(reads, 2);
    assert.equal(moves.length, 1);
    refresh.resolve({ changes: [{ window: { cards: [{ tabIds: committed }] } }] });
    await new Promise((resolve) => setImmediate(resolve));
    assert.equal(notice, undefined);
    assert.equal(split.prepareMove(), true);
    await move();
    assert.deepEqual(
        moves.map((intent) => intent.expectedMembers),
        [original, committed],
    );
});
