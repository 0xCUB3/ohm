---
title: Translate, read, and use page tools
description: Translate webpages on device, use Reader, find text, adjust zoom, share, and export pages.
slug: /page-tools
keywords: [translate, translation, languages, Reader, find, zoom, share, Markdown, PDF, web archive, print, reload]
---

# Translate, read, and use page tools

Page actions operate on the focused page. In Split View, click or tap a card first so the intended page owns the command.

On Mac, each page runs in Chromium or WebKit. Ohm on iPhone and iPad uses WebKit. A few page tools depend on the page's engine, and this page notes where. To switch a page, see [Chromium and WebKit on Mac](./engines.md).

## Translate a page

Ohm translates webpages on your device with Apple's Translation framework, on iPhone, iPad and Mac. On Mac it works on both WebKit and Chromium pages. On a Chromium page you can also select text and translate the selection from the page's context menu; it uses the same on-device translation.

When a page is in a language that isn't one of your Mac's, iPhone's or iPad's preferred languages, Ohm offers to translate it into the first of them. On Mac, a translate button appears beside the address: choose **Translate to** your language from it, from the **View** menu, or press **Shift-Command-L**. On iPhone and iPad, choose it from the page menu in the address bar. What you see is translated first, then the rest of the page, and then anything the page adds as you scroll.

**View Original**, in the same places, brings back the page's own text, and **Stop Translating** ends a translation that's still running. Following a link or reloading shows the original page again.

Text in fields, code and pictures isn't translated. Apple asks before it downloads a language your device doesn't have yet. When Apple doesn't translate a language, there is no button, and choosing Translate from the menu says so.

Downloaded language packs are shared with other apps and remain on the device after Private Browsing ends.

## Read and search

- **Reader** converts a supported article into a focused reading surface. Use the page controls, menu, command palette, or assign a shortcut. Reader works on WebKit pages. On Mac, open a Chromium page in WebKit to read it in Reader.
- **Find in Page** uses **Command-F**. Step through matches and close Find when finished. On a Chromium page, Find shows how many matches there are and which one is selected; on a WebKit page, it shows whether there is a match.
- **Zoom In**, **Zoom Out**, and **Actual Size** use **Command-+**, **Command--**, and **Command-0**.

Set a default zoom for pages in **Settings → Appearance**, from **50% to 300%**.

## Video and audio

Use the sidebar’s Now Playing controls for eligible active media. On Mac, supported videos can open in **Picture in Picture**. Drag the player where you want it, or flick it toward a corner to snap it there. Resize it by dragging an edge or corner where the resize cursor appears. Use the gear in the player to open **Settings → General → Picture in Picture**. Choose when videos float automatically, whether they return inline when their tab regains focus, and whether the player shows a border or uses square corners. The preview updates as you make changes. The border uses your window border width and the video’s Space theme. To block automatic PiP for a site in its Space, open **Site Controls → Site Settings**. Availability depends on the website and its player.

## Copy and share

- **Copy Page Link** uses **Shift-Command-C**.
- **Copy Page Link as Markdown** uses **Option-Shift-Command-C** and produces a title-and-URL link suitable for notes or issue trackers.
- **Share Page** opens the platform share sheet when available.

## Export

- **Print Page** uses **Command-P**.
- **Export as PDF** writes a portable rendered document.
- **Save Web Archive** saves the whole page in one file. A Chromium page saves an `.mhtml` file, and a WebKit page saves a `.webarchive` file.

**File → Open File…** offers the archive format of the focused page's engine. Chromium cannot open a `.webarchive`, and WebKit cannot open an `.mhtml` file.

Export and Share are available through menus and the command palette even when no default shortcut is assigned.

## Reload choices

**Command-R** performs a normal reload. **Shift-Command-R** reloads from the origin when a cached response is not what you need. **Command-.** stops the current load.

## Content and site controls

The contextual site controls also expose the page's engine, Reader and turning content blocking off for the site where the engine offers them, permissions, extension actions, and developer status. Decisions for camera, microphone, automatic downloads, popups, or external-app handoff are remembered within the current Space.
