---
title: Spaces and profile isolation
description: Understand how each Ohm Space separates accounts, history, permissions, and website data.
slug: /spaces-and-isolation
keywords: [Spaces, profiles, isolation, cookies, history, website data, accounts]
---

# Spaces and profile isolation

A Ohm Space is not only a group of tabs. It is a separate browsing profile with its own durable organization, runtime, and privacy boundary.

## What belongs to one Space

- Signed-in website sessions, cookies, caches, local storage, and other website data. On Mac, Chromium and WebKit each keep their own copy for the Space, so a sign-in in one engine does not carry to the other.
- Current, pinned, saved, grouped, and archived tabs
- Nested folders and saved locations
- History, Archive, download records, and their retention choices
- Site permissions and content-blocking choices
- Extensions, actions, permissions, and extension settings on Mac
- Name and symbol

That means the same website can be signed into different accounts in Work and Personal without those sessions meeting.

The Spaces of a [Sub-Space](./sub-spaces.md) group share sign-ins, history and extensions, while each keeps its own tabs.

## Switch Spaces

Select a Space from the sidebar, swipe or scroll through the Space picker, or use **Option-Command-Left/Right** on a keyboard. **Control-1** through **Control-9** selects a Space by position.

Switching changes the whole browser context. The visible tabs, history search, credentials, permissions, and website process pool all follow the selected Space.

## Move a tab between Spaces

Open the tab’s context menu and choose a destination, or drag it to another Space when the interface presents that destination. Ohm moves the durable tab record and loads it inside the destination profile; it does not transfer the source Space’s cookies or signed-in session.

## Delete a Space carefully

Deleting a Space removes its tabs, pins, folders, Archive, history, cookies, website storage, permissions, downloads records, and extension state. [Ohm Passwords](./ohm-passwords.md) stay, since every Space uses them. Read the confirmation before continuing. If you only need less clutter, archive or move tabs instead.

In a group of Sub-Spaces, deleting a Sub-Space deletes only its tabs, and deleting the primary hands the group to its first Sub-Space. See [Delete a Space in a group](./sub-spaces.md#delete-a-space-in-a-group).

