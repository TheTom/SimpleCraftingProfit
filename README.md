# Simple Crafting Profit (SCP)

Lightweight crafting profit calculator for WoW TBC Classic.

## Features

- **Tooltip Profit Display**: See profit/loss directly on tradeskill items
- **Data Freshness Hints**: Know how old your price data is
- **Craft Value Source Control**: Choose how crafted items are valued (AH/Vendor/Manual)
- **Per-Profession Modes**: Different pricing strategies per profession
- **Shareable Snapshots**: Output profit info to chat with `/scp recipe`
- **Local AH Scanning**: User-initiated scans (no background scanning)
- **Passive Caching**: Learns prices as you browse the AH normally

## Installation

1. Copy `SimpleCraftingProfit` folder to `Interface/AddOns/`
2. Restart WoW or `/reload`

## Options Panel

**Interface → AddOns → Simple Crafting Profit**

Or type `/scp config`

The panel provides:
- Enable/Disable toggle
- Crafted Item Price Source selection
- Scan and Clear buttons
- Debug mode toggle

## Commands

| Command | Description |
|---------|-------------|
| `/scp` | Show help |
| `/scp config` | Open options panel |
| `/scp recipe` | Output profit snapshot to chat |
| `/scp scan <item>` | Scan single item |
| `/scp scan recipe` | Scan selected recipe (mats + output) |
| `/scp scan cancel` | Cancel current scan |
| `/scp mode [ah\|vendor\|manual]` | Set global craft value source |
| `/scp mode <prof> [ah\|vendor\|manual]` | Set per-profession mode |
| `/scp mode <prof> clear` | Clear per-profession override |
| `/scp price <amount>` | Set manual price for selected recipe |
| `/scp price clear` | Clear manual price for selected recipe |
| `/scp clear` | Clear price cache |
| `/scp toggle` | Enable/disable addon |
| `/scp status` | Show cache stats |
| `/scp debug` | Toggle debug mode |

## Usage

1. Open your tradeskill window (Blacksmithing, etc)
2. Select a recipe
3. Hover over the crafted item to see profit info

### Sharing Profits

Select a recipe and run `/scp recipe` to output:

```
[SCP] [Alchemy] Super Mana Potion
[SCP]   Mat Cost: 45g
[SCP]   Craft Value: 62g (AH)
[SCP]   Profit: +17g (38%)
```

Copy-paste into guild chat to share findings.

## Craft Value Modes

Control how the **crafted item** (not mats) is valued:

| Mode | Description |
|------|-------------|
| **ah** (default) | Use AH min buyout |
| **vendor** | Use vendor sell price |
| **manual** | Use your custom price |

### Per-Profession Modes

```
/scp mode alchemy ah       # Alchemy uses AH prices
/scp mode enchanting manual  # Enchanting uses manual prices
/scp mode jewelcrafting vendor  # JC uses vendor baseline
/scp mode alchemy clear    # Alchemy falls back to global
```

View all modes: `/scp mode`

## Tooltip Display

```
Crafting Profit:
  Mat Cost: 45g 12s
  Craft Value: 62g 00s (AH)
  Profit: +16g 88s (37%)
  Price Data: 3h old
```

- Green = profit
- Red = loss
- Yellow = break-even
- Orange "stale (Xd)" = data is old, consider rescanning

## Price Priority (for mats)

1. Scanned AH data (min buyout)
2. Passive AH cache
3. Vendor sell price
4. Missing data warning

## Notes

- Cache expires after 7 days
- Respects AH API throttle (30 queries/30 sec)
- No external dependencies
- No background scanning (ever)

## Known Limitations

- **Single-stack distortion**: Classic AH has 1x stacks at inflated prices. SCP uses minimum buyout, so occasional outliers may slip through.
- **Auctions without buyout**: Bid-only auctions are ignored.
- **Enchanting/Beast Training**: CraftFrame recipes not yet supported.
- **Tradeskill UI replacements**: May bypass tooltip hooks.

## Version History

- **1.3.1** - Blizzard Options panel (Interface → AddOns)
- **1.3.0** - Recipe snapshot command, per-profession modes, data freshness hints
- **1.2.0** - Craft value source toggle (AH/Vendor/Manual)
- **1.1.0** - MVP with local AH scanning
