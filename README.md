# CodexMeter

Track your Codex usage limits or DeepSeek API balance from the macOS menu bar.

![CodexMeter preview showing the 5-hour and weekly limits in the macOS menu bar](docs/images/codexmeter-preview.png)

## Features

- See your 5-hour and weekly limits and when they reset.
- Show how much you’ve used or have left in the menu bar.
- Switch to DeepSeek to see your available API balance in the menu bar.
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

## DeepSeek setup

Open **Settings**, choose **DeepSeek** under **Provider**, then go back and enter a [DeepSeek API key](https://platform.deepseek.com/api_keys). CodexMeter validates the key and stores it in macOS Keychain.

The ring compares your current balance with the first positive balance reported for that currency. In Settings, enter a different **Starting balance** and click **Save**, or click **Use current balance** after topping up. If the balance exceeds the starting amount, the ring stays full and the center shows the current balance.

Use **Change API key** in Settings to switch DeepSeek accounts. Saving a different key starts a fresh balance reference.

## Develop in Xcode

Open `CodexMeter.xcodeproj` in Xcode 26 or newer. Select the **CodexMeter** scheme and **My Mac**, then press **⌘R**.

## Playground

The **CodexMeter-Playground** scheme lets you choose **Codex** or **DeepSeek** and preview loading, success, setup, and error states with sample data. For DeepSeek, enter a **Current balance** and **Starting balance**, then choose **Success** to preview the ring. The **Insufficient Funds** scenario uses zero as the current balance. Enter `demo-key` in the DeepSeek setup scenario to simulate connecting without accessing Keychain or the API.

## License

[MIT](LICENSE)
