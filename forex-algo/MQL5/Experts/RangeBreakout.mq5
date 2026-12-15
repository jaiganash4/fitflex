//+------------------------------------------------------------------+
//|                                               RangeBreakout.mq5   |
//|  Range (consolidation) breakout EA for MetaTrader 5.              |
//|                                                                    |
//|  Rules taken from the video "technical analysis -> trades":        |
//|   * Find a range / consolidation (tight sideways area).            |
//|   * Trade 1 - Range break: enter when a candle CLOSES fully        |
//|     outside the range. Stop = other side of the range.             |
//|   * Trade 2 - Second chance: after the break, wait for price to    |
//|     come back and retest the range edge, then enter on the first   |
//|     close away from the retest. Stop = just beyond the retest.     |
//|   * Target = 2 x the height of the range, measured from the edge.  |
//|   * Avoid "sprinting" breaks (price crossed the whole range in a   |
//|     few candles) - they fail more often.                           |
//|   * Avoid choppy breaks (big wicks, small body).                   |
//|   * Optional: trail the stop with the 9 EMA - exit when a candle   |
//|     closes on the wrong side of the 9 EMA.                         |
//+------------------------------------------------------------------+
#property copyright "forex-algo"
#property version   "1.00"
#property strict

#include <Trade\Trade.mqh>

enum ENUM_ENTRY_MODE
  {
   ENTRY_RANGE_BREAK   = 0,  // Trade 1: enter on close outside range
   ENTRY_SECOND_CHANCE = 1   // Trade 2: wait for retest, then enter
  };

enum ENUM_EXIT_MODE
  {
   EXIT_TARGET_2X   = 0,     // Fixed target: 2 x range height
   EXIT_EMA_TRAIL   = 1,     // No target: exit on close beyond 9 EMA
   EXIT_BOTH        = 2      // Target AND 9 EMA trail (whichever first)
  };

input group "Range detection"
input int    RangeBars        = 20;    // Candles that make up the range
input double MaxRangeATR      = 3.0;   // Range height must be <= this x ATR (tight)
input double MinRangeATR      = 0.8;   // Range height must be >= this x ATR
input int    ATRPeriod        = 14;

input group "Entry"
input ENUM_ENTRY_MODE EntryMode   = ENTRY_RANGE_BREAK;
input double MinBodyRatio     = 0.5;   // Break candle body / candle size (filters wicky, choppy breaks)
input int    SprintBars       = 3;     // "Sprint" check: look at the last N candles...
input double SprintRangeFrac  = 1.0;   // ...skip if they travelled >= this x range height
input int    RetestMaxBars    = 10;    // Second chance: max candles to wait for retest + entry
input int    StopBufferPoints = 20;    // Extra room beyond the stop level (points)

input group "Exit"
input ENUM_EXIT_MODE ExitMode = EXIT_TARGET_2X;
input double TargetMultiple   = 2.0;   // Target = this x range height from the range edge
input int    EMAPeriod        = 9;     // Trailing EMA

input group "Risk"
input double RiskPercent      = 1.0;   // Risk per trade (% of balance)
input int    MaxSpreadPoints  = 30;

input group "Trading hours (server time)"
input bool   UseHours         = false;
input int    StartHour        = 8;
input int    EndHour          = 20;

input group "Misc"
input ulong  MagicNumber      = 20261216;
input int    SlippagePoints   = 10;

CTrade trade;
int    hATR = INVALID_HANDLE, hEMA = INVALID_HANDLE;
datetime g_lastBar = 0;

// Second-chance state
bool   sc_active   = false;
int    sc_dir      = 0;      // +1 long, -1 short
double sc_hi = 0, sc_lo = 0; // the range
int    sc_bars     = 0;      // candles since the break
bool   sc_retested = false;
double sc_extreme  = 0;      // retest high (short) / low (long)

//+------------------------------------------------------------------+
int OnInit()
  {
   if(RangeBars < 5 || RiskPercent <= 0 || TargetMultiple <= 0 || SprintBars < 1)
      return(INIT_PARAMETERS_INCORRECT);

   hATR = iATR(_Symbol, _Period, ATRPeriod);
   hEMA = iMA(_Symbol, _Period, EMAPeriod, 0, MODE_EMA, PRICE_CLOSE);
   if(hATR == INVALID_HANDLE || hEMA == INVALID_HANDLE)
     {
      Print("Failed to create indicators");
      return(INIT_FAILED);
     }

   trade.SetExpertMagicNumber(MagicNumber);
   trade.SetDeviationInPoints(SlippagePoints);
   trade.SetTypeFillingBySymbol(_Symbol);
   return(INIT_SUCCEEDED);
  }

