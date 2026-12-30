# Kid Mode

If you have a keyboard warrior toddler like mine, you can use this small macOS app to let them play open select apps without worrying about accidental exits due to various keyboard clicks or trackpad swipes.

Pick an app, press play, and Kid Mode opens it full screen and blocks the usual ways out.

It is not a security lock. A determined kid, the power button or a gesture it doesn't cover can still get out.

<img src="screenshot.png" alt="Kid Mode window listing TinyFingers and Unlocked Dad, each with play and remove buttons" width="520">

## Current capabilities

- Keeps a list of apps to launch, in a window whose height you can change and that is remembered
- Asks the launched app to go full screen
- Stays open behind the app, with a button to quit it
- Blocks Command and Control shortcuts, Fn/Globe combinations, Esc, F3, F4, F11 and media keys
- Blocks clicks in the top strip of the screen (menu bar and window buttons)
- Keeps the pointer out of screen corners
- Turns off "Swipe between full-screen applications" during a session, then restores it
- Exits on a 3-second Esc hold, with an on-screen countdown
- On exit, closes the app it opened; apps that were already open stay open unless you use the quit button

## Requirements

- macOS
- Xcode Command Line Tools: `xcode-select --install`
- Accessibility permission for Kid Mode

## Install

There is no prebuilt download; build it from source.

1. In the project folder, run `bash build.sh`.
2. Drag `Kid Mode.app` into Applications and open it.
3. Click **Open Settings…** and switch Kid Mode on under Accessibility. This lets it see and block keyboard and mouse input.

## Use

1. Click **Add app…** to add games. Web apps made with Safari's **File > Add to Dock** work as entries too.
2. Press ▶ next to a game.
3. To leave, **hold Esc for 3 seconds**, or click the quit button next to the game in Kid Mode.

## Toddler games and apps

- TinyFingers: [website](https://tinyfingers.net/), [Mac App Store](https://apps.apple.com/us/app/tinyfingers-toddler-games/id6827595257)
- Unlocked Dad: [website](https://unlockeddad.com/)

To add a website to Kid Mode, open it in Safari, choose **File > Add to Dock**, then pick it with **Add app…**.

## Development

| File | Purpose |
|---|---|
| `main.swift` | The whole app |
| `build.sh` | Builds and signs `Kid Mode.app` |
| `icon.png` | App icon source |
| `screenshot.png` | Image shown in this README |

### Set up signing (once, recommended)

Without a fixed certificate, you have to re-grant Accessibility after every build.

In **Keychain Access**, choose **Certificate Assistant > Create a Certificate**. Name it `Kid Mode Signing`, with identity type **Self-Signed Root** and certificate type **Code Signing**.

### Build

```bash
bash build.sh
```

Quit any running copy of Kid Mode before opening the new build.

### Test

There are no automated tests. Check the signature:

```bash
codesign --verify "Kid Mode.app"
```

Then, with a game running, check that:

- [ ] The game opens full screen
- [ ] ⌘Q, ⌘Tab, ⌘Space, Control + arrows and Fn + F do nothing
- [ ] A short Esc does nothing
- [ ] Holding Esc shows a countdown, then exits and closes the game
- [ ] The pointer can't trigger hot corners
- [ ] Sideways swipes don't switch apps, and work again after exiting

## Limitations

- Can't block the power / Touch ID button.
- Pressing Fn/Globe alone isn't blocked. Set **System Settings > Keyboard > Press 🌐 key to** to **Do Nothing**.
- Other trackpad gestures aren't handled. Turn them off under **System Settings > Trackpad > More Gestures**.
- Double-press shortcuts for Siri or Dictation aren't blocked.
- Full screen, swipe blocking and hot corner blocking depend on the app and macOS version.
- Games that need Command, Control or Esc won't receive them.
