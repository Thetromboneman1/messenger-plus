<div align="center">
  <img src="resources/logo.png" width="90" alt="Messenger Plus logo">
  <h1>Messenger Plus</h1>

  <p>
    <strong>The ultimate privacy and enhancement tweak for the Messenger iOS app.</strong><br>
    <em>Record calls, keep deleted and unsent messages, watch stories anonymously, reopen "view once" media, upload photos in HD, hide tabs and Meta surfaces, restyle the tab bar with real iOS 26 liquid glass, and more.</em>
  </p>

  <p>
    <a href="LICENSE"><img alt="License" src="https://img.shields.io/badge/License-GPLv3-blue.svg?style=flat-square"></a>
    <img alt="Platform" src="https://img.shields.io/badge/Platform-iOS%2015.1%2B-lightgrey.svg?style=flat-square">
    <a href="https://github.com/shajon-dev/Messenger-Plus/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/shajon-dev/Messenger-Plus?style=flat-square&label=Version&color=success"></a>
  </p>
</div>

---

## ✨ Features

<table>
  <thead>
    <tr>
      <th align="center">Category</th>
      <th align="center">Features</th>
    </tr>
  </thead>
  <tbody>
    <tr><td nowrap rowspan="3">🎨 <b>Appearance</b></td><td>Alternate app icons</td></tr>
    <tr><td>Tab bar material: real iOS 26 <b>Liquid Glass</b>, a <b>Black</b> look with a grey border, or Messenger's own (glass falls back to black below iOS 26)</td></tr>
    <tr><td><b>Custom fonts</b>: a custom font face and a text scale for the app</td></tr>
    <tr><td nowrap rowspan="2">💬 <b>Messages</b></td><td><b>Keep deleted and unsent messages</b>: keep the text and media the other person deletes or unsends, with a trash mark, clear and export; messages that arrive while the app is closed are captured from the notification service</td></tr>
    <tr><td><b>Edit history</b>: mark an edited message and open its versions as a tree with a word diff</td></tr>
    <tr><td nowrap rowspan="2">📞 <b>Calls</b></td><td><b>Call recording</b>: record voice and video calls with an in-call glass control; saved to a Photos album and exportable to Files</td></tr>
    <tr><td><b>In-app calls</b>: run answered calls in-app so recording can reach them</td></tr>
    <tr><td nowrap rowspan="4">🖼️ <b>Media</b></td><td>Always upload photos in <b>HD</b></td></tr>
    <tr><td><b>Unlimited View Once</b>: reopen "view once" photos and videos as often as you like</td></tr>
    <tr><td>Long-press any photo or video to save it to Photos, however it was sent</td></tr>
    <tr><td>Save the <b>original file</b> rather than the copy drawn on screen</td></tr>
    <tr><td nowrap rowspan="4">🔒 <b>Privacy</b></td><td><b>No screenshot detection</b>: never report a screenshot, in normal and disappearing-message chats</td></tr>
    <tr><td>Show <b>"view once" media and Instants</b> in screenshots and screen recordings</td></tr>
    <tr><td><b>Read chats anonymously</b>: open a thread without sending a read receipt</td></tr>
    <tr><td><b>Call confirmation</b>: a stray tap on the call buttons asks before it dials</td></tr>
    <tr><td nowrap rowspan="4">📖 <b>Stories</b></td><td><b>Watch anonymously</b>: view stories without sending a seen receipt</td></tr>
    <tr><td>Hide the reply bar in the story viewer</td></tr>
    <tr><td>Disable auto-advance, and loop story videos</td></tr>
    <tr><td>Mark a story as seen on demand, from an eye button in the viewer</td></tr>
    <tr><td nowrap rowspan="6">🧭 <b>Navigation</b></td><td>Hide the floating <b>Meta AI</b> button</td></tr>
    <tr><td>Hide the "Also from Meta" cross-promotion section in the menu</td></tr>
    <tr><td>Hide the <b>People</b> and <b>Notifications</b> tabs, with the remaining tabs re-spaced</td></tr>
    <tr><td>Hide the <b>People You May Know</b> strip from the chat list</td></tr>
    <tr><td>Hide the <b>Instants</b> entry points</td></tr>
    <tr><td>A Messenger Plus shortcut row in the menu that opens the settings</td></tr>
    <tr><td nowrap rowspan="2">🔗 <b>Links</b></td><td>Open external links in Safari instead of the in-app browser, with no leave prompt</td></tr>
    <tr><td>Facebook links reopen in the Facebook app</td></tr>
    <tr><td nowrap>🧹 <b>Cache</b></td><td>Scheduled automatic cache cleanup (every 12h, 24h, or off) and a manual sweep, run safely at startup</td></tr>
    <tr><td nowrap>👑 <b>Subscriber Features</b></td><td>Preview Meta's paid subscriber features without subscribing; off by default, behind a warning</td></tr>
    <tr><td nowrap>🔔 <b>Updates</b></td><td>In-app update checker with changelog and one-tap download, checked automatically on launch</td></tr>
    <tr><td nowrap rowspan="4">⚙️ <b>General</b></td><td>In-tweak UI language independent of the system, a welcome screen, and reset to defaults</td></tr>
    <tr><td>Search every setting from a field that floats over the list</td></tr>
    <tr><td><b>Notification diagnostics</b>: a page explaining why a push might arrive without its text, with a JSON export</td></tr>
    <tr><td>Keep the diagnostic log across app launches</td></tr>
  </tbody>
