import assert from "node:assert/strict";
import { test } from "node:test";
import { fileURLToPath } from "node:url";
import { createServer } from "vite";

test("the Windows plus chord follows the effective Zoom In binding without taking assigned keys", async (context) => {
    const server = await createServer({
        root: fileURLToPath(new URL("../", import.meta.url)),
        server: { middlewareMode: true, watch: null, ws: false },
    });
    context.after(() => server.close());
    const { WindowShortcuts } = await server.ssrLoadModule("/src/shell/WindowShortcuts.svelte.ts");
    const { ShortcutCommand, ShortcutModifiers, ShortcutPreference } = await server.ssrLoadModule("@ohm/contracts");
    const binding = (command, key, modifiers = ShortcutModifiers.Command) => ({
        command,
        keys: key === null ? null : { key, isSpecialKey: false, modifiers },
        preference: ShortcutPreference.preferWebsite,
        yieldsToTextEditing: false,
    });
    const defaultZoom = binding(ShortcutCommand.zoomIn, "=");
    const reassignedPlus = binding(ShortcutCommand.zoomOut, "=", ShortcutModifiers.Command | ShortcutModifiers.Shift);
    const plus = (bindings, unavailable) =>
        WindowShortcuts.commandBindings(bindings, unavailable).find(
            (chord) => chord.key === 0xbb && chord.control && chord.shift && !chord.alt,
        );

    assert.equal(plus([defaultZoom])?.command, ShortcutCommand.zoomIn.name);
    assert.equal(plus([defaultZoom, reassignedPlus])?.command, ShortcutCommand.zoomOut.name);
    assert.equal(plus([defaultZoom, reassignedPlus], [ShortcutCommand.zoomOut]), undefined);
    assert.equal(plus([binding(ShortcutCommand.zoomIn, "j")]), undefined);
    assert.equal(plus([binding(ShortcutCommand.zoomIn, null)]), undefined);
});
