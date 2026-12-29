---
title: Install from the Chrome Web Store
description: Add an extension from its Chrome Web Store page to the current Ohm Space.
slug: /install-chrome-web-store
sidebar_label: Chrome Web Store
sidebar_position: 1
keywords: [Chrome Web Store, Add to Ohm, CRX3, install extension, Space]
---

# Install from the Chrome Web Store

Ohm installs extensions from the Chrome Web Store on Mac, iPhone, and iPad. On Mac, you add an extension once and it works in both WebKit (macOS 15.4 or later) and Chromium pages. On iPhone and iPad, Chrome Web Store extensions run through WebKit's `WKWebExtension` support (iOS/iPadOS 26.1 or later).

## Before you add it

Switch to the Space that should have the extension. Its permissions, website access, data and place in the toolbar stay separate from every other Space and device, except the other Spaces of its [Sub-Space](../spaces/sub-spaces.md) group, which share it.

## Install the extension

1. In a normal Ohm window on Mac, open the extension's page in the **Chrome Web Store**. **Browse Extensions** in Extensions settings takes you there.
2. Select the store's own button, which reads **Add to Ohm**.
3. Read what the extension can do. To keep it off every website until you say otherwise, turn on **Only on websites I allow**.
4. Select **Add Extension**.

The listing's button then reads **Added to Ohm**, and offers **Remove from Ohm** for this Space.

## Use it after installation

- Its icon appears in the toolbar. See [Pin extensions and use popups](./pin-and-use-popups.md).
- Open **Ohm Settings** and select **Extensions** to turn it off, change its website access, open its settings, add it to another Space, or uninstall it.
- If the extension has keyboard commands, see [Set extension keyboard shortcuts](./keyboard-shortcuts.md).

A few extensions work in only one engine. Extensions settings says so, and the extension's icon is dimmed on pages it can't work in.

## Updates

Ohm updates extensions on its own after checking each new version's signature. A version that asks for more than you allowed waits, and **Update…** in Extensions settings asks you first.

## When you can't install

- Private windows run no extensions.
- A locked Space, or one that has been deleted, cannot receive an extension.
- Apart from unpacked extensions in Chromium's developer mode, Ohm installs extensions from the Chrome Web Store. If an extension is made for another browser, look for its Chrome Web Store version.

Next: [Manage permissions and website access](./manage-permissions-site-access.md).
