# Plumeau

A free cleanup app for macOS 14 and later, with a window and a terminal command.
The interface is in French. *Plumeau* means feather duster.

- **Nettoyage**: app caches, logs older than a week, developer build files
- **Gros fichiers**, **Doublons**: large files, and files with identical content, compared byte by byte
- **Traces de navigation**: history and cookies of Safari, Chrome, Edge, Brave, Vivaldi, Arc and Firefox
- **Applis**, **Mises à jour**: uninstall an app with its leftovers, look for new versions
- **Carte du disque**, **Optimisation**, **Sécurité**: disk usage, launch agents, state of the Mac's protections

Plumeau is not an antivirus. It shows whether FileVault, SIP, Gatekeeper, the firewall
and a [Wazuh](https://wazuh.com) agent are on.

> Early version, tested on few Macs. Keep a backup, and read the list before you confirm.

## What it does with your files

- Plumeau deletes nothing, with the one exception below. Everything goes to the Trash, which you empty yourself in the Finder.
- The history screen puts an item back, as long as the Trash has not been emptied.
- One guard, `PathGuard`, refuses whatever is not explicitly allowed: symbolic links, Apple's own items,
  keychains, Mail, Photos, iCloud, OneDrive, `.ssh`, other volumes, other users' files.
- Each item is checked again right before it moves. If it was replaced, or if its app is open, it stays.
- Every operation is written to `~/Library/Application Support/Plumeau/journal.jsonl` first. No journal, no removal.
- Safari's files are visible only once you give Plumeau Full Disk Access. Its bookmarks, reading list and passwords stay out of reach.
- It asks for administrator rights in one case only: the Sophos ransomware cache, `/Library/Caches/com.sophos.cg`, which
  can grow to hundreds of gigabytes. Plumeau measures it, then empties it for good if you confirm, following
  [Sophos's own instructions](https://support.home.sophos.com/hc/en-us/articles/360000129706-Sophos-Home-Known-Issues).
  macOS asks for the password; Plumeau never sees it. If Sophos protects the folder, Plumeau stops.
- The activity screen can stop a process after you confirm. It refuses what the session needs, security tools, and
  anything that belongs to macOS or to another account.
- The network screen reads speeds, ports and Wi-Fi details on the Mac itself. While it is open, it also pings your
  router and `1.1.1.1` to measure latency. macOS shares the Wi-Fi name only with apps allowed to use location;
  Plumeau asks if you click, and never reads your position.
- Otherwise, it uses the network for two things. Once a day it asks GitHub whether a newer Plumeau exists, which you can turn
  off. When you look for app updates, Apple's App Store lookup gets the identifiers of your App Store apps, and
  each other app's own update feed is read.
- A Plumeau update is installed only when you click. The archive must come from this repository's releases and
  match the SHA-256 that GitHub publishes, otherwise nothing changes.

## Terminal

The command is in `Plumeau.app/Contents/Helpers/plumeau`. The Sécurité screen gives the line that installs it.

    plumeau aide                    # every command
    plumeau nettoyer                # shows what would go, moves nothing
    plumeau nettoyer --appliquer    # moves it to the Trash
    plumeau historique
    plumeau restaurer NUMERO

Exit codes: 0 success, 1 partial failure or security warning, 2 wrong usage.

## Build

The Command Line Tools are enough, Xcode is not needed.

    scripts/build-app.sh    # dist/Plumeau.app, universal, signed locally
    scripts/essai-mac.sh    # full cycle and screenshots on a fake home folder
    swift test              # engine tests; needs Xcode, or the `swift` Docker image on Linux

The app is not notarized by Apple, so macOS blocks a copy downloaded with a browser. Building it yourself avoids that.
Its signature is local too, so macOS asks for Full Disk Access again after each update.

To release: change `VERSION` on `main`. GitHub Actions tests, builds and publishes it.

## Install or update

    curl -fsSL https://raw.githubusercontent.com/JBelliriGenty/Plumeau/main/scripts/installer.sh | bash

It takes the latest release, or builds the code if none exists, and moves the previous app to the Trash.

## License

[MIT](LICENSE)
