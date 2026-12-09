# Status format

Agent Ring reads every `*.json` file in `~/.agent-ring/sessions/`, about every 2 seconds. Each file is one session: one agent, script or job. Anything that can write a file can drive the ring.

The easy way to write one is the `ring` command:

```bash
ring status <state> [title] [detail] [--session ID] [--tool NAME]
ring clear [--session ID | --all]
```

To write the file yourself, use `~/.agent-ring/sessions/<session-id>.json`:

```json
{
  "state": "step",
  "title": "Step 3 of 7",
  "detail": "Running tests · my-app",
  "tool": "My Tool",
  "project": "my-app",
  "updated": 1764633600
}
```

| Field | Required | Meaning |
|---|---|---|
| `state` | yes | One of the states below |
| `title` | yes | The main text in the pill |
| `detail` | no | The smaller text after it |
| `tool`, `project` | no | Labels, used as a fallback detail |
| `updated` | yes | Unix time in seconds. Old files are ignored (see below). |
| `app` | no | Bundle id of the app the agent runs in, e.g. `com.apple.Terminal`. `ring` fills it in from the environment. |

Write the file atomically: write to a temporary file in the same folder, then rename it over the real one. That way the app never reads half a file. Delete the file when the session ends.

## States

| State | Color | Use for |
|---|---|---|
| `ready` | gray | Session started, nothing running yet |
| `working` | gray | Busy |
| `step` | gray | Busy, with progress, e.g. "Step 3 of 7" |
| `thinking` | gray | Busy, model is thinking |
| `compacting` | gray | Busy, summarizing context |
| `idle` | gray | Nothing to report |
| `question` | **amber** | The agent asked something |
| `permission` | **amber** | The agent wants approval to do something |
| `done` | **amber** | Finished, waiting for the person. The ring shows "Done" for a few seconds, then an inner ring at the center instead |
| `error` | **amber** | Stopped because something went wrong |
| `attention` | **amber** | Anything else that needs a look |

## Which status is shown

- Any amber session wins over gray ones. Among equals, the most recently updated one wins.
- `done` and `error` turn gray once the person has seen them: the session's `app` is in front (it finished while they were looking at it, or they switched to it), or they opened the menu or dismissed the ring. The app records this in `~/.agent-ring/seen`. A `done` or `error` updated after that is amber again. Questions and permission requests stay amber until answered.
- If nothing is working and nothing needs the person, the ring shows no text, just particles, and the display can sleep normally.
- With more than one active session (working or needing the person), the detail ends in "· N active". Open sessions that are idle aren't counted, and if none are active the menu says "No agents working".
- A busy session (`working`, `step`, `thinking`, `compacting`) that hasn't updated in 30 minutes is treated as crashed and ignored. Any session older than 12 hours is ignored.
- While any session is busy, Agent Ring can stop the Mac from going to sleep while idle. This is the "Keep Mac Awake While Agents Work" setting.
- While the ring shows, the display stays on if a session is busy, or if a `question`, `permission` or `attention` was updated in the last 20 minutes. After that the display can sleep; the ring stays amber.
- With "Sleep When Agents Finish" on, the Mac sleeps once no session has been busy for 20 minutes and nobody has used the Mac for 20 minutes. Sessions waiting on a question count as finished. A busy session that stopped updating 30 minutes ago counts as crashed, so it can't keep the Mac up all night.

Set the `AGENT_RING_HOME` environment variable to use a folder other than `~/.agent-ring`.

## Knowing when the ring is on screen

When the ring appears or closes, Agent Ring posts a macOS distributed notification: `dev.agentring.didShow` or `dev.agentring.didHide`. Another app or script can listen for them, for example to pause something while you're away. To show or hide the ring yourself, use `ring show` and `ring hide`.

To turn on "Sleep When Agents Finish" from a script or an agent, run `ring sleep-when-done` (or post `dev.agentring.sleepWhenDone.on`); `ring sleep-when-done off` (or `dev.agentring.sleepWhenDone.off`) cancels it. It turns itself off when the Mac wakes.

