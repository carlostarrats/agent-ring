# Integrations

`ring setup <tool>` adds hooks that call `ring hook <tool>`. Each tool sends its own event format, and Agent Ring turns those events into its states. Before any change, a backup of the config file goes to `~/.agent-ring/backups`. `ring uninstall <tool>` removes only the entries that contain `ring … hook <tool>`. Anything else in the file is left alone.

AI tools change their hook systems often. If something stops working, check the tool's current docs, and please open an issue.

| Tool | id | Config file | Events used | What you get |
|---|---|---|---|---|
| Claude Code | `claude` | `~/.claude/settings.json` (`hooks`) | SessionStart, UserPromptSubmit, Pre/PostToolUse, PermissionRequest, Notification, PreCompact, Stop, StopFailure, SessionEnd | Everything, including **Step X of Y** from its todo list, permission and question prompts, and errors |
| OpenAI Codex | `codex` | `~/.codex/hooks.json` | SessionStart, UserPromptSubmit, Pre/PostToolUse, PermissionRequest, Pre/PostCompact, Stop, Interrupt, SessionEnd | Working, the current tool, permission, compacting, done. **Run `/hooks` in Codex once to approve the hooks.** |
| GitHub Copilot CLI | `copilot` | `~/.copilot/hooks/agent-ring.json` (its own file) | sessionStart, userPromptSubmitted, pre/postToolUse, permissionRequest, notification, preCompact, agentStop, errorOccurred, sessionEnd | Everything except step counts |
| Google Antigravity CLI | `antigravity` | `~/.gemini/config/hooks.json` (an `agent-ring` group) | SessionStart, PreInvocation, PostToolUse, Stop | Working, the last tool used, done or error. Antigravity has no permission or notification event yet. |
| Gemini CLI (before Antigravity) | `gemini` | `~/.gemini/settings.json` (`hooks`) | SessionStart, BeforeAgent, Before/AfterTool, Notification, PreCompress, AfterAgent, SessionEnd | Working, the current tool, permission, done |
| Cursor (Grok Build agent) | `cursor` | `~/.cursor/hooks.json` | sessionStart, postToolUse(+Failure), afterShellExecution, afterFileEdit, afterAgentThought, preCompact, stop, sessionEnd | Working, done or error. Cursor has no permission event. Its CLI has been unreliable about user-level hooks, so if nothing shows, see below. |

## Safety choices

- **`ring hook` always exits 0.** For tools that expect JSON (Gemini, Antigravity, Cursor), it also prints `{}`. A crash or slow disk can never block or deny an agent's action.
- **No blocking hooks.** Agent Ring doesn't hook events where a bad reply would block the agent: Antigravity's `PreToolUse` and Cursor's `before…` hooks.
- **Fast.** The hook is a small native binary that writes one small file. It doesn't use the network.

## Anything else

For tools without hooks, or for your own scripts:

```bash
ring run -- <command ...>          # Working while it runs; Done or "Stopped with error" when it exits
ring status <state> "Title" "Detail"
```

Codex's older `notify` setting also works. It only reports "turn finished":

```toml
# ~/.codex/config.toml
notify = ["/Applications/Agent Ring.app/Contents/MacOS/ring", "hook", "codex"]
```

## Cursor CLI: if user-level hooks don't load

Some Cursor CLI versions only read project-level hooks. Copy the `hooks` block from `~/.cursor/hooks.json` into `<your project>/.cursor/hooks.json`.

## Adding a tool

1. Add a `translate<Tool>` function in `Sources/RingCore/Hooks.swift`. It maps the tool's event names to `AgentEvent`s.
2. Add an `Integration` in `Sources/RingCore/OtherIntegrations.swift` that knows how to add and remove the hook entries.
3. Add a row to this table.