</table>

💡 **Dedicated Settings Page:** open the full-screen tweak settings by long-pressing the **Messenger wordmark** above the chat list, or by tapping the **Messenger Plus** row in the menu. Row titles adjust their font size and wrap cleanly across screen sizes and Display Zoom levels.

---

## 🚀 Installation

> [!IMPORTANT]
> **This repository publishes no `.ipa`.** An injected IPA contains Messenger's own
> application, which is not ours to distribute. Our releases carry only the `.deb`
> packages, which hold nothing but this project's own code. See
> [RELEASE-POLICY.md](.github/RELEASE-POLICY.md).

Pick whichever matches your device:

- **Jailbroken** - install the `.deb` for your packaging scheme (`rootless`,
  `rootfull` or `roothide`) from the **[Releases](../../releases)** section with
  Sileo, Zebra or `dpkg -i`. Nothing else is needed.
- **TrollStore** - grab the **TrollFools** zip from Releases (the tweak dylib and
  its resource bundle, with no Messenger code) and inject it into your own installed
  Messenger with TrollFools.
- **Sideloading (Feather, Ksign, AltStore, SideStore, ...)** - build an injected
  IPA with the GitHub Actions workflow below using a direct download link to your
  own decrypted Messenger IPA. It takes about fifteen minutes and needs no Mac.
