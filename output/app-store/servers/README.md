# Servers App Store screenshot

`compose_servers.py` renders "Herdr, Tmux or Rex." as the second image of all
three screenshot slots:

| Slot | Export | Size |
| --- | --- | --- |
| iPhone 6.9-inch | `../iphone-6.9/exports/01a-herdr-tmux-rex.png` | 1320 × 2868 |
| iPad 13-inch | `../ipad-13/exports/01a-herdr-tmux-rex.png` | 2752 × 2064 |
| iPhone Duo | `../iphone-duo/exports/01a-herdr-tmux-rex.png` | 2853 × 2007 |

Each image pairs the Hosts list's row for one machine, which carries a tag per
Server, with that Host's Servers section, where Herdr TUI, Herdr Core, Tmux and
Rex each have a switch. Pieces are cropped and scaled, never repainted.

## Sources

`sources/` holds two unedited captures per device, taken on 2026-12-14 from the
iPhone 17 Pro Max and iPad Pro 13-inch (M5) simulators on iOS 27.0, running an
app built at `00b8cd82d` (0.1.28 build 83). The iPad captures are portrait, from a
window, where both pages are sheets.

- `*-hosts.png` shows the Hosts list with Studio Mac and Build Server. The
  image keeps Studio Mac's row, with its Server tags and its CPU, memory and
  disk line.
- `*-host.png` shows the Host page of Studio Mac.

The iPhone Duo image is composed from the iPhone captures. Folded, the Duo lays
these pages out as an iPhone does; no capture was taken on the Duo simulator.

Studio Mac is one sshd on this Mac in front of four isolated servers, as
[the rig reference](../../../.agents/skills/whats-new/references/store-shots-rig.md#servers) describes. No
Agent runs on any of them.

## Regenerate

From the repository root, with Pillow and NumPy installed:

```sh
python3 output/app-store/servers/compose_servers.py
```
