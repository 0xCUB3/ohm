import assert from "node:assert/strict";
import { test } from "node:test";
import { fileURLToPath } from "node:url";
import { createServer } from "vite";

test("every symbol published by a core catalog has desktop artwork", async () => {
    const server = await createServer({
        root: fileURLToPath(new URL("../", import.meta.url)),
        server: { middlewareMode: true, watch: null, ws: false },
        optimizeDeps: { noDiscovery: true, include: [] },
        ssr: { noExternal: ["@lucide/svelte"] },
    });
    try {
        const contracts = await server.ssrLoadModule("@ohm/contracts");
        const { symbolNames } = await server.ssrLoadModule("/src/symbols.ts");
        const available = new Set(symbolNames);
        const missing = new Set();
        for (const catalog of Object.values(contracts)) {
            if (!Array.isArray(catalog?.all)) continue;
            for (const item of catalog.all) {
                for (const name of [item.symbol, item.systemImage, item.icon]) {
                    if (typeof name === "string" && name && !available.has(name)) missing.add(name);
                }
            }
        }
        assert.deepEqual([...missing].sort(), []);
    } finally {
        await server.close();
    }
});
