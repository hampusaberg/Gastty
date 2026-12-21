# SSH panes in Gastty

Open a saved connection with **File → Quick Connect** (⌘K), double-click it in the sidebar (⌘S), or use **Open in Right Split** in its contextual menu. A saved pane remembers the connection ID and the OpenSSH route it launched. A command typed into a shell, including another SSH login inside an existing session, does not change that identity. Nested SSH users should check the displayed destination carefully.

## Credentials and prompts

Open **File → Connections… → Credentials…** to add a user, an optional identity file and an optional login password. Choose the credential in the connection editor. The Password column uses one background Keychain lookup for attributes and caches the result while you scroll. **Unknown** means the lookup failed. Return to the window to refresh it. You can still select **Clear stored password** when the status is **Unknown**. Leave Password blank when editing to keep the current value, or select **Clear stored password**. If a Keychain change fails, Gastty tries to restore the previous metadata and shows the error. If rollback also fails, check both errors and the refreshed row before retrying.

For a matching SSH password prompt, check the account and host before choosing **Use Saved Password**. Gastty reads the password from Keychain only when you choose that button. A jump host has its own credential. A setup probe and a separate login can each ask once. Enter identity-file passphrases separately. Gastty never fills a passphrase, PIN, confirmation or ambiguous prompt with the saved password.

Quick Connect, saved panes and reconnect use the same launch path. Tunnels, SFTP uploads and key installation use the same bundled prompt helper when asking for credentials. Verification requires public-key authentication and receives no saved passwords. The helper uses a private Unix socket (0600) inside a per-session directory (0700). Gastty checks the local user, helper executable and process ancestry. Saved logins without a security key use the first `ssh` on Gastty’s `PATH`, including Homebrew and MacPorts installations. For passwords, passphrases and PINs, the helper must be launched by a process in that session whose executable resolves to a file named `ssh`. The helper reports rejected requests on standard error. On builds signed with a Developer ID, Gastty and the helper also verify each other’s signing identifier and team. The environment carries the socket address, helper path, prompt mode and timeout. Gastty sends passwords, passphrases and PINs to the helper through the socket. The helper replies to SSH through a pipe.

Gastty keeps SSH arguments separate and quotes each word where libghostty or OpenSSH requires a shell command. Enter paths literally, including spaces, quotes and Unicode. Temporary status, socket and terminal setup files contain no passwords. Startup cleanup skips live processes and removes recognized leftovers from interrupted sessions.

## Disconnect and restore

A clean exit closes the pane. Other exits leave the transcript available for scrolling and copying. An orange dot in the tab marks a disconnected selected pane. Disconnection clears the read-only lock. The transcript still rejects input, and a new connection starts unlocked. **File → Reconnect** (⌘R) replaces the disconnected pane with a fresh session using the current saved connection, jump host and credentials. Copy any output you need before reconnecting. Gastty never sends previous terminal input to the new session. Select a disconnected pane to see its exit status when known, **Reconnect** and **Close** above the terminal. If the connection was deleted, you can still close the pane from this header.

Layout restore remembers the saved UUID and opens a disconnected placeholder. It does not authenticate, restore a transcript or start a local shell in a remote directory. Manually started SSH sessions have the lifecycle of the local shell.

## YubiKey and PIV

### Using a saved connection without your key

When you select a PIV key under **Use YubiKey**, **Use normal SSH login if the YubiKey isn’t plugged in** is on by default, including for existing connections. Clear it to require the saved key path even when unplugged. A saved jump host has its own setting.

At each login, reconnect or tunnel start, Gastty checks the macOS USB registry once for a Yubico device. This check opens no card session and requests no PIN. If none is present, a message in the pane or tunnel window tells you when Gastty uses the same login as **Use YubiKey → Off**. Your SSH configuration, agent, default keys, identity file and credential apply as usual, including saved password prompts. Uploads keep the pane’s original route. Plug the key back in and reconnect to use it again.

Saved logins that use a key, including through a jump host, don’t share connections with other SSH sessions, even when your SSH configuration sets `ControlMaster`. A key login can’t reuse a connection opened without the key. Normal logins keep your sharing settings.

Any connected Yubico device, even a different key, keeps the saved key path. So does an uncertain check. FIDO handles don’t identify the device vendor, so they skip the automatic switch. Gastty never switches automatically after an authentication failure.

After a security key authentication failure, choose **Connect Without YubiKey** beside **Reconnect** for one normal login to both the destination and jump host. You can use Tab and Space to activate the button. **Reconnect** always checks the saved settings again. Neither action edits the connection. Key installation uses its own login, and verification always requires the new key.

### Setting up a key

