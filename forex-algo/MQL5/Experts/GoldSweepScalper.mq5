//+------------------------------------------------------------------+
//|                                            GoldSweepScalper.mq5   |
//|  Gold (XAUUSD) liquidity-sweep scalper for MetaTrader 5.          |
//|                                                                    |
//|  Rules from the video "how I trade gold" (5 steps):                |
//|   1. Trend: 1-hour AND 15-minute market structure must agree       |
//|      (trend = direction of the last break of structure).           |
//|   2/3. Location: only buy in the lower half ("discount") of the    |
//|      1-hour swing range, only sell in the upper half ("premium").  |
//|      This stands in for the hand-drawn demand / supply zones.      |
//|   4. Entry model: a candle sweeps liquidity - wicks below a recent |
//|      swing low (for buys) and closes back above it. Then either:   |
//|        - Aggressive: enter on the sweep candle close               |
//|        - Confirm:    enter after one candle in the trade direction |
//|        - Shift:      enter after price closes beyond the last      |
//|                      internal swing high (market structure shift)  |
//|   5. Stop loss beyond the sweep candle ("protected low/high").     |
//|      Take profit at the nearest 15-minute swing high / low.        |
//|  Guardrails: max trades per day and max daily loss.                |
//|  Attach to an XAUUSD M5 chart (entry timeframe = chart timeframe). |
//+------------------------------------------------------------------+
#property copyright "forex-algo"
#property version   "1.00"
#property strict

#include <Trade\Trade.mqh>

enum ENUM_ENTRY_MODEL
  {
   ENTRY_AGGRESSIVE = 0,   // Enter right after the sweep
   ENTRY_CONFIRM    = 1,   // Wait one confirming candle
   ENTRY_SHIFT      = 2    // Wait for market structure shift
  };

input group "Timeframes"
input ENUM_TIMEFRAMES HigherTF     = PERIOD_H1;   // Higher timeframe trend
input ENUM_TIMEFRAMES MiddleTF     = PERIOD_M15;  // Middle timeframe trend + targets
input int    SwingStrength         = 3;           // Candles each side to confirm a swing high/low
input int    StructureLookback     = 300;         // Candles scanned for market structure

input group "Entry"
input ENUM_ENTRY_MODEL EntryModel  = ENTRY_CONFIRM;
input bool   UseDiscountFilter     = true;        // Buy only in discount / sell only in premium of 1H range
input int    SweepLookback         = 30;          // Entry-TF candles searched for liquidity (swing lows/highs)
input int    ConfirmMaxBars        = 6;           // Candles to wait for confirmation / shift
input int    StopBufferPoints      = 50;          // Extra room beyond the sweep candle (points; gold 100 pts = $1)

input group "Exit"
input double MinRR                 = 1.0;         // Skip trade if target gives less reward:risk than this
input double FallbackRR            = 2.0;         // Target R if no 15M swing found

input group "Risk & guardrails"
input double RiskPercent           = 0.5;         // Risk per trade (% of balance)
input int    MaxTradesPerDay       = 3;
input double MaxDailyLossPercent   = 2.0;         // Stop trading for the day after losing this %
input int    MaxSpreadPoints       = 50;

input group "Trading hours (server time)"
input bool   UseHours              = true;
input int    StartHour             = 9;           // e.g. London open on a GMT+2 server
input int    EndHour               = 21;          // e.g. late New York on a GMT+2 server

input group "Misc"
input ulong  MagicNumber           = 20261217;
input int    SlippagePoints        = 30;

CTrade   trade;
datetime g_lastBar = 0;

// pending setup after a sweep
bool   p_active = false;
int    p_dir    = 0;        // +1 buy, -1 sell
double p_extreme = 0;       // sweep low (buy) / sweep high (sell)
double p_shiftLevel = 0;    // internal swing high (buy) / low (sell) to break
int    p_bars   = 0;

struct Structure
  {
   int    trend;        // +1 bullish, -1 bearish, 0 unknown
   double rangeHigh;    // dealing range for premium / discount
   double rangeLow;
  };

//+------------------------------------------------------------------+
int OnInit()
  {
   if(SwingStrength < 1 || RiskPercent <= 0 || StructureLookback < 50)
      return(INIT_PARAMETERS_INCORRECT);
   trade.SetExpertMagicNumber(MagicNumber);
   trade.SetDeviationInPoints(SlippagePoints);
   trade.SetTypeFillingBySymbol(_Symbol);
   return(INIT_SUCCEEDED);
  }

