# Blobby 🫧

A macOS menu bar app that keeps you on task. You say what you're working on, and a pink jelly blob watches the front app and browser tab. Anything off-task gets a short warning, then the blob walks over and closes the tab or hides the app.

## Run it

macOS 14+ with the Xcode command line tools.

```bash
./build.sh && open Blobby.app
```

A drop icon appears in the menu bar and the blob sits in the top-right corner. Click the blob to open the bar.

The first time you lock in and switch to Chrome or Safari, macOS asks whether Blobby can control the browser. Allow it so the blob can read and close tabs. If you denied it, turn it on in System Settings → Privacy & Security → Automation → Blobby.

## Using it

- Type what you're working on (for example `stats exam`), pick a time, and click Lock in. The timer defaults to 60 minutes, and you can also type a time, like `essay until 6pm`.
- Anything that mentions your task in the URL, tab title, email subject or file path is allowed. Known distractions are closed after a few seconds, and unfamiliar sites get a warning you can dismiss by clicking the blob.
- Music and messaging apps get short visits before they're hidden. If the mouse and keyboard sit idle for a couple of minutes, the blob taps on the screen until you're back.
- Today is a checklist. Add items, click one to edit it, and check them off as you go.
- When the timer runs out, the blob asks whether you want to keep going. Ending early means typing `i am choosing to stop`.

## Canvas and Ed suggestions

Click "Connect Canvas or Ed" under Today, or the gear next to Today once connected.

- Canvas: enter your school's Canvas address (like `canvas.yourschool.edu`), then create a token under Canvas → Account → Settings → New access token and paste it in.
- Ed Discussion (optional): create a token under edstem.org → Settings → API tokens and paste it in.

Tokens are saved in `~/Library/Application Support/Blobby/tokens.json`, readable only by your user account. Every 30 minutes, assignments you haven't submitted appear in light text under the Today checklist, along with unread announcements. You can add one to Today, snooze it until the day before it's due, open it, or hide it.

## Customize

The blocked, allowed and time-limited sites and apps, and all the timings, are in `Sources/Blobby/Rules.swift`. Change them to fit how you work. To block extra sites without touching the code, list them one per line in `~/Library/Application Support/Blobby/blocked.txt`. Check the rules with:

```bash
./build/Blobby --selftest
```

App state is saved in `~/Library/Application Support/Blobby/state.json`.
