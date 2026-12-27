# CodexMeter

Track your Codex usage limits from the macOS menu bar.

CodexMeter shows how much of your 5-hour and weekly Codex limits you've used or have left, and when your limits reset.

## Features

- See your 5-hour and weekly limits and when they reset.
- Show how much you’ve used or have left in the menu bar.
- Refresh every minute by default, or choose another interval.

## Install CodexMeter

1. Open Terminal. If you haven't installed Apple's [Command Line Tools](https://developer.apple.com/documentation/xcode/installing-the-command-line-tools/), run `xcode-select --install` and finish the installer.
2. Download CodexMeter and run the setup script:

   ```sh
   git clone https://github.com/Grosshub/codex-meter.git
   cd codex-meter
   ./Scripts/build-local.sh
   ```

3. Follow the script’s instructions. When the build is ready, move **CodexMeter.app** to **Applications** and open it. CodexMeter appears in the menu bar.

## Codex setup

CodexMeter uses the [Codex CLI](https://github.com/openai/codex) installed on your Mac and its existing ChatGPT sign-in. If the CLI is missing, install it with Homebrew:

```sh
brew install --cask codex
```

Open the CodexMeter panel and choose **Sign in with ChatGPT**, or run `codex login` in Terminal. If you’re already signed in through the CLI, your limits load automatically when CodexMeter starts.

## Develop in Xcode

Open `CodexMeter.xcodeproj` in Xcode 26 or newer. Select the **CodexMeter** scheme and **My Mac**, then press **⌘R**.

## Playground

The **CodexMeter-Playground** scheme lets you preview loading, success, setup, and error states with sample data.

## License

[MIT](LICENSE)