void OnDeinit(const int reason)
  {
   IndicatorRelease(hATR);
   IndicatorRelease(hEMA);
  }

//+------------------------------------------------------------------+
//| Everything runs once per closed candle                            |
//+------------------------------------------------------------------+
void OnTick()
  {
   datetime barTime = iTime(_Symbol, _Period, 0);
   if(barTime == g_lastBar)
      return;
   g_lastBar = barTime;

   if(HasPosition())
     {
      if(ExitMode != EXIT_TARGET_2X)
         EmaTrailExit();
      sc_active = false;
      return;
     }

   if(UseHours && !InHours())
     {
      sc_active = false;
      return;
     }

   if(sc_active)
     {
      SecondChanceStep();
      return;
     }

   LookForBreak();
  }

//+------------------------------------------------------------------+
//| Range + break detection on the last closed candle (index 1)       |
//+------------------------------------------------------------------+
void LookForBreak()
  {
   int need = RangeBars + SprintBars + 2;
   MqlRates r[];
   ArraySetAsSeries(r, true);
   if(CopyRates(_Symbol, _Period, 0, need, r) < need)
      return;

   double atr[];
   ArraySetAsSeries(atr, true);
   if(CopyBuffer(hATR, 0, 1, 1, atr) < 1 || atr[0] <= 0)
      return;

   // Range = candles 2 .. RangeBars+1 (the candles before the break candle)
   double hi = r[2].high, lo = r[2].low;
   for(int i = 3; i <= RangeBars + 1; i++)
     {
      hi = MathMax(hi, r[i].high);
      lo = MathMin(lo, r[i].low);
     }
   double height = hi - lo;
   if(height > MaxRangeATR * atr[0] || height < MinRangeATR * atr[0])
      return;                                    // not a clean consolidation

   // Full CLOSE outside the range
   int dir = 0;
   if(r[1].close > hi) dir = +1;
   else if(r[1].close < lo) dir = -1;
   if(dir == 0)
      return;

   // Clean candle: body must be a decent part of the candle (no chop)
   double size = r[1].high - r[1].low;
   if(size <= 0 || MathAbs(r[1].close - r[1].open) / size < MinBodyRatio)
     {
      Print("Break skipped: choppy candle (big wicks).");
      return;
     }

   // Sprint filter: did price race across the whole range in a few candles?
   double ext = (dir > 0) ? r[1].low : r[1].high;
   for(int i = 1; i <= SprintBars; i++)
      ext = (dir > 0) ? MathMin(ext, r[i].low) : MathMax(ext, r[i].high);
   double travelled = (dir > 0) ? r[1].close - ext : ext - r[1].close;
   if(travelled >= SprintRangeFrac * height)
     {
      Print("Break skipped: sprinting break (moved too far, too fast).");
      return;
     }

   if(EntryMode == ENTRY_RANGE_BREAK)
     {
      // Trade 1: enter now, stop at the other side of the range
      double buf = StopBufferPoints * _Point;
      double sl  = (dir > 0) ? lo - buf : hi + buf;
      double tp  = (dir > 0) ? hi + TargetMultiple * height : lo - TargetMultiple * height;
      Enter(dir, sl, tp, "RangeBreak");
     }
   else
     {
      // Trade 2: remember the break and wait for the retest
      sc_active   = true;
      sc_dir      = dir;
      sc_hi       = hi;
      sc_lo       = lo;
      sc_bars     = 0;
      sc_retested = false;
      sc_extreme  = 0;
      PrintFormat("Break %s detected. Waiting for retest of %s.",
                  dir > 0 ? "UP" : "DOWN", DoubleToString(dir > 0 ? hi : lo, _Digits));
     }
  }

