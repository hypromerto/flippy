# Flippy League

A weekly game of calling the auction house, played inside World of Warcraft: Forever with your guild or with
friends. Each week every player picks up to five items and says whether each will rise or fall. On Monday everyone's
picks are shown and scored on TradeSkillMaster's prices. Weeks add up to a monthly season. No gold changes hands.

It lives in Flippy's **League** tab. There is no website and no server: the copies of Flippy in a league talk to each
other through the game's hidden addon messages.

## The three questions

**How is everyone tied together, if an addon cannot send data out of the game?**
Addons cannot reach the internet, but they can send each other hidden messages inside the game
(`C_ChatInfo.SendAddonMessage`). A guild league uses the guild's channel. A private league uses a hidden chat channel
named after its six-letter code. Invitations go by whisper. Every copy keeps the league's whole record, and copies
compare short summaries now and then and send each other what is missing. So a player who was offline catches up from
whoever is online when they log in. Nobody has to be online at the same time as anybody else.

**How does someone set their choices?**
In the League tab: type an item's name or Shift-click an item, set its share with `-` and `+`, choose Rise or Fall,
and press **Seal picks**. The `/fp league` commands do the joining and inviting from chat.

**Does it happen on a web page?**
No. Everything happens in game. A web page would need the game's data to leave the game, which an addon cannot do,
and it would need a server that somebody keeps running.

## A week

| When | What happens |
| --- | --- |
| All week | You choose your picks for next week and seal them. You may change and seal again as often as you like until the lock. Others see only that you have sealed. |
| Monday 00:00 UTC: the lock | Seals stop counting. Each copy shows its owner's picks to the league. At its first login after the lock, each copy notes TSM's market value of every item. |
| Monday to Monday | The week runs. The table shows everyone's picks and how they are doing on your own TSM's prices ("so far"). |
| The next lock | The copies note the prices again: these are the week's end prices. |
| Three days after it | Notes stop being taken. The week is final, and its scores go into the month's season. |

The lock is Monday 00:00 UTC for everyone. The window shows it in your own clock.

## Rules

