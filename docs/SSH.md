# SSH panes in Gastty

Open a saved connection with **File → Quick Connect** (⌘K), double-click it in the sidebar (⌘S), or use **Open in Right Split** in its contextual menu. A saved pane remembers the connection ID and the OpenSSH route it launched. A command typed into a shell, including another SSH login inside an existing session, does not change that identity. Nested SSH users should check the displayed destination carefully.

## Disconnect and restore

A clean exit closes the pane. Other exits leave the transcript available for scrolling and copying. An orange dot in the tab marks a disconnected selected pane. Disconnection clears the read-only lock. The transcript still rejects input, and a new connection starts unlocked. **File → Reconnect** (⌘R) replaces the disconnected pane with a fresh session using the current saved connection, jump host and credentials. Copy any output you need before reconnecting. Gastty never sends previous terminal input to the new session. Select a disconnected pane to see its exit status when known, **Reconnect** and **Close** above the terminal. If the connection was deleted, you can still close the pane from this header.

Layout restore remembers the saved UUID and opens a disconnected placeholder. It does not authenticate, restore a transcript or start a local shell in a remote directory. Manually started SSH sessions have the lifecycle of the local shell.

## Dropping files

- Drop files onto a terminal to insert shell-quoted paths at the cursor. Quoting targets POSIX shells. Ghostty may ask before pasting paths that include line breaks.
- Hold ⌥ while dropping regular files onto a saved SSH pane to upload. Verify the destination host and remote folder in the sheet. Use an absolute path, `~` or `~/folder`. The sheet can suggest an absolute path from OSC 7. The terminal cannot authenticate that path, so check it before sending.
- Uploads use the launched destination, identity, port and jump route through OpenSSH, with native askpass and reuse of configured control sockets. The server must offer SFTP v3. Each file is written with private permissions under a temporary name in the destination directory. Gastty asks before replacement and uses the OpenSSH POSIX rename extension for that step. A server without that extension can still receive new files.
- Cancel stops the transfer. If a hidden tab or another sheet prevents a replacement prompt, Gastty reports the interruption. Return to the tab and retry the remaining files. Already completed files remain. A connection loss or a forced stop can leave a hidden `.gastty-<UUID>` partial file. Directories and symbolic links are unsupported.

## Port forwards

In **File → Connections**, edit a connection, choose **Port Forwards**, select a type, enter the ports and click **Add or Update**. Choose **Done** and save the connection. Select an existing forward in the first menu to edit or remove it.

| Type | Listener | Destination |
| --- | --- | --- |
| Local (`-L`) | This Mac | Host and service port reached from the SSH server |
| Remote (`-R`) | SSH server | Host and service port reached from this Mac |
| SOCKS (`-D`) | This Mac | Selected by the SOCKS client |

The default bind address is `127.0.0.1`. Other computers may reach a service bound to `0.0.0.0` or `::`. The server can restrict remote listeners. Use ports 1–65535 and enter IPv6 addresses without brackets.

Opening a connection applies its forwards. A failed listener setup fails the login. To tie listener lifetime to the pane, Gastty requests a dedicated foreground SSH connection for saved forwards. These logins bypass shared control sockets, so the first terminfo setup can require separate authentication. The setup probe never opens the saved listeners.

For a tunnel without a shell, use **Start Tunnel Only** in the sidebar contextual menu. A green network icon and **Tunnel** label indicate that the SSH process is running, including while it connects. Every window shows the same running tunnels. Closing the last window leaves Gastty running while a tunnel is active. Click the Dock icon to open a terminal. If several tunnels stop unexpectedly, Gastty shows one alert at a time. After the last tunnel stops, automatic quit waits until you dismiss all alerts and close any remaining windows, including Connections, Settings and Security Keys. Choose **Stop Tunnel** in any sidebar to stop it. Editing or removing the connection or switching workspaces also stops the tunnel. Gastty asks before quitting with active tunnels. Stop it before opening a login that would need the same ports.

## Snippets

Open **Edit → Snippets** (⇧⌘S) at a shell prompt. Choose **New Snippet**, enter a name and a single line of text, and click **Save**. Snippets are global unless restricted to the current saved connection. **Insert** sends text only to the indicated pane. **Run immediately** is an explicit per-snippet option that also sends Return.

Use `{{folder}}` as an unquoted, whole argument, for example `ls {{folder}}`. **Fill In** asks for the value, quotes it for a POSIX shell and shows the resulting command for review. Review the current prompt and command before sending. Gastty cannot identify the foreground program inside a terminal.

Never put secrets in snippets. They are stored as plain text in `snippets.json` in the application's Application Support directory, shared across workspaces. The directory uses mode 0700 and the file uses mode 0600. Changes use a private atomic replacement.

## Broadcast

With at least two writable panes, choose **Edit → Broadcast Input to Tab** (⇧⌘B). Every receiving pane has a red border. A single **Stop Broadcasting** button appears above the terminal. Progress bars remain visible inside the border. Keystrokes and pasted text reach all writable panes in this tab, including local shells. Check each prompt first and turn broadcasting off before entering sensitive information. Snippet insertion and file drops target one pane.

Broadcast is unavailable while zoomed. It starts off and turns off on zoom, tab changes, split changes, read-only changes, SSH disconnection or reconnect. When Gastty detects secure input in any pane, it stops broadcasting and shows a notice. You must turn broadcasting back on yourself. Some remote programs and full-screen prompts do not expose password entry to the local terminal. Other windows never receive mirrored input. Change these shortcuts in **Settings → Keyboard**.
