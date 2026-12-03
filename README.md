# Harno

A free macOS menu bar app (Apple Silicon and Intel) that improves text with an LLM, either local through LM Studio or Ollama or in the cloud
(your ChatGPT plan, Claude, OpenAI, Gemini, DeepSeek). Translation styles can also use the DeepL API.

**Download:** [harno.tehnokrat.ua](https://harno.tehnokrat.ua) — a notarized build that updates itself.
Made by [TEHNOKRAT](https://tehnokrat.ua).

*Formerly Text Enhancer. The bundle id `com.alexeylg.TextEnhancer`, the Keychain service, the settings domain and
the repository names keep the old name, so settings, keys and permissions survive the rename.*

## Source code and license

Harno is free software under the [GNU General Public License v3.0](LICENSE): you may use, study, change and share it,
and anything you distribute that is built from this code must be released under the same license, with its source.

The name **Harno**, the app icon and the TEHNOKRAT name and logo are not covered by the license. A modified version you
distribute must use its own name and icon and must not present itself as Harno or as made by TEHNOKRAT.

This repository is a snapshot of the code published with every release; development happens in a private repository.
Issues and pull requests are welcome — accepted changes are carried over and appear here with the next release.

### Building your own copy

`./scripts/build.sh` (see [Building](#building)) works without an Apple developer account: with no signing
certificate in the Keychain the app is signed ad hoc, so macOS asks for Accessibility again after every rebuild.
Before you run or share your own build:

- **Change the bundle id** in `Resources/Info.plist`. With Harno's id your build shares the official app's settings,
  Keychain keys and permissions.
- **Quick start** (the 100 free requests of a new install, provider `harno`) goes to Harno's server and is paid for by
  TEHNOKRAT. Builds you distribute must not use it: remove the provider or point `Trial.base` in `Trial.swift` to a
  server of your own (`worker/` is that server).
- The update check (`Updater.swift`) and the release scripts point to Harno's repositories; change them for your releases.

## Usage

1. Select text in any app (for example, ⌘A).
2. Press **⌘T** (configurable in settings). A window opens with the selected text. With nothing selected the window
   opens empty. Either way the cursor is in the source field, ready for typing.
3. Pick a style with its button or **⌘1…⌘9**. A fresh install comes with six styles:
   - **Grammar** — fixes mistakes and typos without rewriting; mixed languages and typography stay as written.
   - **Business style** — a polite, clear business tone, addressing the reader formally.
   - **Translate EN** — English into Ukrainian (or the interface language for German, French and Spanish),
     anything else into English.
   - **Translate UA** — any language into Ukrainian. Translations that haven't been run yet use DeepL if it has a key.
   - **Reply to customer** — answers from a knowledge base; it starts without documents, and the window offers
     **Add documents…**, which opens the style in Settings.
   - **Kolorit** — retells the text in Ukrainian as a witty uncle from Poltava region would (Shakespeare for other
     interface languages), at a higher temperature than other styles.

   Settings → Styles → the "add standard styles" icon adds the ones missing from your list, turned off.
   With **Default style** set in General settings, ⌘T runs that style on the selection right away;
   another style can still be picked in the window.
4. Edit the source or the result if needed. To process the result with another style (for example, polish it and then
   translate), move it to the source with **← To source** above the result or **⌘E**, then pick the next style.
   The final result still replaces the originally selected text.

All shortcuts are listed in the menu bar menu → **Keyboard Shortcuts**. While the menu is open, the window comes to the front,
and the commands available right now can be run from the menu.
5. **⌘↩** replaces the text in the original field, **↩** inserts a new line, **⇧⌘C** copies the result, **⌘K** clears the source, **Esc** closes,
   **⌘.** stops generation. Pressing the hotkey again without a new selection brings the window back as it was closed —
   with the result and the selected style; a new selection starts over with the new text.

### Replying to customers from a knowledge base

A style with **Reply from knowledge base** turned on (Settings → Styles) doesn't edit text. It writes a reply to a customer
based on attached documents (.md, .txt, .docx, .rtf, .pdf) or folders that contain them:

1. In a chat, select a customer's message or part of the conversation, press the hotkey, then pick the reply style.
2. You can add an instruction for the model on a line starting with `//`, for example `// offer in-store pickup`.
3. **⌘↩** pastes the reply into the chat input field (**Paste reply**). The reply also stays on the clipboard in case focus ends up elsewhere.

Documents aren't copied: the app rereads them for every reply, so edits take effect immediately.
A folder contributes all its documents, including subfolders; hidden files and Word lock files (`~$…`) are skipped.

**A shared knowledge base.** Add a folder that syncs between computers, such as a shared Synology Drive folder,
Google Drive for desktop, iCloud Drive or Dropbox. Colleagues' edits and new files show up in the very next reply,
with no cloud integration needed. Native Google Docs are stored on disk as `.gdoc` shortcuts without text, so the app
can't read them and lists them as skipped in settings. Keep the base in `.docx`: Google Docs edits these files right
in the browser, including together, without converting them. When two people edit the same file at once, Synology
and Dropbox create a conflicted copy that also ends up in the base, so it's best to keep one file per topic:
delivery, payment, warranty.

The model takes facts only from the base and replies in the customer's language (or always in one chosen language,
see **Reply language**). If the base has no answer, it says it will check and get back.
To let the model tell your messages from the customer's, fill in **My names in chats**.
The documents go at the end of the system prompt and don't change between requests, so providers cache them:
Claude through the `cache_control` marker, OpenAI, Gemini and DeepSeek automatically. For LM Studio, load the model
with a Context Length larger than the base (its size is shown in the style settings); Ollama gets the context size
with every request, so nothing needs to be set there. DeepL isn't available for reply styles.

## First launch

- **LM Studio:** load a model and start the server (Developer tab → Start Server, port 1234).
  From Terminal: `~/.lmstudio/bin/lms server start && ~/.lmstudio/bin/lms load qwen/qwen3.6-35b-a3b`.
- **Ollama:** install the app from ollama.com (or `brew install --cask ollama-app`), open it and download a model,
  for example `ollama pull qwen3.5:9b`. The server listens on port 11434. Harno talks to Ollama through its native
  `/api/chat` and sets `num_ctx` per request (8K, 32K or 128K tokens, in steps so the model isn't reloaded on every
  text) — on the llama.cpp engine (GGUF models, Intel Macs) Ollama would otherwise silently cut long texts and knowledge
  bases to its small default context. The MLX engine on Apple Silicon (Ollama 0.40) doesn't truncate and ignores `num_ctx`. Harno always sends `think: false`. Ollama also runs on Intel Macs.
- **ChatGPT plan:** Settings → Models → ChatGPT → **Continue with ChatGPT** ([Sign in with ChatGPT](https://developers.openai.com/siwc/token-sharing-open-source)).
  The browser signs in at OpenAI (PKCE, callback on `http://127.0.0.1:1455/auth/callback` or a free port), the app verifies the
  ID token (RS256, issuer, audience, nonce) and keeps the tokens in the Keychain (`chatgpt-session`; the issued client id and the
  host id stay after sign-out). Requests go straight to the Responses API with the user's token (`store: false`, `stream: true`,
  `reasoning.effort: low`) and use their ChatGPT plan (Plus, Pro, Go, Business); access tokens are refreshed an hour at a time,
  one refresh at a time since refresh tokens rotate. The window shows **Manage usage** (chatgpt.com/settings/usage) next to the model.
- **Cloud models (optional):** Settings → Models → paste a Claude, OpenAI, Gemini, DeepSeek or DeepL API key and choose a model.
  Keys are stored in the macOS Keychain. If LM Studio or Ollama is off, text is never sent to the cloud automatically; the app only reports the error.
- **Each style has its own model:** the menu at the bottom left of the window shows the chosen style's model and changes it
  (it appears once a style is chosen); the style remembers it and reruns right away. DeepL appears in the menu only for
  translation styles. Styles that haven't run yet use the **Default** model from settings.
- **Accessibility:** System Settings → Privacy & Security → Accessibility → turn on Harno.
  Without it the app can't copy the selection or paste the result (the window still works, and you can paste text manually).
- **Styles:** the window shows enabled styles, up to nine, one per shortcut ⌘1…⌘9. Instead of deleting extra styles,
  turn them off with the checkbox in Settings → Styles. Buttons that don't fit in one row wrap to a second one.
- **Interface language:** Russian, Ukrainian, English, German, French or Spanish. It follows the system, except that
  on a Russian system the app starts in Ukrainian (set once, on the first launch without a manual choice),
  or you can choose it in Settings → General → Interface language (applied after a restart). Switching to Russian,
  including "As in the system" on a Russian system, first asks whose Crimea is; a wrong answer keeps the current
  language and explains why.
- **Updates:** once a day the app checks the [releases](https://github.com/alexeylg2/text-enhancer-releases/releases)
  and shows an **Update to …** button in Settings → General and in the menu bar menu. It downloads the archive itself,
  verifies that the build is signed with the same certificate, replaces itself and relaunches. A download made by the app
  doesn't get the quarantine flag, and the same certificate keeps Accessibility access, Keychain keys and settings,
  so nothing has to be granted again.
- **Active users:** the app checks for updates through a small Cloudflare Worker (`worker/`), at most once per calendar
  day, and falls back to GitHub if the worker is unavailable. The worker returns the same GitHub answer and stores only
  the number of checks per day (Kyiv time) — no IP addresses, identifiers or versions. So the daily number is roughly
  the number of Macs where Harno ran that day: the maintainers' `./scripts/stats.sh [days]` (not in the public snapshot) reads them from the worker's `/stats`,
  which answers only with the key kept in the Keychain (service `harno-stats`) and in the worker secret `STATS_KEY`.
  Deploy changes with `cd worker && npx wrangler@4 deploy`.
- **Free trial:** a new installation gets 100 requests without any setup — provider **Harno**, the default model of a new
  installation (earlier installations keep LM Studio unless the user picked another),
  which sends a regular Claude Messages API request to the worker (`worker/src/trial.js`) with a random installation
  number (`x-harno-install`, kept in the Keychain so a reinstall doesn't reset it) instead of an API key. The worker
  swaps in its own key (secret `UPSTREAM_KEY`) and model — `TRIAL_MODEL` (`claude-sonnet-5-5` while there are few users; `claude-haiku-5-5` to save), and
  `TRIAL_MODEL_CREATIVE` (Sonnet) for the creative style (Kolorit, sent with `x-harno-creative: 1`) — streams the answer back and stores only
  the number of requests per installation and per day. Limits: 60,000 characters per request, 10 requests a minute
  per installation and 30 per address, 3,000 trial requests a day overall. When the requests run out, the window
  offers **Connect a model…**. Test locally: `cd worker && npx wrangler@4 dev --var UPSTREAM_URL:http://localhost:11434/v1/messages
  --var TRIAL_MODEL:qwen3.5:9b` (Ollama speaks the Messages API) and launch the app with `--trial-url http://localhost:8787/trial`.
- **Install from Terminal:** `curl -fsSL https://harno.tehnokrat.ua/install.sh | sh` (the script is `site/install.sh`,
  published with the site). It downloads the latest `Harno.zip`, checks the signature and bundle id, quits a running copy,
  replaces `Harno.app` (or the old `Text Enhancer.app`) in /Applications — or ~/Applications without write access — and
  opens it. A file downloaded by curl gets no quarantine flag, so there is no Gatekeeper warning. Accessibility can't be
  granted from a script; the app asks for it on first launch. For testing: `HARNO_DIR=<folder> HARNO_NO_LAUNCH=1`.
- **Export and import:** Settings → General → Transfer settings (or the icons under the style list) saves styles, models, the LM Studio and Ollama addresses,
  the hotkey, the theme and the interface language to a `.json` file. API keys, history and launch at login are not included.
  Knowledge base paths inside the home folder are written as `~/…`, so a shared iCloud or Synology Drive folder
  resolves on a colleague's Mac too. On import, **Replace all** replaces styles and settings, while **Add styles** keeps
  yours, updates styles with the same id and adds the rest (turned off if all nine shortcuts are taken).
- **Theme:** Settings → General → Appearance. "As in the system" follows macOS light or dark mode; Light and Dark
  stay the same whatever macOS uses. The theme applies to all app windows.
- **Menu bar icon** can be hidden in Settings → General → Show icon in menu bar. Settings then open when you launch
  Harno again from Applications or Spotlight, or with the ⚙ button in the app window.

## Building

Requires Xcode (or Command Line Tools with Swift 5.10+).

```bash
./scripts/build.sh            # build the .app into ~/Library/Caches/TextEnhancer-build/app
./scripts/build.sh --install  # build, install into /Applications and launch
./scripts/build.sh --zip      # build a tester archive into dist/
./scripts/build.sh --dmg      # build a disk image into dist/: drag-to-Applications window and install guide
```

The build is universal: one app runs on both Apple Silicon and Intel (macOS 14+).
The build number is the commit count, so release from a committed state.

Interface translations live in `Resources/<language>.lproj/Localizable.strings`; the keys are the Russian strings in the code.
After adding or changing a string, check that it's translated into every language: `./scripts/check-strings.sh`.
Default style prompts are in `DefaultPrompts.swift` (Russian, Ukrainian, English).

The app icon and the menu bar icon are drawn from a single "lines and spark" mark in `IconArt.swift`.
After changing it, regenerate `Resources/AppIcon.icns` and the site logo and favicon (`site/images/icon.png`, `favicon.png`) with `./scripts/make-icon.sh`. The icon body is a gradient around the TEHNOKRAT slate #66779A.

The script signs the app with the Developer ID Application certificate from the Keychain (team F4V92VDU8H), or with
Apple Development if there is none, always with the hardened runtime and an Apple timestamp. A stable signature keeps
the Accessibility permission across rebuilds. To use another certificate: `CODESIGN_IDENTITY="…" ./scripts/build.sh`.
`--notarize` (used by `release.sh`) submits a Developer ID build to Apple with `notarytool` (Keychain profile `harno`),
waits and staples the ticket, so macOS opens the app without the "cannot verify the developer" warning.
With `--dmg` it also signs, notarizes and staples the disk image, which contains the already stapled app.

The disk image is built by [dmgbuild](https://github.com/dmgbuild/dmgbuild) (no Finder scripting); `build.sh` installs it
on first use into a Python venv in the build cache. The window layout is in `scripts/dmg/settings.py`, the background
(arrow from Harno to Applications) is drawn by `swift scripts/dmg/background.swift scripts/dmg` — keep the icon
positions in both files in sync.

Builds up to 0.5.0 (61) were signed with Apple Development, and their updater accepts only that certificate.
The transition release that follows also accepts Developer ID of the same team (`Updater.developerIDRequirement`);
installed copies must update to it before the first Developer ID release, or they would refuse that update.

### Publishing for colleagues

Builds are distributed through the public repository [alexeylg2/text-enhancer-releases](https://github.com/alexeylg2/text-enhancer-releases),
which contains releases only, no code. Each release has two files with fixed names, so the "latest" links never change:
`Harno.dmg` for the site's Download button
(https://github.com/alexeylg2/text-enhancer-releases/releases/latest/download/Harno.dmg) and `Harno.zip` for the
built-in updater and `install.sh`.

```bash
./scripts/release.sh                 # "What's new" from commit subjects since the previous release
./scripts/release.sh "- Fixed …"     # custom release notes (write them in English)
```

The script publishes only a committed state: it builds the disk image and the archive, creates a `v<version>-<build>` release with
install instructions, and adds a `release-v…` tag in this repository that the next "What's new" is counted from.
It needs `gh` signed in to GitHub. Installed apps pick up the new version at their next check.
After a release, `./scripts/publish-source.sh --push` puts a snapshot of the committed code into the public source
repository as one commit, without this repository's history and internal files; without `--push` it only shows the change.
To test installing an update without publishing: `open -a "Harno" --args --update-feed feed.json --install-update`,
where `feed.json` is a GitHub API release response with a `file://` link to the archive.

### Handing a build to a tester

`--zip` puts an archive "Harno <version> (<build>).zip" into `dist/` with the app and the Ukrainian install guide
[`Встановлення.txt`](scripts/Встановлення.txt). Without `--notarize` the build isn't notarized, so on another Mac the
first launch needs **Open Anyway** in Privacy & Security settings, or removing the quarantine flag:
`xattr -dr com.apple.quarantine "/Applications/Harno.app"`.
LM Studio doesn't run on Intel Macs; testers there can use Ollama or cloud provider keys.

Styles can be moved together with the settings; they contain no keys:
`defaults export com.alexeylg.TextEnhancer styles.plist`, then on the tester's Mac with the app closed:
`defaults import com.alexeylg.TextEnhancer styles.plist`. Knowledge base paths have to be set again afterwards.

Debugging: `open -a "Harno" --args --open "text" --style 1` opens the window with the text and runs a style right away;
adding `--result "text"` skips the model and shows that result instead (used for the site's screenshots);
`--settings models` opens settings on a given tab (`general`, `models`, `styles`, `history`).

## Architecture

| File | Purpose |
|---|---|
| `App.swift` | Entry point, menu bar menu, main menu (⌘C/⌘V in fields), settings window |
| `AppMover.swift` | At launch outside Applications (Downloads, a mounted DMG), offers to copy Harno to Applications, trash the original and relaunch: a translocated copy can't update itself |
| `HotKey.swift` | Global hotkey (Carbon `RegisterEventHotKey`) |
| `TextBridge.swift` | Captures the selection (`AXSelectedText` first, otherwise ⌘C with clipboard restore) and pastes with ⌘V |
| `Updater.swift` | Checks the latest release (via the worker, then GitHub) once a day, downloads, verifies the signature, replaces the app and relaunches |
| `UpdateNotifier.swift` | Local macOS notification after a background check finds a release: at most once a week, permission asked at the first one; no server or device IDs |
| `AppLanguage.swift` | Interface language choice (AppleLanguages) and app relaunch |
| `DefaultPrompts.swift` | Default style prompts in Russian, Ukrainian and English |
| `IconArt.swift` | The "lines and spark" mark: menu bar icon; `scripts/make-icon.sh` also builds AppIcon.icns from it |
| `KnowledgeLoader.swift` | Reads knowledge base documents and folders for reply styles (text, RTF/Word/ODT/HTML, PDF) and estimates their size |
| `LanguageDetector.swift` | Detects the source language for translation styles (distinctive RU/UA letters + `NLLanguageRecognizer`) |
| `LLMProvider.swift` | `LLMProvider` protocol, `OpenAICompatibleProvider` (LM Studio, OpenAI, Gemini, DeepSeek), streaming, stripping `<think>` |
| `OllamaProvider.swift` | Ollama through its native `/api/chat` with a per-request context size (`num_ctx`) |
| `ChatGPT.swift` | Sign in with ChatGPT (OAuth with PKCE and a loopback callback, ID token check, token refresh and revocation) and `ChatGPTProvider` (Responses API with the user's plan) |
| `AnthropicProvider.swift` | Claude through the Messages API (`anthropic-version: 2026-10-21`, SSE streaming) |
| `DeepLProvider.swift` | DeepL API `/v2/translate` (Free/Pro by key, key check through `/v2/usage`) |
| `Providers.swift`, `Keychain.swift` | Provider list, default models, API key storage (Keychain service = bundle id; keys are cached after the first read) |
| `EnhancerSession.swift` | Window state: running a style, cancelling, replacing, history; auto-translate one second after editing the source while a translation style is active; mixed-language text is translated in same-language segments, since DeepL and models leave lines in a second language as they are |
| `EnhancerPanel.swift`, `EnhancerView.swift` | Floating window centered on the screen and its UI; style buttons wrap to a new row |
| `Onboarding.swift` | First-launch intro on a fresh install (menu: “Getting started…”): Accessibility with live status, LM Studio/Ollama detection and keys, a sample text that opens the real window with a style |
| `SettingsView.swift` | Settings: hotkey, access, launch at login, language, updates, models, style editor, history |
| `SettingsTransfer.swift` | Export and import of settings and styles (`.json`) |
| `Theme.swift` | Themes: as in the system, light, dark |
| `SettingsStore.swift` | Settings (UserDefaults) and history (`~/Library/Application Support/TextEnhancer/history.json`) |

To add a provider, add a case to `ProviderID` and return its `LLMProvider` implementation from `SettingsStore.makeProvider`.
OpenAI-compatible services (OpenRouter, Groq and so on) are a new `Flavor` of `OpenAICompatibleProvider`.

### Cloud providers

| Provider | Default model | Always sent to skip thinking | Not sent |
|---|---|---|---|
| Claude | `claude-sonnet-5-5` | `output_config.effort: low` (Opus 5.5 can't turn thinking off) | `temperature`: a 400 error since API version 2026-10-21 |
| OpenAI | `gpt-6.1-sol` | `reasoning_effort: low` | `temperature`: GPT-6 models don't accept it |
| Gemini | `gemini-3.6-flash` | `reasoning_effort: low` (Gemini 3 can't turn thinking off, and `minimal` isn't accepted by every model) | `temperature`: Gemini 3 is tuned for 1.0, lower values can make it loop |
| DeepSeek | `deepseek-flash` | `thinking: {type: disabled}` | — |
| DeepL | — (translation only) | — | the prompt: the app picks the direction and target language |

Each provider returns its own model list (the **Refresh** button). If a server rejects an optional parameter (HTTP 400),
the request is retried once without them. If a provider no longer has the chosen model
(Claude, OpenAI and Gemini answer 404, DeepSeek 400), the app switches to the provider's default model, or to the model
from the same family with the longest common name prefix, retries the request once and shows a notice in the window.
The new choice is saved in settings. Claude Opus 5.5 / Sonnet 5.5 use the server-side fallback
(`fallbacks: "default"`), so a request that trips the classifier moves to another model instead of failing.

Temperature isn't a per-style setting: translations use 0.2, knowledge base replies 0.3 and other styles 0.4.
Only LM Studio, Ollama and DeepSeek receive it.

### Notes

- Qwen3.6 ignores `/no_think` but understands `reasoning_effort: "none"`, which brings replies down to ~1–2 s from 15–35 s.
  Harno always asks models not to think: a text tool needs an answer in seconds.
- Translation styles don't ask the model to choose the direction: with a prompt like "if Russian, translate to English,
  otherwise to Russian" qwen3.6 often returned English text untranslated. So a style has a language pair, the app detects
  the source language and puts the exact target language into the prompt.
  Instead of language 1 you can choose **Detect language**, which makes the translation one-way: text in any language
  is translated into language 2. The prompt placeholder is replaced with the target language name in the prompt's language:
  `{language}` in English, `{язык}` in Russian, `{мова}` in Ukrainian. Without a placeholder, an instruction with the
  target language is added automatically.
- Selection capture time is written to the system log:
  `log show --last 10m --predicate 'process == "TextEnhancer"' | grep захват`.
