# Forex Algo: London Session Breakout (MetaTrader 5)

An Expert Advisor (EA) for MetaTrader 5 that trades the breakout of the Asian-session range at the London open.

## Strategy

1. **Range:** It records the high and low between `RangeStartHour` and `RangeEndHour`, using M5 bars.
2. **Entry:** At `RangeEndHour` it places a **Buy Stop** at the range high + `BufferPoints` and a **Sell Stop** at the range low − `BufferPoints`.
3. **OCO:** When one order fills, it deletes the other.
4. **Stop loss:** The stop goes on the opposite side of the range (default) or at the range midpoint (`StopMode`).
5. **Take profit:** `RewardRisk` × the stop distance.
6. **Break-even:** After price moves `BreakEvenAtR` × the risk in your favour, the stop moves to the entry price.
7. **Position size:** Each trade risks `RiskPercent` of the account balance.
8. **Time exits:** It deletes unfilled orders at `CancelHour` and closes open trades at `CloseHour`.
9. **Filters:** It skips the day if the range is smaller than `MinRangePoints` or larger than `MaxRangePoints`, or if the spread is above `MaxSpreadPoints`. You can also turn individual weekdays off.

It places at most one setup per symbol per day.

## Install

1. In MT5, go to **File → Open Data Folder**.
2. Copy `MQL5/Experts/LondonBreakout.mq5` into the `MQL5/Experts/` folder there.
3. Open the file in MetaEditor (F4) and compile it (F7).
4. Attach it to a chart (for example EURUSD or GBPUSD) and turn on **Algo Trading**.

## ⚠️ Set the hours for your broker's server time

All hours are in **broker server time**, not your local time and not GMT. Many brokers run their servers on GMT+2 in winter and GMT+3 in summer. With those brokers:

| Event | GMT | Server time (GMT+2) |
|---|---|---|
| Asian range start | 00:00 | 2 |
| London open | 07:00 | 9 |
| Cancel pendings | 10:00 | 12 |
| Close trades | 18:00 | 20 |

The defaults (`0 / 7 / 12 / 20`) assume a server running on GMT. For a GMT+2 server, use `2 / 9 / 12 / 20`. Check your server time in Market Watch, then shift all four hours.

## Point values

The inputs are in **points**. On a 5-digit broker, 10 points equal 1 pip. So `BufferPoints = 20` is 2 pips and `MinRangePoints = 150` is 15 pips. On JPY pairs and gold, adjust the min/max range filters.

## Backtesting

1. Open **View → Strategy Tester**.
2. Choose Expert `LondonBreakout`, a symbol such as GBPUSD, and the **"Every tick based on real ticks"** model.
3. Test over at least 2–3 years. Then optimize `BufferPoints`, `RewardRisk`, `StopMode` and the range filters, and check the results on a separate out-of-sample period.

## Risk warning

This is example code. It has not been tested against live market conditions. Run it on a **demo account** first. Past backtest results do not guarantee future profit, and leveraged forex trading can lose more than you deposit.

---

# Robot 2: Range Breakout (from the YouTube video)

File: `MQL5/Experts/RangeBreakout.mq5`. Install it the same way as the London robot.

These rules come from the video. The robot checks them once each candle closes:

1. **Find a range.** It looks at the last `RangeBars` candles (default 20). If they stay in a tight sideways box, that box is the range.
2. **Wait for a break.** A candle has to **close** fully above or below the range. A wick poking out is not enough.
3. **Skip bad breaks:**
   - **Choppy candle:** the candle has big wicks and a small body.
   - **Sprinting break:** price raced across the whole range in only a few candles. The video says these fail more often.
4. **Entry (`EntryMode`):**
   - **Trade 1, Range Break:** enter as soon as the candle closes outside the range. Stop = the other side of the range.
   - **Trade 2, Second Chance:** wait for price to come back and touch the range edge (the retest), then enter on the first candle that closes away from it. Stop = just beyond the retest. The stop is smaller, so the reward is bigger for the same risk.
5. **Exit (`ExitMode`):**
   - **Target 2x (default):** take profit at 2 × the height of the range.
   - **9 EMA trail:** no fixed target. It exits when a candle closes on the wrong side of the 9 EMA.
   - **Both:** whichever comes first.
6. **Risk:** each trade risks `RiskPercent` (default 1%) of the balance.

**Suggested start:** EURUSD or GBPUSD on the **15-minute** chart, with `UseHours = true` so it trades only in the busy London/New York hours.

**Not in the robot:** the video also shows a double-bottom fade, a failed-breakout trade and an "ABC scalp". Those depend on the trader's judgement while watching the chart, so they aren't coded.

---

# Robot 3: Gold Sweep Scalper (from the gold YouTube video)

File: `MQL5/Experts/GoldSweepScalper.mq5`. Attach it to an **XAUUSD M5** chart.

These are the video's 5 steps as the robot follows them:

1. **Trend:** the 1-hour and 15-minute charts must agree. Trend = the direction of the last "break of structure", meaning a candle closing beyond the last swing high or low.
2. **Location:** it buys only in the lower half ("discount") of the 1-hour swing range and sells only in the upper half ("premium"). This stands in for the hand-drawn demand and supply zones.
3. **Patience:** it does nothing until price is in that area.
4. **Liquidity sweep:** a candle wicks below a recent swing low and closes back above it (or the reverse for sells). The entry depends on `EntryModel`:
   - **Aggressive:** enter right away.
   - **Confirm (default):** wait for one candle in the trade direction. This is what the presenter does himself.
   - **Shift:** wait for price to close beyond the last internal swing (a "market structure shift").
5. **Exit:** the stop goes just beyond the sweep candle. The target is the nearest 15-minute swing high or low. The trade is skipped if the reward is less than 1× the risk.

**Guardrails:** 0.5% risk per trade, at most 3 trades a day, and it stops for the day after a 2% loss.

**Gold point values:** 100 points = $1 of gold price. Gold spreads are larger than on forex pairs, so `MaxSpreadPoints` defaults to 50.

**Warning:** in the video, the presenter removes his stop loss on one trade. The robot **never** does that.
