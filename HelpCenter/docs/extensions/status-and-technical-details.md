---
title: Check an extension's status and details
description: See whether an extension is on, and find its errors and permissions in Chromium's extension manager.
slug: /extension-status
sidebar_label: Status & details
sidebar_position: 7
keywords: [extension status, enabled, extension error, extension manager, troubleshooting]
---

# Check an extension's status and details

Ohm shows each extension's basic state in its own settings. Chromium's extension manager holds the detailed record: errors, permissions and site access.

## In Ohm Settings

Open **Ohm Settings**, select **Extensions**, and choose the Space below the list. The checkbox beside an extension turns it off and keeps its data in the Space.

Select an extension to see its version, description, permissions and website access, and whether an engine can't run it.

## In Chromium's extension manager

For errors and every other detail, open the manager for the extension's Space:

In a tab of that Space, go to `chrome://extensions`. Turning an extension off or removing it there does the same in the whole Space.

The manager shows every detail of the extension, including errors it reported. Include them, with the extension version, Ohm version and the steps that fail, in a bug report.

## An extension whose files are gone

If an engine loses its copy of an extension that is still in the Space's list, Ohm installs it there again the next time the engine shows a page of the Space.

Continue with [Troubleshoot an extension](./troubleshoot-partial-compatibility.md).
