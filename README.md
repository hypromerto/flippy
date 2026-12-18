# Flippy

**Adapts to live Auction House listings to find safe flips, relists above cost, spots cheap gear to disenchant, and tracks real Gold/Hour.**

Built for **World of Warcraft: Forever** with zero setup (no groups, no custom price strings, no AH lag) and **100% manual hardware input only**.

![Flippy Deals tab in game](screenshots/1_deals.png)

## How Flippy Is Different
- **Checks the next cheapest listing on the live AH:** Instead of flagging a fake "50% deal" off a stale historical average when someone dumps 500 cheap herbs, Flippy checks the live listings right above your buy so you don't buy into a crashed market.
- **Ranks flips by how fast your gold comes back:** Deals are sorted by return per hour (factoring in sale velocity and the 1-hour mail hold), not just "% below market".
- **Spots thin cheap stacks you can sweep:** Finds small underpriced commodity walls sitting below a deeper normal price wall, capped to a safe slice of daily volume so you aren't stuck holding bags.
- **Deposit-safe cancelling and relisting:** Accounts for `2h / 8h / 24h` deposit costs and won't suggest cancelling single gear or recipes when the lost deposit would eat your profit.
- **Isolated flip book and real Gold/Hour (`/fp gph`):** Only ever offers items Flippy tracked you buying (never posts your personal items, and never posts below cost on keybind), with realized net profit after the 5% AH cut and lost deposits.
- **Prices from your own TradeSkillMaster:** Flippy reads your house's prices and the region's real sales from TSM (free) when the auction house opens, takes the most cautious price of each item, and checks every deal against the live listings.
- **Built for WoW: Forever:** Lightweight pure Lua that leaves the default AH and mailbox windows alone, with support for Waylaid Crates, Forever Blueprints, live random-suffix gear disenchanting (only gear your Enchanting skill can take apart), short-time (`<30m`) bids, and profitable NPC vendor items.

![Flippy Ledger tab: the author's 25 days, +1,512 g after the auction cut](screenshots/2_ledger.png)

## Quick Start
1. Install **TradeSkillMaster** (free) and its desktop app, and add your realm in the app so it downloads your auction house's prices. Flippy needs them.
2. Install **Flippy** from CurseForge, or copy the `Flippy`, `Flippy_EU` and `Flippy_US` folders into `World of Warcraft\_forever_\Interface\AddOns\`.
3. Open the Auction House in any major city.
4. Click **Settings** (or type `/fp settings`) and pick a preset: `Starter (<100g)`, `Recommended`, or `High Gold (500g+)`.
5. *(Optional)* Bind keys under **Options -> Key Bindings -> AddOns -> Flippy** (`Buy`, `Post`, `Start/Stop`, `Cancel`, `Disenchant`).
6. Click **Start**.

![Flippy Sold tab: each sale with its cost and profit](screenshots/3_sold.png)

## Flippy League
A weekly game of calling the market with your guild or friends, in the **League** tab. Each week, pick up to five
items that sell on your auction house, split 100% between them, and say whether each will rise or fall. Picks are
sealed until Monday 00:00 UTC; then everyone's are shown and scored on TSM's prices. Weeks add up to a monthly season.
No gold changes hands, and there is no website: the copies of Flippy in a league talk through the game's hidden
addon messages (guild chat for your guild's league, a hidden channel for a private league with a six-letter code).
How it works and why nobody can cheat it: [docs/LEAGUE.md](docs/LEAGUE.md).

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
- `/fp prices [name|auto]` - Which house's prices are used; choose one by hand, or let Flippy match them again
- `/fp league guild` / `create <name>` / `join <code>` / `invite <name>` / `leave` - Flippy League: your guild's league, a private league, invitations
- `/fp reset` - Reset window position and scale

## Blizzard Terms of Use and Zero-Automation Policy
- **Zero automation / zero botting:** Flippy never buys, posts, cancels, disenchants, moves your character, or loots mail on its own. Every protected action requires a direct manual click or keypress.
- **Data sources:** prices and sales come from your own TradeSkillMaster, read in game through its public interface for addons; Flippy ships none of TSM's data. Flippy also learns your house's price levels as you scan. Which vendors sell what comes from ForeverDB.net (GPL-3.0), and from Classic's lists (cMaNGOS) where it has none.

## Tests
The engine runs outside the game against a stand-in auction house, the league against a simulated guild (players
coming and going, messages lost), and the window against hollow frames:
`cd tests && npm ci && node run.js` (Node 20+). Every auction-house function and event Flippy uses is checked
against WoW: Forever's own interface documentation. `node tools/render/render.cjs` draws the window without the game
(the addon's own code against stand-in frames and a made-up auction house; a stand-in font, plain squares for icons)
and photographs a few moments into `tools/render/out/`. It needs Playwright.

## License
MIT - see [LICENSE](LICENSE).
