# Kusunga plan

Phase: MVP. Approved by the PM on 2026-11-03 (deck: `docs/slides/mvp-plan.html`).

## Decided (PM, 2026-11-03)

- D1 tech stack: Flutter desktop UI + small native code (option A).
- D2 bank-details vault: its own milestone, M2.
- D3 crash reports and usage stats: none in M1.
- DPIA: a short DPIA before the beta (added to M1.9).
- Plan approved; M1.1 starts.
- M1.2 (2026-11-03): Mac key in the login keychain until M1.9 signed builds.
- M1.3 (2026-11-04): taken-shortcut reporting accepted as a Mac limitation (Windows only).
- M1.3 (2026-11-04): direct notarised Mac download with the App Sandbox on (ADR 0003); default picker shortcut ⌘⇧V / Ctrl+Shift+V; pasted item stays on the clipboard; design approved.
- M1.4 (2026-11-04): snippets in the same encrypted file; pasting a snippet does not add it to history; pinning copies (the item stays in history); the picker always opens on History; bank and card details allowed with a note until the M2 vault; design approved.
- M1.5 (2026-11-08): matching in native code, typed keys never leave it (ADR 0004); a shortcut fires as soon as it is typed and may not start another; the previous clipboard text is put back after 0.5 s; off until the user turns it on; ignored-apps list built now (M1.6 reuses it); keys sent by other software are ignored; keystroke-watching DPIA in the M1.9 DPIA; design approved.
- M1.6 (2026-11-10): capture skips decided in native code before reading, the source app never leaves it (ADR 0005); one ignore list for history and typed shortcuts; password-manager presets only (banking apps a Later line); a pause survives a restart; a Privacy tab holds pause and the list; on Mac the pasteboard source marker counts first; design approved.
- M1.2 (2026-11-03): default history 200 items (range 10–5,000); keychain failure → memory only with a warning; Apple Developer account only if unsigned builds cannot use the Keychain; scope change approved.
Research behind this plan: `docs/marketing/competitor-research.md`.

## Goal

One app that keeps your clipboard history and your saved snippets, and pastes them with a shortcut. Desktop (Mac and Windows) comes first, because only desktop allows full clipboard history. Mobile follows as a snippets keyboard with history synced from desktop.

## Open decisions (PM)

