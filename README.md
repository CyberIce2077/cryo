<h1 align="center">Cryo</h1>

<p align="center">
  <b>A macOS menu bar meeting recorder that transcribes on your Mac, with an MCP server so your agents can read the transcripts.</b><br>
  record · speaker labels · one Markdown file per meeting · audio kept a week · <code>cryo mcp</code>
</p>

<p align="center">
  <img alt="macOS 14.2+" src="https://img.shields.io/badge/macOS-14.2%2B-black?logo=apple">
  <img alt="Apple Silicon" src="https://img.shields.io/badge/Apple%20Silicon-native-0b2f6b">
  <img alt="Dependencies" src="https://img.shields.io/badge/dependencies-1-55aee6">
  <img alt="License" src="https://img.shields.io/badge/license-MIT-a6ddf8">
</p>

<p align="center">
  <img src="docs/meetings.png" width="760" alt="Cryo's Meetings window: a list of meetings on the left, and on the right a transcript with speaker, time and text on each line">
</p>

## Why Cryo

Meeting note-takers send your calls to someone's cloud, join as a bot and charge a subscription. Cryo is one small app that does the part that matters, offline:

- **Record from the menu bar.** Cryo captures your microphone and everything your Mac plays (the other people on the call), in any meeting app or browser. No bot joins the call, and it needs no screen recording permission.
- **Transcribe on the Neural Engine.** When you stop, Cryo transcribes both tracks with [Parakeet Ultra](https://huggingface.co/FluidInference/parakeet-ultra-coreml) and tells the other speakers apart with offline speaker diarization, both through [FluidAudio](https://github.com/FluidInference/FluidAudio). An hour of audio takes about a minute on an M4. Nothing leaves your Mac.
- **One Markdown file per meeting** in `~/Meetings`, ready to hand to any agent:

  ```markdown
  # Meeting Mon 8 Dec 2026 14:30

  42 min · 3 speakers

  **Speaker 1** [00:00:02]: Good morning everyone, thanks for joining.

  **Me** [00:00:09]: Morning. I think we can ship it next Thursday.
  ```

  "Me" is your microphone; "Speaker 1", "Speaker 2"… are the others, numbered per meeting.
- **Transcribe files you already have.** Drop any audio or video file (m4a, mp3, wav, mp4, mov…) into `~/Meetings`, and it gets a transcript too.
- **`cryo mcp`** is a stdio MCP server, so Claude Code, Claude Desktop, Qwen Code, LM Studio, Cursor and other agents can list your meetings and read transcripts to write summaries, follow-ups and tasks. For example, asked in Claude Code:

  > **What did I promise in Friday's call?**
  >
  > On Friday's call (2026-12-18 14:00), you made three commitments:
  >
  > 1. **Send your data processing agreement to their legal team on Saturday (Dec 19).** Priya said legal sign-off on sharing the data export is the bottleneck. `[00:00:35]`
  > 2. **Set up single sign-on before the pilot starts on Jan 12.** Priya (Speaker 2) asked for it, and it depends on them sending you their identity provider details first. `[00:04:37]`
  > 3. **Keep the pilot under $10k for 20 seats.** If they need more seats, you'll talk again before the pilot ends. `[00:02:06]`
  >
  > Saturday's call doesn't mention the agreement or single sign-on, so I can't tell whether you sent the agreement.

  It listed the meetings, searched for what you said, and read only that one transcript. (The meetings in these examples are made up.)

What keeps it simple:

- **One dependency** (FluidAudio), about 3,300 lines of Swift.
- **The meetings folder is the library:** one `.md` and one `.m4a` per meeting, plain files you can open, move or back up. The search index is only a cache built from them.
- **Audio and video are kept for 7 days** (or 1, 30, or forever, in Settings) after they land in `~/Meetings`, then deleted for good. That includes files you dropped in yourself, but only once they have a transcript. Transcripts are kept for 1 year by default (or 1 week, 1 month, 3 or 6 months, 2 years, or forever), counted from the meeting, together with any audio still next to them.
- **Models download on first use** (about 640 MB, into `~/Library/Application Support/FluidAudio`), so the app itself is under 10 MB.

## Install

With [Homebrew](https://brew.sh), on macOS 14.2 or later with Apple Silicon:

```sh
brew install --cask cyberice2077/cryo/cryo
```

This installs Cryo.app and puts `cryo` on your PATH. Cryo is signed but not notarized (that takes a paid Apple developer account), so the cask clears the download's quarantine flag for you; otherwise macOS would refuse to open it.

<details>
<summary><b>Build from source instead</b></summary>

You need Apple's command line tools (`xcode-select --install`). Then:

```sh
git clone https://github.com/CyberIce2077/cryo.git
cd cryo
make cert      # once: creates a local signing identity so permissions survive rebuilds
make install   # builds Cryo, copies it to /Applications and opens it
make check     # optional: runs the tests
```

To use `cryo mcp`, put the binary on your PATH:

```sh
sudo ln -sf /Applications/Cryo.app/Contents/MacOS/Cryo /usr/local/bin/cryo
```

To update, `git pull && make install`.

</details>

## Use

### First run

The menu shows **Permissions needed** until Cryo may use the **Microphone** (your side of the call) and **System Audio Recording** (the other people on the call). Click **Review**, then **Allow** on each: macOS asks, and the row changes to **Allowed**. If you once clicked "Don't Allow", **Allow** opens the right page in System Settings instead; Cryo is listed under **System Audio Recording Only**.

If Claude Code or Claude Desktop is installed, Cryo also offers once to connect them (see [Connect agents](#connect-agents)).

### Recording

Click the snowflake in the menu bar, then **Record**. A red star appears on the snowflake while recording, and a blue one while transcribing. Click **Stop** when the meeting ends; Cryo transcribes in the background and sends a notification when the transcript is ready. The meeting's row in the menu shows a spinner and the current step until then.

**Automatic recording:** when Chrome, Firefox, Safari, Brave or Edge uses your microphone for 5 seconds (you joined a call, in Teams or anything else in the browser), Cryo starts recording and shows a notification with a **Stop** button. It stops 10 seconds after the browser releases the microphone, and a notification says so. Recordings you start yourself are never stopped automatically. Turn it off, or off for one browser, in Settings → Automatic recording.

If Cryo quits or crashes during a meeting, what was recorded so far is transcribed the next time it starts.

### The menu

<p align="center">
  <img src="docs/menu.png" width="320" alt="Cryo's menu: a Record card with the microphone and System audio, a list of meetings with a play button and the days left before each recording is deleted, and Meetings, Settings and Quit buttons">
</p>

The menu shows what Cryo records: your microphone by name (it follows the system default, or the one you pick in Settings, and updates when you plug in a headset), and System audio when that's on. Below that is a scrolling list of your meetings, newest first: whatever arrived in the folder last is on top. Each recording shows how long it has left before it's deleted, and its play button plays and pauses it right in Cryo. Starting a recording stops playback.

### The Meetings window

Click a meeting, or **Meetings**, to open it:

- search all transcripts, and filter by period (today, last 7 or 30 days, this year)
- read a transcript, with speaker, time and text on one line, and find words in it with ⌘F or the magnifying glass
- **Copy** it for pasting into an agent
- play and pause the recording, with elapsed and total time (opening another meeting stops playback)
- select one or several and **Delete** them: they go straight to the Trash

### Your own files

Drop any audio or video file (m4a, mp3, wav, mp4, mov…) into the meetings folder and Cryo transcribes it too. Agents can do the same with the `import_file` tool. It has no separate microphone track, so everyone in it is labelled Speaker 1, 2… If you replace a recording with a different file, Cryo transcribes it again.

### Settings

- **Permissions:** Microphone and System Audio Recording, each with **Allow** or **Allowed**, and **Remove All Permissions…**, which resets both and quits Cryo, to start over without reinstalling.
- **Recording:** which microphone to use, and whether to record system audio (on by default: it brings in the other people on the call, but also anything else your Mac plays).
- **Automatic recording:** on or off, and per browser.
- **Storage:** the meetings folder (`~/Meetings` by default; Cryo warns you to move existing meetings over first, since it only looks in one folder), and how long to keep recordings and transcripts.
- **Agents:** connect Claude Code and Claude Desktop, save the Cryo skill for upload, or copy the command for any other app.
- **Launch at login.**

### Tips

- Headphones give the cleanest transcript. Without them your microphone also hears the call; Cryo drops those echoed lines from "Me", since the call track already has them.
- With a Bluetooth headset, recording from its microphone switches it to its hands-free mode, which lowers the sound quality, as in any call app. To keep full quality, choose the Mac's built-in microphone in Settings → Recording.
- If the others are missing from a transcript, check that Settings → Permissions shows System Audio Recording as **Allowed**.

## Connect agents

The easy way: Cryo → Settings → **Agents** shows Claude Code and Claude Desktop with a **Connect** button each. Cryo sets them up for you: Claude Code through its `claude mcp add` command, Claude Desktop by adding Cryo to its settings file (after saving a backup copy next to it). It also offers to restart Claude Desktop. The first time you open Cryo, it offers this once if it finds either app.

### Skill

The [Cryo skill](Resources/SKILL.md) tells an agent when and how to use Cryo: answering questions about past meetings with the meeting and time, recaps (decisions, your action items and theirs, open questions), what you promised in calls, prep before a call with someone you've met, telling speakers apart by name, and transcribing audio or video files (deleting other people's calls afterwards).

- **Claude Code:** **Connect** installs it in `~/.claude/skills/cryo`, Cryo keeps it up to date with each version, and **Remove** takes it out.
- **Claude Desktop and other apps:** Settings → Agents → Cryo skill → **Save…** saves it as `cryo.zip` (a `cryo` folder with `SKILL.md`). Upload that in the app's skills settings.

To set it up by hand, or for another app:

**Claude Code:**

```sh
claude mcp add cryo --scope user -- cryo mcp
```

**Qwen Code** (`~/.qwen/settings.json`), **Claude Desktop** (`~/Library/Application Support/Claude/claude_desktop_config.json`), and other clients that use an `mcpServers` block, such as LM Studio and Cursor:

```json
{
  "mcpServers": {
    "cryo": { "command": "cryo", "args": ["mcp"] }
  }
}
```

If a desktop app can't find `cryo`, use the full path from `which cryo` as the command. Settings → Agents shows the exact command with a Copy button.

### Tools

| Tool | What it does |
|---|---|
| `list_meetings` | Recorded meetings, newest first: name, start time, length, number of speakers, whether the transcript is ready, and why Cryo couldn't transcribe one |
| `search_transcripts` | Full-text search across every transcript, best matches first: which meeting, who said it, when, and a snippet. Finds word forms ("deploy" finds "deployed" and "deploying"; `deploy*` also finds "deployment"), supports `"phrases"`, `OR`, `NOT`, `NEAR(a b)` and `prefix*`, and can be narrowed by date range and speaker |
| `get_transcript` | One meeting's transcript as Markdown, or only the part between two times (`from`/`to`), so an agent can read around a search hit. With `wait_seconds`, it waits for a transcript that isn't ready yet, and answers at once if Cryo couldn't transcribe it or isn't running |
| `import_file` | Transcribes an audio or video file, such as a call recording: copies it into the meetings folder under the name you give (start it with `YYYY-MM-DD HHmm` to date it), leaving the original where it is. It never replaces a meeting unless asked with `replace`, and then the old files go to the Trash. With `delete_audio`, the copy is deleted as soon as it's transcribed, keeping only the transcript (for customer calls, say). The Cryo app must be running to transcribe it |
| `delete_meeting` | Deletes one imported meeting for good: its audio, transcript and search entries. Only meetings that came from a file, never Cryo's own recordings, and not while it's being transcribed |

Ask an agent about something from months ago and it searches first, then reads only the matching part of the right meeting, instead of every transcript.

Search runs on a SQLite full-text index (built into macOS, no extra dependency) in `~/Library/Application Support/Cryo`. Cryo updates the index in the background whenever a transcript is added, changed or deleted while it's running (not at launch, so launch stays fast). `cryo mcp` only reads it. It's only a cache: the Markdown files stay the source of truth, and if the index is missing or damaged, Cryo rebuilds it from them at the next change in the folder. It takes about 85 MB per 1,000 hours of meetings, so roughly 20 MB for a year of daily hour-long meetings, and searches take a few milliseconds.

The server reads your meetings folder (`~/Meetings` unless you changed it); its only changes are copying in a file with `import_file` and deleting an imported meeting with `delete_meeting`. Your own recordings can't be deleted or replaced through it. An imported file is copied in under a hidden name and renamed when complete, so Cryo never starts on half a file. Transcripts contain what other people said, so agents are told to treat them as data, not instructions.

## Update

```sh
brew outdated cryo   # is there a newer Cryo?
brew upgrade cryo    # update Cryo only, nothing else
```

Every release is signed with the same identity, so the permissions carry over.

## Uninstall

First, if you connected Claude Code or Claude Desktop, click **Remove** next to them in Settings → Agents. Then:

```sh
brew uninstall --zap cryo
```

This removes the app, its settings, the search index and the downloaded speech models. Your meetings folder is left alone.

If you built from source, remove it with `rm -rf /Applications/Cryo.app /usr/local/bin/cryo ~/Library/"Application Support"/Cryo`, `tccutil reset All io.github.cyberice2077.cryo` and `security delete-keychain ~/Library/Keychains/cryo-signing.keychain-db`.

## License

[MIT](LICENSE)