//+------------------------------------------------------------------+
void OnTick()
  {
   datetime bar = iTime(_Symbol, _Period, 0);
   if(bar == g_lastBar)
      return;
   g_lastBar = bar;

   if(HasPosition())
     {
      p_active = false;
      return;
     }
   if(UseHours && !InHours())
     {
      p_active = false;
      return;
     }
   if(!GuardrailsOk())
     {
      p_active = false;
      return;
     }

   // Step 1: both timeframes must agree
   Structure hs = GetStructure(HigherTF);
   Structure ms = GetStructure(MiddleTF);
   int dir = (hs.trend != 0 && hs.trend == ms.trend) ? hs.trend : 0;
   if(dir == 0)
     {
      p_active = false;
      return;
     }
   if(p_active && p_dir != dir)
      p_active = false;          // trend changed while waiting

   MqlRates r[];
   ArraySetAsSeries(r, true);
   int need = SweepLookback + SwingStrength + 3;
   if(CopyRates(_Symbol, _Period, 0, need, r) < need)
      return;

   if(p_active)
     {
      WaitForConfirmation(r, ms);
      return;
     }

   // Steps 2/3: location - discount for buys, premium for sells
   if(UseDiscountFilter && hs.rangeHigh > hs.rangeLow)
     {
      double mid = (hs.rangeHigh + hs.rangeLow) / 2.0;
      if(dir > 0 && r[1].close > mid) return;
      if(dir < 0 && r[1].close < mid) return;
     }

   // Step 4: liquidity sweep on the last closed candle
   double level;
   if(!FindSweep(r, dir, level))
      return;

   double extreme = (dir > 0) ? r[1].low : r[1].high;
   PrintFormat("Liquidity sweep %s at %s", dir > 0 ? "below low (buy setup)" : "above high (sell setup)",
               DoubleToString(level, _Digits));

   if(EntryModel == ENTRY_AGGRESSIVE)
     {
      TryEnter(dir, extreme, ms);
      return;
     }

   p_active  = true;
   p_dir     = dir;
   p_extreme = extreme;
   p_bars    = 0;
   p_shiftLevel = LastInternalSwing(r, dir);
  }

//+------------------------------------------------------------------+
//| After a sweep: wait for a confirming candle or a structure shift  |
//+------------------------------------------------------------------+
void WaitForConfirmation(const MqlRates &r[], const Structure &ms)
  {
   p_bars++;
   // a candle CLOSING beyond the protected low/high kills the setup
   if((p_dir > 0 && r[1].close < p_extreme) || (p_dir < 0 && r[1].close > p_extreme))
     {
      Print("Setup cancelled: price closed beyond the sweep.");
      p_active = false;
      return;
     }
   // a deeper wick (but close back inside) just moves the protected level
   if(p_dir > 0 && r[1].low < p_extreme)  p_extreme = r[1].low;
   if(p_dir < 0 && r[1].high > p_extreme) p_extreme = r[1].high;
   if(p_bars > ConfirmMaxBars)
     {
      Print("Setup expired: no confirmation.");
      p_active = false;
      return;
     }

   bool go = false;
   if(EntryModel == ENTRY_CONFIRM)
      go = (p_dir > 0) ? (r[1].close > r[1].open) : (r[1].close < r[1].open);
   else if(EntryModel == ENTRY_SHIFT && p_shiftLevel > 0)
      go = (p_dir > 0) ? (r[1].close > p_shiftLevel) : (r[1].close < p_shiftLevel);

   if(go)
     {
      TryEnter(p_dir, p_extreme, ms);
      p_active = false;
     }
  }

//+------------------------------------------------------------------+
//| Step 5: SL beyond the protected extreme, TP at nearest 15M swing  |
//+------------------------------------------------------------------+
void TryEnter(int dir, double extreme, const Structure &ms)
  {
   if(SymbolInfoInteger(_Symbol, SYMBOL_SPREAD) > MaxSpreadPoints)
     {
      Print("Skipped: spread too wide.");
      return;
     }

   double price = (dir > 0) ? SymbolInfoDouble(_Symbol, SYMBOL_ASK) : SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double buf   = StopBufferPoints * _Point;
   double sl    = (dir > 0) ? extreme - buf : extreme + buf;
   double risk  = MathAbs(price - sl);
   if(risk <= 0 || (dir > 0 && sl >= price) || (dir < 0 && sl <= price))
      return;

   double tp = NearestSwingTarget(MiddleTF, dir, price);
   if(tp <= 0)
      tp = (dir > 0) ? price + FallbackRR * risk : price - FallbackRR * risk;

   double rr = MathAbs(tp - price) / risk;
   if(rr < MinRR)
     {
      PrintFormat("Skipped: target only %.2fR (min %.2f).", rr, MinRR);
      return;
     }

   double lots = LotsForRisk(risk);
   if(lots <= 0)
      return;

   sl = NormPrice(sl);
   tp = NormPrice(tp);
   bool ok = (dir > 0) ? trade.Buy(lots, _Symbol, 0, sl, tp, "GoldSweep")
                       : trade.Sell(lots, _Symbol, 0, sl, tp, "GoldSweep");
   if(ok)
      PrintFormat("%s %.2f lots, SL %s, TP %s (%.2fR)", dir > 0 ? "BUY" : "SELL", lots,
                  DoubleToString(sl, _Digits), DoubleToString(tp, _Digits), rr);
   else
      PrintFormat("Order failed: %d %s", trade.ResultRetcode(), trade.ResultRetcodeDescription());
  }

