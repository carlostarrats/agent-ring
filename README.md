<p align="center"><img src="docs/icon.png" width="128" alt="Agent Ring icon"></p>

<h1 align="center">Agent Ring</h1>

<p align="center">A quiet, burn-in-safe screen for your Mac that shows what your AI coding agent is doing while you're away.</p>

<p align="center">
  <img src="docs/screenshot-working.png" width="420" alt="Agent Ring showing Step 3 of 7, Running tests">
  <img src="docs/screenshot-attention.png" width="420" alt="Agent Ring in amber showing Needs permission">
</p>
<p align="center"><sub>Screenshots are brightened so they read here. On your screen the ring is dimmer on purpose.</sub></p>

## Why

AI agents like Claude Code, Codex or Copilot can run for a long time. If your Mac sleeps, the work can stop. If it never sleeps, the same window sits on screen for hours.

Agent Ring fills the gap. When you step away, the screen goes black except for a slowly turning ring of particles and a small, dim status pill. From across the room you can tell:

- **Gray:** all good. It's working, on step 3 of 7, compacting, and so on.
- **Amber:** come look. It needs permission, it has a question, it's done, or it hit an error.

When an agent finishes, "Done" shows for a few seconds, then a smaller inner ring fades in at the center and stays, like the dot in the menu-bar icon, so you can tell it's done from across the room even where the color is hard to make out.

A Done or an error only turns amber if you're not already looking at it. If the agent finishes while its app is in front, nothing changes. If you're in another app, it turns amber, and switching back to the agent's app clears it. Questions and permission requests stay amber until you answer them.

Nothing on screen stays still: the particles orbit and twinkle, the pill and the inner ring breathe, and the whole scene drifts slowly. That protects OLED and other screens from burn-in. While an agent is working, Agent Ring can also keep your Mac from sleeping, so you don't need to leave "never sleep" on all the time.

## Features

- **Menu-bar app.** A small ring of dots sits next to the clock and turns amber when an agent needs you. From there you can show the ring now, have the Mac sleep once agents finish, choose when the ring shows by itself, and connect your AI tools.
- **Shows itself when you're idle, like a screensaver.** Pick a delay from 1 to 30 minutes, or never. Move the mouse or press a key to dismiss it.
- **Stays out of the way.** It never shows while your Mac is asleep, locked, or has its screen off, or while a video, video call or presentation is on screen. After you wake or unlock your Mac, it waits until you've used it and then left it for the full delay.
- **Works with the big AI coding tools:** Claude Code, OpenAI Codex, GitHub Copilot CLI, Google Antigravity (and the older Gemini CLI), and Cursor.
- **Works with anything else too.** `ring run -- <any command>` shows Working while a command runs and Done when it exits. `ring status …` lets any script set the status.
- **A plain screensaver when no agent is busy.** With nothing working and nothing waiting on you, the ring shows just the particles, no text, and your display sleeps on its normal schedule.
- **Still locks your Mac.** If you've been away, dismissing the ring locks the Mac, so nobody can walk up and use it.
- **Keeps your Mac awake only while agents work,** and keeps the display on while an agent is working or has just asked you something. A question nobody answers lets the display sleep after 20 minutes.
- **Keeps working with the lid closed.** Turn on **Keep Working With Lid Closed**, close your MacBook and walk away: agents keep running while the screen is off, so nothing burns in. Closing the lid locks the Mac, so opening it asks for your password. It sleeps as soon as no agent is working, if it gets too hot, or if the battery drops below 15%.
- **Sleeps your Mac when the night's work is done.** Turn on **Sleep When Agents Finish** before bed. Once no agent has worked for 20 minutes and nobody has touched the Mac, it goes to sleep, even if a leftover dev server or browser tab would keep it awake. Nothing is closed: every app and session is right where you left it in the morning.
- **Doesn't nag.** If an agent finishes while you're in its app, nothing turns amber. If you're elsewhere it does, and switching back clears it.
- **Several sessions at once:** whichever session needs you is shown first.
- **Light on battery.** In the background it uses about a quarter of a percent of one CPU core. The ring is drawn with Metal: all 5,000 particles in one draw call on the graphics chip, 24 times a second. While it shows, the app uses about 2–3% of one core, and because it covers your desktop, your Mac as a whole does less work than usual.
- **Private.** Everything stays on your Mac. There's no network access, analytics or account. Status is a few small JSON files in `~/.agent-ring`.

## Install

### Option A: let your AI assistant do it

