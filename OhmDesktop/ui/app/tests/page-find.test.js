import assert from "node:assert/strict";
import { after, before, test } from "node:test";
import { fileURLToPath } from "node:url";
import { createServer } from "vite";

let server;
let WindowFindPages;
let PageFindSession;
let FindBarStatus;
let PageNavigationStarted;
let PageNavigationCommitted;

before(async () => {
    server = await createServer({
        root: fileURLToPath(new URL("../", import.meta.url)),
        server: { middlewareMode: true, watch: null, ws: false },
    });
    ({ WindowFindPages } = await server.ssrLoadModule("/src/shell/WindowFindPages.svelte.ts"));
    ({ PageFindSession } = await server.ssrLoadModule("/src/shell/PageFindSession.svelte.ts"));
    ({ FindBarStatus, PageNavigationStarted, PageNavigationCommitted } =
        await server.ssrLoadModule("@ohm/contracts"));
});

after(async () => {
    await server?.close();
});

test("navigation clears only its page and retires searches waiting on the native clear", async () => {
    const requests = [];
    const clearing = Promise.withResolvers();
    const workspaceId = "workspace";
    const windowId = "current";
    const live = { url: "https://example.test", pendingUrl: null };
    const page = { workspaceId, windowId, live, phase: { holdsEnginePage: true } };
    const core = {
        state: {
            pages: new Map([
                ["navigating", page],
                ["another", page],
            ]),
        },
        request(request) {
            requests.push([request.pageId, request.query]);
            return request.query ? Promise.resolve(true) : clearing.promise;
        },
        async query({ matches, activeMatch }) {
            return { status: FindBarStatus.found, count: { total: matches, ordinal: activeMatch } };
        },
    };
    const session = { core, workspaceId, windowId, shell: {} };
    const window = new WindowFindPages(session);
    window.present("navigating");
    window.present("another");
    const navigating = window.read("navigating");
    const another = window.read("another");
    navigating.search("old");
    another.search("other");
    window.finished({ pageId: "another", matches: 2, activeMatch: 1 });

    window.presented(PageNavigationStarted({ pageId: "navigating" }));
    assert.equal(navigating.presented, false);
    assert.equal(another.presented, true);
    window.present("navigating");
    navigating.search("outgoing");
    window.presented(PageNavigationCommitted({ pageId: "navigating", url: live.url, isLoading: true }));
    window.present("navigating");
    navigating.search("fresh");
    window.finished({ pageId: "navigating", matches: 0, activeMatch: 0 });

    assert.deepEqual(requests, [
        ["navigating", "old"],
        ["another", "other"],
        ["navigating", ""],
    ]);
    assert.equal(navigating.reading.status, FindBarStatus.searching);
    clearing.resolve(true);
    await new Promise((resolve) => setImmediate(resolve));
    assert.deepEqual(requests.at(-1), ["navigating", "fresh"]);
    assert.equal(requests.length, 4);

    window.finished({ pageId: "navigating", matches: 3, activeMatch: 1 });
    await new Promise((resolve) => setImmediate(resolve));
    assert.deepEqual(navigating.reading.count, { total: 3, ordinal: 1 });
    assert.deepEqual(another.reading.count, { total: 2, ordinal: 1 });

    const development = new WindowFindPages({ ...session, shell: null });
    development.present("navigating");
    core.state.pages.set("navigating", {
        ...page,
        windowId: "destination",
        live: { ...live, url: "https://destination.example.test" },
    });
    window.presented(PageNavigationStarted({ pageId: "navigating" }));
    assert.equal(navigating.presented, false);
    assert.equal(requests.length, 4);

    // The development engine supplies snapshots in place of native navigation reports.
    development.reconcile();
    development.present("navigating");
    assert.equal(development.read("navigating"), undefined);
    assert.equal(requests.length, 4);

    const destination = new WindowFindPages({ core, workspaceId, windowId: "destination", shell: {} });
    destination.present("navigating");
    destination.read("navigating").dismiss();
    assert.deepEqual(requests.slice(4), [["navigating", ""]]);
});

test("a missed clear reply releases the latest search and an unconfirmed clear can be retried", async (context) => {
    const { ShellChannel, ShellRequest } = await server.ssrLoadModule("@ohm/core-client");
    const disconnected = new ShellChannel({});
    const deadline = new AbortController();
    const requests = [];
    let clears = 0;
    let clearSignal;
    const core = {
        async request({ query }, signal) {
            requests.push(query);
            if (query) return true;
            clears++;
            if (clears === 1) {
                clearSignal = signal;
                await new Promise((_, reject) => signal.addEventListener("abort", () => reject(signal.reason)));
            }
            if (clears === 2) return disconnected.callOne(ShellRequest.request, "", signal);
            return true;
        },
        async query({ matches, activeMatch }) {
            if (matches === 0) return { status: FindBarStatus.noMatch, count: null };
            return { status: FindBarStatus.found, count: { total: matches, ordinal: activeMatch } };
        },
    };
    const page = new PageFindSession(core, "page", { url: "https://example.test", pendingUrl: null });
    page.search("old");
    const timeout = context.mock.method(AbortSignal, "timeout", () => deadline.signal);
    page.dismiss();
    timeout.mock.restore();
    assert.equal(clearSignal, deadline.signal);
    page.dismiss();
    page.search("retired");
    page.search("fresh");
    assert.deepEqual(requests, ["old", ""]);
    deadline.abort();
    await new Promise((resolve) => setImmediate(resolve));
    assert.deepEqual(requests, ["old", "", "fresh"]);
    page.finished({ pageId: "page", matches: 0, activeMatch: 0 });
    await new Promise((resolve) => setImmediate(resolve));
    assert.equal(page.reading.status, FindBarStatus.searching);
    page.finished({ pageId: "page", matches: 2, activeMatch: 1 });
    await new Promise((resolve) => setImmediate(resolve));
    assert.deepEqual(page.reading.count, { total: 2, ordinal: 1 });

    page.search("absent");
    page.finished({ pageId: "page", matches: 0, activeMatch: 0 });
    await new Promise((resolve) => setImmediate(resolve));
    assert.equal(page.reading.status, FindBarStatus.noMatch);

    const nextUrl = "https://next.example.test";
    page.observe({ url: "https://example.test", pendingUrl: nextUrl });
    page.observe({ url: nextUrl, pendingUrl: null });
    await new Promise((resolve) => setImmediate(resolve));
    assert.equal(clears, 3);
    page.dismiss();
    assert.equal(clears, 3);

    // The retry reached Chromium and reports its clear. The disconnected send never did.
    page.finished({ pageId: "page", matches: 0, activeMatch: 0 });
    page.present();
    page.search("still absent");
    page.finished({ pageId: "page", matches: 0, activeMatch: 0 });
    await new Promise((resolve) => setImmediate(resolve));
    assert.equal(page.reading.status, FindBarStatus.noMatch);
});
