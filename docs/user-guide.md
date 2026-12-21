# SparkLab's Legacy TCG Launcher: user guide

An unofficial macOS launcher that switches which server the legacy Pokémon Trading Card Game Online client talks to. It does this by editing the three server lines in your own copy's `cake.cfg`. You must supply your own copy of the game. The [disclaimer](../README.md#disclaimer) applies.

![The Play tab](images/play.png)

## Profiles and Play

A **profile** is a saved server: a name plus the three values the game reads from `cake.cfg` (hostname, server URL, asset URL). The sidebar lists your profiles under SERVERS.

- **Play** writes the selected profile's three lines into the game's `cake.cfg`, then opens the game. Quit the game before you switch servers.
- The first Play keeps a copy of the original as `cake.cfg.orig` next to `cake.cfg` (see [Rolling back](#rolling-back)).
- The first launch after a server switch re-downloads game data. That is the game, not the launcher.
- The bar under the main area shows which game the launcher will edit (default `/Applications/Pokemon Trading Card Game Online.app`). **Change** picks another one; it shows "valid" when the bundle has a `cake.cfg`.
- The first Play may ask for System Settings > Privacy & Security > **App Management**, which macOS needs before one app may edit another's files. The status bar offers an **Open System Settings** button.

## Add, edit, duplicate, delete

Use the **+**, duplicate and **−** buttons under the sidebar. Deleting a profile only removes it from the launcher; the game is not changed.

On the **Edit** tab you change **Name** and **Server URL**, plus **Hostname** and **Asset URL** under Advanced. Play is disabled while you edit. **Save** applies the change; **Cancel** or Discard drops it. Invalid values are marked in red with a short reason.

## Import a cake.cfg

**Import** in the sidebar makes a new profile from existing server settings. Pick one source:

- **Paste**: paste the `cake.cfg` snippet a server operator published (the three-line form; the old seven-line form is accepted and the extra lines are ignored).
- **Choose file…**: pick a `cake.cfg` file.
- **URL**: fetch a snippet from an https address (plain http only for localhost). Redirects are not followed.

The preview shows the name and the three values before anything is saved. If the name is taken the launcher suggests a free one. **Import as new profile** saves it. Nothing connects to the server until you press Play.

## The Directory: browsing servers

The **Directory** switch at the top of the sidebar shows **listings**: small JSON files, published by someone you trust, that name a set of servers. The launcher ships with none. The format is in [Server listing format](listing-format.md).

![The Directory view](images/directory.png)

1. **Add listing** and paste the listing's https URL. A warning explains the risk: a listing can point the game at any server, so only add ones you trust. Opening a listing contacts every server in it; nothing from your profiles is sent.
2. Pick a listing in the sidebar to see its servers with live status.
3. **Add** on a server opens a preview, then saves it as a normal profile. **Refresh** reloads the listing and rechecks every server.
4. The **−** button under the list removes the selected listing. Profiles you added from it stay.

You can keep up to 20 listings. If saving fails, the status bar says so and the listing stays.

## Status dots

Each server shows a status. Every state has its own shape, so colour is never the only clue.

| Status | Shape | Meaning |
| --- | --- | --- |
| **Online** | filled circle | The server answered and its game port is open. Latency is shown. |
| **Starting** | half circle | The server is up but still starting. |
| **No game port** | diamond | The server answered but the game port is closed. |
| **Offline** | cross | The server did not answer. The reason is shown on the Play tab. |
| **Checking…** | hollow circle | A check is running. |
| **Not checked** | hollow circle | No check has run yet. Press Refresh. |

The launcher checks every profile once when it starts, and again whenever you press **Refresh** or save a change to a profile's server URL or hostname. It does not check on a timer, because each check makes a few requests that the server logs. Press **Refresh** to see current status and latency. Server operators can see exactly what is sent in [what the launcher sends to a server](server-requests.md).

### Offline and version-mismatch cards

When a server is **Offline** the Play tab shows a red card with the reason. Check the URL on the Edit tab, or Refresh. Play still works.

When the server's expected client build and your installed build are both known and differ, a yellow **Client version mismatch** card appears ("Server expects build N, you have M"). Play still works; the game may not run.

## Client patching

Some servers run a newer game client than the one you have installed, and the stock game then stops at **Error during update**. If a server publishes a client patch, the yellow **Client version mismatch** card gains an **Apply server patch…** button.

- **What it is.** The patch is a set of game files published by the server's operator, not by the game's publisher. They are installed over the game's own files and run with your account's permissions. Only apply a patch from a server you trust.
- **Consent.** **Apply server patch…** opens a dialog with the server, the download address, the build, the SHA-256 and the list of files it replaces. Cancel is the default button; nothing is downloaded into the game, stored or changed until you choose **Apply patch**.
- **After it is installed.** The card turns teal ("Client patch installed"). Play uses the patched client for that server and switches the stock files back automatically for other servers.
- **If the server changes its patch.** The card turns yellow and offers **Review new patch…**. Your installed patch keeps working and Play is never blocked.
- **Undo.** **Restore original** puts the files the launcher saved before patching back, byte for byte, and the server's profile stops using a patch. If the originals were not saved (the game was already patched when the launcher first saw it), reinstall the game to get stock files.
- **Your data.** Decks and account data live outside the game and are shared by the patched and original game; nothing is copied or separated.
- **The game must be closed** to apply or restore a patch.
- **If the original files were not saved** (the game was already patched when the launcher first saw it), Play stays blocked for a profile that would need them and says so: reinstall the game to get the stock files back. The launcher does not launch with a client that does not match the profile.
- **The build number is the server's own label.** The patch zip carries no build number, so the build the launcher shows is what the server's manifest says. Only the patch's SHA-256 identifies exactly which files you approved; if the hash changes, the card asks you to review again even when the build number does not.
- **One gap remains.** The launcher checks that the game is closed before it swaps the files, and again before each file. If the game starts while the files are being swapped (a short window), the launcher cannot stop it. Do not open the game by hand while Apply, Restore or Play is working; if the game then misbehaves, quit it and press **Restore original**.

## Updates

The launcher tells you when a newer SparkLab release exists. Staying current keeps you secure and keeps the launcher a good neighbor to the servers you connect to.

- **The banner.** When a newer release exists, a line appears at the top of the window: "Update available: SparkLab v0.9.0 (you have v0.8.0)". **View release** opens that release's page on GitHub in your browser. **Later** hides the banner for this session only; it comes back at every launch until you update. It never blocks or disables Play.
- **Why am I seeing this?** The link in the banner opens a short explanation with a close button (X, or Esc) and a link to this section.
- **When it checks.** Once at every launch, and whenever you choose **Check for Updates…** under the app menu (next to About). There is no timer and no setting to turn it off. **Check for Updates…** always shows a result: up to date, update available, or why it could not check. The automatic check at launch says nothing if it fails.
- **What is sent.** One read-only request to `raw.githubusercontent.com` (the repository's public `latest.json`, which names the newest published version of each release channel: stable, release candidate and dev), over https, with no cookies, no account and no body. Like any web request it exposes your IP address to GitHub. Nothing about you, your profiles, your servers or your game is sent. To block it entirely, block that host in your firewall; the launcher works the same without it.
- **What it never does.** The launcher never downloads, installs, replaces or runs anything by itself. To update, use **View release**, download the installer (`.pkg`) or the zip from the release page and install it over the old app (see the [README](../README.md#install-from-a-release), including the `.sha256` check).
- **Channels.** A normal release follows stable releases only. A release-candidate or dev build also follows its own channel, so testers hear about newer test builds and are moved to the final release when it ships.
- **Development builds** (no version number, such as `swift run`) do not check.

## How it works

**Help > How It Works…** opens a short in-app summary of the above.

![How it works](images/how-it-works.png)

## Rolling back

The first Play saves your original `cake.cfg` as `cake.cfg.orig` in the same folder (inside the game bundle, `Contents/Resources`). To undo the server setting the launcher wrote, quit the game and copy `cake.cfg.orig` over `cake.cfg`. If you applied a client patch, press **Restore original** on that server's card first (see [Client patching](#client-patching)); Restore is refused while the game is running.

## Troubleshooting

- **macOS blocks the installer or the launcher the first time**: both are unsigned and not notarized. For the installer (`.pkg`), click Done, then open System Settings > Privacy & Security and click **Open Anyway**. See the install steps in the [README](../README.md#install-from-a-release).
- **Play says it could not write cake.cfg**: allow the launcher under System Settings > Privacy & Security > **App Management**, then press Play again.
- **"invalid" next to the game path**: the chosen app has no `cake.cfg`. Press **Change** and pick the game.
- **"Error during update" in the game**: the server expects a newer client. If its card offers **Apply server patch…**, see [Client patching](#client-patching). Otherwise ask the server's operator for a client patch.
- **macOS asks to let the game access your Desktop folder**: macOS shows this when the game app sits in Desktop, Documents or Downloads, which it protects (seen in testing with the game on the Desktop; not yet checked for a game in Applications). It is not part of client patching; keeping the game in Applications should avoid it.
- **A client patch could not be applied**: the card says why. Quit the game and try again; if it says the original files were not saved or an interrupted change could not be undone, reinstall the game.
- **Game still running**: quit it first; Play will not switch servers underneath a running game.
- **A server shows Offline but others work**: check the Server URL and Hostname on the Edit tab.
- **A listing "Couldn't load"**: the URL must be https, return the file directly (no redirect), and match the [format](listing-format.md).
- **Profiles file unreadable**: the launcher leaves it untouched and says so. Fix or remove `~/Library/Application Support/PTCGOLauncher/profiles.json`.
- **Something else**: Help > Report an Issue… opens a GitHub issue form in your browser with your SparkLab and macOS versions filled in. Those two versions are in the link, so GitHub sees them when the page opens; nothing else is included, and the form is posted only when you submit it.

## Related projects

- [Spirit-PTCGO](https://github.com/Bratah123/Spirit-PTCGO): open-source server emulator for the 2.95.0.5815 client, if you want to host your own server.
- [libre-tcg-online-launcher](https://github.com/LibreSoldier/libre-tcg-online-launcher): launcher for Windows and Linux.
- [ptcgotop.com](https://ptcgotop.com): a community-ranked list of PTCGO private servers, with votes, reviews and filters. It links out to each server rather than listing addresses. This launcher has been tested with two servers listed there, PTCGO Revival and GLC PTCGO.
