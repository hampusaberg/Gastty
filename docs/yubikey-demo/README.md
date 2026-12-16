# YubiKey SSH in Gastty

Open **File → Security Keys…** in a Debug build. You can inspect a connected key without entering a PIN. The demo reads one device at a time. Click **Refresh** after plugging in a different key or finishing a command in a terminal tab. Use the eye beside the serial number to check which device is selected.

[Device inventory](device.png) · [Guided setup](setup.png)

## First try

1. Install [YubiKey Manager](https://formulae.brew.sh/formula/ykman) with `brew install ykman` if needed. The prototype was tested with ykman 5.9.1. It looks in the usual Apple Silicon and Intel Homebrew locations, including Yubico’s `/usr/local/bin/ykman`.
2. Connect one YubiKey. Open **Device** and expand **Certificate and public key**. Check the slot, certificate dates and PIN attempts. Do not guess a PIN or try factory codes on a used device.
3. For an existing PIV key, skip setup. If SSH can’t see it, try [Yubico’s PKCS#11 provider](https://developers.yubico.com/PIV/Guides/SSH_with_PIV_and_PKCS11.html) with `brew install yubico-piv-tool`, then refresh. Gastty checks Apple’s provider first, then looks for a matching public key in YKCS11. Choose **Add to Gastty** to save that provider’s identity. A public key can be exported even if neither provider offers it. Do not rely on that key for login until verified.
4. For an existing FIDO2 key, choose **Show Keys…** only if you know its PIN. Gastty filters the resident credential list to SSH entries. To use one, install `brew install openssh`, choose **Download SSH References…**, follow the OpenSSH prompts in the new tab and refresh. Download retrieves the SSH references for the device. Choose a passphrase when prompted.
5. Choose **Servers**. Start with one disposable test account that you already control. Select a saved connection or type `user@host:2222`, a hostname, an IPv4 address or `user@[IPv6]:port`. A missing username uses your local Mac account. Review the account list and click **Install**. Confirm the host fingerprint independently before accepting a new host, then authenticate with your existing login. Touch the key when it flashes.
6. Read the result in the new tab. An installation can succeed even when login verification fails. Keep a working session and your previous access until you have tested the replacement. Edit the saved connection and select its public identity under **Use YubiKey**. Connect from the sidebar or Quick Connect. Choose **Off** to return to the original connection settings.
7. For provisioning, choose **Export**. Copy the OpenSSH public key, save a `.pub` file, or copy a cloud-init snippet for the image’s default account. For eligible keys, copy the exact EC2 import command or confirm an import with your configured AWS CLI v2. Check the account and region first. Import registers a key pair for provisioning. It does not update existing instances.

## Setting up a spare, factory-fresh key

Use a spare for the first trial. Each change takes effect separately and immediately. There is no transaction or rollback. Avoid concurrent administration in another app.

1. Open **Set Up**. For PIV, change the factory PIN and recovery code (PUK) to separate values of 6–8 digits. Store the recovery code securely offline. Check [Yubico’s factory settings and retry guidance](https://docs.yubico.com/software/yubikey/tools/authenticator/auth-guide/piv-certificates.html) for a genuinely new device.
2. Choose **Protect Management Key…**. Gastty requires a changed PIN and a reported factory management key. ykman chooses the device’s current algorithm, normally TDES before firmware 5.7 and AES-192 from 5.7. It generates a random replacement and protects it with the PIN on the token. Custom management keys and older devices with insufficient metadata require separate administration.
3. For PIV, choose RSA-2048 and an empty slot, normally 9A. Confirm **Create Key…**, enter the PIV PIN, then touch the device when it flashes. The demo requires firmware 5.4+ to inspect key metadata and generate the certificate. It rechecks the serial-targeted slot for keys and certificate records. A successful generation is followed by a self-signed 10-year certificate for smart card discovery. If certificate creation fails, finish that certificate separately with ykman. Do not regenerate the key. Generating a certificate can also change the card’s CHUID.
4. For FIDO2, set a FIDO2 PIN if one is missing. This PIN covers all FIDO2 credentials. Select **Resident Ed25519-SK**. Leave only the intended authenticator attached since OpenSSH cannot select a YubiKey by serial. Confirm and complete OpenSSH’s PIN, touch and local passphrase prompts. A unique SSH application name avoids reusing an existing resident credential.
5. Refresh, add the PIV public key or select the new FIDO identity in **Servers**, and try one test host.

## Choosing a key

| Choice | Server and cloud requirements | Mac requirements |
| --- | --- | --- |
| PIV RSA-2048 | Recommended for a mixed fleet. EC2 accepts RSA on Linux and Windows. Servers restricted to SHA-1 signatures may still fail. | An SSH-visible PIV certificate. PIN once per card session and touch for each signature on newly generated keys. |
| PIV ECDSA P-256 | OpenSSH 5.7+ supports ECDSA. EC2 import excludes ECDSA. | Check provider visibility. |
| PIV Ed25519 | Ordinary Ed25519 works with OpenSSH 6.5+ and EC2 Linux. | Firmware 5.7+ and compatible provider support. Certificate generation alone does not establish SSH support. |
| FIDO2 resident Ed25519-SK | OpenSSH 8.2+ introduced SK keys. Plan for 8.4+ for verification requirements. EC2 import excludes SK keys. | Firmware 5.2.3+ and Homebrew OpenSSH. The demo requests user verification and the default touch policy. |

See [OpenSSH’s compatibility notes](https://www.openssh.org/txt/release-8.2), [Yubico’s SSH guide](https://developers.yubico.com/SSH/), [PIV firmware support](https://docs.yubico.com/hardware/yubikey/yk-tech-manual/yk5-apps-piv.html) and [EC2 import requirements](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/create-key-pairs.html). The CLI command uses [fileb:// public key input](https://docs.aws.amazon.com/cli/latest/reference/ec2/import-key-pair.html).

## Recovery and reset

A key generated on a YubiKey **cannot be extracted or cloned**. A downloaded FIDO reference still needs the originating device. Generate a distinct key on a second YubiKey, add both public identities, select one as **Primary** and one as **Backup**, choose **All saved servers** and review **Install Both Keys…**. The batch appends both public keys and verifies the primary. Swap devices and test the backup separately. Store the spare securely. Removing or resetting a device does not revoke its public keys on servers. Remove obsolete entries separately.

**Reset…** permanently erases the entire selected application, including unrelated credentials. PIV may be used for Mac login. FIDO reset includes U2F registrations and passkeys. Check recovery access before entering the requested phrase containing the serial number. FIDO reset also requires ykman’s confirmation, reinsertion and touch. The demo deliberately omits off-device generation and private key imports.

## Implementation and evidence

- The small `SecurityKeyProvider` interface and injectable command runner isolate device access. ykman covers both PIV and FIDO2, management-key algorithms and device selection. Raw APDUs would require separate smart card management and FIDO transports. CryptoTokenKit remains useful for signing through Apple’s PKCS#11 bridge.
- PIN fields use bounded stdin lines sent to ykman prompts. The app discards tool diagnostics instead of displaying secrets. OpenSSH prompts in its own PTY. Gastty never supplies a saved server password to a hardware PIN prompt. Public files and OpenSSH FIDO references are under `~/Library/Application Support/com.hampusaberg.Gastty/Security Keys/`. No hardware signing key is stored there.
- A saved identity pins the public key for PIV or the local reference for FIDO. Hardware sessions and verification use only public-key authentication, disable agent and control-socket reuse and bypass SSH configuration with `-F none`. Installation also uses explicit destinations. Use real hostnames and ports, including explicit jump hosts. SSH aliases, host-specific compatibility settings, custom known-hosts paths and automatic Keychain passwords are outside this prototype. Bulk installation uses all saved connections across workspaces. Review the targets first.
- The remote command wraps a single-line POSIX script in `sh -c`. It protects file modes, skips symlinks, preserves existing entries, handles a missing final newline and compares key type and blob independently of comments. It leaves existing restrictions intact. Concurrent writers are not serialized.
- On the test Mac, OpenSSH 10.5p1 with LibreSSL 3.3.6 advertised SK algorithms in `ssh -Q key`. `ssh -G -F none localhost` showed an external provider variable. Apple’s `/usr/libexec/ssh-sk-helper` reported disabled internal support in its compiled strings and had no libfido2 linkage. The demo uses Homebrew’s matched ssh and ssh-keygen binaries. A custom provider must implement OpenSSH’s SK API. A bare libfido2 library is insufficient.
- Read-only discovery found a 5C Nano on firmware 5.7.1 with an existing P-256 key and certificate in 9A. The system provider returned no slots with `ssh-keygen -D /usr/lib/ssh-keychain.dylib`. No physical PIN verification, generation, changes, resets or signing were performed. Homebrew OpenSSH, YKCS11 and the AWS CLI were absent. Hardware signing, resident retrieval, physical setup and cloud import remain unverified.
- Run `scripts/test-yubikey-install/unit.sh` for fixtures and exact command checks, then `scripts/test-yubikey-install/run.sh` for isolated Docker SSH servers. The latter uses ephemeral software keys and pinned loopback host keys. Alpine ash and Debian bash, dash, tcsh and fish passed creation, mode checks, duplicate handling, two-key installation and independent logins. Temporary keys and containers are torn down on exit.
- The Debug build used a cached GhosttyKit framework and resources from the same submodule revision. The only build warning was the existing AppIntents metadata warning. The screenshots are AppKit window captures from the running Debug app, with serial and certificate details hidden.