Open Claude Code, Codex, Copilot, Gemini/Antigravity, Cursor or any assistant that can run commands on your Mac, and paste:

> Install Agent Ring from https://github.com/carlostarrats/agent-ring on this Mac. Follow the instructions in its AGENTS.md, and ask me which AI tools I want it connected to.

[AGENTS.md](AGENTS.md) has step-by-step instructions written for AI assistants.

### Option B: build it yourself (about a minute)

You need macOS 13 or later and Apple's developer tools. If you don't have them, `xcode-select --install` installs them.

```bash
git clone https://github.com/carlostarrats/agent-ring.git
cd agent-ring
./install.sh
```

The script builds the app, installs it to `/Applications`, adds the `ring` command, and asks which AI tools to connect. A ring of dots then appears in your menu bar.

### Option C: download the app

Download `Agent-Ring-x.y.z.zip` from [Releases](https://github.com/carlostarrats/agent-ring/releases), unzip it, and drag **Agent Ring** to Applications.

The app isn't notarized by Apple, so the first time you open it, macOS will warn you. Try to open it once, then go to System Settings → Privacy & Security and click **Open Anyway**. Building it yourself (Option B) avoids this. Then connect your tools from the menu bar, under **AI Tools**.

### After installing: check two Mac settings

Agent Ring works alongside your Mac's own screen settings. Open **System Settings → Lock Screen** and check:

1. **Start Screen Saver when inactive → Never.** Otherwise Apple's screensaver comes on instead of the ring.
2. **Turn display off when inactive** (on battery and on power adapter) **is longer than the ring's idle delay**, which is 5 minutes unless you change it. If the screen turns off first, you never see the ring. For example, 10 minutes on battery and 1 hour on power adapter work well.

If either setting would hide the ring, the Agent Ring menu shows a ⚠︎ warning. Click it to open Lock Screen settings.

While an agent is working, Agent Ring keeps the screen on anyway. When nothing is going on, these settings decide when the screen turns off, and **Require password after screen saver begins or display is turned off** still protects your Mac. Agent Ring's own **Lock Mac When Ring Is Dismissed** setting covers the time the ring is showing.

## Use

The menu is short: what your agents are doing right now, **Show Ring Now**, **Sleep When Agents Finish**, **Keep Working With Lid Closed** (MacBooks only), then two submenus.

| Menu | What's in it |
|---|---|
| **Show Ring Now** | Shows the ring right away, for example when you walk away. Move the mouse or press a key to hide it. |
| **Sleep When Agents Finish** | For tonight only. Once no agent has worked for 20 minutes and nobody has touched the Mac, it goes to sleep, the same as Apple menu → Sleep. An agent stuck on a question counts as finished, since nobody will answer it until morning. It turns itself off when the Mac wakes. |
| **Keep Working With Lid Closed** | Close the lid and agents keep working. See [Lid-closed mode](#lid-closed-mode) below. |
| **Settings → Show Ring When Mac Is Idle** | When you stop using your Mac for 1–30 minutes, the screen goes black and shows the ring. **Off** never shows it by itself. |
| **Settings → Lock Mac When Ring Is Dismissed** | If the ring has been showing at least this long (5 minutes by default), moving the mouse locks your Mac, so whoever is there needs your password. The ring keeps showing status while you're away. **Never** turns this off. |
| **Settings → Keep Mac Awake While Agents Work** | Stops your Mac from sleeping while an agent is working, so the work doesn't stop. Normal sleep returns when they finish. |
| **Settings → Start at Login** | Opens Agent Ring when you log in, so it's always in the menu bar. |
| **AI Tools** | Each tool shows **Connected**, **Not connected** or **Not installed**. Click one to connect or disconnect it. |

From the terminal (Options A and B add the `ring` command for you; if you downloaded the app, run `mkdir -p ~/.local/bin && ln -sf "/Applications/Agent Ring.app/Contents/MacOS/ring" ~/.local/bin/ring` first):

```bash
ring setup                 # connect AI tools (asks for each one it finds)
ring setup claude codex    # or name them
ring doctor                # what's connected, what's showing
ring show                  # show the ring now
ring sleep-when-done       # sleep the Mac once agents finish (tonight only); "off" cancels
ring uninstall             # disconnect every tool
```

## Lid-closed mode

Closing a MacBook's lid normally puts it to sleep, and that stops any agent running on it. With **Keep Working With Lid Closed** on:

- **While an agent works, closing the lid doesn't sleep the Mac.** The built-in screen turns off, so there's nothing to burn in, and the ring doesn't show.
- **Closing the lid locks the Mac,** so opening it asks for your password. If nothing is working, the Mac usually sleeps before the lock happens, and your usual password-after-sleep setting applies.
- **With the lid closed, the Mac sleeps as soon as:**
  - no agent has worked for a minute (finished, stopped with an error, or waiting on a question, because nobody is there to answer it),
  - macOS reports the Mac is running hot (it's already slowing down to cool off), or
  - it's on battery and below 15%.

  Sleep pauses everything where it is. Nothing is closed, and agents pick up when you open the lid. Agents running in the cloud aren't affected. The menu then shows why it slept, for example "Slept at 2:14 AM: Mac was too hot".
- **After it sleeps, it stays off until you open the lid,** so a brief wake-up in a bag can't start it again.
- **With an external display plugged in,** a closed lid means you're working docked: no lock and no forced sleep.

**The first time you turn it on,** macOS asks for your password. Keeping a Mac awake with the lid closed uses a system setting only an admin can change (`pmset disablesleep`). Agent Ring adds a one-line rule (`/etc/sudoers.d/agent-ring`) that lets it turn this one setting on and off, and nothing else.

**Good to know:**
- While an agent works, Apple menu → Sleep won't sleep the Mac. Turn the mode off first, or let the agent finish.
- **Wondering why your Mac slept, or didn't?** `~/.agent-ring/lid.log` lists each lid close and open, lock, sleep and its reason.
- An agent that stays silent for 30 minutes (say, one very long test run) counts as stopped, so a closed Mac sleeps then. The same rule means a crashed agent can't keep it awake for long.
- The setting survives crashes and restarts. Agent Ring turns it off whenever it starts or quits, and a tiny watchdog turns it off (and sleeps a closed Mac) if the app is force-quit, crashes or stops responding for 30 seconds. It only ever turns off a setting it turned on itself. If your Mac ever stops sleeping when you close the lid, run `sudo pmset -a disablesleep 0`.

## Using another AI tool, or your own scripts

Any tool, script or AI can drive the ring:

```bash
ring run -- aider                       # Working while it runs, then Done (or error if it fails)
ring run --name "nightly build" -- make release

ring status working "Deploying" "staging"
ring status attention "Build broke" "CI"
ring clear
```

Or write the JSON file yourself. See [docs/STATUS-FORMAT.md](docs/STATUS-FORMAT.md). For exactly what Agent Ring adds to each AI tool and which events it uses, see [docs/INTEGRATIONS.md](docs/INTEGRATIONS.md).

## Uninstall

```bash
ring uninstall                       # removes Agent Ring's hooks from every tool (your own hooks are kept)
# quit Agent Ring first, then, only if you used Keep Working With Lid Closed:
sudo rm -f /etc/sudoers.d/agent-ring
rm -rf "/Applications/Agent Ring.app" ~/.local/bin/ring ~/.agent-ring
```

Before Agent Ring changes a config file, it saves a copy in `~/.agent-ring/backups`. Copy anything you want to keep out of that folder before deleting `~/.agent-ring`.

## How it works

```
AI tool ──hook──▶ ring hook <tool> ──▶ ~/.agent-ring/sessions/<id>.json ──▶ Agent Ring.app ──▶ ring + menu bar
```

- **`ring`** is a small command-line tool, bundled inside the app. Each AI tool calls it from its own hook system. It turns that tool's events into one of the states and writes one small file per session. It always exits successfully, so it can never block your agent.
- **Agent Ring.app** reads those files every 2 seconds, picks the most important one, and drives the menu-bar icon and the fullscreen ring. The ring is drawn with Metal (`Sources/AgentRing/RingView.swift`). `Resources/ring.html` is the same animation as a web page: open it in a browser to see a demo.

## Build from source

```bash
swift build                 # debug build of the app and the ring command
./scripts/build.sh          # dist/Agent Ring.app (+ zip), universal for Apple silicon and Intel
```

It's plain Swift Package Manager with no dependencies. The code layout:

- `Sources/RingCore`: the status format, adapters for each tool, and hook install/uninstall
- `Sources/ring`: the command-line tool
- `Sources/AgentRing`: the menu-bar app
- `Sources/AgentRing/RingView.swift`: the ring, drawn with Metal
- `Resources/ring.html`: a browser demo of the same animation

## Contributing

Issues and pull requests are welcome, especially adapters for more AI tools. An adapter is one `translate…` function in `Sources/RingCore/Hooks.swift` plus an install entry in `Sources/RingCore/OtherIntegrations.swift`.

## License

[MIT](LICENSE)
