---
title: Chromium and WebKit on Mac
description: Choose the engine new pages open in, send a website to the other engine, and see what each engine supports.
slug: /engines
keywords: [engine, Chromium, WebKit, privacy, default engine, website rules, protected video, DRM, Widevine, FairPlay, third-party cookies]
---

# Chromium and WebKit on Mac

Ohm for Mac works with two web engines. New pages open in WebKit, Apple's web engine, and you can open any page or website in Chromium when you want to. Ohm on iPhone and iPad uses WebKit.

Your Spaces, tabs, history, passwords and settings are the same whichever engine shows a page. Website data is not: each engine keeps its own cookies and storage for a Space. A page you move to the other engine takes its sign-in along; other pages keep the one their engine has.

## Chromium

Ohm's Chromium engine is Chromium with Ohm's privacy changes. It sends Google none of your browsing, form or account data, and contacts Google only to keep certificate checks, download warnings and your extensions up to date. It runs [Chrome Web Store extensions](../extensions/install-chrome-web-store.md).

Chromium is a separate download, about 106 MB, so Ohm stays small if you never use it. There are two ways to get it:

- Open **Ohm Settings → Advanced** and select **Download…** beside **Chromium**.
- Open a page in Chromium. Ohm asks before it downloads anything, and the page can open in WebKit instead.

To remove it, open **Ohm Settings → Advanced** and select **Remove**. Your Chromium website data stays for when you download it again. If Chromium has run since you opened Ohm, quit Ohm and open it again first.

Chromium starts the first time a page needs it. Until then it stays unloaded and uses no memory. Once started, it stays running until you quit Ohm.

## Choose the default engine

1. Open **Ohm Settings → Advanced**.
2. Choose **Chromium** or **WebKit** for **Default engine**.

The default applies to pages you open afterwards. Open pages keep their engine. After you choose an engine, select **Use Recommended Engine** to return to WebKit.

Turn on **Open links in new tabs using the same engine** to use the web engine that the original tab is using (either WebKit or Chromium) instead of your default for sites that you don't have a rule for.

## Reload a page in the other engine

If a page doesn't work, try it in the other engine. Right-click **Reload**, or press and hold it:

- **Reload in Chromium** or **Reload in WebKit** reloads this page there. It stays there while you're on that website. Your other pages keep opening where they did.
- **Always Use Chromium on example.com** reloads the page there and remembers the website. A check mark shows it's on. Choose it again to go back to the engine the website opens in by default. In a private window the choice lasts until you quit Ohm.

The same choices are in a tab's menu, the **Page** menu and the command bar. A page with unsaved changes can ask you to stay first, as it does when you close it.

The page keeps its tab, place, zoom and history. What you see stays on screen until the other engine has drawn it.

Either way, you stay signed in to the website, unless it keeps its sign-in somewhere other than cookies or ties it to one browser. If the other engine is already signed in and this one is not, its sign-in stays. Private windows and locked Spaces carry nothing over. Signing out in one engine does not sign you out in the other.

While a page isn't in your default engine, the engine's name shows beside its address. Click the name to go back.

## Website rules

**Always Use** saves a website rule. To see your rules, open **Ohm Settings → Advanced** and select **Manage Site Rules…**. There you can add a website before you visit it, change its engine, or remove it to return it to your default engine.

Rules match the website's scheme, host and port. A rule for `example.com` does not cover its subdomains.

## Protected video

Protected video plays in WebKit, with Apple's FairPlay. Netflix, Disney+, Max and Prime Video open in WebKit unless you choose an engine for them.

When a page in Chromium asks for Widevine or PlayReady protected video, Ohm automatically switches to WebKit to play it with FairPlay, unless you chose an engine for that website or reloaded the page in Chromium yourself. A video player the page embeds from another website does not switch it; choose **Page → Reload in WebKit** instead. The switch checks for unsaved work first. Choosing **Stay on Page** keeps the page in Chromium and leaves its website rule unchanged; repeated requests from that document do not prompt again. After an allowed move, the website opens in WebKit on later visits. Select **Move Back** to return it to Chromium, or remove its rule in Settings. Playback still depends on the site's support for FairPlay.

## After updating from a WebKit-only Ohm

Ohm 0.6 and earlier used WebKit only. Updating from one of them keeps your Spaces, tabs, history and Ohm Passwords. New pages open in Chromium unless you choose WebKit as your default. Each engine keeps separate website data, so a page you open in Chromium does not start with your WebKit sign-ins; one you move there from WebKit does. Your existing WebKit website data remains available to pages opened in WebKit.

Extensions installed in earlier versions do not carry over. Install them again from the Chrome Web Store.

## What each engine supports

| Feature | Chromium | WebKit |
| --- | --- | --- |
| Chrome Web Store extensions | Yes | No |
| Reader | No | Yes |
| Built-in ad and tracker blocking | Yes | Yes |
| Protected video | No. Pages that ask for Widevine or PlayReady switch to WebKit | FairPlay, when the website supports it |
| Third-party cookies | Allowed, except in private windows | Limited by WebKit's tracking prevention |
| Find in Page | Shows the number of matches | Shows whether there is a match |
| Save Web Archive | `.mhtml` file | `.webarchive` file |
| Inspect a page | Chromium DevTools | Web Inspector |

Tabs, Spaces, Split View, Peek, Ohm Passwords, site permissions, Picture in Picture and downloads are available in both. Ohm uses the same Picture in Picture player for video from both engines. Chromium downloads also offer pause and resume. See [Translate, read, and use page tools](./page-tools.md) and [Downloads](../privacy/history-archive-and-downloads.md#downloads) for details.

## Current Chromium limits

- Ohm Passwords handles saved passwords. Built-in address and payment-card autofill are not available.
- Screen sharing goes through the macOS picker in both, for a window or your screen. It shares no audio in Chromium.
- Local service-worker and extension notifications work while Ohm runs. Remote Web Push is not available.

See [Site permissions and notifications](../privacy/content-blocking-and-site-permissions.md) for permission controls and the Chromium engine's site and download protection limits.
