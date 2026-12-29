# SayIP for ASL3

![GitHub total downloads](https://img.shields.io/github/downloads/hardenedpenguin/sayip-reboot-halt-saypublicip/total?style=flat-square)

This is a Debian package for AllStarLink V3 nodes that speaks the node's IP address at boot. It can announce the **local** or **public** IP address and includes features to **halt** or **reboot** the node using DTMF commands.

IPv4 is supported for IP discovery and announcement. IPv6 addresses are intentionally ignored.

Announcements are spoken with `asl-tts` (Piper) from the AllStarLink `asl3-tts` package, which is installed automatically as a dependency. Rendering takes a few seconds (longer on a Raspberry Pi), so expect a short pause after a DTMF command before the node speaks.

---

## 🔧 Installation

Packages are published in the [hardenedpenguin APT repository](https://github.com/hardenedpenguin/hardenedpenguin-apt). One-time setup:

```bash
cd /tmp
curl -fsSLO https://hardenedpenguin.github.io/hardenedpenguin-apt/pool/main/h/hardenedpenguin-archive-keyring/hardenedpenguin-archive-keyring_1.0_all.deb
sudo apt install ./hardenedpenguin-archive-keyring_1.0_all.deb
sudo apt update
```

The keyring package adds the GPG signing key and `/etc/apt/sources.list.d/hardenedpenguin.list`.

Install **sayip-node-utils**:

```bash
sudo apt install sayip-node-utils
```

Optionally pin announcements to one node:

```bash
sudo NODE_NUMBER=12345 apt install sayip-node-utils
```

On an interactive install, debconf may prompt for a node number. Leave it blank to announce on every local node. Upgrades reuse `NODE` from `/etc/default/sayip` or recover it from the previous install.

A first install or a migration reloads `app_rpt` so the DTMF commands work right away.

### What gets installed

This will:
- Install the `sayip-node-utils` Ruby script to `/usr/sbin/sayip-node-utils`
- Install the core library and leftover-wiring helper to `/usr/lib/sayip-node-utils/`
- Pull in `asl3-tts` for speech
- Install `/etc/default/sayip` and `/etc/sudoers.d/sayip-node-utils`
- Create `/etc/asterisk/custom/rpt/sayip.conf` with DTMF commands that append to `[functions]` and `[functions-main]`
- Enable a systemd service (`allstar-sayip.service`) that announces the local IP on boot

Stock ASL3 loads `custom/rpt/*.conf` from `rpt.conf`. If the installer warns that the include is missing, add it, then reload `app_rpt`:

```bash
sudo asterisk -rx "module reload app_rpt.so"
```

If your node uses a custom functions table, it needs to inherit `functions-main` and be defined after the `custom/rpt` include.

The node number can be supplied at install time via the `NODE_NUMBER` environment variable, debconf, or an interactive prompt. Leave it blank to announce on every local node. On noninteractive installs, the package also tries `/etc/default/sayip`, the previous `sayip.conf`, `/etc/asterisk/rpt.conf`, and `/etc/internet-monitor.conf` when present. The boot service no longer needs a node number in the unit file.

### Post-Installation

Upgrades migrate the old `functions-sayip` include and remove leftover `rpt.conf` wiring. If DTMF does not respond after an upgrade:

```bash
sudo asterisk -rx "module reload app_rpt.so"
```

Optional: use **asl-menu → Customization** if you prefer managing other custom function packs there.

---

## 🎛️ Operation

Use the following DTMF commands from your AllStar node:

| Command | Action                         |
|---------|--------------------------------|
| `*A1`   | Say **Local IP** address       |
| `*A3`   | Say **Public IP** address      |
| `*B1`   | **Halt** the node              |
| `*B3`   | **Reboot** the node            |

---

## 🔧 Configuration

### Runtime settings (`/etc/default/sayip`)

Voice, speech speed, playback timing, local IP filtering, and busy-channel behavior are tuned in `/etc/default/sayip`. The package creates this file on first install; upgrades do not overwrite your changes.

**Edit settings:**

```bash
sudo nano /etc/default/sayip
```

Use `KEY=value` lines (no `export`). Changes apply on the **next** DTMF command or boot-time announcement — no Asterisk restart is required.

**After upgrading the package**, compare your file with the shipped example for any new options:

```bash
diff -u /etc/default/sayip /usr/share/doc/sayip-node-utils/sayip.example
```

Copy only the variables you want to add or change; leave your existing values in place.

| Variable | Purpose |
|----------|---------|
| `NODE` | Node that speaks announcements; empty means every local node |
| `TTS_VOICE` | Piper voice for `asl-tts -v` (a model in `/var/lib/piper-tts` or an asl3-tts 3.x preset such as `male`/`female`); empty uses the default voice |
| `TTS_SPEED` | Piper length scale for `asl-tts -l` (asl3-tts 3.0+); above `1.0` is slower, e.g. `1.3`; empty uses the voice's speed |
| `PLAYBACK_PADDING` | Extra seconds added after calculated ulaw playback |
| `SKIP_IF_PREFIX` | Comma-separated interface prefixes to skip in `all` mode (docker, veth, etc.) |
| `LOCAL_IP_MODE` | `default_route` uses the kernel default route; `all` announces every non-skipped address |
| `LOCAL_IP_INTERFACE` | Announce only this interface (overrides other local IP settings) |
| `PREFER_INTERFACES` | Comma-separated interfaces to try before `LOCAL_IP_MODE` fallback |
| `USER_AGENT` | HTTP User-Agent for public IP lookups |
| `BUSY_CHECK` | `yes`/`no` — skip or defer IP announcements when the repeater is busy |
| `BUSY_WAIT_MAX` | Seconds to wait for idle channel before skipping (`0` = skip immediately if busy) |
| `BUSY_POLL_INTERVAL` | Seconds between busy checks while waiting |

Before playing a local or public IP announcement (after the speech is rendered), the script checks `rpt xnode` and `rpt stats` for **local RX** activity and an ID **queued in tail**. Transmitter keyed alone (hangtime or linked audio) and Identifier `QUEUED FOR CLEANUP` (normal ASL3 idle) are not treated as busy, so `*A1`/`*A3` work on connected nodes. If the receiver is busy or an ID is queued in the tail, it waits up to `BUSY_WAIT_MAX` seconds (default 120), then skips if still busy. Set `BUSY_CHECK=no` to restore always-announce behavior.

`LOCAL_IP_MODE=default_route` follows the kernel default route. If your default route is `wlan0` but you reach the node over a VPN such as `wrinkles`, set either:

```bash
LOCAL_IP_INTERFACE=wrinkles
```

or:

```bash
PREFER_INTERFACES=wrinkles
```

Loopback addresses are never announced.

Full defaults and comments: `/usr/share/doc/sayip-node-utils/sayip.example`

### Halt and reboot permissions

DTMF and the boot service run as the `asterisk` user. The package installs `/etc/sudoers.d/sayip-node-utils`, allowing `asterisk` to run `/usr/sbin/poweroff` and `/usr/sbin/reboot` without a password.

Manual use as root still works directly; non-root manual use requires `sudo`.

### Changing the Node Number

DTMF codes live in `/etc/asterisk/custom/rpt/sayip.conf` and do not include a node number. To pin announcements to one node, set `NODE=` in `/etc/default/sayip`. Leave `NODE` empty to announce on every local node.

If you change DTMF codes, keep both blocks in `sayip.conf` identical, then reload:

```bash
sudo asterisk -rx "module reload app_rpt.so"
```

---

## 🔇 Disable IP Announcement on Boot

If you prefer not to announce the IP address at boot, disable the systemd service:

```bash
sudo systemctl disable allstar-sayip.service
```

To re-enable it:

```bash
sudo systemctl enable allstar-sayip.service
```

---

## 🗑️ Uninstall

To remove the package:

```bash
sudo apt remove sayip-node-utils
```

This will:
- Remove the `sayip-node-utils` script and library
- Stop and disable the systemd service
- **Note:** `/etc/asterisk/custom/rpt/sayip.conf` is preserved

To remove package-owned configuration as well:

```bash
sudo apt purge sayip-node-utils
sudo rm -f /etc/asterisk/custom/rpt/sayip.conf
```

Purging also removes `/etc/default/sayip` and `/etc/sudoers.d/sayip-node-utils`.

---

## 📦 Package Contents

- **Script**: `/usr/sbin/sayip-node-utils` - CLI entry point
- **Library**: `/usr/lib/sayip-node-utils/utils.rb` - Core logic
- **Configuration**: `/etc/asterisk/custom/rpt/sayip.conf` - DTMF command configuration
- **Environment**: `/etc/default/sayip` - Runtime tuning
- **Sudoers**: `/etc/sudoers.d/sayip-node-utils` - Halt/reboot permissions for `asterisk`
- **Systemd Service**: `/etc/systemd/system/allstar-sayip.service` - Boot-time IP announcement service
- **Example Config**: `/usr/share/doc/sayip-node-utils/sayip.conf.example` - Example DTMF configuration

---

## 🔍 Manual Usage

You can also run the script manually from the command line:

```bash
sudo /usr/sbin/sayip-node-utils local
sudo /usr/sbin/sayip-node-utils public
sudo /usr/sbin/sayip-node-utils halt
sudo /usr/sbin/sayip-node-utils reboot
```

Pass a node number to announce on that node only. Short options are also available: `l`, `p`, `h`, `r`.

Halt and reboot can run without audio using `--force`:

```bash
sudo /usr/sbin/sayip-node-utils halt --force
sudo /usr/sbin/sayip-node-utils reboot --force
```

---

## 🧪 Development

Run unit tests locally:

```bash
for f in test/test_*.rb; do ruby -Itest "$f"; done
```

---

## 📝 License

This package is licensed under the GPL-2+ license.

---

## 👤 Maintainer

Jory A. Pratt, W5GLE <geekypenguin@gmail.com>