| # | Decision | Options | Lead recommendation | Needed before |
|---|---|---|---|---|
| D1 | Tech stack | A: Flutter desktop UI + small native code for clipboard, hotkeys and paste · B: Tauri (Rust + web UI) · C: fully native (Swift on Mac, C# on Windows) | A — one UI codebase that we can reuse for the mobile apps in M4; native code only where the OS needs it | M1.1 |
| D2 | Bank-details vault in the first release? | In M1 · Own milestone (M2) | M2 — it is the biggest privacy and security risk and needs its own design and review | M1 start |
| D3 | Crash reports and usage stats | None · Opt-in only, no clipboard content ever | None in M1; revisit with a trigger (see Later) | M1.1 |
| D4 | Product name "Kusunga" | Keep · Choose another | Keep, after a quick trademark and app-store name check. **Decided 2026-11-13 — keep** (PM said: "we are keeping the name") | M1.9 |
| D5 | Code signing (Apple Developer Program, about £79/year; a Windows signing certificate) | Buy now · Buy before first beta | Before first beta (M1.9) — needed so Mac and Windows don't block the app. **Mac: decided 2026-11-13 — PM will join the Apple Developer Program** ("i will get the apple developer account"). **Windows: decided 2026-11-19 — Microsoft Store (MSIX), SignPath Foundation as the fall-back** (M1.9 D1 A) | M1.9 |
| D6 | Pricing | Free core + one-off payment for sync · Subscription · Free | Free core + one-off sync unlock (users complain about Paste's subscription) | M3 |
| D7 | Lawful basis for any data that leaves the device | PM decides (likely contract for sync) | n/a in M1 — nothing leaves the device | M3 |
| D8 | Licence | GPL-3.0 · MIT · No licence / PolyForm Noncommercial | GPL-3.0. **Decided 2026-11-18 — GPL-3.0** (PM said: "go with GPL-3.0"); **2026-11-19 — GPL-3.0-only** (PM said: "go with only") | Before the repo is made public |

## M1 — Desktop MVP (Mac + Windows)

Everything stays on the device. No account, no server.

- [x] **M1.1 Project setup** — small. Repo, chosen stack, check command, CI on Mac and Windows, `qa-artifacts/` git-ignored.
  - AC: the check command runs on both OSes in CI and passes on an empty app that opens a window and a tray/menu-bar icon.
- [x] **M1.2 Clipboard history capture** — large (new local data store, personal data).
  - AC: text and links copied in any app appear in history within 1 second.
  - AC: history keeps the newest N items; N is set in settings (default 200, range 10–5,000); the oldest item is removed when the limit is reached.
  - AC: duplicates move to the top instead of being saved twice.
  - AC: history is stored encrypted on disk, with the key in the OS keychain (Mac Keychain / Windows Credential Manager).
  - AC: items marked secret by password managers (Mac `org.nspasteboard.ConcealedType`/`TransientType`/`AutoGeneratedType`; Windows `ExcludeClipboardContentFromMonitorProcessing`, `CanIncludeInClipboardHistory`=0, `Clipboard Viewer Ignore`) are never saved (moved from M1.6, PM 2026-11-03).
  - AC: the user can delete one item (with Undo) and clear all history (moved from M1.8, PM 2026-11-03).
  - AC: if the keychain cannot be reached, history is kept in memory only with a warning and is never written unencrypted (PM 2026-11-03).
  - Design: `docs/design/clipboard-history.md`, ADR 0002, UI spec `docs/ui/clipboard-history.md`, deck `docs/slides/clipboard-history.html` (approved 2026-11-03).
  - Brief note: save data safely on every exit path (tray Quit, Cmd+Q, Dock Quit, Windows logoff/WM_ENDSESSION), not only Dart's onQuit (reviewer note, 2026-11-03).
- [x] **M1.3 History picker and paste** — large (OS permissions, UI).
  - Done: ADR 0003 — direct notarised Mac download, App Sandbox on, PostEvent only (PM 2026-11-04).
  - Design: `docs/design/history-picker.md`, UI spec `docs/ui/history-picker.md`, deck `docs/slides/history-picker.html` (approved 2026-11-04).
  - AC: a global shortcut (default Cmd+Shift+V / Ctrl+Shift+V, changeable) opens a picker over the current app.
  - AC: type to search; arrow keys and Enter paste the item into the app that was in focus; Esc closes.
  - AC: the picker works with keyboard only and with a screen reader (VoiceOver, Narrator).
  - AC: if the Mac Accessibility permission is missing, the app explains why it is needed and how to grant it.
  - AC: Kusunga posts the paste keystroke only after confirming the app that had focus is in front again (up to 500 ms); otherwise, and for Windows admin windows, it copies the item and says "press ⌘V / Ctrl+V".
  - AC: after pasting, the pasted item stays on the clipboard (PM 2026-11-04).
  - AC: a shortcut taken by another app is reported where the OS reports it (Windows `RegisterHotKey` fails); on Mac the OS lets two apps share a shortcut and does not tell Kusunga, so this is a known limitation; the user can always choose another (PM 2026-11-04).
- [x] **M1.4 Saved snippets** — large (new data store, personal data).
  - AC: create, edit, delete and reorder snippets with a name, content and type (phone, email, link, address, other).
  - AC: snippets show in the picker in their own tab, and pinning a history item turns it into a snippet.
  - AC: snippets are never removed by the history limit.
  - Design: `docs/design/saved-snippets.md`, UI spec `docs/ui/saved-snippets.md`, deck `docs/slides/saved-snippets.html` (approved 2026-11-04).
- [x] **M1.5 Typed shortcuts** — large (keyboard monitoring, trust boundary).
  - AC: each snippet can have a shortcut such as `;email`; typing it in any app replaces it with the snippet.
  - AC: shortcuts do not fire in password fields or in apps on the ignore list.
  - AC: a single switch turns typed shortcuts off.
  - Design: `docs/design/typed-shortcuts.md`, ADR 0004, UI spec `docs/ui/typed-shortcuts.md`, deck `docs/slides/typed-shortcuts.html` (approved 2026-11-08).
- [x] **M1.6 Sensitive-content protection** — large (personal data).
  - (Secret-marker skip moved to M1.2.)
  - AC: an app ignore list (preset with common password managers) stops capture from those apps. (Banking apps moved to a Later line, PM 2026-11-10, D2.)
  - AC: "Pause history" for 15 min / 1 h / until resumed, from the tray/menu bar.
  - Design: `docs/design/sensitive-content.md`, ADR 0005 (accepted 2026-11-10), UI spec `docs/ui/sensitive-content.md`, deck `docs/slides/sensitive-content.html` (approved 2026-11-10).
- [x] **M1.7 Settings and expiry** — large (resized by lead 2026-11-10: changes how long personal data is kept; login items on two OSes).
  - Design: `docs/design/settings-and-expiry.md`, UI spec `docs/ui/settings-and-expiry.md`, deck `docs/slides/settings-and-expiry.html` (approved 2026-11-11: D1 A, D2 A, D3 B, D4 B, D5 A).
  - AC: history limit, auto-delete after a set time (never / 1 day / 7 days / 30 days), shortcut, launch at login, ignore list.
  - AC: the most private choice is the default where there is one (e.g. launch at login off until the user turns it on).
- [x] **M1.8 Your data: export and delete** — large (resized by lead 2026-11-12: export moves personal data out of the encrypted file; import reads an untrusted file; Delete everything removes the key).
  - Design: `docs/design/your-data.md`, UI spec `docs/ui/your-data.md`, deck `docs/slides/your-data.html` (approved 2026-11-12: D1 A, D2 A, D3 A, D4 A, D5 A, D6 A).
  - AC: export snippets (and optionally history) as a JSON file; import the same file.
  - AC: "Delete all history" and "Delete everything" remove all stored data and the keychain key.
- [x] **Licence (GPL-3.0)** — small (no code; one licence file and notices).
  - AC: a `LICENSE` file with the unchanged GPL-3.0 text from gnu.org at the repo root; `README` (or a new short README) says Kusunga is licensed under the GNU General Public License, version 3 only (SPDX: GPL-3.0-only; R5, PM 2026-11-19), with no "or later" wording, with "Copyright (C) 2026 William Nasoni"; every direct dependency's licence is listed and confirmed compatible with GPL-3.0 (reviewer).
  - Decision: D8 (PM, 2026-11-18); R5 GPL-3.0-only (PM, 2026-11-19).
- [x] **Windows CI green** — large (spans many test modules; may touch Delete everything on Windows).
  - Design: `docs/design/windows-ci-green.md`, deck `docs/slides/windows-ci-green.html` (approved 2026-11-19: W1 A tests only, W2 A fix the export over a dangling link here, W3 A single instance in M1.9d).
  - AC: the CI windows job passes: check.ps1 with 0 failures, and `flutter build windows` succeeds.
  - AC: the CI macos job passes, with no test that fails only from CI timing.
  - AC: any product bug found on Windows (for example files still open when Delete everything deletes them) is fixed with a test that fails without the fix, or raised to the PM.
  - AC: verified on a pushed branch with a pull request, so CI runs on Windows before the merge (PM, 2026-11-19: "Yes, branch and PR").
- [ ] **M1.9 Signed installers and first beta** — large (release).
  - Design: `docs/design/signed-installers-and-beta.md`, ADR 0006 and 0007 (accepted), UI spec `docs/ui/about-and-licences.md`, deck `docs/slides/signed-installers-and-beta.html` (approved 2026-11-19: D1 A Store + SignPath fall-back, D2 A pinned prebuilt, D3 A Apple silicon only, D4 A 5–20 testers on GitHub Releases, D5 A 0.9.0, D6 A script on the PM's Mac, D7 A email; open: lawful basis and retention for tester data).
  - AC: the app has an About / licences screen with the GPL notice (GPLv3 section 5(d)) and every third-party notice shipped in the binary, including SQLite3 Multiple Ciphers and SQLite (not collected in NOTICES.Z), before any build is given to anyone; and each shipped platform's sqlite3mc binary is checked to contain no extensionfunctions.c code (no licence text upstream; absent from the macOS arm64 binary, 2026-11-19) — owner developer (moved from Later, reviewer note on the licence item, 2026-11-19).
  - AC: a notarised Mac build and a signed Windows installer install and launch without OS security warnings.
  - AC: only one Kusunga runs at a time on Windows; starting a second copy brings the running one forward instead (part d; PM 2026-11-19, W3).
  - AC: Hardened Runtime enabled for the macOS build (notarisation needs it).
  - AC: the Mac history key moves from the login keychain to the data-protection keychain, with a key move (read old item, write new, delete old) so no user's history is moved aside; must be done before the first external beta (PM decision 2026-11-03).
  - AC: release notes and a rollback plan exist; the PM approves the release.
  - AC: a short DPIA is written in `docs/design/dpia.md` and the PM signs it off before the beta; it covers typed-shortcut keystroke watching (M1.5 D6, PM 2026-11-08).
  - M1.9a (About section and licences page) merged to main 2026-11-23 (PR 10, merge commit c2bc618); all gates passed, PM approved the merge ("Yes, merge when green").
  - M1.9b (Mac release build: Apple silicon only, Hardened Runtime, release guards) merged to main 2026-11-22; its launch check is in M1.9e.
  - M1.9f: DPIA drafted 2026-11-19 (lead); waiting for the PM's decisions in its section 7 and sign-off.
  - AC: the app's licence page includes the SQLite3 Multiple Ciphers MIT notice (reviewer note, 2026-11-03).
  - AC: profile and release macOS builds succeed on the current macOS (Flutter 3.44.6 fails on macOS 27: the new `lipo` takes one architecture per `-verify_arch`; workaround `ARCHS = arm64` or a Flutter update), and the built architectures are stated (developer note, 2026-11-05).
  - AC: the minimum macOS (12.0, forced by Xcode 27.2 in M1.3) is stated in ADR 0003 or the README and in the release notes (reviewer note C7, 2026-11-04).
  - AC: the release pipeline fails if the shipped Mac binary contains `KusungaAcceptSyntheticKeys` (`strings … | grep -c` is 0), and a guard checks `Local.xcconfig.example` sets no Swift compilation conditions — owner developer, due with M1.9, before the first beta (reviewer note N-R1, 2026-11-09).
  - AC: the release script runs `tool/mac_release_guards.sh xcconfig` on the real `Local.xcconfig` too (it is included for every configuration and can override ARCHS and Hardened Runtime), checks `lipo -archs` is arm64 and the codesign flags include `runtime` on the shipped binary, runs the `binary` guard on a Debug build as a positive control expecting exit 1, and passes the guard absolute or `./` paths (reviewer notes, M1.9b review, 2026-11-22).
  - AC: QA launches the Developer ID-signed Release build (Hardened Runtime on) and checks it starts, captures a copy and opens the picker; done in M1.9e, because Release builds ignore the test profile (PM 2026-11-22: "Do it on signed build").
  - AC: the release script passes `--dart-define=KUSUNGA_VERSION` and `KUSUNGA_BUILD` taken from the release tag, and fails if they are missing or differ from the tag, so no release shows "version unknown" or links the wrong source (reviewer note R5, M1.9a review, 2026-11-21).
  - Before start: decide whether to build sqlite3mc from source instead of the SHA-256-pinned prebuilt download (reviewer note, 2026-11-03). Decided 2026-11-19: keep the pinned prebuilt (D2 A).

- [ ] **M1.10 Dependency updates** — large (the sqlite3 update changes the bundled SQLite3 Multiple Ciphers 2.5.0 → 2.7.1). Split into M1.10a and M1.10b, in that order (PM 2026-11-24: "Flutter first, then pkgs"): the latest versions need Flutter >=3.50. Starts after M1.9a merges (PM 2026-11-23: "Close, plan one item"). Replaces Dependabot PRs 6, 7 and 8, closed 2026-11-23.
  - [x] M1.10a Flutter 3.50.1 — large (SDK change for the whole app; new ADR superseding the version in ADR 0001). Design note, ADR and deck approved by the PM before the developer starts; the PM approves the SDK install.
    - AC: the app builds, `./tool/check.sh` and `.\tool\check.ps1` pass, and both CI jobs pass on Flutter 3.50.1, with every Flutter/Dart version pin (CI, CLAUDE.md, ADR, docs) changed together.
    - AC: no package version changes except those 3.50.1 forces; existing history and snippets open unchanged.
    - AC: QA runs the main flows on Mac (and Windows through CI) in the qa profile.
    - Merged to main 2026-11-24 (PR 11, merge commit 58548e4); all gates passed, PM approved the merge ("Yes, merge"). Done.
  - M1.10b and M1.10c follow `docs/design/package-updates.md` and ADR 0009, approved by the PM 2026-11-24 ("Approve, all A": G1 A split into two items, each with its own pull request; G2 A native API). Never sqlite3 3.7.0–3.8.x (they carry SQLite3 Multiple Ciphers 2.6.x with a ChaCha20 counter bug).
  - [x] M1.10b sqlite3 3.9.2 — large (changes the library that encrypts the history database). Branch `chore/sqlite3-3-9`.
    - AC: sqlite3 3.5.2 → 3.9.2 (bundled SQLite3 Multiple Ciphers 2.5.0 → 2.7.1, SQLite 3.53.4 → 3.54.1); no other package changes except those it forces; no `lib/` change unless a breaking change needs one.
    - AC: the encrypted database still opens with the existing key: the frozen v3 and v6 fixtures open on the new library, a wrong key still fails, and QA opens the qa profile written by the earlier build; QA also opens a database written by the new build with the previous build (rollback).
    - AC: the 4 sqlite3mc SHA-256 values, the version text and the licence notices (texts, `docs/licences.md`) match the new bundled library; `tool/check_sqlite3mc.sh` passes.
    - AC: `./tool/check.sh` and `.\tool\check.ps1` pass with no new analyzer ignores; both CI jobs pass; developer, tester, reviewer and QA gates as usual.
    - Merged to main 2026-11-24 (PR 12, merge commit 6e9fcf2); bundled SQLite3 Multiple Ciphers is 2.7.1. Windows CI green; macOS CI not run (GitHub runner capacity), merged on a PM risk acceptance ("Merge", docs/status.md 2026-11-24; review: the next macOS CI run on main must pass). Done.
  - [ ] M1.10c window_manager 0.7.1 and tray_manager 0.9.1 on the native API — large (two native integrations on both platforms; ADR 0009). Branch `chore/window-tray-nativeapi`; starts after M1.10b merges.
    - AC: window_manager 0.5.2 → 0.7.1 and tray_manager 0.5.3 → 0.9.1, used through the native API only (no `legacy.dart`, no analyzer ignores); the two port files stay the only code that touches them.
    - AC: the tray port has an injectable backend; no test calls the real plugin.
    - AC: tray icon, tooltip, menu and submenu, left and right click, window show/hide/focus, close-to-hide, minimum size, the picker, hotkey, Dock reopen and Cmd+Q flush work as today on Mac (QA) and Windows (CI build and tests); a hidden Windows start still gets its window.
    - AC: the licence page and `docs/licences.md` list every new package that ships (nativeapi, nativeapi_flutter, cnativeapi, process); the Mac release guards (`tool/mac_release_guards.sh`) pass with the new native asset signed.
    - AC: both CI jobs pass; developer, tester, reviewer and QA gates as usual.

## M2 — Secure vault (bank details, IDs)

Needs its own design note, privacy section and deck before it starts.

- [ ] Vault for sensitive snippets: locked by Touch ID / Windows Hello, masked in the UI, never in history.
- [ ] Pasting a vault item marks it concealed and clears the clipboard after 30 seconds (setting).
- [ ] No card numbers or bank details ever leave the device in M2.

## M3 — Encrypted sync between devices

Needs its own design note, privacy section and deck. Decisions D6 and D7 first.

- [ ] Pair devices with a code; end-to-end encrypted; no account.
- [ ] Sync snippets and history; vault items sync only if the user turns it on.

## M4 — Mobile (iOS + Android)

Needs its own design note and deck. Mobile cannot record clipboard history in the background (iOS and Android rules).

- [ ] Snippets keyboard (iOS keyboard that does not need Full Access; Android keyboard).
- [ ] Save to Kusunga from the share sheet.
- [ ] History synced from desktop (after M3).

## Later

- Universal (Intel + Apple silicon) Mac build — Apple silicon only is now a PM product choice (D3 A, kept by F3 A on 2026-11-24): there is no Intel Mac to test on. The macOS 27 lipo failure that D3 A also avoided is fixed in Flutter 3.47.0 and later, so the toolchain no longer blocks it. Intel Macs on macOS 26 or older get no build — trigger: ≥ 1 tester or user asks for an Intel build — noted 2026-11-22 by reviewer (M1.9b review D1) — trigger updated 2026-11-24 by lead (M1.10a, F3 A) — why updated 2026-11-24 by developer (M1.10a review R5)
- Export save name typed with `.json` becomes `name.json.json` (the Mac save panel's name field already ends in `.json`; QA, Windows CI green, 2026-11-22) — small polish, the file still exports correctly — trigger: ≥ 2 beta reports of a doubled `.json`, or the next change to the export dialog — noted 2026-11-22 by lead (PM chose Later)
- Lost or garbled log lines when two Kusunga processes write the diagnostic log at the same instant (BUG-L5) — dart:io file locks are per process; a fix needs native append on Mac and Windows — trigger: ≥ 1 support case where a needed log line is missing or garbled, or the next change to the log writer — noted 2026-11-06 by lead (PM chose to skip)
  - Garble rate note (developer, 2026-11-19, Windows CI green): with two isolates writing 3,000 lines each and rotating every 20,000 bytes, a loaded CI Mac kept 501 whole lines of 591 (85%; CI run 44550682517); locally 98–100%. The rate depends on CPU load, so test/log/file_error_log_handle_test.dart no longer has a 90% floor: it checks that the log kept lines and that each writer's whole lines stay in order (no per-writer floor: when one writer finishes before the other starts, rotation pushes all its lines out, BUG-T1, 2026-11-21).
- End in a long History list is slow (about 4.8 s over 5,000 items in a profile build) because rows are 1–2 lines tall and every row on the way is laid out — fix: one fixed row height for History, as Snippets has — trigger: ≥ 3 beta reports of a slow End or Home, or > 10% of beta users set Keep above 1,000 — noted 2026-11-05 by lead (PM chose to defer)
- Images and files in history — not needed for the core text use case — trigger: > 30% of beta users ask for it in feedback, or > 20 requests — noted 2026-11-03 by lead
- Linux desktop — small share of users — trigger: > 100 requests or > 5% of website visits from Linux — noted 2026-11-03 by lead
- Opt-in crash reports — not needed while the beta is small — trigger: > 200 active beta users — noted 2026-11-03 by lead
- Lock Kusunga with Touch ID / Windows Hello — protects history at an unlocked computer — trigger: > 10 beta users ask, or the M2 vault ships — noted 2026-11-03 by lead
- Rich text in history (keep formatting) — plain text covers the main use — trigger: > 20 requests — noted 2026-11-03 by lead
- Hide picker previews while the screen is shared or recorded — trigger: ≥ 5 beta users ask, or the M2 vault ships — noted 2026-11-04 by lead
- Mac App Store build — App Review risk for posting ⌘V (ADR 0003) — trigger: ≥ 50 requests for an App Store version, or > 20% of website visitors leave at the download step — noted 2026-11-04 by lead
- Typo-tolerant picker search — trigger: ≥ 10 beta users report "can't find" in feedback — noted 2026-11-04 by lead
- Sharing snippets with a team — not part of the personal use case — trigger: > 20 requests from teams — noted 2026-11-03 by lead
- Refresh only the changed rows of the history list — the list reloads all rows (up to 2,000 characters each) after every copy, which is fine for 200 items — trigger: the list takes longer than 100 ms to refresh with 5,000 items, or idle CPU above 1% while copying — noted 2026-11-03 by developer
- Windows tray "Open picker" pastes into the previous window — the tray click itself takes focus, so Kusunga can't know which window had it; copy-only is safe — trigger: ≥ 5 beta reports about it — noted 2026-11-04 by developer
- Unicode-aware picker search (ß/ss, composed vs decomposed accents) — substring search with simple case folding covers most text — trigger: ≥ 3 beta reports of not finding accented or ß text — noted 2026-11-04 by lead
- Picker shortcut pressed within 120 ms of clicking away is ignored, and a click within 1 s of the target app quitting needs one extra click — nothing is lost or pasted — trigger: ≥ 3 beta reports, or the next change to the picker's dismiss logic — noted 2026-11-04 by lead (reviewer C1, N2)
- Picker shortcut pressed straight after clicking from Kusunga's main window into another app (QA M1.4 session 3, under 1 s) can open with no paste target, because macOS has not yet reported the new front app: Enter only copies and shows the copy-only toast (`pasteTargetGone`); nothing is lost — fix by waiting up to ~150 ms for the app-activated notification when the front app is still Kusunga — trigger: ≥ 3 beta reports, or the next change to the picker's open or dismiss logic — noted 2026-11-05 by developer
- Picker test tidy-ups: the fake scheduler honours the 0.12 s delay (N1), remove the unused targetAlive parameter (N3), a source guard that runPaste uses the real permissionMask, and the signing-id guard also checks the local id outside macos/ios/tool/.github — trigger: the next change to these files or M1.9 start, whichever is first — noted 2026-11-04 by lead (reviewer notes)
- Snippet placeholders ({date}, cursor position) — not needed for fixed text like a phone number — trigger: ≥ 10 beta requests — noted 2026-11-04 by lead
- Snippet folders or tags — a flat list is enough at a few dozen snippets — trigger: median beta user has > 50 snippets, or ≥ 10 requests — noted 2026-11-04 by lead
- Paste counts and "most used" snippet order — no use until the list is long — trigger: median beta user has > 30 snippets — noted 2026-11-04 by lead
- Snippet editor: lay out very long content lazily (today the whole text is laid out, so pasting one unbroken 1 MiB line can take seconds) — fixed text like a phone number is a few bytes — trigger: pasting 100 KB into the editor takes > 1 s on the QA Mac, or ≥ 3 beta reports of a slow editor — noted 2026-11-04 by developer
- Undo a typed-shortcut replacement with Backspace straight after it — not needed to paste fixed text — trigger: ≥ 10 beta requests, or ≥ 5 reports of an unwanted replacement — noted 2026-11-08 by lead
- Per-app typed-shortcut sets — one global set covers personal use — trigger: ≥ 10 beta requests — noted 2026-11-08 by lead
- Typed shortcuts with input methods (Chinese, Japanese, Korean) and dead keys — shortcuts are usually ASCII such as ;email — trigger: ≥ 5 beta reports of a shortcut that won't fire — noted 2026-11-08 by lead
- Typed shortcuts in Windows apps running as administrator (needs an elevated helper) — rare, and a large security change — trigger: ≥ 5 beta reports — noted 2026-11-08 by lead
- Typed shortcuts from on-screen keyboards and remote-desktop tools — ignored for safety (M1.5 D5) — trigger: ≥ 5 beta reports from such users — noted 2026-11-08 by lead
- Windows typed-shortcut skip codes (shortcutSkipped*) and the hook's error number in the log — the Windows runner has no native log; Dart logs fired, cancelled and hookFailed only — trigger: the first Windows QA run of M1.5, or ≥ 1 Windows support case about a shortcut that won't fire — noted 2026-11-08 by developer
- A typed shortcut that sits inside another one, not at its start (`;em` inside `x;emy`) — the approved rule (D1) checks only "the start of"; the inner one fires first — trigger: ≥ 3 beta reports of a shortcut firing inside another — noted 2026-11-08 by developer
- Undo after removing an ignored app puts it back at the end of the list, not in its old place — the table keeps no order column — trigger: ≥ 3 beta reports — noted 2026-11-08 by developer
- Import of an export bigger than 20 MB (history near 5,000 long items) — export has no cap but import refuses files over 20 MB, so such a file can't come back; streaming or chunked import would lift it — trigger: ≥ 3 beta reports of "This file can't be imported" for a Kusunga export, or any export over 20 MB seen in QA — noted 2026-11-12 by developer
- Emoji, combining marks and decomposed accents in typed shortcuts — Mac matches canonically equal text and deletes user-visible characters; Windows matches exact code points and deletes code points (";👍🏽": Mac 2, Windows 3), so Windows may delete text before the shortcut; a shortcut may start with a combining mark (tester notes N1-N3, PM kept the approved rules 2026-11-08) — trigger: the first Windows QA run of M1.5, or ≥ 1 report of a shortcut deleting text it should not — noted 2026-11-08 by lead
- App icons in the Windows "Add app…" list of typed shortcuts — Windows shows names only; icon extraction is Windows-only code that can't be run here (PM chose names only 2026-11-08) — trigger: ≥ 5 beta requests for icons on Windows — noted 2026-11-08 by lead
- Restore formatted copies (HTML, RTF, files, images) after a typed shortcut, not only plain text — the approved design leaves the snippet on the clipboard when the previous copy held anything but text, so most browser and rich-editor copies are not put back (PM kept the design 2026-11-09) — trigger: ≥ 5 beta reports of losing a formatted copy after a shortcut — noted 2026-11-09 by lead
- Banking app presets for the ignore list — very few desktop banking apps exist in the UK and EU, and their ids can't be verified here — trigger: ≥ 3 beta requests naming a banking app — noted 2026-11-10 by lead
- Ignore by website or browser tab — needs browser extensions or Accessibility access, which ADR 0003 rules out — trigger: ≥ 10 beta requests — noted 2026-11-10 by lead
- Detect card numbers, IBANs or passwords by content and skip or mask them — risk of false positives; the M2 vault covers bank details — trigger: ≥ 5 beta reports of a secret kept in history — noted 2026-11-10 by lead
- "Copied from <app>" label on history items — needs the source app stored per item, which ADR 0005 avoids — trigger: ≥ 10 beta requests — noted 2026-11-10 by lead
- Separate ignore lists for history and typed shortcuts — one shared list chosen (M1.6 D1) — trigger: ≥ 3 beta requests — noted 2026-11-10 by lead
- Safari-extension companion apps in the ignore-list presets (LastPass for Safari `com.lastpass.lastpassforsafari`, NordPass `com.nordpass.safari.app.password.manager`, Proton Pass for Safari `me.proton.pass.catalyst`, Keeper `com.keepersecurity.safari.keeperfill`) — verified on the App Store but copies rarely come from these container apps; the extensions copy from the browser, which secret markers and Pause cover — trigger: ≥ 3 beta reports of a copy from one of them kept in history — noted 2026-11-10 by developer
- Windows ignore-list match by MSIX package family for Keeper and Proton Pass — their current Windows builds are MSIX packages whose running exe name could not be confirmed (presets use the older `keeperpasswordmanager.exe` and `protonpass.exe`) — trigger: the first Windows QA run of M1.6 shows a copy from either app kept, or ≥ 1 beta report of it — noted 2026-11-10 by developer
- A native wake-from-sleep hook for the pause UI — the banner, tray tooltip and menu refresh on a 15 s Dart tick (which resumes on wake) and when Kusunga becomes active; capture itself is exact because native code checks the wall clock on every copy — trigger: QA measures the banner or tooltip showing an ended pause more than 15 s after wake — noted 2026-11-10 by developer
- Auto-delete after 1 hour — Pause covers short private moments — trigger: ≥ 5 beta requests — noted 2026-11-10 by lead
- Auto-delete per app — one global time covers personal use — trigger: ≥ 5 beta requests — noted 2026-11-10 by lead
- Password-protected export — plain JSON matches the plan and the warning covers the risk — trigger: ≥ 5 beta requests — noted 2026-11-12 by lead
- Import from other clipboard apps (Paste, Maccy, Ditto, Windows clipboard history) — each needs its own format reader — trigger: ≥ 10 beta requests naming one app — noted 2026-11-12 by lead
- Export temp file made and opened with no gap at all against a link swapped in (BUG-C1 residual) — Kusunga checks that nothing is at the temp name before the exclusive create, and opens the temp name only if it is a plain file and checks again once open, but dart:io has no write open without create and no O_NOFOLLOW, so a link swapped in (by someone who can already write to the export folder and has listed the random name) could still make an empty file where it points in two gaps: between the plain-file check and the open (every OS), and on Windows also between the nothing-there check and the exclusive create, because Windows' exclusive create (CREATE_NEW) follows a link, so the empty file is made before the write's own checks run; closing them needs native create and open (O_NOFOLLOW on Mac, FILE_FLAG_OPEN_REPARSE_POINT on Windows) — trigger: the pinned Dart SDK gains such an open mode, or ≥ 1 report of a stray empty file next to an export — noted 2026-11-21 by developer
- Windows paste trace in release builds (a setting, or always on) — the W7 trace (`pasteTrace…` codes, numbers only) is sent and logged in debug builds only, 16 to 18 trace lines for a pick that pasted — trigger: ≥ 1 report from a release build of a Windows pick that does not paste, or the first Windows beta build — noted 2026-12-06 by developer (M1.10c, W7)
- Windows typed-shortcut paste sends Ctrl+V the way the picker now does (scan codes, `SendInput`'s answer read, owed key-ups sent) — it still sends virtual keys only and does not read the answer — trigger: ≥ 1 report of a Windows typed shortcut that deletes the shortcut but pastes nothing, or the next change to `typed_shortcut_bridge.cpp`'s `SendPaste` — noted 2026-12-06 by developer (M1.10c, W7)
- Windows picker scan codes from the target's keyboard layout (`MapVirtualKeyExW` with the target thread's `GetKeyboardLayout`), not Kusunga's — the two differ only when the user gives apps different layouts — trigger: ≥ 1 report of a wrong or missing paste on Windows with more than one keyboard layout — noted 2026-12-06 by developer (M1.10c, W7)
- Windows picker: retry, or carry over to the next pick, key-ups Windows refused after it took only part of Ctrl+V — today one release call is made, so a refused one leaves Ctrl down until the user presses it; a short retry helps only while the block is brief — trigger: ≥ 1 Windows trace with `pasteTraceSent 1` or `pasteTraceSent 3`, or ≥ 1 report of Ctrl stuck after a pick — noted 2026-12-06 by developer (M1.10c, W7 tester design gap)
