# Hand-test checklist

Run on the installed release (not `swift run`), on a Mac that also has the real game, before every 1.0.0 release candidate and before 1.0.0. Record each line as PASS or FAIL in the tracking issue, with the build version, the macOS version and, for a FAIL, what happened and a screenshot. Severity of a FAIL: **Blocker** (loses data, breaks install, update or Play, or shows wrong text about what the app does), **Fix** (wrong or confusing behavior with a workaround), **Polish** (cosmetic). Blockers and Fixes are fixed before 1.0.0; Polish becomes a labeled issue for 1.0.x.

Needs: the published release's `.pkg`, a copy of the game at `/Applications/Pokemon Trading Card Game Online.app` (keep a backup), the previous release's `.pkg` (for the update banner), one reachable server, one unreachable address, the PTCGO Revival listing (for client patching), and the Docker test server in `test-server/` (optional, for a local server).

## A. Install and first launch
1. Download the `.pkg` from the release page, check it against its `.sha256`, install. App is in `/Applications`. Expect: installs without a terminal.
2. First launch. Expect: it opens (one Gatekeeper confirmation is normal for an unsigned app), About shows the version you installed.
3. Reinstall the same `.pkg` over the installed app. Expect: profiles and settings are kept.
4. The zip: unzip, move to `/Applications`, first launch per the README. Expect: the README steps work as written.

## B. Profiles
5. Add a profile (+), edit Name, Server URL and the Advanced fields, Save. Expect: shows in the sidebar; Play is disabled while editing.
6. Cancel and Discard on unsaved edits. Expect: nothing saved; the prompt appears when switching away.
7. Duplicate, then delete a profile. Expect: delete asks first; the game is untouched.
8. Quit and reopen. Expect: profiles, selection and the chosen game path are kept.

## C. Import
9. Paste a `cake.cfg`. Expect: preview shows the three values; add as a profile works.
10. Choose a `cake.cfg` file. Expect: same.
11. Import from a server URL (https). Expect: preview with a defaulted hostname.
12. A bad URL, an unreachable URL and a plain `http://` URL. Expect: a clear error each; "Not checked" for plain http.

## D. Directory
13. Add the Revival listing. Expect: entries load with live status dots.
14. Add a listing entry as a profile, return to the profile list. Expect: it is there, no duplicate.
15. Remove a listing; try removing while offline. Expect: a clear message on failure.
16. An invalid listing URL. Expect: a clear "not a listing" error.

## E. Status
17. Online server, offline server, version-mismatch server (or a profile with an old version). Expect: the right dot and card for each.
18. Refresh, and edit a profile then Save. Expect: that profile is probed again; no polling timer.

## F. Play
19. Press Play on a profile. Expect: `cake.cfg` has the three lines, `cake.cfg.orig` exists next to it, the game opens on that server.
20. First Play asks for App Management. Expect: the Open System Settings button works; Play succeeds after allowing it.
21. Play again while the game is running. Expect: blocked with "Game is running", nothing written.
22. Switch to another profile, quit the game first, Play. Expect: the new server's values are written.
23. Roll back by copying `cake.cfg.orig` over `cake.cfg` as the user guide says. Expect: the game starts on its original settings.
24. A wrong game path (Change to a non-game app). Expect: not "valid", Play blocked with a reason.

## G. Client patching (PTCGO Revival)
25. Select a profile with a client patch. Expect: the card says what will change; nothing changes until you agree.
26. Review and Apply. Expect: the five files are patched, Play starts the patched game.
27. Switch to a profile without the patch, Play. Expect: stock files are restored first.
28. Restore from the sheet. Expect: stock files back, a clear result.
29. Quit the launcher mid-swap is not tested by hand; record "not tested".

## H. Update banner
30. Install the previous release over the app, quit, launch. Expect: the banner "Update available" appears with the new version.
31. View release, Later, and "Why am I seeing this?". Expect: the release page opens; Later hides it for the session; the explanation opens and closes.
32. App menu > Check for Updates. Expect: always shows a result (up to date, available, or a reason).
33. Install the new release and Check for Updates. Expect: up to date.

## I. Report an Issue and Help
34. Help > Report an Issue. Expect: the browser opens the issue form with the app version and macOS version already filled in, nothing else; closing it sends nothing.
35. Help > User Guide, Listing Format, Disclaimer, How It Works, and About. Expect: each opens; the text matches what the app does (no claim that nothing connects before Play).

## J. Look and feel
36. Resize the window small and large. Expect: no clipped text; the watermark behaves.
37. Dark and light mode, Increase Contrast. Expect: readable cards and dots.
38. Dock, Finder and `/Applications` icon. Expect: the SparkLab icon.
39. VoiceOver on the profile list, Play and the status dots. Expect: sensible labels.

## K. Docs
40. Read the README install section and the user guide start to finish on the installed build. Note every statement that is no longer true (and any outdated screenshot). Expect: none, or each one filed.
