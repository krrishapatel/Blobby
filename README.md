# Blobby 🫧

A pink jelly blob that lives on your Mac and closes the stuff you shouldn't be on while you're locked in.

## Run it

```bash
./build.sh && open Blobby.app
```

Look for the drop icon in the menu bar. The goals bar sits in the top-right corner. Drag it anywhere, and click it to expand.

The first time you lock in and switch to Chrome or Safari, macOS asks **"Blobby wants to control Google Chrome"**. Click **OK**, or the blob can't see your tabs. If you clicked Don't Allow, go to System Settings → Privacy & Security → Automation → Blobby.

## Using it

- Type what you're working on (e.g. `stats exam`), pick a time, and click **Lock in**.
- The time defaults to 60 min. Pick another from the menu, or type it, like `essay until 6pm`.
- Click the blob to open the bar. **Today** is a checklist: add items, click to edit, tick them off as you go.
- Ending early means typing `i am choosing to stop`.
- When the timer runs out, the blob cheers and asks if you want to keep going (+15 / +30 / I'm done).

## Rules

| What | What happens |
|---|---|
| Anything mentioning your task (e.g. your course code or topic in the URL, tab title, email subject, or file path) | ✅ allowed |
| Instagram, TikTok, X, Reddit, Netflix, Amazon, YouTube Shorts… | 😠 4 sec, then the blob walks over and closes the tab |
| LinkedIn, Handshake, Indeed, Greenhouse, Workday… | 😠 blocked, even if the page mentions your class |
| Gmail / Outlook / Mail app not about your task | 🤨 12 sec warning, tap the blob if it *is* about your task |
| Spotify / Music / Messages | 🎵 15 sec per visit, 90 sec per hour, then the app gets hidden (music keeps playing) |
| Google search, ChatGPT, Claude | 🤨 60 sec, tap the blob to okay the site for the session |
| Unknown sites / other Canvas classes / random YouTube | 🤨 15–20 sec, tap the blob to okay it |
| Docs, Notion, GitHub, StackOverflow, Canvas dashboard, VS Code, Preview… | ✅ allowed |
| 10+ app/site switches in a minute | 😵‍💫 blob sits in the middle of your screen |
| No mouse/keyboard for 2 min (5 min if reading a PDF or lecture) | 👀 blob taps on the glass until you're back |
| 3 closes in 10 min | 😤 blob sits grumpily in the middle for 15 sec |

Closed tabs are saved under **Closed for later** in the bar, so you don't lose that job posting.

Edit the lists in `Sources/Blobby/Rules.swift`. Run `./build/Blobby --selftest` to check the rules after changing them.

State is saved in `~/Library/Application Support/Blobby/state.json`.
