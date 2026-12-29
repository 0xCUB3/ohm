---
title: Extension known limitations
description: Where extensions run in Ohm, and the limits that apply to them.
slug: /extension-compatibility
sidebar_label: Known limitations
sidebar_position: 8
keywords: [extension compatibility, known limitations, Chrome Web Store, Chromium, private windows]
---

# Extension known limitations

Ohm for Mac runs Chrome extensions from the Chrome Web Store in both WebKit and Chromium pages. The [extension compatibility](./api-compatibility-matrix.md) page lists which browser features Ohm connects to its interface. This page collects the limits.

:::info Platform support
WebKit pages run Chrome Web Store extensions through `WKWebExtension` on Mac (macOS 15.4 or later) and on iPhone and iPad (iOS/iPadOS 26.1 or later). Chromium-only features such as unpacked extensions, side panels, `chrome.debugger`, and native messaging companion apps remain Mac only. Installations stay in one Space on one device.
:::

## Package formats

- Chrome Web Store extensions install once and run in both engines.
- Unpacked extensions install from Chromium's extension manager in developer mode, and run in Chromium pages only.
- Extensions in other browsers' formats, including ones that ship inside a Mac app, are not supported. Many are also on the Chrome Web Store.

## Spaces and private windows

- Each Space has its own installation and data. Copying an extension to another Space installs it fresh; its data does not follow. The Spaces of a [Sub-Space](../spaces/sub-spaces.md) group share one installation.
- Private windows use a fresh, separate profile and do not run installed extensions. You cannot install or remove extensions from a private window.
- A locked Space cannot receive an extension until you unlock it.

## Browser features

- WebKit supports fewer extension features than Chromium, so a tool that does less in a WebKit page may do more in a Chromium one.
- An extension's own settings and sign-ins are separate in WebKit and Chromium.
- Ohm does not yet support every extension API. A feature that needs a part of the browser window Ohm does not draw may be missing.
- A window an extension opens appears as a Ohm window in the extension's Space. A requested window state, such as maximized, is ignored.
- Extension shortcuts work only when Ohm's own shortcuts don't use the same keys.

## Companion apps

Extensions that talk to a Mac app, such as password managers, depend on that app trusting Ohm's signature. See [Native companions](./native-companion-limits.md), [Set up 1Password in Ohm](./onepassword.md) and [iCloud Passwords in Ohm](./icloud-passwords.md).

## Extensions from older Ohm versions

Extensions you added to a Space in WebKit or in Chromium before the two shared one list all join it. Those that were on in one engine are added to the other.

If an installed extension misbehaves, continue with [Troubleshoot an extension](./troubleshoot-partial-compatibility.md).
