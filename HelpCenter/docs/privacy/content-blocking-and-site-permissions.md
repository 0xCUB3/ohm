---
title: Content blocking and site permissions
description: Block ads and trackers everywhere, and control camera, microphone, pop-ups, downloads, and external apps per Space.
slug: /content-blocking-and-site-permissions
keywords: [ad blocking, content blocking, ads, trackers, filter lists, cookie notices, my filters, block element, permissions, camera, microphone, pop-ups, downloads]
---

# Content blocking and site permissions

Privacy decisions belong to the current Space. A permission granted to a work account does not silently become a permission for the same host in Personal. The Spaces of a [Sub-Space](../spaces/sub-spaces.md) group share their site permissions. Ad blocking is the exception: it applies to every Space alike.

## Content blocking

Ohm blocks ads and trackers with the filter lists that ad blockers use: EasyList, EasyPrivacy and uBlock Origin's lists, plus a regional list for your language. It applies on iPhone, iPad and Mac, to Chromium and WebKit pages alike. Blocked ads leave no empty boxes behind, and floating video players are hidden. Like uBlock Origin, Ohm also runs the small fixes the lists include for sites that work around ad blockers. The lists download from their maintainers and stay up to date on their own.

Open **Settings → Ad Blocker** to choose what goes. **Block** has ads, trackers, and malware and scams. **Hide** has cookie notices, mobile app banners, pop-ups, social and chat widgets, AI features and other annoyances. Ohm starts with everything under Block, the cookie notices and the app banners, much as Brave and uBlock Origin do. If you had turned blocking off in every Space, it starts off.

Each of these is a set of filter lists, and you can choose the lists yourself:

- **Filter Lists** shows every list by category, with regional ones for more than 30 languages. Search for a name or a language, turn a list on or off, and see how many rules it has, when it last updated and where it comes from. **Applies to** keeps a list to some websites, or off them. A switch marked Custom has lists of your choosing behind it, and **Restore Defaults** goes back to Ohm's.
- **Add List** takes one address or several, pasted text, or files. A list from an address stays up to date like the built-in ones. You can name it and choose its category.
- **My Filters** is a plain editor for rules of your own, in the syntax uBlock Origin uses. It says which lines Ohm can't use and why, and can import and export them.

**Update Lists** says how often Ohm looks for new versions, and **Update Now** looks at once. **Export** and **Import** carry all of it to another device in one file. With [Sync](../spaces/sync-across-devices.md) on, your other devices follow by themselves. A list for phones follows only your phones and tablets, or only your Macs.

To hide something the lists miss, choose **Hide Elements** from the shield in the Mac's toolbar, from the **Page** menu or by right-clicking the page, or from the page menu in the address bar on iPhone and iPad. Click or tap what you want to hide, and it goes at once. Press and drag away from it to take in something bigger. Undo brings the last one back, and **Done** keeps the rest hidden. To bring something back later, open the shield on Mac, or **Ad Blocker** in the page menu on iPhone and iPad, and choose **Show** beside it, or choose **Show Hidden Elements** from the Page menu for all of it.

When a site doesn’t work with blocking, choose **Turn Off Blocking on** the site from the page’s actions, or assign **Toggle Content Blocking** a shortcut. The site stays unblocked in every Space until you turn blocking on again from the same place or from the paused sites in **Settings → Ad Blocker**, which leave out sites you turned it off for in a Space that is locked now. Turned off from a private window, it stays unblocked only until Ohm quits.

On Chromium pages, a content-blocking extension you install works alongside the lists. Extensions do not run on WebKit pages.

## Malicious sites and downloads

Ohm's Chromium build doesn't use Google Safe Browsing or another site and download reputation service, so it cannot warn about every known phishing site or malicious download. Certificate checks, with revocation lists Ohm keeps up to date, Chromium's sandbox, and warnings about executable or insecure downloads remain in place. Those checks do not determine whether a file is malware, and a completed download is not a safety verdict.

## Site permissions

Ohm can remember decisions for:

- Camera
- Microphone
- Camera and microphone together
- Location
- Notifications
- Pop-ups
- Automatic downloads
- Opening external apps

On Mac, a site's question has a **Remember my decision** box. Leave it off and nothing is saved. To inspect or reset a saved decision, open **Settings → Privacy**, choose the Space, and select **Manage Website Permissions…**.

On iPhone and iPad, a site that wants your location, camera or microphone asks in an alert with **Don’t Allow** and **Allow**, and Ohm doesn’t save your answer. The first time you allow each of these, iOS also asks whether Ohm may use it. **Always Allow**, for opening another app, is saved. Once a site has something saved, **Settings > Privacy** lists it under Website permissions, where you can change it or swipe to remove it.

An answer that isn’t saved lasts until the page reloads, goes to another page or closes. Another tab asks for itself. On pages that run in Chromium, a page that lets another site inside it use a permission shares its own answer with that site. On pages that run in WebKit, locking the Space ends it too.

Screen sharing asks what to share each time. You can block it for a site, but cannot preapprove a screen or window. On Mac, the macOS picker lists your windows and screens, and choosing nothing tells the site no. While you share a window, macOS replaces its red, yellow and green buttons with a purple one, whose menu stops the sharing.

## Notifications

Allow the site in Ohm and allow Ohm in macOS notification settings to receive notifications. Document notifications belong to their open page. Chromium also supports local service-worker and extension notifications while Ohm runs, including a service worker's notification after its tab closes. Private profiles do not deliver these background notifications. Locking a Space or revoking its site permission withdraws notifications it can no longer show.

Remote Web Push delivery is not available in Ohm's Chromium build: it needs Google's push service, which gives the browser a persistent identity. Local service-worker notifications do not mean that a site can receive server pushes or wake Ohm after it quits.

## Reset a site

If a site behaves as though an old choice still applies, first reset its saved permission rather than deleting the entire Space. [Clearing a site's data](./clear-website-data.md) is broader: it signs you out and removes what the site stored in that Space.

## Extension site access

Extension permissions are a separate layer. An extension may be installed but still blocked from the current host, or it may require approval for additional sites. See [Manage extension permissions and site access](../extensions/manage-permissions-site-access.md) for the extension-specific controls.
