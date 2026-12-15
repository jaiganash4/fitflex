---
name: market-analyst
description: Write an institutional-style research note on a forex pair, gold (XAUUSD) or another market - macro drivers, central banks, calendar, positioning, multi-timeframe technicals, scenarios with probabilities and a risk-managed trade plan. Use when the user asks to "analyse", "give outlook", "what will EURUSD / gold do", "research note", "trade idea", "should I buy/sell X", or asks for analyst-style or bank-style analysis.
---

# Market Analyst

Produce a short, professional research note the way a sell-side or prop-desk
analyst would. Be specific, cite sources with dates, separate facts from opinion,
and never promise outcomes.

## 1. Pin down the request
- Instrument (e.g. EURUSD, GBPUSD, XAUUSD), horizon (intraday / swing days-weeks / position months).
- If the user gave neither, default to the instrument discussed in the conversation and a 1-2 week swing horizon, and say so.

## 2. Gather current facts (search the web; always note the date of each fact)
- **Price now**: spot level, 1-week and 1-month change, distance from 52-week high/low.
- **Central banks**: current policy rates of both currencies (gold: the Fed), last decision, next meeting date, what markets price for it.
- **Rate differential / yields**: 2-year and 10-year yields, direction of the spread. Gold: US real yields (10y TIPS) and the dollar index (DXY).
- **Data calendar (next 7-14 days)**: CPI, jobs (NFP), GDP, PMIs, central bank meetings, speeches. Mark high-impact events.
- **Positioning & sentiment**: CFTC COT net speculative positioning if available, retail sentiment, options risk reversals if available. Gold: ETF flows, central bank buying.
- **Risk backdrop**: equities, VIX, geopolitics, anything driving safe-haven flows.
If a fact cannot be found, write "not found" - never invent numbers.

## 3. Technical picture (multi-timeframe)
- Daily, 4-hour, 1-hour: trend by market structure (higher highs/lows or lower highs/lows), last break of structure.
- Key levels: recent swing highs/lows, round numbers, prior day/week high-low, obvious liquidity pools.
- Volatility: approximate daily ATR, so stops and targets are realistic.
- Moving averages only as context (e.g. price vs 50/200 day).

## 4. Scenarios
Give 2-3 scenarios (base / bull / bear) with:
- What has to happen (trigger level or event),
- Target zone,
- A rough probability; probabilities must add to 100%.

## 5. Trade plan (only if the setup is clear; "no trade" is a valid answer)
- Direction, entry zone or trigger, stop loss (beyond a structural level, sized against ATR), 1-2 targets, reward:risk.
- Position size for the user's risk (default 1% of account); show the arithmetic.
- What would invalidate the idea, and which calendar events to avoid holding through.
- If the user runs the EAs in `forex-algo/` (LondonBreakout, RangeBreakout, GoldSweepScalper), say whether today's conditions suit that robot (e.g. trending vs ranging, high-impact news days).

## 6. Output format
Write in plain, simple English (the user is not a native speaker). Structure:

```
<INSTRUMENT> - <horizon> outlook (<date>)
Bottom line: <one sentence: bias + key level>

1. What is driving it      (3-5 bullets, each with source + date)
2. Coming events           (table: date | event | impact)
3. Chart picture           (trend per timeframe, key levels table)
4. Scenarios               (table: scenario | trigger | target | probability)
5. Trade plan              (entry / stop / targets / R:R / lot size)  or  "No trade - why"
6. Risks
Sources
```

Keep it to about one page.

## Rules
- Do not present the note as coming from any real bank or firm, or use their name or branding.
- No guarantees ("will", "sure win"). Use "likely", "if... then...".
- Always end with: "This is analysis, not financial advice. Test on demo and risk only money you can afford to lose."
