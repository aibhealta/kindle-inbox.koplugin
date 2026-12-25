# Kindle Inbox

A KOReader plugin for receiving books from a self-hosted HTTPS queue. It checks when you start KOReader, wake your reader, reconnect to Wi-Fi or close a book. It also connects when you explicitly request a download, history, pairing or connection test. It never switches on Wi-Fi.

**You need a compatible server.** This repository contains the client and the [protocol](#server-protocol). No hosted service or account is included. A plain folder, WebDAV share or OPDS catalog will not work on its own.

## Install

Look for **Kindle Inbox** in [Storefront](https://github.com/ultimatejimmy/storefront.koplugin), or download [inbox.koplugin.zip](https://github.com/aibhealta/kindle-inbox.koplugin/releases/latest/download/inbox.koplugin.zip). Extract the entire `inbox.koplugin` directory into KOReader’s plugins folder and restart KOReader.

The target is a Kindle running KOReader with a POSIX shell, /proc/uptime, /proc/self/fd, curl with HTTPS and netrc support, flock, awk, sha256sum, df and the standard file utilities. The client has been tested with Linux fixtures and simulated KOReader events. Physical Kindle compatibility and battery consumption have yet to be measured.

## Set up

### Choose your folder and sign in (v1.4)

Open **Kindle Inbox → Download folder** in KOReader. Tap folders to browse, then tap **Select this folder** and **Choose**. You can also long-press a folder to choose it. If you choose a folder before signing in, it stays in memory until you save your login. Connect to Wi-Fi and choose a sign-in method.

- **Sign in with phone (QR)** requires a server with phone approval. Enter the HTTPS hostname and any IP overrides. Choose **Show QR code**. Scan with your phone, verify the site address, sign in and enter the six digits displayed above the QR. After approving on your phone, tap **I approved** on the reader. If the code expires, tap **New code**. **Back** returns to your entries.
- **Sign in with password** takes the HTTPS hostname, optional port (for example `books.example.org:8443`), device username and password. Use letters, digits or `._~-` in the credentials. At first setup you can switch to **Server IPs** and back without losing your entries.

**Test connection** in setup checks pairing availability or your draft credentials. You can proceed directly from the result. Errors keep your entries available to edit.

The QR contains an approval link. The separate random device password stays on the reader. Pairing only makes requests on your taps and never polls while waiting.

### After sign-in

The menu shows your sign-in method, server and destination. **Last download check** works offline.

- **Download books now** checks the queue, downloads waiting books and shows the result. Tap the progress message to let it finish in the background.
- **Test connection** checks sign-in and shows the route that answered, waiting books and the last download result. The server offers up to three books per request, so three or more are shown as a lower bound. The test never downloads or acknowledges books.
- **Download history** lists previously delivered books on servers that support redownloads. Select a book and confirm **Download again** to restore it to the current folder. The client verifies an identical file without downloading it again. If a different file occupies the same name, it stays untouched. Inspect the conflict or choose a different folder before retrying.
- **Download folder** changes the destination for future downloads. Existing books stay in place.
- **Download settings** shows the automatic download switch and the timing and limits already in effect.
- **Account and server** lets you change the login, edit **Server IPs** or sign out.

### Progress popup (v1.5)

A popup appears during every check, automatic or manual. It shows when the plugin is looking for books, then each title with rough progress, then the number received. Tap to hide it without stopping the download. Automatic checks that find nothing, or fail before finding a waiting book, close it without another message. The popup reads a local progress file only while a check is running.

### Restoring books

Deleting a local file does not automatically request another copy. **Download history** requires a connection and a server that retains verified copies. A book marked **Unavailable** has a receipt but no verified copy available from the server. Choose **Older downloads** to continue beyond the first 40 entries when available.

On compatible servers, the owner website can also queue a book with **Send again**. The next automatic check or **Download books now** picks it up. If automatic downloads are off, use the manual check. Changing folders does not move existing files or scan other folders for duplicates.

### Folder and network settings

Set **Download folder** to your existing books directory before downloading. The default is `/mnt/us/documents/Inbox`. Leave both IPs blank for DNS. If you use different networks, you can enter a primary IPv4 address and a fallback IPv4 address. A blank primary with a fallback tries DNS first. Both routes must serve the same HTTPS hostname and certificate validation is always enabled. Your Wi-Fi or router must already provide a route to the relevant IP.

When a connection fails before sending the request, the plugin tries the other address once within the same time budget. It remembers the last working route in temporary storage until reboot or a change of addresses. Authentication errors never trigger a second login. No extra idle requests are made.

Settings stay on the reader in `settings/kindle-inbox.netrc`, separate from the plugin. The file contains a plaintext device password. Keep it out of shared backups and screenshots. A blank password field retains the saved password only for the same server, port and username. **Sign out** removes the settings and leaves downloaded books alone.

## Timing and transfers

Automatic downloads start enabled. These defaults apply immediately unless you change them. **Reset timing and limits** restores the values below and preserves your automatic download switch.

| Setting | Default | Range |
| --- | --- | --- |
| Start or wake delay | 6 seconds | 0–120 |
| Reconnect delay | 2 seconds | 0–120 |
| Book close delay | 1 second | 0–120 |
| Automatic check cooldown | 30 seconds | 1–3600 |
| Network time budget per check | 90 seconds | 10–300 |
| Books per check | 3 | 1–3 |

Set any event delay to zero to disable that trigger. Uncheck **Automatic downloads** for manual delivery only. A reconnect can retry a failed wake check during cooldown. No timer polls for new books.

The download runs outside the reader UI. Each book is checked for length and SHA-256 before being moved into place. An interrupted file restarts on the next check. If a receipt is lost, the client verifies the existing file and retries the receipt. It leaves conflicting files untouched. Keep the destination dedicated to books. Use only a trusted server and content you have permission to receive.

## Server protocol

Serve these routes at the HTTPS origin root with a trusted certificate, HTTP Basic authentication and caching disabled. The client does not follow redirects. Keep each device’s queue separate and retain the bytes until acknowledged.

| Request | Expected response |
| --- | --- |
| `GET /pending` | HTTP 200 and up to three newline-terminated records. An empty body means no books. |
| `GET /books/{sha256}` | HTTP 200 and the exact file bytes. |
| `POST /ack/{sha256}` | HTTP 204, including repeated receipts for the same book. |

Each record is `sha256 size filename` separated by single ASCII spaces. Use 64 lowercase hexadecimal digits, a decimal byte count from 1 to 268435456 and a unique stable filename beginning with a letter or digit. Only ASCII letters, digits, dots, underscores and hyphens are allowed. Keep the whole response under 4096 bytes. Rotate which file is offered first to avoid blocking the queue behind a slow transfer.

### Optional download history

Both routes require the same device authentication and no-store policy as the queue. Keep a verified archive before offering a book for redownload.

- `GET /history?offset=0` returns up to 40 lines, newest first, each containing `sha256 available filename`. Use 1 for available or 0 for unavailable. When another page exists, append a final line containing `more` and the next offset separated by a space, for example `more 40` on the first page. Keep responses within 16 KiB. Return an empty body for an empty history.
- `POST /resend/{sha256}` queues a previously acknowledged book and returns HTTP 200 with one newline-terminated pending record for that same digest, or 404 if unavailable. The client uses the normal book and receipt routes. A failed transfer stays queued for a later check.

### Optional pairing endpoints

All pairing responses must use HTTPS and disable caching. For **POST /pair/start**, return an opaque 32-character lowercase hex ID, a six-digit code (including leading zeros) and a 64-character lowercase hex credential, space-separated on one line. Keep that credential inactive until approval. Do not log the response.

Serve an authenticated owner-only page at **/pair/{id}**. Require an explicit same-origin POST with the correct code. Limit guessing, expire requests within five minutes, and never return the credential to the phone. Bind approval to that exact pending device. The reference flow replaces the last paired device when approving a new one. Explain the access being granted, including history and redownloads if supported. Support revocation on the server.

**GET /pair/status/{id}** returns the single word `approved` for the active ID, otherwise `pending`. The reader then uses HTTP Basic with username `paired` and the original device credential. Signing out locally does not revoke a server login.

## Development

Run `luajit tests/events.lua` and `sh -n inbox.koplugin/fetch.sh` from the repository root. The tests use disposable credentials and simulated device events.

Licensed under [AGPL-3.0-only](LICENSE).