Open **File → Security Keys…** (no default shortcut). Start with a spare key and a test server. Keep an independent login open until the new key is verified. **Device** shows the slot metadata, PIN attempts and certificate details. Setup requires readable metadata (firmware 5.3+). **Set Up** defaults to Apple’s built-in SSH provider, RSA-2048, 9A and Recommended. Gastty never switches slots automatically. Apple offers only RSA. Select Yubico for P-256 or supported Ed25519 keys.

On a new or reset key, change the factory PIV PIN and PUK, then choose **Protect Management Key…** in step 1. The FIDO2 PIN is separate and protects passkeys. If **Create Key…**, **Replace key in 9A…** or **Finish Certificate…** is disabled, look below the button for the first step to resolve.

| Slot | SSH setup |
| --- | --- |
| 9A · Authentication | Recommended. May already be used for Mac login. |
| 9C · Signature | Advanced. Requires installing and selecting Yubico’s libykcs11. Apple’s ssh-keychain.dylib can fail the extra login for signing. |
| 9D · Key management | Advanced, unverified for SSH. Only offered for creation when empty. |
| 9E · Card authentication | Advanced, unverified for SSH. Check PIN and touch carefully. |

**Replace key in 9A** permanently destroys the old private key. Check recovery access and remove the old public key from servers. The Gastty label is a hint from a matching certificate on a device-generated key. The date is the certificate’s validity start. Neither proves ownership. Keep an existing 9A key by leaving the slot alone.

| Device policy | Trade-off |
| --- | --- |
| PIN Never | **Convenient** with Touch Always. Anyone holding the plugged-in key can use it with a touch. Gastty signs on the card without a PIN. |
| PIN Once per session | **Recommended** with Touch Always. A new SSH process or jump may need another PIN. |
| PIN Always | **Strict** with Touch Always. Requires Yubico’s provider for per-signature PIN checks. |
| Touch Never | No physical approval. With PIN Never, any app running as you can use the key silently while it’s plugged in. |
| Touch Always | Touch for each signature, including each ProxyJump hop that signs with this key. |
| Touch Cached | Firmware 4.3+. More signatures can follow a touch for 15 seconds, including from other apps. Useful for ProxyJump or Git bursts. |

Choose **Custom** to mix policies. The device fixes both at generation. Changing either requires a new key and server installation. Even PIN Never needs your current PIN during setup. PIN Always verifies it again immediately before certificate signing. Touch whenever the key blinks for an expected operation. Stop after a rejection and check attempts. See the [setup walkthrough](yubikey-demo/README.md) for management keys, recovery and installation.

For **Touch Always** and **Touch Cached**, watch for **Touch your YubiKey** during certificate signing, installation and the verification login. Saved SSH panes also show it when Gastty’s private agent signs. Tap the gold contact when it blinks for an operation you started. A cached signature can dismiss the prompt immediately. **Cancel** stops the operation but can’t undo a key or server change already made.

For a **PIN Never** key saved by an earlier version, plug it in and open **File → Security Keys…** or click **Refresh** once before connecting. Gastty records the policy when it reads the matching key and slot. The saved public file and connection stay the same.

For saved logins, jump hosts, key installation and verification, tunnels and uploads, Gastty uses a private agent for that key. It checks the public key and PIN Never on the card before each signature. Agent forwarding and connection sharing are disabled for these routes. Touch the key whenever it blinks for an expected login, including a separate terminal setup connection. If signing fails because the key was removed, is busy or has changed, check Security Keys and try again. Gastty won’t retry with a PIN. Plain `ssh` in a shell still uses your SSH configuration and can prompt for a PIN through the PKCS#11 provider.

macOS needs a card identifier (CHUID) to discover the key. Creating, replacing or finishing a key adds and verifies this identifier only when the card confirms it is missing. Gastty preserves any existing CHUID.

If a key created with Gastty 0.8.0 has a certificate but no card identifier, choose **Device → Repair Card ID…**. Enter the PIV PIN and any requested custom management key. The repair leaves keys and certificates intact. Reinsert the YubiKey and click **Refresh**.

After an interruption, refresh and check the slot. **Finish Certificate…** uses the device directly and can complete a matching pending key even if libykcs11 is missing. Adding a non-RSA key or a key in 9C to Gastty still needs libykcs11. Keys requiring a PIN also need their SSH provider for login. For a pending key in 9A, **Replace the unfinished key instead** exposes the destructive replacement option.

Choose **Device → Add to Gastty** with the intended provider, then **Servers → Install Key…**. If the saved destination key is gone, the confirmation explains that installation will use the normal SSH login. A missing jump host key or unavailable provider still stops installation.

