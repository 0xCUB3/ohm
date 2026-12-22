---
title: Content blocking and site permissions
description: Block ads and trackers everywhere, and control camera, microphone, pop-ups, downloads, and external apps per Space.
slug: /content-blocking-and-site-permissions
keywords: [ad blocking, content blocking, ads, trackers, filter lists, strict, block element, permissions, camera, microphone, pop-ups, downloads]
---

# Content blocking and site permissions

Privacy decisions belong to the current Space. A permission granted to a work account does not silently become a permission for the same host in Personal. The Spaces of a [Sub-Space](../spaces/sub-spaces.md) group share their site permissions. Ad blocking is the exception: it applies to every Space alike.

## Content blocking

Ohm blocks ads and trackers with the filter lists that ad blockers use: EasyList, EasyPrivacy and uBlock Origin's lists, plus a regional list for your language. It applies on iPhone, iPad and Mac, to Chromium and WebKit pages alike. Blocked ads leave no empty boxes behind, and floating video players are hidden. Like uBlock Origin, Ohm also runs the small fixes the lists include for sites that work around ad blockers. The lists download from their maintainers and stay up to date on their own.

Open **Settings → Ad Blocking** and choose how much Ohm blocks:

- **Off** blocks nothing.
- **Balanced** blocks ads and trackers while keeping sites working. This is where Ohm starts, unless you had turned blocking off in every Space, when it starts at Off.
- **Strict** also hides cookie notices and other annoyances, and adds AdGuard's ad list. A few sites may not work.

Each level turns the filter lists below it on or off. You can still turn a single list on or off; the setting then says **Customized**, and its reset button brings back the level's lists. **Update Now** downloads every list again.

Under **Your Lists**, subscribe to any other list by its address; it stays up to date like the built-in ones. Under **My Filters**, write your own rules, one per line, in the lists' syntax, then choose **Save**. Ad blocking settings stay on the device and don't sync.

To hide something the lists miss, choose **Hide Elements** from the shield in the Mac's toolbar, from the **Page** menu or by right-clicking the page, or from the page menu in the address bar on iPhone and iPad. Click or tap what you want to hide, and it goes at once. Press and drag away from it to take in something bigger. Undo brings the last one back, and **Done** keeps the rest hidden: Ohm adds the rules to My Filters for that site. To bring something back later, open the shield on Mac, or **Ad Blocker** in the page menu on iPhone and iPad, and choose **Show** beside it, or choose **Show Hidden Elements** from the Page menu for all of it.

When a site doesn’t work with blocking, choose **Turn Off Blocking on** the site from the page’s actions, or assign **Toggle Content Blocking** a shortcut. The site stays unblocked in every Space until you turn blocking on again from the same place or from **Sites with Blocking Off** in Settings → Ad Blocking, which leaves out sites you turned it off for in a Space that is locked now. Turned off from a private window, it stays unblocked only until Ohm quits.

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

On Mac, a site's question has a **Remember my decision** box. Leave it off and nothing is saved. To inspect or reset a saved decision, open Site Controls on the affected page, or open Settings, select the Space in the sidebar, then select **Privacy**.

On iPhone and iPad, a site that wants your location, camera or microphone asks in an alert with **Don’t Allow** and **Allow**, and Ohm doesn’t save your answer. The first time you allow each of these, iOS also asks whether Ohm may use it. **Always Allow**, for opening another app, is saved. Once a site has something saved, **Settings > Privacy** lists it under Website permissions, where you can change it or swipe to remove it.

On pages that run in WebKit, an answer that isn't saved lasts until the page reloads, goes to another page or closes. Another tab, or another site inside the page, asks for itself. Locking the Space ends it too. On pages that run in Chromium, a site you didn't allow can ask again, and Chromium decides how long an Allow you didn't save lasts.

Screen sharing asks what to share each time. You can block it for a site, but cannot preapprove a tab, screen or window. On pages that run in Chromium on Mac, Ohm first lists the tabs in the same Space, and can share a tab's audio. Choose Window or Screen to use the macOS picker instead, which shares no audio. While a tab is shared, it and the sharing page show a bar with Stop sharing, and the shared tab is outlined in the sidebar. Minimize a bar to hide it until you come back to that tab. To stop from the sidebar, right-click either tab and choose Stop Sharing. Clicking the sharing symbol on a shared tab also offers to go to the tab it is shared to.

## Notifications

Allow the site in Ohm and allow Ohm in macOS notification settings to receive notifications. On Mac, **Settings → Privacy → System permissions** shows whether macOS allows it. Document notifications belong to their open page. Chromium also supports local service-worker and extension notifications while Ohm runs, including a service worker's notification after its tab closes. Private profiles do not deliver these background notifications. Locking a Space or revoking its site permission withdraws notifications it can no longer show.

Remote Web Push delivery is not available in Ohm's Chromium build: it needs Google's push service, which gives the browser a persistent identity. Local service-worker notifications do not mean that a site can receive server pushes or wake Ohm after it quits.

## Reset a site

If a site behaves as though an old choice still applies, first reset its saved permission rather than deleting the entire Space. [Clearing a site's data](./clear-website-data.md) is broader: it signs you out and removes what the site stored in that Space.

## Extension site access

Extension permissions are a separate layer. An extension may be installed but still blocked from the current host, or it may require approval for additional sites. See [Manage extension permissions and site access](../extensions/manage-permissions-site-access.md) for the extension-specific controls.
