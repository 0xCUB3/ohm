---
title: Manage permissions and website access per Space
description: Review and change an extension's permissions and site access without changing another Ohm Space.
slug: /manage-extension-permissions
sidebar_label: Permissions & site access
sidebar_position: 4
keywords: [extension permissions, website access, site access, Space isolation]
---

# Manage permissions and website access per Space

Every Space keeps its own extensions, permissions and website access. Allowing a tool in Work does not grant it the same access in Personal or on another Mac. The Spaces of a [Sub-Space](../spaces/sub-spaces.md) group share theirs. Within a Space, an extension has the same access in WebKit and Chromium pages.

## At installation

Ohm lists what the extension can do before it adds it. Turn on **Only on websites I allow** to have it reach a website only after you allow it. See [Install from the Chrome Web Store](./install-chrome-web-store.md).

## Change website access

1. Open **Ohm Settings** and select **Extensions**.
2. Choose the Space below the list, and select the extension.
3. Under **Use on**, choose **Every website it asks for** or **Only websites I allow**.

Websites you allowed are listed there, each with a button that stops allowing it. To allow the website you're on, open the menu of the extension's toolbar icon and choose **Allow on** that website. An extension can also ask while you use it.

## Turn an extension off without removing it

Clear the checkbox beside the extension. Its data in the Space stays put, ready for when you turn it back on.

## Settings and sign-ins

An extension keeps its own settings and sign-ins separately in WebKit and Chromium. You may need to sign in to it once in each. When it has both, **Settings** in Extensions settings lets you choose which to open.

## Remove it and its data

Select the extension and choose **Uninstall…**. Ohm removes the extension and its data from that Space, or from every Space of its Sub-Space group. Other Spaces are unchanged.

A locked Space must be unlocked before Ohm shows or changes its extensions.
