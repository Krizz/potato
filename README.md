# potato

A macOS menu bar app that operates your Mac by voice. Say what you want, and a vision model through OpenAI or OpenRouter drives the mouse and keyboard until it's done. Touch the mouse, trackpad or keyboard to stop it, or say "stop".

## Run

```sh
./scripts/build.sh --run
```

On first launch, grant Accessibility, Screen Recording and Microphone access. Relaunch from the menu bar if prompted. Choose a connection in **Setup → Connect a model**. You can return directly from **Connection…** in the menu bar.

- **OpenRouter** is the default. Sign in or enter a key, which potato stores in the login keychain.
- **OpenAI** connects directly with your [OpenAI API key](https://platform.openai.com/api-keys). Choose **Check and save** to verify access. potato uses GPT-6.3 Astra. The key is saved separately in your login Keychain. Use **Change** or **Forget** to replace or remove it.

**Web Search** is on by default for both providers. The model can look up current public information without opening your browser. Search queries go to the provider’s search service and may cost extra. Uncheck **Web Search** in the menu bar to disable the built-in tool for future tasks.

**Keep Mac Awake** in the menu bar prevents idle system sleep while potato runs. It starts off and remembers your choice. The display can still turn off. Uncheck it or quit potato to release the sleep prevention request.

## Optional location sharing

**Share Location** is off by default. Enable it in **Setup → Extras** or **Permissions** and allow macOS Location Services. For tasks on your Mac or connected phone, your selected OpenAI or OpenRouter model can request the Mac’s approximate coordinates once per task, for example to find a nearby restaurant. The model decides when to request them. A request can add a model turn.

potato rounds latitude and longitude to three decimal places and includes estimated accuracy. It uses a location up to five minutes old or requests a single reading. It does not track you continuously or read Android GPS. Turning sharing off cancels an active task that requested location and clears conversation context. It cannot retract data already sent, including locations visible in screenshots or saved in About Me.

## Android

Enable **Android phone** in **Setup → Extras**. Install Android Platform Tools if needed with `brew install android-platform-tools`.

- **Wi-Fi** — On Android 11 or later, connect both devices to the same trusted Wi-Fi network. Open **Settings → Developer options** on your phone. Turn on **Wireless debugging**, then tap the **Wireless debugging** row. Choose **Pair device with QR code** to open the pairing scanner. Use it to scan the code under **Connect over Wi-Fi…** in potato. The regular Camera app can’t pair your phone. If discovery fails, choose **Pairing Code** in potato and enter the address and six-digit code from the phone’s pairing dialog.
- **USB** — Enable USB debugging, plug in the cable and approve this Mac. If Developer options is hidden, tap **Build number** seven times under **About phone**.

ADB remembers the pairing and reconnects when wireless debugging and network discovery are available. If discovery is blocked, choose **Already Paired** and enter the IP address and port from the main Wireless debugging screen. To revoke access, tap this Mac under **Paired devices** on Android and choose **Forget**.

If entering the current address also times out, the Wi-Fi network may block communication between devices. This can happen on guest, hotel or office Wi-Fi. Connect both devices to a trusted private network or use USB.

## Public macOS release

Use a Mac with Xcode and a Developer ID Application certificate and its private key in Keychain. Find your developer email in **Xcode → Settings → Apple Accounts**. Sign in at [account.apple.com](https://account.apple.com) with that email and open **Sign-In and Security → App-Specific Passwords**. [Generate a password](https://support.apple.com/en-us/102654) for potato. Run this command once with your email and team ID, then paste the generated password at the hidden prompt.

```sh
xcrun notarytool store-credentials potato --apple-id YOUR_EMAIL --team-id YOUR_TEAM_ID
```

Run `swift test`, then `./scripts/build.sh --release`. The script signs the app with Hardened Runtime and a secure timestamp, signs the DMG, and submits the DMG to Apple. To continue after an interruption, use `./scripts/build.sh --resume`. A saved submission ID lets it wait for the original request. If you have multiple Developer ID Application identities, set `DEVELOPER_ID_APPLICATION` to the desired identity hash from `security find-identity -v -p codesigning`. Set `NOTARY_PROFILE` to use a different Keychain profile.

After Apple accepts the submission, the script attaches the tickets and checks Gatekeeper. Distribute `build/release/potato.dmg` or `build/release/potato.zip`. Keep the matching `potato.dSYM.zip` for crash reports. The build targets the architecture of the build machine. The signing certificate includes the developer's name.

## Website

The verified release refreshes `potato.dmg` in both `website/public` and `website/dist`. Local development builds leave the public download alone. From `website`, run `npm ci` once, then `npm run dev` for local development or `npm run build` to generate the static site in `dist`. Vite includes the staged installer on every build.

## Voice conversations

Hold right ⌥ to give one command and release to send it. This works with conversations **Off**, the default. The computer model receives an audio clip and screenshots. Results appear on screen. **Listen to Microphone** is off by default. Turn it on in the Mac menu bar for continuous listening.

For spoken replies, choose **Setup → Voice conversations** or **Voice Assistant** in the menu bar. You can pair either assistant with either computer model provider.

- **OpenAI** uses [GPT-Live 1.2](https://developers.openai.com/api/docs/guides/live) and Astra for task delegation. It reuses your OpenAI key if one is saved. Changing or forgetting that key also affects direct OpenAI commands.
- **ElevenLabs** uses your agent named **potato**. Choose its voice in ElevenLabs. For Mac control, add three [client tools](https://elevenlabs.io/docs/eleven-agents/customization/tools/client-tools) and enable **Wait for response**. Give the API key access to list agents and obtain signed conversation URLs.

| ElevenLabs client tool | Parameters | Purpose |
|---|---|---|
| `run_task` | `task` (required string) | Start a task or answer a pending question |
| `task_status` | None | Get the current status |
| `stop_task` | None | Cancel the task |

Double-tap right ⌥ to start a conversation. A single tap closes a visible card, stops a running task, or ends the conversation. The microphone pauses during playback to prevent echo. Idle conversations end after about 45 seconds. Switching to **Off** keeps the saved keys.

During a conversation the voice provider receives microphone audio and task updates, including questions and results. The computer model receives delegated requests and screenshots. Each provider may bill for its own usage. Saving a key does not start a call.

## Direct OpenAI commands

Hold right ⌥ to speak and release to send, or choose **Run Command…** in the menu bar. Tap right ⌥ to stop a task. Spoken commands, answers and follow-ups go to OpenAI as audio clips.

potato sends the command, screenshots, visible controls, task context and any saved About Me details directly to the selected model through the OpenAI Responses API. The model chooses actions such as clicks and typing, which potato performs on your Mac.

The menu bar offers **Reasoning** and **About Me…** for both providers. Reasoning settings are separate. About Me is shared and sent with each task.

OpenAI uses standard processing by default. To request [Fast Mode](https://developers.openai.com/api/docs/guides/fast-mode), enable **Fast Mode (priority tier, 2× price)** in the menu bar. The setting applies from the next model request and is saved separately from OpenRouter. [API charges](https://developers.openai.com/api/docs/pricing) are separate from your ChatGPT subscription.

## How OpenRouter works

Choose GPT-6.3 Astra, Gemini Helium, Gemini 4 Neon, Gemini 4 Carbon, MiMo V2.6 Pro UltraSpeed or Meta Muse Ember 1.1 in Setup or the menu bar. All six receive spoken commands directly as audio. MiMo runs with thinking off for fast tool calls.

1. A local speech detector (adaptive noise floor, ends after 0.8 s of quiet) cuts each spoken clip; the clip goes to the model as audio with the first screenshot.
2. ScreenCaptureKit captures the main display at ≤1280 px, excluding potato's own HUD.
3. The screenshot and tool definitions stream to OpenRouter; each tool call runs as soon as the stream completes it.
4. After the actions, potato waits until the screen stops changing (≤1.5 s), sends a fresh screenshot, and repeats until the model replies without tool calls.

Only the latest screenshot is kept in the conversation.

## iPhone remote

The iPhone app in `ios/` starts listening as soon as it opens, like the Mac's **Listen to Microphone**. Every pause sends what you said to potato on your Mac, and the app keeps listening for the next command. Tap the circle to stop. To use the Action button, choose **Settings → Action Button → Shortcut → potato → Talk to potato**. One press starts listening and the next stops it. Stopping sends anything already said. **Cancel** stops without sending.

While you speak, the Mac glows and its own microphone pauses, so it doesn't hear the command twice. Clips without speech are dropped. The app shows progress and questions, and you can stop the task from there. The app is about 700 KB and has no dependencies.

On the Mac, open **Setup → Extras → iPhone relay** and enter the HTTPS address of a relay you trust, such as `https://relay.example.com`. The field starts empty. Choose **Continue** to save or **Pair iPhone…** to save and show a QR code. Scan it in the iPhone app to transfer the relay address and pairing key. After upgrading from a version with a fixed relay, update both apps and pair again.

Scanning with the Camera app opens a web remote for typed or dictated commands. Only use this option with a relay you trust, since it serves the page that handles your key. Anyone with the pairing code can run tasks on your Mac. Choose **iPhone Remote → Unpair** to revoke it. Changing or clearing the address also revokes the pairing.

To install, open `ios/potato.xcodeproj`, select your iPhone and press Run. The listening ring is a Metal shader, so Xcode needs its Metal Toolchain component (`xcodebuild -downloadComponent MetalToolchain`). The Mac must be awake with potato running.

The Mac and phone make outbound connections to the relay in `relay/`. They seal commands and replies with AES-GCM using the pairing key. To deploy your own Cloudflare Worker, set `CLOUDFLARE_WORKER_NAME`, `CLOUDFLARE_API_TOKEN` and `CLOUDFLARE_ACCOUNT_ID` in the ignored `.env` file and run `./scripts/deploy-relay.sh`.

## Responsiveness

After you hold right ⌥ for 300 ms, potato prepares screen text, controls and image encoding locally. It may also contact the selected provider to warm up its connection. That request contains no audio or screenshot. On release, potato captures the screen again. It reuses analysis for matching frames and checks the focused window before reusing controls. Taking over with the mouse, keyboard or phone stops the task silently.

After a Mac action, a temporary low-resolution ScreenCaptureKit stream checks for motion. With phone control enabled, potato tracks device connections through ADB. Only switching to the phone starts the Android helper and touch monitor. The helper streams H.264 video and handles taps, swipes, keys and text. potato removes the temporary ADB forward after connecting and stops the helper when the task ends or switches back to the Mac. If the helper can't start, potato falls back to `screencap`, `input` and a short low-resolution motion stream.

The helper reads visible Android controls through UI automation. Accessibility events refresh the list in the background and help detect when the screen settles. The model receives screenshots, control labels, state and positions. Video stays local. During a refresh, recent labels can appear briefly as hints without coordinates. Pressing a numbered control requires a fresh match. A window change clears the hints. potato skips OCR when the control list supplies enough text and keeps screenshot-based input available when an app exposes few controls.

The agent can press a numbered control or run up to six navigation and search steps locally in one app. A sequence starts with a numbered control. It can type printable ASCII into the field it just focused, wait for an exact control label, or press a uniquely matching label. Missing, ambiguous or stale targets stop the sequence so the agent can inspect a fresh screenshot. Taking over stops the task.

The helper is `Resources/overdive-phone.jar`, built from `PhoneServer/`. After changing the Java, rebuild it with `./scripts/build-phone-server.sh`, which needs the Android SDK and Android Studio's bundled JDK.

To measure push-to-talk latency without enabling Detailed Logs, run

```sh
log stream --info --predicate 'subsystem == "dev.overdive.Overdive" AND (eventMessage BEGINSWITH "release to " OR eventMessage BEGINSWITH "first output at " OR eventMessage BEGINSWITH "HTTP 200 after")'
```

Release times start at key-up. HTTP and first-output times start at the model request. First action dispatch measures when potato starts handling an action, before the target app responds.

On supported volumes, local development builds apply transparent filesystem compression to `build/potato.app` and verify its signature. Copying or extracting the app can change its allocated disk space. Use `du -sk build/potato.app` to see the allocation.
