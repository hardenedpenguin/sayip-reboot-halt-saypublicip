# SayIP for ASL3

![GitHub total downloads](https://img.shields.io/github/downloads/hardenedpenguin/sayip-reboot-halt-saypublicip/total?style=flat-square)
[![Latest release](https://img.shields.io/github/v/release/hardenedpenguin/sayip-reboot-halt-saypublicip?style=flat-square)](https://github.com/hardenedpenguin/sayip-reboot-halt-saypublicip/releases/latest)
[![License: GPL-2+](https://img.shields.io/badge/license-GPL--2%2B-blue?style=flat-square)](debian/copyright)

Speak an AllStarLink V3 node's IPv4 address at boot, and announce the local or public IP, halt, or reboot from DTMF.

IPv6 addresses are ignored. Announcements use `asl-tts` (Piper) from the AllStarLink `asl3-tts` package, which is installed automatically as a dependency. Rendering takes a few seconds, longer on a Raspberry Pi, so expect a short pause after a DTMF command before the node speaks.

---

## Installation

Packages are published in the [hardenedpenguin APT repository](https://github.com/hardenedpenguin/hardenedpenguin-apt). One-time setup:

```bash
cd /tmp
curl -fsSLO https://hardenedpenguin.github.io/hardenedpenguin-apt/pool/main/h/hardenedpenguin-archive-keyring/hardenedpenguin-archive-keyring_1.0_all.deb
sudo apt install ./hardenedpenguin-archive-keyring_1.0_all.deb
sudo apt update
```

Install:

```bash
sudo apt install sayip-node-utils
```

A first install reloads `app_rpt` so the DTMF commands work right away. Announcements play on every local node unless you set `NODE` in `/etc/default/sayip`. To pin a node at install time:

```bash
sudo NODE_NUMBER=12345 apt install sayip-node-utils
```

The DTMF commands live in `/etc/asterisk/custom/rpt/sayip.conf`. Stock ASL3 loads that directory from `rpt.conf`. If the installer warns that the include is missing, add it, then reload `app_rpt`:

```bash
sudo asterisk -rx "module reload app_rpt.so"
```

If your node uses a custom functions table, it needs to inherit `functions-main` and be defined after the `custom/rpt` include.

Linked and phone users can run these commands unless `link_functions` and `phone_functions` use a table without SayIP. See [Local-only DTMF](#local-only-dtmf).

Upgrades from older SayIP releases rewrite the DTMF include and drop leftover `functions-sayip` wiring in `rpt.conf`.

---

## Operation

| Command | Action |
|---------|--------|
| `*A1` | Say local IP address |
| `*A3` | Say public IP address |
| `*B1` | Halt the node |
| `*B3` | Reboot the node |

The boot service `allstar-sayip.service` announces the local IP after Asterisk starts. To skip that announcement:

```bash
sudo systemctl disable allstar-sayip.service
```

Re-enable it with `sudo systemctl enable allstar-sayip.service`.

---

## Configuration

### DTMF codes

Edit `/etc/asterisk/custom/rpt/sayip.conf`, keep both blocks identical, then reload:

```bash
sudo asterisk -rx "module reload app_rpt.so"
```

Avoid codes that are a prefix of another function key.

### Local-only DTMF

A linked node can send commands to your node after `*4` plus your node number. Stock ASL3 uses the same command table for the local radio, links, and phone/IAX users, so a remote operator can run `*A1`, `*B1`, and `*B3` unless those paths use a different table.

To keep SayIP on the local radio and block it from links and phone users, give those paths a copy of the stock command set taken **before** `custom/rpt` is loaded. After that include, `[functions-main]` already contains the SayIP commands.

In `/etc/asterisk/rpt.conf`, add these two stanzas immediately **above** the `custom/rpt` includes:

```ini
; Copy the stock command set before custom/rpt is loaded.
; After the include, [functions-main] also has SayIP commands.
[functions-link](functions-main)
[functions-phone](functions-main)

#tryinclude "custom/rpt.conf"
#tryinclude "custom/rpt/*.conf"
```

In your node stanza, keep local `functions` as they are, and point the remote paths at the new tables. Replace `functions-NODE` with your node’s current table name if you use one:

```ini
functions = functions-NODE
phone_functions = functions-phone
link_functions = functions-link
```

On a stock node that still uses `functions = functions`, leave that line unchanged and set only `phone_functions` and `link_functions`.

Reload:

```bash
sudo asterisk -rx "module reload app_rpt.so"
```

Local `*A1` / `*A3` / `*B1` / `*B3` still work. A remote `*4<node>` then `*B3` does not halt the node. Link and phone users keep the normal commands such as connect, disconnect, command mode, and status.

`[functions-link]` and `[functions-phone]` must stay above the `custom/rpt` includes. If they are placed after the include, they inherit the SayIP commands and the lock does not work.

This lock also keeps other per-node extras, such as a custom skydescribe table, on the local radio only.

### Runtime settings (`/etc/default/sayip`)

| Variable | Purpose |
|----------|---------|
| `NODE` | Node that speaks announcements; empty means every local node |
| `TTS_VOICE` | Piper voice for `asl-tts -v`; empty uses the default voice |
| `TTS_SPEED` | Piper length scale for `asl-tts -l` (asl3-tts 3.0+); above `1.0` is slower |
| `PLAYBACK_PADDING` | Extra seconds added after calculated ulaw playback |
| `SKIP_IF_PREFIX` | Comma-separated interface prefixes to skip in `all` mode |
| `LOCAL_IP_MODE` | `default_route` (default) or `all` |
| `LOCAL_IP_INTERFACE` | Announce only this interface |
| `PREFER_INTERFACES` | Interfaces to try before `LOCAL_IP_MODE` fallback |
| `USER_AGENT` | HTTP User-Agent for public IP lookups |
| `BUSY_CHECK` | `yes`/`no`; wait or skip IP announcements while the receiver is busy |
| `BUSY_WAIT_MAX` | Seconds to wait for an idle channel before skipping (`0` = skip immediately) |
| `BUSY_POLL_INTERVAL` | Seconds between busy checks while waiting |

Edits take effect on the next DTMF command or boot announcement. Use `KEY=value` lines. The package creates this file on first install; upgrades leave your changes in place. Compare with `/usr/share/doc/sayip-node-utils/sayip.example` after an upgrade if you want new options.

Before playing a local or public IP, the script waits while local RX is keyed or an ID is queued in tail. Hangtime, linked audio, and Identifier `QUEUED FOR CLEANUP` do not count as busy. Loopback addresses are never announced.

If the default route is `wlan0` but you reach the node over a VPN such as `wg0`, set `LOCAL_IP_INTERFACE=wg0` or `PREFER_INTERFACES=wg0`.

### Halt and reboot permissions

DTMF and the boot service run as `asterisk`. The package installs `/etc/sudoers.d/sayip-node-utils` so that user can run `/usr/sbin/poweroff` and `/usr/sbin/reboot`.

---

## Manual usage

```bash
sudo /usr/sbin/sayip-node-utils local
sudo /usr/sbin/sayip-node-utils public
sudo /usr/sbin/sayip-node-utils halt
sudo /usr/sbin/sayip-node-utils reboot
```

Pass a node number to announce on that node only. Short forms are `l`, `p`, `h`, and `r`. Halt and reboot can skip audio with `--force`.

---

## Uninstall

```bash
sudo apt remove sayip-node-utils
```

`/etc/asterisk/custom/rpt/sayip.conf` is kept. To remove it and the other package config:

```bash
sudo apt purge sayip-node-utils
sudo rm -f /etc/asterisk/custom/rpt/sayip.conf
sudo asterisk -rx "module reload app_rpt.so"
```

Purge also removes `/etc/default/sayip` and `/etc/sudoers.d/sayip-node-utils`.

---

## Development

```bash
for f in test/test_*.rb; do ruby -Itest "$f"; done
```

---

## License

This package is licensed under the GPL-2+ license.

## Maintainer

Jory A. Pratt, W5GLE <geekypenguin@gmail.com>
