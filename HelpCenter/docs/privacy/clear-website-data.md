---
title: Clear website data
description: Clear one site's cookies or cache, manage each Space's website data, and clear browsing data by time range.
slug: /clear-website-data
keywords: [cookies, cache, website data, site data, clear browsing data, sign out, storage, service workers]
---

# Clear website data

Website data belongs to the Space that stored it, and it stays on this device. Clearing it in one Space never touches another Space, your saved passwords, extensions, downloaded files, or site permissions. The Spaces of a [Sub-Space](../spaces/sub-spaces.md) group share their website data, so clearing it in one clears it for the whole group.

## Clear one site

Run one of these from the command bar. On Mac they're also in the menus:

- **Clear Cookies for This Site** removes the site's cookies and everything else it stored in the Space: local storage, IndexedDB, Cache Storage and service workers, including what sites embedded in it stored there. It signs you out of the site.
- **Clear Cache for This Site** removes only the responses Ohm kept to load the site faster.

Ohm clears the whole site, such as `example.com` and its subdomains, in both engines, reloads the page, and shows the result at the top of the window. In a private window, they clear only what that window holds in memory.

## Manage a Space's website data

Open **Settings → Privacy** and choose the Space. On Mac, select **Manage Website Data…**. The list shows the sites that keep data in the Space and what each keeps. Remove one site, or choose **Remove All…** for every site in the Space.

## Clear browsing data

In the same place, **Clear browsing data** removes what the Space browsed within a time range, from **Last Hour** to **All Time**. Choose any of **History**, **Cookies and Site Data**, and **Cached Images and Files**, then **Clear Data**. Clearing history in a Space that syncs removes it from your other devices too.