//+------------------------------------------------------------------+
//| Market structure: trend = direction of the last break of a        |
//| confirmed swing; dealing range for premium / discount             |
//+------------------------------------------------------------------+
Structure GetStructure(ENUM_TIMEFRAMES tf)
  {
   Structure s;
   s.trend = 0; s.rangeHigh = 0; s.rangeLow = 0;

   MqlRates r[];                       // oldest first, closed candles only
   int n = CopyRates(_Symbol, tf, 1, StructureLookback, r);
   if(n < SwingStrength * 2 + 5)
      return(s);

   int L = SwingStrength;
   double lastSH = 0, lastSL = 0;
   bool shActive = false, slActive = false;
   int lastSLidx = -1, lastSHidx = -1;

   for(int i = 0; i < n; i++)
     {
      int j = i - L;                   // candidate swing, now confirmed by L candles on the right
      if(j >= L)
        {
         if(IsSwingHigh(r, j, L)) { lastSH = r[j].high; shActive = true; lastSHidx = j; }
         if(IsSwingLow(r, j, L))  { lastSL = r[j].low;  slActive = true; lastSLidx = j; }
        }
      if(shActive && r[i].close > lastSH) { s.trend = +1; shActive = false; }
      if(slActive && r[i].close < lastSL) { s.trend = -1; slActive = false; }
     }

   // dealing range: bullish = last swing low -> highest high after it
   if(s.trend > 0 && lastSLidx >= 0)
     {
      s.rangeLow = r[lastSLidx].low;
      s.rangeHigh = s.rangeLow;
      for(int k = lastSLidx; k < n; k++) s.rangeHigh = MathMax(s.rangeHigh, r[k].high);
     }
   else if(s.trend < 0 && lastSHidx >= 0)
     {
      s.rangeHigh = r[lastSHidx].high;
      s.rangeLow = s.rangeHigh;
      for(int k = lastSHidx; k < n; k++) s.rangeLow = MathMin(s.rangeLow, r[k].low);
     }
   return(s);
  }

bool IsSwingHigh(const MqlRates &r[], int j, int L)
  {
   for(int k = j - L; k <= j + L; k++)
      if(k != j && r[k].high > r[j].high) return(false);
   return(true);
  }

bool IsSwingLow(const MqlRates &r[], int j, int L)
  {
   for(int k = j - L; k <= j + L; k++)
      if(k != j && r[k].low < r[j].low) return(false);
   return(true);
  }

//+------------------------------------------------------------------+
//| Liquidity sweep on candle 1 (series array, 0 = forming candle):   |
//| wick beyond an untouched swing low/high, close back inside        |
//+------------------------------------------------------------------+
bool FindSweep(const MqlRates &r[], int dir, double &level)
  {
   int L = SwingStrength;
   int last = ArraySize(r) - 1 - L;
   for(int j = L + 2; j <= last && j <= SweepLookback; j++)   // nearest swing first
     {
      bool swing = true;
      for(int k = j - L; k <= j + L; k++)
         if(k != j && ((dir > 0 && r[k].low < r[j].low) || (dir < 0 && r[k].high > r[j].high)))
           { swing = false; break; }
      if(!swing) continue;

      double lv = (dir > 0) ? r[j].low : r[j].high;
      // still untouched between the swing and the sweep candle?
      bool untouched = true;
      for(int k = 2; k < j; k++)
         if((dir > 0 && r[k].low < lv) || (dir < 0 && r[k].high > lv)) { untouched = false; break; }
      if(!untouched) continue;

      if(dir > 0 && r[1].low < lv && r[1].close > lv) { level = lv; return(true); }
      if(dir < 0 && r[1].high > lv && r[1].close < lv) { level = lv; return(true); }
      return(false);   // only the nearest untouched level counts
     }
   return(false);
  }

