# Activity

Activity is a personal monitor for Apple silicon Macs running macOS 13 or later. It uses Rust to sample and group processes and AppKit to display the live table. It keeps no history.

Unzip `Activity.zip`, move `Activity.app` to Applications and open it. This build has a local signature and is not notarized by Apple. If macOS blocks it, use **System Settings → Privacy & Security → Open Anyway** only if you trust this copy.

Click a column to sort, then click again to reverse the order. Expand **System & background** to see individual processes. Right-click an app to request a normal quit. Hiding or minimizing Activity pauses sampling. The red close button and ⌘Q both exit the app.

## Reading the table

- CPU measures the share of all cores. On an eight-core M1, one fully busy core is 12.5%.
- An app row includes helpers macOS associates with it. Memory shows the physical footprint of those processes. System & background also includes CPU and memory that macOS doesn't attribute to visible apps.
- Disk combines reads and writes. The header measures physical device traffic, so it can differ from the sum of the process counters.
- Network combines sent and received TCP and UDP traffic, including local connections. macOS can restrict which traffic and process details Activity sees. A dash means a reading isn't available yet or macOS didn't provide it.
- CPU and GPU temperatures appear only when macOS exposes compatible sensors. Temperature and network readings use undocumented macOS interfaces that can change between releases.

## Building on a Mac

Install Xcode Command Line Tools and a current stable Rust toolchain with Clippy. Run `make test` for the Rust tests and lints. Run `make zip` to produce `target/Activity.app` and `target/Activity.zip`. The app runs without Rust installed.
