# Blobby 🫧

**A jelly blob that closes your distractions.**

A macOS menu bar app that keeps you on task. You say what you're working on, and a jelly blob watches the front app and your browser tabs. Anything off-task gets a short warning, then the blob walks over and closes the tab or quits the app. It also keeps your to-dos, long-term goals and daily check-ins in a small bar in the corner of your screen.

<img src="docs/blobby.webp" width="800" alt="Blobby asking whether a video is for the lab report, next to its panel with a timer and to-do list">

## Run it

macOS 14+ with the Xcode command line tools.

```bash
./build.sh && cp -R Blobby.app /Applications/ && open /Applications/Blobby.app
```

A drop icon appears in the menu bar and the blob sits in the top-right corner. Click the blob, or press ⌃⌥B from anywhere, to open the bar. While you're locked in, the blob stays out of sight and only pops up when it has something to say; click the eye in the bar to keep it in the corner instead. Blobby opens at login by default; turn that off from the menu bar icon.

The first time you lock in and switch to Chrome or Safari, macOS asks whether Blobby can control the browser. Allow it so the blob can read and close tabs. If you denied it, turn it on in System Settings → Privacy & Security → Automation → Blobby.

## Locking in

- Type what you're working on (for example `stats exam`), pick a time, and click Lock in. The timer defaults to 60 minutes, and you can also type a time, like `essay until 6pm`.
- Anything that mentions your task in the URL, tab title, email subject or file path is allowed. Known distractions are closed after a few seconds, and unfamiliar sites get a warning you can dismiss by clicking the blob.
- Goals about interviews or jobs allow job boards and interview prep sites.
- Shows and movies are closed even in background tabs or picture-in-picture on the side. Other background tabs are left alone.
- Music apps get short visits before they're hidden so the music keeps playing. Messaging apps get short visits before they're closed. If the mouse and keyboard sit idle for a couple of minutes, the blob taps on the screen until you're back.
- Switching apps and tabs constantly gets a nudge, and so do long stretches on feeds or video sites when you're not locked in.
- When the timer runs out, the blob asks whether you want to keep going. Ending early means typing `i am choosing to stop`.

## Today, Later and Goals

- Today is a checklist. Click an item to edit it, drag to reorder, and check it off when it's done. Unfinished items carry over to the next day.
- Today is split into School, Growth (interview prep, OAs, recruiting, reading, side projects) and Life (workouts, errands, everything else). Blobby guesses the section from the words, and course codes or Canvas items go to School. Hover an item and click its label to change it, drag it into another section, or end it with `#school`, `#growth` or `#life`. Upcoming shows each item's section as a colored dot.
- Add a day to schedule something, like `ask prof about extra credit monday`, `email prof dec 3` or `laundry tmrw`. It waits in Upcoming until that day.
- Later holds things without a date. Plan one for a day with the calendar menu and it moves into Today on that day, or move it to Today now. Items sitting in Later for a week come back as suggestions. Later also has a notes box; drag its bottom edge for more room.
- Goals are long-term, with optional lines underneath. The blob brings up a goal that fits what you're locked in on.
- Morning check-in: the first time you use your Mac each day, the bar walks you through your goals and asks for one thing to do today.
- Night check-in: around 9pm the blob tells you how much is left today and what's due tomorrow.

## The blob grows

Time locked in adds up. The blob earns a bow at 3 hours, a flower at 10, a graduation cap at 25 and a crown at 50. Any day with at least 25 minutes locked in counts toward your streak, which shows at the bottom of Today.

## Canvas and Ed suggestions

Click "Connect Canvas or Ed" under Today, or the gear next to Today once connected.

- Canvas: enter your school's Canvas address (like `canvas.yourschool.edu`), then create a token under Canvas → Account → Settings → New access token and paste it in.
- Ed Discussion (optional): create a token under edstem.org → Settings → API tokens and paste it in.

Tokens are saved in `~/Library/Application Support/Blobby/tokens.json`, readable only by your user account. Every 30 minutes, assignments you haven't submitted appear in light text under the Today checklist, along with unread announcements. You can add one to Today, snooze it until the day before it's due, open it, or hide it.

## Silence your phone while locked in

Create a shortcut in the Shortcuts app, named exactly `Blobby Focus On`, using the Set Focus action to turn Do Not Disturb on until turned off. Blobby runs it when a session starts, unless a Focus is already on, and never turns it off. With Share Across Devices turned on in System Settings → Focus, your iPhone goes quiet too.

## Shortcuts and links

- ⌃⌥B opens the bar with the cursor ready to type.
- `blobby://lockin`, `blobby://morning` and `blobby://night` open the bar, the morning check-in and the night check-in. They work from Spotlight, a browser or the Shortcuts app.

## Customize

The blocked, allowed and time-limited sites and apps, and all the timings, are in `Sources/Blobby/Rules.swift`. Change them to fit how you work. To block extra sites without touching the code, list them one per line in `~/Library/Application Support/Blobby/blocked.txt`. Check the rules with:

```bash
./build/Blobby --selftest
```

App state is saved in `~/Library/Application Support/Blobby/state.json`.