- Up to five picks. Each pick has a share of 10% to 50%, in steps of 10%. The shares add up to 100%.
- Each pick is **Rise** or **Fall**.
- Only items that sell at least 20 a day (by TSM's region figures) and are worth at least 5 silver may be picked. Busy
  items are hard to push around, so nobody can win by buying out a thin market.
- A player may be in three leagues at most.

## Scoring

A pick's change is `end price / start price - 1`, turned round for Fall. The week's score is the sum of each pick's
change times its share.

> Tin Ore up 40%, from 10s to 12s: +20% x 0.4 = +8%.
> Linen Cloth down 30%, from 10s to 9s: +10% x 0.3 = +3%.
> Wool Cloth up 30%, from 10s to 11s: +10% x 0.3 = +3%.
> The week: **+14.0%**.

The start price of an item is the **median** of the members' notes at the lock; the end price is the median of their
notes at the next lock. The season of a month is the sum of the scores of its weeks (a week belongs to the month in
which it starts). The Season view also counts weeks played, weeks won and the best week, and names past champions.

## Why it is fair

**Nobody can copy or change picks after the lock.** A seal is a code: the first 32 hex digits of the SHA-256 of the
picks, a random secret, the player, the league and the week. After the lock the player's copy sends the picks and the
secret; every copy works the code out again and keeps the picks only when it matches the seal. Before the lock a seal
says nothing about the picks.

**Nobody can choose the prices.** Every copy notes the prices from its own TSM, and the median of the members' notes
is used. One member's wrong or stale note cannot move the median while the others agree. Notes are counted only from
members, and only the lower one when a member sent two that differ.

**Nobody reports their own score.** Every copy works out every score from the same record, so every copy shows the
same table. The tests check this with eight players over three weeks, with players coming and going and one message in
ten lost.

**A seal made too late is marked.** A seal carries the time its sender gives it. A copy changed to lie could seal
after the lock, once prices had started to move, and date the seal before it. To show this, every copy tells the
league, after the lock, which seals it had received before the lock. A seal that no other member had in time gets a
`?` beside the player's name, and hovering the row says why. It still scores, because a time cannot be proved: a
player who sealed late on Sunday night while everyone else was offline would get the same mark.

**Two different seals with the same number** (only a changed copy can send them) are marked disputed and score
nothing.

What it cannot stop: a majority of a league agreeing to send false prices, a player who also plays a second account
in the league (it can witness and note prices), and a group buying up a busy item for a week. With no gold at stake,
none of these is worth much.

## How the copies talk

Every message starts with the format's version and a letter, fields separated by `|`. A league is `g:<guild name>`
or `p:<CODE>`. Each message fits the game's 255 bytes; a message that would not fit is never sent.

| Letter | Means | Fields |
| --- | --- | --- |
| `J` | joined | league, player, time, league name |
| `L` | left | league, player, time |
| `C` | sealed | league, week, player, number, code, time |
| `R` | shown after the lock | league, week, player, number, secret, picks |
| `S` | price notes | league, week, start or end, player, `item=copper,...` |
| `K` | seals had before the lock | league, week, player, first 8 digits of each code |
| `I` | invitation (by whisper) | league, name, code |
| `D` | summary of the record | league, count, checksum |
| `B` | summary by part (members, each week) | league, piece, pieces, `part:count:checksum,...` |
| `W` | what is missing | league, part, piece, pieces, event ids |

`J L C R S K` are **events**: kept for good (until pruned) and known by the first 8 hex digits of their SHA-256, so
the same event from two copies is kept once. `D B W` are the catching-up talk. Every three minutes or so, and soon
after something new, a copy sends its summary. A copy whose summary differs answers with summaries by part; for a part
that differs, the other side lists the ids it holds, and the events the asker lacks are sent by whoever has them,
after a random short wait. An event someone else sends first is not sent again. Each copy sends at most one message
every 1.2 seconds per league, four at once at most, well under what the game allows.

A private league's channel is joined inside one of your clicks in the League tab, in case the game wants a click for
it. It is joined as a lasting channel, so the game rejoins it at every login. It is taken out of the chat window and
its notices are hidden. When you leave a league, its channel is left once your goodbye has gone out.

## What is kept

Per character, in Flippy's saved variables: each league's record (ten weeks of events; results of older weeks are
kept as a small table), your seals and secrets, your draft, the last two weeks of price notes, pending invitations.
Ten weeks of a guild of twenty is about a thousand short lines, around 100 KB.

## Rules of the game, and of TSM

- No gold changes hands: no stake, no fee, no prize. It is a game of opinions, not a wager. A guild that puts gold on
  it does so outside Flippy.
- Nothing leaves the game. The messages go only to players in your league.
- Prices come from each player's own TradeSkillMaster, read in game through TSM's public interface for addons. Every
  player in a league runs TSM themselves (picking needs it). The league passes on only a few notes, for the items
  someone picked, among players who already have the same figures. No table of TSM's data is ever sent or shipped.

## Not yet seen in the game

The rules and the talk are tested outside the game: 14 engine tests (including the SHA-256 standard vectors, the
round and season calendar, forgeries, lateness, catching up, eight players with churn and losses) and a walk through
the League tab with two players in Flippy's window test. These need a check in WoW: Forever itself:

1. Addon messages over a private chat channel (`CHANNEL`) arrive.
2. Joining the channel from a click works, and the game rejoins it at the next login (`JoinPermanentChannel`).
3. The name a message comes from carries the realm (`Name-Realm`), or Flippy adds yours.
4. `GetServerTime` gives the same time on every player's game.
5. Shift-clicking an item while the search box is in use adds it.

Two accounts in one guild are enough to see a week through.

## For later

Not built: a line on the Deals tab when a pick moves a lot; a guild-chat post of the week's winner (off unless asked);
head-to-head weeks; an open league for a whole realm over a public channel.

## Files

- `Flippy/League.lua`: the rules, the record, scoring, the talk between copies. No frames; runs outside the game.
- `Flippy/LeagueUI.lua`: the League tab.
- `Flippy/UI.lua`: the link to the game (addon messages, channels, the server's clock, TSM's prices, `/fp league`).
- `tests/league_test.lua`: the engine's tests; `tests/ui_smoke.lua`: the tab, with a second player's copy beside it.
