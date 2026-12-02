# Agent Bar on macOS

Click **AB** on the right side of the menu bar to list open VS Code chats. The orange **✳** (Claude) and teal **⌘** (Codex) counters show chats needing review / chats open. Both stay visible at `0/0`. Click a counter to open its oldest review, or to list that provider’s chats when none need review.

The primary display also has a translucent second row with provider counters, working and waiting counts, and one-click reviews. A window that reaches the menu bar takes precedence over the row. To see both, leave 28 points above the window (in Rectangle, use a 28-point top screen-edge gap for Maximize). Click **AB → Hide second row** to use just the native menu bar.

Each chat awaiting review also gets a project button with its provider’s icon. If several belong to the same project, the buttons are numbered from the oldest review. Hover for the full title or click to open that exact conversation.

macOS can hide items when the menu bar fills up, particularly on a display with a camera housing. Command-drag **AB** or a counter nearer the clock to keep it in reach. All chats are also available from **AB**. For windows that share a workspace or have no local folder or workspace file, VS Code may ask you to allow an Agent Bar link.

## Run from a checkout

Use Python 3.10 or later, Xcode Command Line Tools, and VS Code with the Claude Code or Codex extension. From the repository root, build the menu and install the bridge:

```sh
python3 -m venv .venv
.venv/bin/python -m pip install -e .
mkdir -p build
xcrun swiftc macos/*.swift -o build/AgentBar
"/Applications/Visual Studio Code.app/Contents/Resources/app/bin/code" --install-extension \
  "$(.venv/bin/python -c 'from agent_bar.bridge import build; print(build())')"
```

Run **Developer: Reload Window** in any existing test window. Codex reports completed turns through its session files. For Claude’s turn events, install its hooks with the checkout’s interpreter before starting a test conversation:

```sh
.venv/bin/python -c 'from agent_bar import hooks; hooks.install("claude")'
```

Start `.venv/bin/agent-bar serve` in one terminal. In a second terminal, run `build/AgentBar "$PWD/.venv/bin/python"` from the repository root.

Open two VS Code windows with a different conversation in each. Finish a turn in the background window and click its project button. Check that the window comes forward, the correct conversation is selected, and its review clears. If the view changed during the click, Agent Bar keeps the review pending.

Choose **Quit Agent Bar** to close the menu and press Ctrl-C in the collector terminal to stop it. To remove the Claude hooks, run `.venv/bin/python -c 'from agent_bar import hooks; hooks.remove("claude")'` before removing the checkout. The bridge can be uninstalled from VS Code’s Extensions view.
