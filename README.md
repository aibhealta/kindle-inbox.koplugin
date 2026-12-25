# Kindle Inbox

A KOReader plugin for receiving books from a self-hosted HTTPS queue. It checks when you start KOReader, wake your reader, reconnect to Wi-Fi or close a book. Between events it makes no requests. It never switches on Wi-Fi.

**You need a compatible server.** This repository contains the client and the [protocol](#server-protocol). No hosted service or account is included. A plain folder, WebDAV share or OPDS catalog will not work on its own.

## Install

Look for **Kindle Inbox** in [Storefront](https://github.com/ultimatejimmy/storefront.koplugin), or download [inbox.koplugin.zip](https://github.com/aibhealta/kindle-inbox.koplugin/releases/latest/download/inbox.koplugin.zip). Extract the entire `inbox.koplugin` directory into KOReader’s plugins folder and restart KOReader.

The target is a Kindle running KOReader with a POSIX shell, /proc/uptime, /proc/self/fd, curl with HTTPS and netrc support, flock, awk, sha256sum, df and the standard file utilities. The client has been tested with Linux fixtures and simulated KOReader events. Physical Kindle compatibility and battery consumption have yet to be measured.

## Set up

### Connect and test (v1.2 or later)

Open **Kindle Inbox** in KOReader with Wi-Fi connected. Choose one sign-in method.

- **Pair with phone** needs a server with phone approval. Enter the HTTPS hostname, download folder and any IP overrides. **Test connection** checks pairing availability. Choose **Show QR code**, scan it with your phone, verify the site address, sign in and enter the six digits displayed above the QR. Close the QR screen after approval. You can download now or later. Use **Finish pairing** to retry approval, or start over if the code expired.
- **Server and sign-in** takes the HTTPS hostname, optional port (for example `books.example.org:8443`), device username and password. Use letters, digits or `._~-` in the credentials. Switch to **Folder and IPs** to adjust delivery without losing your entries. **Test connection** on either page checks your draft credentials against the pending list and offers **Save** on success. Errors leave your entries available to edit.

The QR contains an approval link. The separate random device password stays on the reader. The plugin checks approval on dismissal or on request and never polls while waiting.

### Folder and IPs

Set **Download folder** to your existing books directory before downloading. The default is `/mnt/us/documents/Inbox`. Leave both IPs blank for DNS. If you use different networks, you can enter a primary IPv4 address and a fallback IPv4 address. A blank primary with a fallback tries DNS first. Both routes must serve the same HTTPS hostname and certificate validation is always enabled. Your Wi-Fi or router must already provide a route to the relevant IP.

When a connection fails before sending the request, the plugin tries the other address once within the same time budget. It remembers the last working route in temporary storage until reboot or a change of addresses. Authentication errors never trigger a second login. No extra idle requests are made.

**Test connection** shows which route answered. It never downloads or acknowledges a book. **Check now** performs a real delivery and shows the result directly. Tap the progress message to let it finish in the background. **Status** retains the last delivery result.

Settings stay on the reader in `settings/kindle-inbox.netrc`, separate from the plugin. The file contains a plaintext device password. Keep it out of shared backups and screenshots. A blank password field retains the saved password only for the same server, port and username. **Forget server** removes the settings and leaves downloaded books alone.

## Timing and transfers

| Setting | Default | Range |
| --- | --- | --- |
| Start or wake delay | 6 seconds | 0–120 |
| Reconnect delay | 2 seconds | 0–120 |
| Book close delay | 1 second | 0–120 |
| Automatic check cooldown | 30 seconds | 1–3600 |
| Network time budget per check | 90 seconds | 10–300 |
| Books per check | 3 | 1–3 |

Set any event delay to zero to disable that trigger. Turn off **Automatic checks** for manual delivery only. A reconnect can retry a failed wake check during cooldown. No timer polls for new books.

The download runs outside the reader UI. Each book is checked for length and SHA-256 before being moved into place. An interrupted file restarts on the next check. If a receipt is lost, the client verifies the existing file and retries the receipt. It leaves conflicting files untouched. Keep the destination dedicated to books. Use only a trusted server and content you have permission to receive.

## Server protocol

Serve these routes at the HTTPS origin root with a trusted certificate, HTTP Basic authentication and caching disabled. The client does not follow redirects. Keep each device’s queue separate and retain the bytes until acknowledged.

| Request | Expected response |
| --- | --- |
| `GET /pending` | HTTP 200 and up to three newline-terminated records. An empty body means no books. |
| `GET /books/{sha256}` | HTTP 200 and the exact file bytes. |
| `POST /ack/{sha256}` | HTTP 204, including repeated receipts for the same book. |

Each record is `sha256 size filename` separated by single ASCII spaces. Use 64 lowercase hexadecimal digits, a decimal byte count from 1 to 268435456 and a unique stable filename beginning with a letter or digit. Only ASCII letters, digits, dots, underscores and hyphens are allowed. Keep the whole response under 4096 bytes. Rotate which file is offered first to avoid blocking the queue behind a slow transfer.

### Optional pairing endpoints

All pairing responses must use HTTPS and disable caching. For **POST /pair/start**, return an opaque 32-character lowercase hex ID, a six-digit code (including leading zeros) and a 64-character lowercase hex credential, space-separated on one line. Keep that credential inactive until approval. Do not log the response.

Serve an authenticated owner-only page at **/pair/{id}**. Require an explicit same-origin POST with the correct code. Limit guessing, expire requests within five minutes, and never return the credential to the phone. Bind approval to that exact pending device. The reference flow replaces the last paired device when approving a new one. Support revocation on the server.

**GET /pair/status/{id}** returns the single word `approved` for the active ID, otherwise `pending`. The reader then uses HTTP Basic with username `paired` and the original device credential. Forgetting settings locally does not revoke a server login.

## Development

Run `luajit tests/events.lua` and `sh -n inbox.koplugin/fetch.sh` from the repository root. The tests use disposable credentials and simulated device events.

Licensed under [AGPL-3.0-only](LICENSE).
