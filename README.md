# Ohm

Ohm is a private browser project. The Mac app uses SwiftUI, WebKit, a native .NET core, and local Swift packages for Ask, memory, and device connectivity.

## Try Ask on Mac

- Select a passage and click the dot. Press Return to ask inline, or Command-Return to keep reading. Use the tabs menu on the card to check the selection against another open page.
- Open Ask with Shift-Command-A. Choose up to six loaded HTTP or HTTPS tabs from the current unlocked Space. Type a question or send with an empty prompt to compare them. Removing a source leaves the browser tab open.
- Expand the source rows to inspect the excerpts sent with the question. Each comparison excerpt contains up to 4,500 characters. Reopening a comparison checks for changes locally. Refresh sends a new question using fresh excerpts.

Source rows show the input to the agent. They are not independent verification of its answer or an access policy for its tools.

## Build the Mac app

Install Xcode, XcodeGen, rustup, and the .NET SDK specified in `OhmKernel/global.json`. Make sure `dotnet` is on `PATH`. The content filter builds from source using the pinned Rust toolchain.

```sh
Scripts/bootstrap.sh
Scripts/control-plane/generate-contracts.sh --check
xcodebuild -project Ohm.xcodeproj -scheme Ohm -destination 'platform=macOS' -configuration Release build
```

For development, open `Ohm.xcodeproj` and select the `Ohm` scheme. Use `OHM_ISOLATED_SESSION=1` and a unique `OHM_ISOLATED_PERSISTENCE_ID` for test launches. Edit `project.yml` and regenerate the project rather than editing its generated files directly.

## Licensing

See [LICENSE](LICENSE), [NOTICE](NOTICE), [TRADEMARKS.md](TRADEMARKS.md), and [third-party notices](THIRD_PARTY_NOTICES.md) for source attribution, license terms, and distribution restrictions.