- **On a Mac, from source** - see [Building from Source](#️-building-from-source--automated-injection).
  `python3 build.py` writes the injected IPA straight to `packages/`.

## ⚡ Build your own IPA with GitHub Actions

No Mac required. The **Build Messenger Plus (.ipa)** workflow builds the tweak from
source and injects it into a decrypted Messenger IPA from a direct download link you
provide, then publishes the result as a **draft** release on your fork. A draft is
visible only to you, which is the point: the IPA it holds is your own copy of
Messenger, so keep it that way and do not publish it.

> [!IMPORTANT]
> You must supply a direct download URL to your own **decrypted** Messenger `.ipa`.
> We cannot distribute one for legal reasons.

**First time only:**

1. **Fork** this repository (top-right **Fork** button).
2. On your fork, open the **Actions** tab and click **I understand my workflows, go ahead and enable them**.

**To build:**

1. If your fork is behind, click **Sync fork -> Update branch**.
2. Go to **Actions -> Build Messenger Plus (.ipa)**.
3. Click **Run workflow** on the right.
4. In the **Direct download URL to the decrypted Messenger IPA** field, paste the **direct download link** to your decrypted `.ipa` file (for example, upload it to [**filebin.net**](https://filebin.net) or any direct file host and copy the direct file link). A link to a *web page* instead of the direct file URL will fail validation.
5. Click **Run workflow** and wait for it to finish (about 10-15 min).
6. Download the IPA from your fork's **Releases** section. The release is created as
   a **draft**, so only you can see it: open it and download the assets. (If you
   don't see Releases, append `/releases` to your fork's URL, e.g.
   `github.com/<you>/Messenger-Plus/releases`.) Leave it as a draft; publishing an
   IPA is what this project does not do, and why.

The workflow reuses [`build.py`](build.py) in the cloud to inject the tweak and
custom app icons, all fakesigned for sideloading.

## 🛠️ Building from Source & Automated Injection

This project requires [Theos](https://theos.dev) to build. Ensure you have it installed and configured.

1. **Clone the repository** (including submodules):
   ```bash
   git clone --recursive https://github.com/shajon-dev/Messenger-Plus.git
   cd Messenger-Plus
   ```

2. **Set up the Python environment**:
   Create a virtual environment and install the required tools:
   ```bash
   python3 -m venv venv && source venv/bin/activate && pip install -r requirements.txt && pipx install --force https://github.com/asdfzxcvbn/pyzule-rw/archive/main.zip && pipx inject --force cyan lief
   ```

3. **Automated pipeline (`build.py`)**:
   - Run `python3 build.py` to build **every variant**, or narrow it with
     `--rootless` / `--rootfull` / `--roothide` / `--trollfools`. See
     `python3 build.py --help` for the full set of flags (`--ipa`, `--install`,
     `--ssh`, `--both`, `--clean`, ...).
   - To also produce an injected `.ipa`, place a decrypted Messenger `.ipa` at
     `test/com.facebook.Messenger.ipa` before running (optional: set
     `BUNDLE_ID=com.example.id` to install alongside the stock app; the tweak is
     bundle-id-agnostic).

   **What `build.py` does:**
   - Builds each variant into `packages/`:

     | Variant | Output |
     |---|---|
     | `rootless` | `Messenger-Plus-v<version>-rootless.deb` |
     | `rootfull` | `Messenger-Plus-v<version>-rootfull.deb` |
     | `roothide` | `Messenger-Plus-v<version>-roothide.deb` (jbroot-relative paths, arm64e) |
     | `trollfools` | `Messenger-Plus-v<version>-TrollFools.zip` (dylib + bundle) |

   - If a decrypted `.ipa` is present, injects the **rootless** build into it with
     `cyan` and writes `packages/Messenger-Plus-v<messenger-version>-rootless.ipa`.
     The same `cyan` run also:
     - merges any custom app icons (`msgplus_*.png` in `resources/logo/`) into
       `CFBundleAlternateIcons`, preserving Messenger's native icons;
     - fakesigns every injected binary for sideloading;
     - builds `MSGPNotifyBridge/src` and adds the resulting dylib to the app's
       `NotificationServiceExtension.appex` (see
       [below](#-notifications-on-sideloaded-builds)); skip it with
       `NSE_BRIDGE=0 python3 build.py`.


<details>
<summary><b>Code Editor Setup</b></summary>

Theos does not emit a compilation database by default, causing editors to fail at finding the iOS SDK. Generate one with [`bear`](https://github.com/rizsotto/Bear):

```bash
make compile-commands
```

This writes a per-machine `.clangd` (with your theos path and SDK baked in) and a `compile_commands.json`. Re-run it after adding new source files. Note: Logos `.xm` files cannot be fully parsed by clang, so `.clangd` suppresses false diagnostics while ensuring they compile correctly.

</details>

---

## 🔔 Notifications on sideloaded builds

Whether a sideloaded build delivers real notifications or just
*"You have a new notification"* depends on your signing certificate. `cyan` injects
into the main binary only, so a slim bridge dylib is added to Messenger's
`NotificationServiceExtension.appex` to expand each push into real text when the
certificate allows it. See **[SECURITY.md](SECURITY.md)** for account-safety notes.

---

## 🏗️ Project Architecture

```text
├── MSGPNotifyBridge     # Slim dylib injected into NotificationServiceExtension.appex (session bridge)
├── Localizations        # UI strings (Base / English; the generator can emit more languages)
├── resources            # Assets (app icons, SVGs, and the asset bundle)
│   ├── bundle           # Compiled UI images and tweak resources
│   ├── logo             # Custom app-icons drop folder for build.py injection
│   └── svg              # Source vector graphics
├── scripts              # doctor.py: typecheck, link, prefs, strings, lint, hook, dead-code and comment checks
├── src                  # Tweak source code
│   ├── Core             # Constructor, preferences, resources, logging/diagnostics, fishhook submodule
│   ├── Features         # All hooks & feature implementations:
│   │   ├── AppChrome     # Settings entry (wordmark long-press) and launch bootstrap
│   │   ├── AppIcons      # Alternate app-icon picker
│   │   ├── Cache         # Scheduled automatic cache cleaner and manual sweep
│   │   ├── Language      # In-tweak UI language override
│   │   ├── Links         # Open external links in Safari; Facebook links in the app
│   │   ├── Media         # HD upload, unlimited view-once, long-press save
│   │   ├── FacebookPlus # Preview paid subscriber features (client-side gate override)
│   │   ├── Onboarding    # Welcome screen controller
│   │   ├── Privacy       # Screenshot detection and screen-capture handling
│   │   ├── Stories       # Anonymous viewing, mark-as-seen, reply bar, auto-advance, loop
│   │   ├── TabBar        # Tab bar material (Liquid Glass / Black / Messenger's own) and tab hiding
│   │   ├── Universal     # Hide Meta AI and "Also from Meta", hide the native links setting, add the menu row
│   │   └── Update        # In-app update checker and update screen (GitHub Releases)
│   ├── PluginsInject    # Sideload compatibility layer (Keychain / App-Group rebinds)
│   ├── Settings         # Dedicated full-screen Messenger Plus settings UI
│   └── UI               # Shared UI components
│       ├── Alert        # The tweak's own confirmation card (centred text, side-by-side buttons)
│       ├── Sheet        # Detent & presentation controllers
│       └── Toast        # HUD / progress pills (app-logo toast)
└── test                 # Decrypted input IPA and signing certificates (local only)
```

**Resilient Hooking:** each hook verifies that its target class and selector exist
before it installs. If a Messenger update changes one class, only that single
feature degrades safely instead of crashing the whole tweak. The settings gesture
and the tab bar styling both account for the iOS 26 liquid-glass bar, so they keep
working across iOS versions.

---

## 🗺️ Credits

The project's provenance, third-party attributions, and credits are documented in
**[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)**. Contributions and suggestions
are welcome: open an issue or a pull request.

## 🔒 Security & Disclaimer

Please read **[SECURITY.md](SECURITY.md)** for the security policy, account-safety guidelines, and disclaimer of warranty and liability. Use Messenger Plus at your own risk.

## ⚖️ License

This project is open-source and distributed under the terms of the **[GNU General Public License v3.0 (GPL-3.0)](LICENSE)**.
Please refer to the `LICENSE` file for more details.

---
<p align="center">
  <b>Copyright &copy; 2026 S. SHAJON</b>
</p>