For saved connections with **Use YubiKey** off or a missing key, the confirmation offers to select the primary key after **Verified**. Clear the checkbox to keep the current setting. Gastty skips failed installs, existing keys and connections whose login or jump host changed during installation. Cancelling the batch leaves all settings unchanged. Entering an address never updates a saved connection.

For a failed signature, check the disconnected header and its tooltip. A rejected PIN means you should check attempts before trying again. For a blocked PIN, stop and use the PUK with Yubico tools. A truncated PKCS#11 token name in a PIN prompt is insufficient to identify a key.

Gastty writes new public references with mode 0600. Migration preserves read-only permissions. Opening or refreshing Security Keys compares them with the selected device. **Not on this key** in Servers or Export can mean a reset, a replacement or a different device. **Remove…** deletes the local reference and sets **Use YubiKey** to **Off** for all saved connections that use it, including jump hosts. Their next login uses ordinary SSH. Open sessions stay connected. Revoke server access separately.

## Dropped connections

When a connection drops while a remote program is running, that program cannot turn off the terminal modes it enabled. If you typed `ssh` in a local shell with Gastty's shell integration, Gastty turns off mouse reporting, the alternate screen and other leftover modes before the prompt returns. Background jobs such as `ssh -N host &` and commands with piped or redirected output are left alone. The cleanup does not run if your shell defines its own `ssh` function, or after you suspend `ssh` with `~^Z` and resume it. In those cases, and for other programs, choose **View → Reset Terminal**.

## Dropping files

- Drop files onto a terminal to insert shell-quoted paths at the cursor. Quoting targets POSIX shells. Ghostty may ask before pasting paths that include line breaks.
- Hold ⌥ while dropping regular files onto a saved SSH pane to upload. Verify the destination host and remote folder in the sheet. Use an absolute path, `~` or `~/folder`. The sheet can suggest an absolute path from OSC 7. The terminal cannot authenticate that path, so check it before sending.
- Uploads use the launched destination, identity, port and jump route through OpenSSH, with native askpass and reuse of configured control sockets except on security key routes. The server must offer SFTP v3. Each file is written with private permissions under a temporary name in the destination directory. Gastty asks before replacement and uses the OpenSSH POSIX rename extension for that step. A server without that extension can still receive new files.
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

For a tunnel without a shell, use **Start Tunnel Only** in the sidebar contextual menu. A green network icon and **Tunnel** label indicate that the SSH process is running, including while it connects. Every window shows the same running tunnels. Closing the last window leaves Gastty running while a tunnel is active. Click the Dock icon to open a terminal. If several tunnels stop unexpectedly, Gastty shows one alert at a time. After the last tunnel stops, automatic quit waits until you dismiss all alerts and close any remaining windows, including Connections, Settings and Security Keys. Choose **Stop Tunnel** in any sidebar to stop it. Changing **Use YubiKey** or its fallback checkbox leaves an open tunnel running. Other connection edits, removal or switching workspaces stop the tunnel. Gastty asks before quitting with active tunnels. Stop it before opening a login that would need the same ports.

## Snippets

Open **Edit → Snippets** (⇧⌘S) at a shell prompt. Choose **New Snippet**, enter a name and a single line of text, and click **Save**. Snippets are global unless restricted to the current saved connection. **Insert** sends text only to the indicated pane. **Run immediately** is an explicit per-snippet option that also sends Return.

Use `{{folder}}` as an unquoted, whole argument, for example `ls {{folder}}`. **Fill In** asks for the value, quotes it for a POSIX shell and shows the resulting command for review. Review the current prompt and command before sending. Gastty cannot identify the foreground program inside a terminal.

Never put secrets in snippets. They are stored as plain text in `snippets.json` in the application's Application Support directory, shared across workspaces. The directory uses mode 0700 and the file uses mode 0600. Changes use a private atomic replacement. If two copies edit the same snippet, the last save wins and the previous version remains in `snippets.json.bak` until the next change.

## Broadcast

With at least two writable panes, choose **Edit → Broadcast Input to Tab** (⇧⌘B). Every receiving pane has a red border. A single **Stop Broadcasting** button appears above the terminal. Progress bars remain visible inside the border. Keystrokes and pasted text reach all writable panes in this tab, including local shells. Check each prompt first and turn broadcasting off before entering sensitive information. Snippet insertion and file drops target one pane.

Broadcast is unavailable while zoomed. It starts off and turns off on zoom, tab changes, split changes, read-only changes, SSH disconnection or reconnect. When Gastty detects secure input in any pane, it stops broadcasting and shows a notice. You must turn broadcasting back on yourself. Some remote programs and full-screen prompts do not expose password entry to the local terminal. Other windows never receive mirrored input. Change these shortcuts in **Settings → Keyboard**.
