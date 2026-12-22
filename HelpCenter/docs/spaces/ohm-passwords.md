---
title: Turn Ohm Passwords on or off per Space
description: Control Ohm-owned password suggestions, generation, and save prompts independently for every Space.
slug: /ohm-passwords-per-space
sidebar_label: Ohm Passwords
sidebar_position: 6
keywords: [Ohm Passwords, password settings, Space, Keychain, turn off]
---

# Turn Ohm Passwords on or off per Space

Ohm Passwords are private to the Space that owns them. You can stop using Ohm-owned suggestions, generation, and save prompts in one Space without deleting its saved passwords or changing another Space. The Spaces of a [Sub-Space](./sub-spaces.md) group share one set of passwords and these settings.

## Change the setting

On Mac:

1. Open **Ohm Settings** and select the Space in the sidebar.
2. Select **Passwords**.
3. Turn **Use Ohm Passwords** on or off.

On iPhone and iPad:

1. Open **Settings → Passwords**.
2. Choose the Space you want to change from the **Space** menu.
3. Turn **Use Ohm Passwords** on or off.

When Ohm Passwords is off, saved passwords remain in that Space until you delete them. Turning the setting back on makes them available to matching sites again.

## See and change your passwords

On Mac, choose **Ohm → Passwords…**, or **Open Passwords…** in **Settings → Passwords**. On iPhone and iPad, open **Settings → Passwords & Vault** and choose **Open Passwords**. Ohm asks for Touch ID, Face ID or your password first, and locks Passwords again after five minutes or when you close it.

**All**, **Passkeys** and **Codes** group what the Space keeps. Select an item to see everything about it. Click a value to copy it, and use the eye to show a password. **Edit** changes or deletes a password, and a passkey has **Delete Passkey…**.

## Fill a password on Mac

Click a sign-in field. Ohm shows a key at the end of the field and lists the passwords, passkeys and verification codes this Space keeps for the site, best match first. **Show More** lists the rest. Passkeys appear on websites that ask for one there. Choose one with a click, or with the arrow keys and Return. Escape closes the list. On a Mac with Touch ID, Ohm asks for your fingerprint before it fills.

In a field for a new password, choose **Suggest New Password** to use a strong one, which Ohm saves for you. After you sign in with a password Ohm doesn’t have, it asks whether to save it or update the one it has. After **Never for This Website**, Ohm stops asking there. To take that back, choose **Show Excluded Websites…** in **Settings → Passwords** and remove the website.

Ohm lists a password only on the websites it was saved for. Choose **Other Passwords…** to see the rest.

## Related controls

The same page has **Import Passwords…** and **Export Passwords…**. When Ohm Passwords is on, supported Mac builds can also show:

- **Sync with iCloud Keychain**, which updates whether existing and future Ohm credentials in that Space synchronize through the system Keychain.
- **Offer a copy to Passwords**, which lets the system Passwords app ask separately for a copy after Ohm saves in the Space.

System Passwords and passkeys are provider-managed and may appear in any Space for a matching site. They are separate from Ohm Passwords’ Space-local records. On Mac, check Ohm’s access to system passkeys in **Settings → Privacy → System permissions → Passkeys**.

:::info What turning it off does not do
It does not delete saved passwords, export them, move them to another Space, or place password values in CloudKit session data.
:::

Private Spaces must be unlocked before Ohm reveals account and site metadata or changes their password settings.
