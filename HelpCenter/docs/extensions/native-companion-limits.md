---
title: Native companions
description: How extensions in Ohm for Mac connect to their companion Mac apps, and what those apps check.
slug: /native-companion-limits
sidebar_label: Native companions
sidebar_position: 8
keywords: [Ohm for Mac, nativeMessaging, native companion, allowed_origins, password manager]
---

# Native companions

Most extensions need no desktop helper. A smaller group, with password managers the common example, uses `nativeMessaging` to talk to a separate Mac app.

## How Ohm finds the helper

Extensions run on Chromium, which handles `nativeMessaging` itself. Each companion app registers a small manifest that names its helper and the extension IDs it will answer.

Chromium's own lookup checks Ohm's folder, `~/Library/Application Support/Ohm/Chromium/NativeMessagingHosts`, and `/Library/Application Support/Chromium/NativeMessagingHosts`. Most companion apps register their helper only in another browser's folder, not Ohm's. When Chromium's own lookup finds no manifest, Ohm also checks these folders, in order:

1. `~/Library/Application Support/Google/Chrome/NativeMessagingHosts`
2. The same folder for Chrome Beta, Dev and Canary: `Google/Chrome Beta`, `Google/Chrome Dev` and `Google/Chrome Canary`
3. `~/Library/Application Support/Chromium/NativeMessagingHosts`
4. `/Library/Google/Chrome/NativeMessagingHosts`

A helper registered anywhere else is not found. Chromium still checks the manifest's `allowed_origins`, so a helper answers only the extensions its app lists.

## The app decides whether to trust Ohm

Some companion apps check the browser's code signature before they answer.

- **1Password** accepts a browser you add through its **Add Browser** setting, and checks that browser's signature. See [Set up 1Password in Ohm](./onepassword.md).
- **iCloud Passwords** uses Apple's password helper, which Apple protects with a launch constraint on the browser's identity and entitlements. See [iCloud Passwords in Ohm](./icloud-passwords.md).

Use the signed and notarized Ohm release in `/Applications`. A development build carries a different signature, and companion apps that check the signature reject it.

## What Ohm does not do

- Ohm does not copy another browser's profile or read a companion app's data.
- App extensions made for other browsers, and their native handlers, do not work in Ohm.

## Availability

Official Ohm for Mac builds are signed with Developer ID, notarized, and published through GitHub Releases, with updates through a signed Sparkle appcast.
