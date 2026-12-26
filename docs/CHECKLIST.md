# Your manual test (20 minutes)

Everything else is covered by automated tests (`tests/`). This list is only what needs your voice, your screen and your permissions.

## Before you start (2 min)
1. Open `~/jiyan/app/build/Jiyan.app`. A **J** appears in the menu bar. If macOS asks for the microphone and speech recognition, allow both.
2. The first-run screen appears: go through it. Grant Accessibility and Screen Recording when asked (System Settings opens). Restart Jiyan once after granting Screen Recording.
3. In Chrome: View, Developer, **Allow JavaScript from Apple Events** (for the browser test).

## A. The basics (5 min)
| # | Do | Expect |
|---|---|---|
| 1 | Hold **Option+Space**, say "Telegramni och", release | a small pill at the top, Telegram opens, the pill disappears after a few seconds |
| 2 | Hold Option+Space, say "Vazifa qo'sh matematika uy ishi" | reply in Uzbek text, a click sound, the task shows in Today (open the panels with the ▦ button) |
| 3 | Same, say "Ovozni pasaytir" | volume goes down |
| 4 | Type "what is on my screen" in the bar (open a page with some text first) | the pill shows "Looking…", then a summary. Nothing leaves the Mac (the chip says "On this computer only") |
| 5 | Say "Nima qilishim kerak" | the list of your open tasks, text only (no Uzbek voice yet) |
| 6 | Say in English "what time is it" | it answers and **speaks** it in a male voice |
| 7 | Say in Russian "Открой Safari" | Safari opens |

## B. Safety (5 min)
| # | Do | Expect |
|---|---|---|
| 8 | Ask "delete the task matematika" | an amber card with exactly what will be deleted. **Saying "yes" out loud does nothing.** Only the Confirm button or Return works |
| 9 | While it is speaking or working, press **Control+Option+Command+.** | everything stops, "To'xtatildi" |
| 10 | Click the red **Stop** button during a long answer | same |
| 11 | Menu bar J, Mute microphone | the J shows a cross; the orange macOS microphone dot disappears; Option+Space says it is muted |
| 12 | Open a web form with a password field. Say "fill in name Aziza and password abc" | the name is filled, the password is refused, **it does not submit** |
| 13 | Settings, switch Local only off, brain Claude, ask to read your screen | a card shows the screen text and says it goes to Anthropic. Cancel it. Switch Local only back on |

## C. Telegram (3 min, optional)
Add yourself to `~/Library/Application Support/Jiyan/profile.json` under `contacts`:
`"me": {"username": "your_username", "name": "Your Telegram display name"}`
Then say "send telegram to me: test". The card shows the exact message. Confirm. Expect "Sent to …". If the chat name does not match it must refuse.

## D. Your 50 recordings (5 min)
`scripts/record_set.sh`, then
`~/jiyan/.venv/bin/python benchmark/run_benchmark.py --audio benchmark/recordings --models multi,uz-small`
Send me `benchmark/results.md`.

## E. Leave it running (passive)
Leave Jiyan running while you work. If it quits, send me `~/Library/Application Support/Jiyan/logs/jiyan.log` (the last lines say why).
