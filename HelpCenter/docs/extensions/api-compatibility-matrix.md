---
title: Extension compatibility
description: Which extensions Ohm runs, where, and which extension features Ohm connects to its own interface.
slug: /extension-api-compatibility
sidebar_label: Extension compatibility
sidebar_position: 8
keywords: [extension compatibility, Chrome Web Store, Chromium, side panel, extension shortcuts, iCloud Passwords]
---

# Extension compatibility

Extensions in Ohm for Mac run in the engine that shows the page. Chromium runs each one with every API its developer built it for. WebKit runs them through its own web extension support, which covers less. The table of features below describes Chromium pages. Ohm connects the parts that appear in a browser window, such as the toolbar, popups, side panels and shortcuts, to its own interface.

## Where extensions run

| Where | Extensions |
| --- | --- |
| Chromium pages in Ohm for Mac | Extensions from the Chrome Web Store |
| WebKit pages in Ohm for Mac | The same extensions, on macOS 15.4 or later |
| Ohm on iPhone and iPad | Extensions from the Chrome Web Store via `WKWebExtension` |

Ohm installs extensions from the Chrome Web Store, and unpacked ones in developer mode. Many extensions made for other browsers are also published on the store.

## Packages

| Package | Support |
| --- | --- |
| Chrome Web Store extensions | Supported. Chromium checks the publisher's signature and the extension's ID before Ohm shows its install review. |
| Extensions in more than one Space | Each Space gets its own installation and data, except that the Spaces of a [Sub-Space](../spaces/sub-spaces.md) group share one. A copy reuses your approval only when the extension's identity, version and permission warnings match what you reviewed. |
| Unpacked extensions | For development. Install them from Chromium's extension manager in developer mode, at `chrome://extensions` in a tab of the Space. |
| Extensions in other browsers' formats, including ones inside a Mac app | Not supported. |

## Browser features extensions use

| Feature | In Ohm |
| --- | --- |
| Toolbar actions and popups | The action appears in the toolbar. Its popup opens below the button in a window attached to the Ohm window. `action.openPopup()` opens it the same way, from the icon. Icons belong to the Space, so they appear even on the Start Page. |
| Side panels | `chrome.sidePanel` opens as a card beside the page it belongs to. The action's context menu, an icon click set to open the panel, and `sidePanel.open()` and `close()` all reach that card. |
| Keyboard shortcuts | `chrome.commands` shortcuts work when Ohm's own shortcuts do not use the same keys. Change them on Chromium's extension shortcuts page, at `chrome://extensions/shortcuts` in a tab of the Space. See [Set extension keyboard shortcuts](./keyboard-shortcuts.md). |
| New windows | `chrome.windows.create` opens a Ohm window in the Space that owns the extension's profile. A popup window, such as a password manager's popout, opens as a tab in the current window instead, and the extension can still find, move and close it as its own window. A requested window state is ignored. A request no Space can host fails with an error. |
| Tab groups | A group an extension makes with `chrome.tabs.group` or `chrome.tabGroups` appears as a folder in the Space's open tabs, with the group's name and color. Renaming, recoloring, collapsing or deleting the folder, or moving tabs into or out of it, changes the group, and the extension sees the change. A pinned or saved tab an extension groups stays where it is. After Ohm restarts, the folder keeps following the group, which comes back under the same ID as its tabs load. This Mac keeps the link between folder and group; it does not sync to your other devices. |
| Signing in | `chrome.identity.launchWebAuthFlow` returns to the extension's own sign-in address, so an extension that signs you back in on its own, such as Claude, stays signed in after Ohm restarts. |
| Private windows | Private windows use separate profiles and do not run installed extensions. |
| Tab sharing and debugging bars | Chromium's confirmation bars, such as the one `chrome.debugger` shows, appear inside the page. |
| Updates | Chromium updates Chrome Web Store extensions and checks their signatures and permissions. |
| Native companion apps | Supported through `nativeMessaging`. When Chromium's own lookup finds no helper, Ohm also looks in the per-user folders where most companion apps register for Google Chrome, in any channel, or Chromium, then in `/Library/Google/Chrome/NativeMessagingHosts`. A helper still answers only the extensions it lists. See [Native companions](./native-companion-limits.md). |

## Known limits

- Ohm's registration of the Chromium engine states that full extension API parity is not complete. Features that need a part of the browser window Ohm does not draw may be missing.
- Apple's iCloud Passwords helper checks the browser's signature and entitlements before it pairs. See [iCloud Passwords in Ohm](./icloud-passwords.md).
- An extension that is still enabled but whose files are gone shows no toolbar tile or settings row, and its action reports that it is unavailable.

For package-specific native limits, continue with [Native companions](./native-companion-limits.md).
