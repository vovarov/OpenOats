# Cashew — our meeting recorder

Cashew is our fork of [OpenOats](https://github.com/yazinsai/OpenOats): records calls on your Mac, transcribes them on-device,
writes Markdown notes, and shares team meetings through a private GitHub repo. Personal meetings never leave your Mac.

## What this build adds

- **Contexts.** Each meeting belongs to a Context (e.g. Fynex, Personal, Spanish class) with its own notes folder,
  language, notes prompt and vocabulary. Picked in the menu bar, by calendar-title keywords or call app, or the
  default. Move a meeting later from its right-click menu.
- **Team Contexts.** A Context marked *Team* writes into your clone of the team repo. Your name replaces "You", the
  note is committed and pushed, and the app pulls teammates' notes every 10 minutes.
- **Dictation.** Hold ⌥Space and speak, or tap it to start and tap again to stop. A "Listening…" pill shows next to the
  text cursor, and the text is pasted there. Transcribed on-device in under a second; no model stays in memory.
- **Starting a recording:** the red **New recording** button (⌘N) in the window, **one click** on the menu bar icon
  (right-click or ⌥-click for the menu), or **Record** in the "call detected" window that pops up when Zoom, Meet,
  Telegram, Slack or another call app starts a call.
- **Share with team:** the two-people button on a meeting moves it into the team Context and pushes it.
- Notes open in Obsidian when they're inside a vault.
- Spanish goes to Whisper (Parakeet drifts into English). Audio is deleted after processing by default.
- Upstream auto-updates are off, so the stock OpenOats doesn't replace this build.
- Summaries use Claude (Settings → AI → Anthropic, your API key); the ✨ button summarizes any meeting again.
- Signed with a local certificate (`scripts/setup_signing.sh`, run by the install script), so you allow
  Microphone, System Audio and Accessibility once and they survive updates. Settings → General → Permissions shows all of them.

## Install

```bash
git clone https://github.com/vovarov/OpenOats.git
cd OpenOats
./scripts/install_team.sh
```

Installs `/Applications/Cashew.app`. Needs the Xcode Command Line Tools (`xcode-select --install`). There's no
Developer ID signing yet, so the app is built on your Mac; to update, `git pull` and run the script again.

## First run

1. Allow **Microphone** and **System Audio Recording** when asked.
2. For dictation, allow Cashew in **System Settings → Privacy & Security → Accessibility** (needed to paste).
3. Ask for access to [fynex-ai/team-meetings](https://github.com/fynex-ai/team-meetings) (private), then clone it,
   e.g. `git clone https://github.com/fynex-ai/team-meetings.git ~/Documents/team-meetings` (inside your Obsidian
   vault if you use one). Your git must be able to push to it without a prompt (`gh auth login` or an SSH key).
4. **Cashew → Settings → Contexts:** set **Your name**; add the team Context, turn on **Team Context**, choose
   `meetings/` in your clone as its folder, and add calendar keywords. Add your own private Contexts as you like.
5. **Settings → AI:** choose a Notes backend (e.g. Anthropic with your key) for summaries, decisions and action items.
   Without one you get the transcript only.

## Rules of thumb

- One person records each call; others don't need to.
- Tell people on the call that it's being recorded.
- Agents reading the team repo follow its `AGENTS.md`: decisions and action items count, the transcript is context.

The team repo's starting files are in [`team-repo-template/`](team-repo-template/).
