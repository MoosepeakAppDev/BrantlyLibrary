# Reading and shared libraries

Use the layout menu at the left of the reader toolbar to dock beside the bookshelf, dock below the library, or open a separate window. Drag the divider to resize a docked reader. Detached windows support standard macOS resizing and full screen, including the green window button. Moving a reader retains its page and draft note. Add a note with **Add page note** to save it.

## Nextcloud setup

1. Install and configure the Nextcloud desktop client on each Mac. Keep the whole library folder downloaded locally.
2. On the first Mac, open **Library storage** (the drive button) and choose **Copy current library to folder…**. Select an empty folder inside Nextcloud. The original library is retained.
3. Wait for Nextcloud to finish uploading all files.
4. On another Mac, wait for that folder to download, then choose **Open library folder…** in this app. Select the folder containing `catalog.json`.
5. After working on another computer, wait for synchronization to complete and use **Reload catalog from disk**. Reopen the book to load its updated PDF annotations.

This is desktop-folder synchronization, not a direct WebDAV connection or a database server. The app is currently macOS-only. Catalog paths are relative so the folder can have a different location on each Mac. Each Mac remembers its own folder permission.

## Conflicts and recovery

Make changes on one computer at a time. Nextcloud cannot provide a distributed editing lock. The app rejects catalog and PDF saves when it detects that their on-disk contents have changed since loading; it cannot detect remote changes that have not synced yet.

Catalog saves retain uniquely named metadata snapshots in `History`: the catalog as it was before a session's first save, any version from another computer that a save merges with, and at most one copy every five minutes of the catalog as saved. The app keeps the 50 most recent snapshots plus the newest snapshot of each day for 60 days, and deletes older ones. Snapshots do not contain PDF files or cover images; covers are stored once per book in the `Covers` folder, which must sync with the rest of the library. Keep a separate backup of the complete library. If Nextcloud reports a conflict, retain both copies and reconcile them before continuing. See [Nextcloud's conflict guidance](https://docs.nextcloud.com/server/stable/user_manual/en/desktop/conflicts.html).

If a PDF changes externally, use **Reload PDF from disk** in its reader layout menu before adding more annotations. Unsaved text in the notebook remains a draft until added.

If a library folder is offline, inaccessible, or has an unreadable catalog, the app reports the failure instead of replacing it with an empty shared library. Reconnect the folder and open it again.
