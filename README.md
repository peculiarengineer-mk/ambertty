# AmberTTY

Native post-quantum SSH, VNC, and AI Agent cockpit for iPhone, iPad, and Mac.

Built in Swift and SwiftUI for iOS 18+, iPadOS, and Mac Catalyst—designed for calm, fast control over remote machines, home-lab servers, cloud droplets, and persistent remote coding agents with zero telemetry.

## Highlights

- **Security & Cryptography**
  - Post-quantum hybrid key exchange (`mlkem768x25519`) powered by OpenSSL 3 + libssh2
  - Hardware-backed Secure Enclave P-256 and Ed25519 keys with 1-tap `ssh-copy-id` key installation
  - ProxyJump bastions, TOFU host-key verification, Face ID lock, and App Switcher privacy veil
  - Optional encrypted iCloud sync with zero telemetry or analytics
- **Calm AI Agent Cockpit**
  - Persistent remote `tmux` sessions for Claude Code, Antigravity (`agy`), Codex, Aider, OpenCode, and custom CLI presets
  - Calm grouped Agents Inbox with live status classification and borderless Markdown & table rendering
  - Interactive single/multi-select questions and TUI picker controls, live CLI model discovery, voice dictation, and `@` file mentions
  - Git worktree launch & cleanup plus the Artifacts Inspector (unified diffs, inline diff comments sent back to the agent, commit/push, 1-tap GitHub PRs, and `-L` dev-server preview)
- **Calm SSH Terminal & Tools**
  - Floating dual-pill mobile key dock, `⌘F` scrollback search, command snippets, and split panes on iPad and Mac
  - SFTP file browser, local `-L` port forwarding, and LAN Bonjour (`_ssh._tcp` / `_rfb._tcp`) discovery
  - Zero-install Server Pulse dashboard (CPU, RAM, Disk, open ports, and Docker containers)
- **VNC Remote Desktop**
  - Direct and SSH-tunneled VNC with RFB `ExtendedDesktopSize` display matching and multi-touch trackpad gestures
- **Cloud & Apple Ecosystem**
  - DigitalOcean Droplets and Cloudflare DNS & Zero Trust Tunnels
  - Global `⌘K` Quick Switcher, Dynamic Island Live Activities, Home & Lock Screen Widgets, and Siri / Shortcuts (`AppIntents`)

## Tech Stack

- **UI & Platform:** Swift 6, SwiftUI, SwiftData, iOS 18+ / iPadOS / Mac Catalyst
- **Terminal:** [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm)
- **SSH & SFTP:** libssh2 + OpenSSL 3 (`mlkem768x25519` hybrid post-quantum KEX), packaged as `CLibSSH2.xcframework`
- **Modular Swift Packages:**
  - `Packages/SSHKit` — SSH transport, key management, port forwarding, SFTP, and remote command helpers
  - `Packages/VNCKit` — RFB / VNC client and display sizing
  - `Packages/Store` — SwiftData models, Keychain/iCloud persistence, agent inbox classification, and cloud API clients
  - `Packages/TermUI` — shared design tokens and terminal UI components

## Building from Source

1. Build the vendored OpenSSL 3 + libssh2 XCFramework (requires Xcode and `cmake`):
   ```bash
   ./scripts/build-libssh2.sh
   ```
2. Open `TermApp.xcodeproj` in Xcode and build the `TermApp` scheme for iOS Simulator, iOS device, or Mac Catalyst.
3. Run tests from the command line:
   ```bash
   ./scripts/test.sh TermApp
   ./scripts/test.sh Store
   ```

## License & Policies

- Licensed under **GPLv3** — see [`LICENSE`](LICENSE)
- Privacy Policy: [`PRIVACY.md`](PRIVACY.md)
- Terms of Use: [`TERMS.md`](TERMS.md)
- Support: [`SUPPORT.md`](SUPPORT.md)
