# What the launcher sends to a server

For server operators. This lists every request SparkLab's Legacy TCG Launcher makes to a server, and when. It sends nothing from a profile except the request itself: no cookies, no credentials, no request body.

## Status check

One status check is these requests, sent at the same time, to the host in the profile's server URL:

| Request | Purpose |
|---|---|
| `GET <server URL>/health` | up, starting or not ready; the latency shown in the app is how long this request takes |
| `GET <server URL>/motd.json` | the welcome message |
| `GET <server URL>/patch/manifest.json` | the server's latest client build, and whether a client patch is published |
| TCP connect to port 39389 | whether the game port is open (connects, then closes; sends no data) |

Each HTTP request has a 2 second timeout and a 64 KB cap, is read-only, and does not follow redirects. Plain http is used only for loopback; everything else is https.

**When it runs.** Before 0.7.1 the launcher repeated this check for every saved profile every 30 seconds while its window was open, which put three log lines per profile per half minute into a server's access log. Since 0.7.1 there is no timer. A status check runs:

- once for every saved profile when the launcher window first becomes active after the app starts;
- for every saved profile when the user presses **Refresh**;
- for one profile when the user saves a change to its server URL or hostname.

Switching away from the window and back does not run one. The latency figure is therefore as old as the last of these, and the Play tab shows when it was checked.

## Directory listings

Opening a listing downloads its JSON once (64 KB cap) and then runs one status check per listed server, at most 8 at a time. Refresh runs them again. Nothing is cached and nothing runs in the background.

## Client patch

Only for a server whose card offers **Apply server patch…**:

- When the user presses **Apply server patch…**, the launcher downloads the patch zip from the profile's own host over https (50 MiB cap; the Revival patch is about 2 MB) and shows what it contains. Nothing is installed until the user agrees.
- For a profile with an installed patch, the launcher downloads the zip again, once per profile per launcher session, to notice a changed patch. That download is capped at the approved zip's size plus 1 MiB (about 3 MB for the Revival patch); a longer answer counts as a changed patch.

## Report an Issue

Help > Report an Issue… sends nothing from the launcher. It opens a GitHub issue form in the browser with the app version and macOS version in the address; the user then submits the form or closes it. No profile, server or path is included.

## What it does not do

It does not log in, send account or deck data, send the user's name, or contact any host other than the profile's own (and the listing host, for listings). The game itself makes its own connections once it is running; those are not the launcher's.
