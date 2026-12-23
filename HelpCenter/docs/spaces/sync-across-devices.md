---
title: Sync Ohm across devices
description: Keep Spaces, saved tabs and history the same on your Mac, iPhone and iPad, and see what is open on each.
slug: /sync-across-devices
keywords: [iCloud, sync, devices, tabs, Handoff, conflict, Mac, iPad, iPhone]
---

# Sync Ohm across devices

Open **Settings → Devices** and turn on **Sync** on each device. Ohm syncs through iCloud when you are signed in to it, and directly with a Mac you connected to. Changes travel by themselves.

## What stays the same everywhere

- Spaces and [Sub-Spaces](./sub-spaces.md), with their names, icons, colors and order
- Pinned tabs, saved tabs and folders
- History, and the tabs you closed
- How each Space browses, such as its search engine and data retention
- The [Ad Blocker](../privacy/content-blocking-and-site-permissions.md): whether it is on, which lists are on, the lists you added, your own filters, the websites you paused and how lists update
- Settings that are about you: search engines, theme, Start Page, how tabs and links behave, keyboard shortcuts, and how Ask’s chats look

Deleting one of these on one device deletes it on the others. If you change something on one device while another that has not caught up deletes it, it stays, with your change. Filters you wrote on two devices in the meantime are both kept.

The first time two devices sync, each gets what the other has. Nothing you added is lost.

A list you added by its address syncs as its address, and each device downloads it. A list for phones, such as AdGuard Mobile Filter, follows your phones and tablets, and its switch on a Mac follows your Macs.

## Choose what syncs

Under **Sync**, turn off **Spaces and Tabs**, **History**, **Passwords**, **Ad Blocker** or **Settings** to keep that part to this device. Nothing is deleted, here or on your other devices. Turn it on again and it catches up.

## Tabs open on other devices

An open tab belongs to the device it is open on. Opening or closing tabs on your iPhone leaves the ones on your Mac alone. To have a tab on every device, save it or pin it.

The Start Page lists what is open on your other devices in that Space, under **From** and the device's name. On iPhone and iPad, the lists are also at the end of the tab overview. Choose a tab to open its page here. To close it on the other device, touch and hold it, or Control-click it on a Mac, and choose **Close on** that device. A tab someone is looking at there stays until they leave it.

A device you have not used for two weeks drops out of the lists until you use it again. To hide the lists, choose **Edit** on the Start Page and turn off **Tabs from Other Devices**.

With Handoff on, the page you are looking at also waits in the Dock or the app switcher of your other devices.

## What stays on this device

Private windows never sync. What a locked Space holds stays on the device it is on. If your other devices already have that Space, they lock it too. Unlocking it for good, in its settings, syncs it again.

What Ask and other agents may do without asking is set on each device, and never syncs. Neither do things about one device, such as its window layout, page zoom, downloads folder, default browser, command line, API keys and the devices it lets connect.

Passwords, passkeys and verification codes sync through iCloud Keychain, end-to-end encrypted. Turn on **Passwords & Keychain** in your device’s iCloud settings on each device. They sync that way even with **Sync** off, unless you turn off **Passwords** below it. See [Ohm Passwords](ohm-passwords.md).

## Check status

The line under **Sync** says how sync stands, and what to do when it needs you. If it says that sync is off on another device, turn on **Sync** there.

## After the iCloud account changes

When the signed-in Apple Account changes and iCloud holds different Spaces and tabs, Ohm asks which to keep. **Keep This Device** replaces what is in iCloud. **Use iCloud** replaces what is on this device, except locked Spaces. Read the confirmation carefully, because the other copy is gone afterwards.

## Connect to a Mac

Connecting to a Mac syncs with it without iCloud. Each device also gets full access to the other’s tabs and Ask, so connect only devices of your own. To limit one later, choose what it can do next to its name in **Settings → Devices**.

1. On the Mac, open **Settings → Devices** and turn on **Let other devices connect**.
2. On the iPhone, iPad or other Mac, open **Settings → Devices**, choose **Connect to a Mac**, and pick the Mac. Both devices need to be on the same Wi-Fi.
3. The Mac asks about the device. Check that both screens show the same number, then choose **Connect** on both. If the numbers differ, choose **Cancel**.

For a Mac that is not nearby, choose **Copy Invite Link** in its **Settings → Devices** and paste the link on the other device within two minutes.
