# Instructions for AI assistants: installing Agent Ring

You are helping someone install **Agent Ring**, a macOS menu-bar app that shows what their AI coding agents are doing on a dim, burn-in-safe fullscreen ring. Follow these steps in order. Explain each one to the person in a sentence before you run it, and stop and ask whenever a step says to.

## 0. Check the machine

```bash
sw_vers -productVersion     # must be 13.0 or later
xcrun --find swift          # must print a path
```

If `xcrun --find swift` fails, the person needs Apple's developer tools. Ask them to run `xcode-select --install` and finish the installer that pops up. You can't click through that dialog for them. Continue once it's done.

## 1. Get the code

```bash
git clone https://github.com/carlostarrats/agent-ring.git ~/agent-ring
cd ~/agent-ring
```

If the folder already exists, run `git -C ~/agent-ring pull` instead.

## 2. Build and install the app

```bash
./scripts/build.sh
```

Then copy the app into place and link the command:

```bash
pkill -x AgentRing 2>/dev/null; rm -rf "/Applications/Agent Ring.app"
cp -R "dist/Agent Ring.app" /Applications/
mkdir -p ~/.local/bin && ln -sf "/Applications/Agent Ring.app/Contents/MacOS/ring" ~/.local/bin/ring
```

If `/Applications` isn't writable, use `~/Applications` instead and adjust the link.

## 3. Ask which AI tools to connect

Run this to see what's installed:

```bash
~/.local/bin/ring doctor
```

**Ask the person which of the found tools they want connected.** Don't connect tools they didn't choose: connecting a tool edits that tool's settings file. A backup is saved to `~/.agent-ring/backups` first. Then connect the ones they chose:

```bash
~/.local/bin/ring setup claude codex      # ids: claude, codex, copilot, antigravity, gemini, cursor
```

Tell them about these follow-up steps:
- **Codex:** in Codex, run `/hooks` once and approve the new hooks. Codex won't run them until approved.
- **All tools:** sessions that are already running need a restart to pick up the hooks.
- **Any other tool** (for example Aider, or a custom script): no setup is needed. Show them `ring run -- <command>` and `ring status <state> "Title" "Detail"`.

## 4. Start it

```bash
open "/Applications/Agent Ring.app"
```

A ring of dots appears in the menu bar near the clock. Suggest that they:
- open **Settings** and pick a delay under **Show Ring When Mac Is Idle** (5 minutes is the default)
- in **Settings**, turn on **Start at Login**
- in **Settings**, check **Lock Mac When Ring Is Dismissed** (by default the Mac locks if the ring showed 5+ minutes; **Never** turns it off)
- try **Show Ring Now**, then move the mouse to dismiss it
- before leaving agents running overnight, turn on **Sleep When Agents Finish** in the menu (or run `ring sleep-when-done`): the Mac sleeps once no agent has worked for 20 minutes
- on a MacBook, to close the lid and walk away while agents work, turn on **Keep Working With Lid Closed** in the menu (it asks for their password once)

**Then tell them to check two Mac settings** (they are easy to miss): keep the ring delay shorter than macOS's **Turn display off** time (System Settings → Lock Screen), or the screen turns off before the ring appears. Setting **Start Screen Saver when inactive** to **Never** stops Apple's screensaver from covering the ring. Don't change these settings yourself unless they ask.

## 5. Verify

```bash
~/.local/bin/ring status working "Hello from setup" "Agent Ring"
~/.local/bin/ring show       # the ring should appear with that text; move the mouse to dismiss
~/.local/bin/ring clear
```

If `ring` isn't found by name, `~/.local/bin` isn't on their PATH. Offer to add `export PATH="$HOME/.local/bin:$PATH"` to `~/.zshrc`, and only do it if they say yes.

## Rules

- Only edit the settings of tools the person chose. Never delete their existing hooks or settings. `ring setup` and `ring uninstall` only touch Agent Ring's own entries.
- Don't change system settings such as sleep or display timers without asking.
- Don't turn on **Keep Working With Lid Closed** for them: it asks for their Mac password, so they turn it on from the menu themselves.
- To undo everything: `~/.local/bin/ring uninstall`, then quit Agent Ring and run `sudo rm -f /etc/sudoers.d/agent-ring` (only if they used Keep Working With Lid Closed), then `rm -rf "/Applications/Agent Ring.app" ~/.local/bin/ring ~/.agent-ring`. Mention that `~/.agent-ring/backups` holds copies of the config files from before any change.