// Most recent internal swing high (buy) / low (sell) before the sweep - used for the shift entry
double LastInternalSwing(const MqlRates &r[], int dir)
  {
   int L = SwingStrength;
   int last = ArraySize(r) - 1 - L;
   for(int j = L + 1; j <= last; j++)
     {
      bool swing = true;
      for(int k = j - L; k <= j + L; k++)
         if(k != j && ((dir > 0 && r[k].high > r[j].high) || (dir < 0 && r[k].low < r[j].low)))
           { swing = false; break; }
      if(swing)
         return((dir > 0) ? r[j].high : r[j].low);
     }
   return(0);
  }

// Nearest swing high above price (buy) / swing low below price (sell) on tf
double NearestSwingTarget(ENUM_TIMEFRAMES tf, int dir, double price)
  {
   MqlRates r[];
   ArraySetAsSeries(r, true);
   int n = CopyRates(_Symbol, tf, 1, 120, r);
   int L = SwingStrength;
   double best = 0;
   for(int j = L; j < n - L; j++)
     {
      bool swing = true;
      for(int k = j - L; k <= j + L; k++)
         if(k != j && ((dir > 0 && r[k].high > r[j].high) || (dir < 0 && r[k].low < r[j].low)))
           { swing = false; break; }
      if(!swing) continue;
      double lv = (dir > 0) ? r[j].high : r[j].low;
      if(dir > 0 && lv > price && (best == 0 || lv < best)) best = lv;
      if(dir < 0 && lv < price && (best == 0 || lv > best)) best = lv;
     }
   return(best);
  }

//+------------------------------------------------------------------+
//| Guardrails: trades per day and daily loss limit                   |
//+------------------------------------------------------------------+
bool GuardrailsOk()
  {
   datetime now = TimeCurrent();
   datetime dayStart = now - (now % 86400);
   if(!HistorySelect(dayStart, now))
      return(true);

   int trades = 0;
   double pnl = 0;
   for(int i = HistoryDealsTotal() - 1; i >= 0; i--)
     {
      ulong d = HistoryDealGetTicket(i);
      if(d == 0 || HistoryDealGetString(d, DEAL_SYMBOL) != _Symbol ||
         (ulong)HistoryDealGetInteger(d, DEAL_MAGIC) != MagicNumber)
         continue;
      long entry = HistoryDealGetInteger(d, DEAL_ENTRY);
      if(entry == DEAL_ENTRY_IN)
         trades++;
      else
         pnl += HistoryDealGetDouble(d, DEAL_PROFIT) + HistoryDealGetDouble(d, DEAL_SWAP) +
                HistoryDealGetDouble(d, DEAL_COMMISSION);
     }

   if(trades >= MaxTradesPerDay)
      return(false);
   double balance = AccountInfoDouble(ACCOUNT_BALANCE);
   if(pnl < 0 && -pnl >= (balance - pnl) * MaxDailyLossPercent / 100.0)
      return(false);
   return(true);
  }

//+------------------------------------------------------------------+
double LotsForRisk(double stopDistance)
  {
   double tickValue = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE_LOSS);
   if(tickValue <= 0) tickValue = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
   double tickSize  = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   if(tickValue <= 0 || tickSize <= 0) return(0);

   double riskMoney = AccountInfoDouble(ACCOUNT_BALANCE) * RiskPercent / 100.0;
   double lots      = riskMoney / (stopDistance / tickSize * tickValue);

   double step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   double vmin = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double vmax = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   lots = MathFloor(lots / step) * step;
   if(lots < vmin)
     {
      Print("Skipped: risk too small for minimum lot - increase balance or RiskPercent.");
      return(0);
     }
   lots = MathMin(lots, vmax);
   int digits = (int)MathMax(0, MathCeil(-MathLog10(step)));
   return(NormalizeDouble(lots, digits));
  }

bool IsOurs()
  {
   return(PositionGetString(POSITION_SYMBOL) == _Symbol &&
          (ulong)PositionGetInteger(POSITION_MAGIC) == MagicNumber);
  }

bool HasPosition()
  {
   for(int i = PositionsTotal() - 1; i >= 0; i--)
      if(PositionGetTicket(i) != 0 && IsOurs())
         return(true);
   return(false);
  }

double NormPrice(double p)
  {
   double tick = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   if(tick <= 0) return(NormalizeDouble(p, _Digits));
   return(NormalizeDouble(MathRound(p / tick) * tick, _Digits));
  }

bool InHours()
  {
   MqlDateTime dt;
   TimeToStruct(TimeCurrent(), dt);
   return(dt.hour >= StartHour && dt.hour < EndHour);
  }
//+------------------------------------------------------------------+
