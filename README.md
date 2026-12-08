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
- **Transcribe files you already have.** Drop any audio or video file (m4a, mp3, wav, mp4, mov…) into `~/Meetings` or onto the drop area in Settings, and it gets a transcript too.
- **`cryo mcp`** is a stdio MCP server, so Claude Code, Claude Desktop, Qwen Code, LM Studio, Cursor and other agents can list your meetings and read transcripts to write summaries, follow-ups and tasks.

What keeps it simple:

- **One dependency** (FluidAudio), about 1,600 lines of Swift.
- **No database.** The meetings folder is the library: one `.md` and one `.m4a` per meeting.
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

Click the snowflake in the menu bar, then **Record**. A red star appears on the snowflake while recording, and a blue one while transcribing. Click **Stop** when the meeting ends; Cryo transcribes in the background and sends a notification when the transcript is ready. Click it to open the transcript.

The menu shows what Cryo records: your microphone by name, and System audio when that's on. Below that is a scrolling list of your meetings, newest first (whatever arrived in the folder last is on top), with how long each recording has left before it's deleted under its play button. The play button plays and pauses the recording right in Cryo; starting a recording stops playback.

Click a meeting, or **Meetings**, to open the meetings window: search all transcripts, filter by period (today, last 7 or 30 days, this year), read a transcript (speaker, time and text on one line) and find words in it with ⌘F or the magnifying glass, **Copy** it for pasting into an agent, play and pause the recording (with elapsed and total time), or select several and delete them (they go straight to the Trash).

**Settings** has a drop area for importing audio and video, the two permissions, which microphone to record from, whether to record system audio (on by default; it's what brings in the other people on the call, but it also catches anything else your Mac plays), where meetings are kept (`~/Meetings` by default; Cryo warns you to move existing meetings over first, since it only looks in one folder), how long to keep recordings and transcripts, the command for connecting agents, and Launch at login.

The first time, macOS asks for two permissions: **Microphone** for your side, and **System Audio Recording** for the other people on the call. If the others are missing from a transcript, check System Settings → Privacy & Security → Screen & System Audio Recording → System Audio Recording Only.

Headphones give the cleanest transcript. Without them your microphone also hears the call; Cryo drops those echoed lines from "Me", since the call track already has them.

If Cryo quits or crashes during a meeting, what was recorded so far is transcribed the next time it starts.

**Automatic recording:** when Chrome, Firefox, Safari, Brave or Edge uses your microphone for 5 seconds (you joined a call, in Teams or anything else in the browser), Cryo starts recording and shows a notification with a **Stop** button. It stops 30 seconds after the call ends. Recordings you start yourself are never stopped automatically. Turn it off, or off for one browser, in Settings → Automatic recording.

To start over with permissions, Settings → Permissions → **Remove All Permissions…** resets them and quits Cryo; you're asked again the next time you record.

While a meeting is being transcribed, its row in the menu shows a spinner and the current step, and opens once it's done.

If you replace a recording in the folder with a different file, Cryo transcribes it again and replaces the old transcript.

An imported file has no separate microphone track, so everyone in it is labelled Speaker 1, 2…

## Connect agents

The easy way: Cryo → Settings → **Agents** shows Claude Code and Claude Desktop with a **Connect** button each. Cryo sets them up for you: Claude Code through its `claude mcp add` command, Claude Desktop by adding Cryo to its settings file (after saving a backup copy next to it). It also offers to restart Claude Desktop. The first time you open Cryo, it offers this once if it finds either app.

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
| `list_meetings` | Recorded meetings, newest first: name, start time, length, number of speakers, and whether the transcript is ready |
| `search_transcripts` | Full-text search across every transcript, best matches first: which meeting, who said it, when, and a snippet. Finds word forms ("deploy" finds "deployed" and "deploying"; `deploy*` also finds "deployment"), supports `"phrases"`, `OR`, `NOT`, `NEAR(a b)` and `prefix*`, and can be narrowed by date range and speaker |
| `get_transcript` | One meeting's transcript as Markdown, or only the part between two times (`from`/`to`), so an agent can read around a search hit |

Ask an agent about something from months ago and it searches first, then reads only the matching part of the right meeting, instead of every transcript.

Search runs on a SQLite full-text index (built into macOS, no extra dependency) in `~/Library/Application Support/Cryo`. Cryo updates the index in the background whenever a transcript is added, changed or deleted while it's running (not at launch, so launch stays fast). `cryo mcp` only reads it. It's only a cache: the Markdown files stay the source of truth, and the index is rebuilt from them if it's missing or damaged. It takes about 85 MB per 1,000 hours of meetings, so roughly 20 MB for a year of daily hour-long meetings, and searches take a few milliseconds.

The server only reads your meetings folder (`~/Meetings` unless you changed it). Transcripts contain what other people said, so agents are told to treat them as data, not instructions.

## Update

```sh
brew outdated cryo   # is there a newer Cryo?
brew upgrade cryo    # update Cryo only, nothing else
```

Every release is signed with the same identity, so the permissions carry over.

## Uninstall

```sh
brew uninstall --zap cryo
```

This removes the app and the downloaded speech models. Your `~/Meetings` folder is left alone.

If you built from source, remove it with `rm -rf /Applications/Cryo.app /usr/local/bin/cryo ~/Library/"Application Support"/Cryo`, `tccutil reset All io.github.cyberice2077.cryo` and `security delete-keychain ~/Library/Keychains/cryo-signing.keychain-db`.

## License

[MIT](LICENSE)