//+------------------------------------------------------------------+
//| Second chance: retest the range edge, then first close away       |
//+------------------------------------------------------------------+
void SecondChanceStep()
  {
   sc_bars++;
   if(sc_bars > RetestMaxBars)
     {
      Print("Second chance expired.");
      sc_active = false;
      return;
     }

   MqlRates r[];
   ArraySetAsSeries(r, true);
   if(CopyRates(_Symbol, _Period, 1, 1, r) < 1)
      return;
   double height = sc_hi - sc_lo;
   double mid    = (sc_hi + sc_lo) / 2.0;

   if(sc_dir < 0)   // short setup: broke DOWN, retest = come back up to range low
     {
      if(r[0].close > mid) { Print("Second chance cancelled: back inside range."); sc_active = false; return; }

      if(r[0].high >= sc_lo)          // touched the old range low from below
        {
         sc_extreme  = sc_retested ? MathMax(sc_extreme, r[0].high) : r[0].high;
         sc_retested = true;
         return;
        }
      if(sc_retested && r[0].close < sc_lo)   // first close away after the retest
        {
         double sl = sc_extreme + StopBufferPoints * _Point;
         double tp = sc_lo - TargetMultiple * height;
         Enter(-1, sl, tp, "SecondChance");
         sc_active = false;
        }
     }
   else             // long setup: broke UP, retest = come back down to range high
     {
      if(r[0].close < mid) { Print("Second chance cancelled: back inside range."); sc_active = false; return; }

      if(r[0].low <= sc_hi)
        {
         sc_extreme  = sc_retested ? MathMin(sc_extreme, r[0].low) : r[0].low;
         sc_retested = true;
         return;
        }
      if(sc_retested && r[0].close > sc_hi)
        {
         double sl = sc_extreme - StopBufferPoints * _Point;
         double tp = sc_hi + TargetMultiple * height;
         Enter(+1, sl, tp, "SecondChance");
         sc_active = false;
        }
     }
  }

//+------------------------------------------------------------------+
//| Exit when a closed candle is on the wrong side of the 9 EMA       |
//+------------------------------------------------------------------+
void EmaTrailExit()
  {
   double ema[];
   ArraySetAsSeries(ema, true);
   if(CopyBuffer(hEMA, 0, 1, 1, ema) < 1)
      return;
   double close1 = iClose(_Symbol, _Period, 1);

   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t == 0 || !IsOurs())
         continue;
      long type = PositionGetInteger(POSITION_TYPE);
      if((type == POSITION_TYPE_BUY  && close1 < ema[0]) ||
         (type == POSITION_TYPE_SELL && close1 > ema[0]))
        {
         Print("9 EMA trail: closing position.");
         trade.PositionClose(t);
        }
     }
  }

//+------------------------------------------------------------------+
void Enter(int dir, double sl, double tp, string tag)
  {
   if(SymbolInfoInteger(_Symbol, SYMBOL_SPREAD) > MaxSpreadPoints)
     {
      Print("Entry skipped: spread too wide.");
      return;
     }

   double price = (dir > 0) ? SymbolInfoDouble(_Symbol, SYMBOL_ASK) : SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double risk  = MathAbs(price - sl);
   if(risk <= 0 || (dir > 0 && sl >= price) || (dir < 0 && sl <= price))
      return;

   // Target already passed? skip
   if(ExitMode != EXIT_EMA_TRAIL && ((dir > 0 && tp <= price) || (dir < 0 && tp >= price)))
     {
      Print("Entry skipped: price already at target.");
      return;
     }

   sl = NormPrice(sl);
   tp = (ExitMode == EXIT_EMA_TRAIL) ? 0 : NormPrice(tp);
   double lots = LotsForRisk(risk);
   if(lots <= 0)
      return;

   bool ok = (dir > 0) ? trade.Buy(lots, _Symbol, 0, sl, tp, tag)
                       : trade.Sell(lots, _Symbol, 0, sl, tp, tag);
   if(!ok)
      PrintFormat("%s order failed: %d %s", tag, trade.ResultRetcode(), trade.ResultRetcodeDescription());
  }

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
      Print("Entry skipped: risk too small for minimum lot.");
      return(0);
     }
   lots = MathMin(lots, vmax);
   int digits = (int)MathMax(0, MathCeil(-MathLog10(step)));
   return(NormalizeDouble(lots, digits));
  }

//+------------------------------------------------------------------+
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
