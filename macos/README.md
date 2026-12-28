# Agent Bar on macOS

Open **Agent Bar.app** and click the fedora logo. The dropdown has Chats, Git, Messages, Tickets, History, Quota and Info. The Claude and Codex buttons show how many of each provider’s open VS Code chats need review. Click a counter to open its oldest review, or a project button to go straight to that conversation. Click a weekly quota, activity, message or ticket count to open its view.

**Settings → Placement** moves the controls to the native menu bar, a second row at the top, a left or right sidebar, or the bottom of the primary display. Selecting an edge moves Settings there and shows the controls immediately. Bottom placement sits above a visible bottom Dock. The desktop positions follow the area macOS leaves for windows. By default, the fitted top row is transparent. Full-screen apps have their own Space. On a crowded native menu bar, macOS may hide some buttons. The logo and the two provider counters share one menu-bar item. Each has its own click action. Command-drag the group closer to the clock to keep it within reach.

For any desktop edge, choose **Settings → Placement → Bar background**. **Wallpaper** shows the desktop picture behind the controls. For **Solid color** or **Gradient**, click a swatch to pick its color. Each swatch has an **Opacity** slider from transparent (0%) to opaque (100%). The controls stay visible at every setting.

The sidebars are 52 points wide. When a sidebar opens, Agent Bar uses Accessibility to shift desktop widgets inward once. You can rearrange them afterward. Turn off **Settings → Placement → Move desktop widgets** to keep them in place. Where widgets still occupy the edge, the sidebar uses the longest clear stretch. If even the logo cannot fit, the controls move to the native menu bar.

The first time you use a screen edge with window fitting on, Agent Bar offers to open **Privacy & Security → Accessibility**. Turn on **Agent Bar** there to let it move and resize windows. If you choose **Not Now**, you can open the same pane later from **Settings → Window layout**.

With fitting on, Agent Bar moves or resizes windows that overlap the selected edge, including stacked windows. If a window still covers the bar after two seconds, the controls move to the native menu bar until the edge is clear. Turning fitting off pins the bar above regular windows. Native full screen gets the whole display.

Under **Settings → Review buttons**, choose which events get a shortcut. A quota stop counts as a usage limit. When finished queues are the only selected reason, the shortcut has an outline and a queue count. Right-click a project shortcut to mark its chat reviewed.

### Optional Queues and Cluster extensions

In **Settings → Optional extensions**, click **Connect** beside the view you want. Choose a local, mounted or synced ROTA collector folder. Queues needs `queue-progress.tsv`. Cluster needs `cluster-status.json`. Enable either independently. **Disconnect** removes its tab and indicators.

Queue dependencies and per-node allocations also use the scheduler paths recorded in the snapshots. To adjust queues, hosts or the pool from the dropdown, install and configure the ROTA command for the same pool on the Mac. The Queues tab shows **Pause** or **Resume** beside active queues. **Kill** requires a mounted ROTA share and asks for confirmation before stopping running jobs. **Adjust** opens the other controls. The [ROTA section of the guide](../docs/guide.md#the-rota-job-scheduler-optional) describes the scheduler data.

### Install from a checkout

Use Python 3.10 or later, Xcode Command Line Tools, and VS Code with the Claude Code or Codex extension. From the repository root:

```sh
python3 -m venv .venv
.venv/bin/python -m pip install -e .
"/Applications/Visual Studio Code.app/Contents/Resources/app/bin/code" --install-extension \
  "$(.venv/bin/python -c 'from agent_bar.bridge import build; print(build())')"
.venv/bin/python macos/build_app.py .venv/bin/python "$HOME/Applications/Agent Bar.app"
open "$HOME/Applications/Agent Bar.app"
```

The application starts its collector at launch. Keep the Python environment at the path used to build the app. For an update, quit the app from **Settings**, build into an empty destination and replace the previous bundle. macOS may ask for Accessibility access again after a local rebuild. If the switch is already on and Agent Bar still asks for access, remove the old Agent Bar entry in Accessibility, add the installed copy with **+**, and reopen the app.

Run **Developer: Reload Window** in each existing VS Code window. Codex records completed turns in its session files. For Claude turn events, install its hooks before starting a conversation:

```sh
.venv/bin/python -c 'from agent_bar import hooks; hooks.install("claude")'
```

For Codex to announce unread messages at the start of a prompt, install its hooks as well. In Codex, run `/hooks` and approve Agent Bar’s hooks when prompted.

```sh
.venv/bin/python -c 'from agent_bar import hooks; hooks.install("codex")'
```

With **Wake idle chats** off, send a message and check for the unread notice on the recipient’s next prompt. To let messages start a turn, enable **Settings → Agent messages** and **Wake idle chats**. **Resume Claude after reset** also requires both switches.

For a quick check, finish a turn in a background VS Code window and click its project button. The correct chat should come forward and its review should clear. When several windows share a workspace, VS Code may ask you to allow an Agent Bar link.

To uninstall, quit Agent Bar, remove its VS Code extension, and run `.venv/bin/python -c 'from agent_bar import hooks; hooks.remove("claude"); hooks.remove("codex")'` before removing the app and its Python environment.
