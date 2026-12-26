# Blocked or waiting

Items I could not finish without you, or that need something outside this repo. Each says what is needed.

1. **Hosting the converted Uzbek speech model.** The Setup screen downloads models from URLs. The multilingual model comes from the whisper.cpp Hugging Face repo. The Uzbek fine-tune has to be converted (`scripts/convert_uz_model.sh`) and then hosted somewhere you control (a GitHub Release or a Hugging Face repo of your own). Until then new users cannot download it from Setup. Set `JIYAN_UZ_MODEL_URL` once it exists.
2. **Developer ID signing and notarization.** Needs an Apple Developer Program membership (USD 99 per year). I will not buy it. Without it the `.dmg` works but each user must right-click, Open the first time.
3. **Your real recordings for the benchmark.** The 50 commands are in `benchmark/commands_uz_50.csv`. Until you record them, the numbers in `benchmark/results_synthetic.md` come from machine voices and are only a development proxy.
4. **Telegram official API.** You chose app automation with verification first. The official route needs an api_id from my.telegram.org and a one-time login. Not built (see IDEAS.md).
5. **Fable 5.1.** The model refuses on this login: "requires usage credits".
6. **Permissions only you can grant** (the app cannot grant them to itself): Screen Recording, Accessibility, Notifications, Automation for Chrome/Safari, and Chrome's "Allow JavaScript from Apple Events".
