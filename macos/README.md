# Agent Bar on macOS

The main menu-bar icon lists open Claude Code and Codex conversations in VS Code. A smaller provider icon appears when a chat needs review. Hover to see the project and title, or click to open that provider’s oldest outstanding review. For windows that share a workspace or have no local folder or workspace file, VS Code may ask you to allow an Agent Bar link.

## Run from a checkout

Use Python 3.10 or later, Xcode Command Line Tools, and VS Code with the Claude Code or Codex extension. From the repository root, build the menu and install the bridge:

```sh
python3 -m venv .venv
.venv/bin/python -m pip install -e .
mkdir -p build
xcrun swiftc macos/MenuBar.swift macos/main.swift -o build/AgentBar
"/Applications/Visual Studio Code.app/Contents/Resources/app/bin/code" --install-extension \
  "$(.venv/bin/python -c 'from agent_bar.bridge import build; print(build())')"
```

Run **Developer: Reload Window** in any existing test window. Codex reports completed turns through its session files. For Claude’s turn events, install its hooks with the checkout’s interpreter before starting a test conversation:

```sh
.venv/bin/python -c 'from agent_bar import hooks; hooks.install("claude")'
```

Start `.venv/bin/agent-bar serve` in one terminal. In a second terminal, run `build/AgentBar "$PWD/.venv/bin/python"` from the repository root.

Open two VS Code windows with a different conversation in each. Finish a turn in the background window and click its provider icon. Check that the window comes forward, the correct conversation is selected, and its review clears. If the view changed during the click, Agent Bar keeps the review pending.

Choose **Quit Agent Bar** to close the menu and press Ctrl-C in the collector terminal to stop it. To remove the Claude hooks, run `.venv/bin/python -c 'from agent_bar import hooks; hooks.remove("claude")'` before removing the checkout. The bridge can be uninstalled from VS Code’s Extensions view.
