---
title: Sync Ohm across devices
description: Sync Spaces through iCloud, and connect your devices to a Mac running Ohm.
slug: /sync-across-devices
keywords: [iCloud, CloudKit, sync, conflict, Mac, iPad, iPhone]
---

# Sync Ohm across devices

Open **Settings → Devices** and turn on iCloud sync on each device signed into the same Apple Account.

## What sync carries

Ohm synchronizes durable browser structure such as Spaces, tabs, saved folders, Split View groups, appearance, Archive, history, and supported preferences. Mac, iPad, and iPhone then render the same model in an interface suited to the screen.

Password values never enter CloudKit. Private Spaces and transient Quick Window or Peek state are not normal synced browsing state.

[Sub-Space](./sub-spaces.md) groups sync too. A device that runs an earlier version of Ohm shows each Sub-Space as a Space on its own, signed out, until it updates.

## Check status

The line under **Sync with iCloud** says how sync stands, and what to do when it needs you. Apple does not expose the Apple Account email to Ohm, so confirm the account directly in System Settings if two devices do not meet.

A second device merges its Spaces and tabs with the ones in iCloud on its own.

## After the iCloud account changes

When the signed-in Apple Account changes and iCloud holds different Spaces and tabs, Ohm asks which to keep. **Keep This Device** replaces what is in iCloud. **Use iCloud** replaces what is on this device. Read the confirmation carefully, because the other copy is gone afterwards.

## Connect to a Mac

1. On the Mac, open **Settings → Devices** and turn on **Allow linked devices**.
2. On the iPhone, iPad or other Mac, open **Settings → Devices**, choose **Connect to a Mac**, and pick the Mac. Both devices need to be on the same Wi-Fi.
3. The Mac asks about the device. Check that both screens show the same number, then choose **Connect** on both. If the numbers differ, choose **Cancel**.

For a Mac that is not nearby, choose **Copy Invite Link** in its **Settings → Devices** and paste the link on the other device within two minutes.
