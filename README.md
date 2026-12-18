# Flippy

**Adapts to live Auction House listings to find safe flips, relists above cost, spots cheap gear to disenchant, and tracks real Gold/Hour.**

Built for **World of Warcraft: Forever** with zero setup (no groups, no custom price strings, no AH lag) and **100% manual hardware input only**.

![Flippy Deals Tab](screenshots/1_deals.png)

## How Flippy Is Different
- **Checks the next cheapest listing on the live AH:** Instead of flagging a fake "50% deal" off a stale historical average when someone dumps 500 cheap herbs, Flippy checks the live listings right above your buy so you don't buy into a crashed market.
- **Ranks flips by how fast your gold comes back:** Deals are sorted by return per hour (factoring in sale velocity and the 1-hour mail hold), not just "% below market".
- **Spots thin cheap stacks you can sweep:** Finds small underpriced commodity walls sitting below a deeper normal price wall, capped to a safe slice of daily volume so you aren't stuck holding bags.
- **Deposit-safe cancelling and relisting:** Accounts for `2h / 8h / 24h` deposit costs and won't suggest cancelling single gear or recipes when the lost deposit would eat your profit.
- **Isolated flip book and real Gold/Hour (`/fp gph`):** Only ever offers items Flippy tracked you buying (never posts your personal items, and never posts below cost on keybind), with realized net profit after the 5% AH cut and lost deposits.
- **Built for WoW: Forever:** Lightweight pure Lua that doesn't lag the AH or break Blizzard's native `Open All Mail`, with support for Waylaid Crates, Forever Blueprints, live random-suffix gear disenchanting, short-time (`<30m`) bid-sniping, and profitable NPC vendor items.

![Flippy Profit Ledger and Gold/Hour](screenshots/2_ledger.png)

## Quick Start
1. Install **Flippy** from CurseForge, or copy the `Flippy/` folder into `World of Warcraft\_forever_\Interface\AddOns\Flippy`.
2. Open the Auction House in any major city.
3. Click **Settings** (or type `/fp settings`) and pick a preset: `Starter (<100g)`, `Recommended`, or `High Gold (500g+)`.
4. *(Optional)* Bind keys under **Options -> Key Bindings -> AddOns -> Flippy** (`Buy`, `Post`, `Start/Stop`, `Cancel`, `Disenchant`).
5. Click **Start**.

![Flippy Settings and Presets](screenshots/3_settings.png)

## Slash Commands
- `/fp settings` - Open settings and bankroll presets
- `/fp gph` - Realized Gold/Hour, Gold/Day, and active pipeline breakdown
- `/fp stats` / `/fp copy` - Session stats and copyable summary box
- `/fp min <silver>` - Minimum profit threshold
- `/fp share <percent>` - Max % of your gold per deal
- `/fp hours 2|8|24` - Listing duration
- `/fp de [on|off]` - Disenchanting scanner toggle and status
- `/fp bid [on|off]` / `/fp bids` - Short-time (`<30m`) bid-sniping toggle and open bids
- `/fp gapsweep [on|off]` - Commodity wall-sweep toggle
- `/fp syncbags [all]` - Restore untracked AH items in bags into the Sell tab
- `/fp watch on|off <item>` - Customize your watched item list
- `/fp reset` - Reset window position and scale

## Blizzard Terms of Use and Zero-Automation Policy
- **Zero automation / zero botting:** Flippy never buys, posts, cancels, disenchants, moves your character, or loots mail on its own. Every protected action requires a direct manual click or keypress.
- **Official Blizzard API pricing:** Bundled baseline `Data.lua` is derived strictly from official Blizzard Battle.net Game Data API Auction House snapshots, and Flippy continuously learns your own realm's live market floor as you scan.

## License
MIT - see [LICENSE](LICENSE).
