//+------------------------------------------------------------------+
//|                                              LondonBreakout.mq5   |
//|  London session breakout Expert Advisor for MetaTrader 5.         |
//|                                                                    |
//|  Logic                                                             |
//|  1. Measure the Asian-session range (high/low) between            |
//|     RangeStartHour and RangeEndHour (broker server time).          |
//|  2. At RangeEndHour place a Buy Stop above the high and a          |
//|     Sell Stop below the low (plus a buffer).                       |
//|  3. When one side fills, the other pending order is deleted (OCO). |
//|  4. Stop loss = opposite side of the range (or range midpoint),    |
//|     take profit = RewardRisk x stop distance.                      |
//|  5. Position size risks RiskPercent of account balance.            |
//|  6. Unfilled orders are cancelled at CancelHour; open trades are   |
//|     closed at CloseHour. One setup per day.                        |
//+------------------------------------------------------------------+
#property copyright "forex-algo"
#property version   "1.00"
#property strict

#include <Trade\Trade.mqh>

enum ENUM_SL_MODE
  {
   SL_OPPOSITE_SIDE = 0,   // Opposite side of the range
   SL_RANGE_MID     = 1    // Middle of the range
  };

//--- Session times (broker SERVER time, hours 0-23)
input group "Session (server time)"
input int    RangeStartHour   = 0;    // Asian range start hour
input int    RangeEndHour     = 7;    // Asian range end hour (= London open)
input int    CancelHour       = 12;   // Delete unfilled pending orders at
input int    CloseHour        = 20;   // Close any open trade at

//--- Entry filters
input group "Entry"
input int    BufferPoints     = 20;   // Buffer beyond range high/low (points)
input int    MinRangePoints   = 150;  // Skip day if range is smaller (points)
input int    MaxRangePoints   = 600;  // Skip day if range is larger (points)
input int    MaxSpreadPoints  = 30;   // Do not place orders if spread above (points)
input bool   TradeMonday      = true;
input bool   TradeTuesday     = true;
input bool   TradeWednesday   = true;
input bool   TradeThursday    = true;
input bool   TradeFriday      = true;

//--- Risk management
input group "Risk"
input double       RiskPercent    = 1.0;              // Risk per trade (% of balance)
input double       RewardRisk     = 1.5;              // Take profit as multiple of stop distance
input ENUM_SL_MODE StopMode       = SL_OPPOSITE_SIDE; // Stop loss placement
input double       BreakEvenAtR   = 1.0;              // Move SL to entry after this many R (0 = off)

//--- Misc
input group "Misc"
input ulong  MagicNumber      = 20261215;
input int    SlippagePoints   = 10;

CTrade   trade;
datetime g_setupDay = 0;      // day (00:00) for which orders were placed / day was evaluated
double   g_rangeHigh = 0, g_rangeLow = 0;

//+------------------------------------------------------------------+
int OnInit()
  {
   if(RangeStartHour < 0 || RangeStartHour > 23 || RangeEndHour < 1 || RangeEndHour > 23 ||
      RangeEndHour <= RangeStartHour || CancelHour <= RangeEndHour || CloseHour < CancelHour ||
      CloseHour > 23)
     {
      Print("Invalid session hours. Need RangeStart < RangeEnd < Cancel <= Close <= 23.");
      return(INIT_PARAMETERS_INCORRECT);
     }
   if(RiskPercent <= 0 || RewardRisk <= 0)
     {
      Print("RiskPercent and RewardRisk must be > 0.");
      return(INIT_PARAMETERS_INCORRECT);
     }

   trade.SetExpertMagicNumber(MagicNumber);
   trade.SetDeviationInPoints(SlippagePoints);
   trade.SetTypeFillingBySymbol(_Symbol);
   return(INIT_SUCCEEDED);
  }

//+------------------------------------------------------------------+
void OnTick()
  {
   datetime now   = TimeCurrent();
   datetime today = DayStart(now);
   int      hour  = HourOf(now);

   ManageOco();
   ManageBreakEven();

   // Cancel unfilled pendings after CancelHour
   if(hour >= CancelHour)
      DeletePendings();

   // Close open trades at CloseHour
   if(hour >= CloseHour)
      ClosePositions();

   // Place the day's setup once, inside the entry window
   if(g_setupDay != today && hour >= RangeEndHour && hour < CancelHour)
     {
      g_setupDay = today;   // evaluate only once per day, whatever the outcome
      if(TradingDayAllowed(now))
         PlaceSetup(today);
     }
  }

//+------------------------------------------------------------------+
//| Build the Asian range and place both pending orders               |
//+------------------------------------------------------------------+
void PlaceSetup(datetime today)
  {
   if(HasOurOrdersOrPositions() || TradedToday(today))
      return;

   datetime from = today + RangeStartHour * 3600;
   datetime to   = today + RangeEndHour * 3600 - 1;

   MqlRates rates[];
   int n = CopyRates(_Symbol, PERIOD_M5, from, to, rates);
   if(n <= 0)
     {
      PrintFormat("No M5 data for range %s - %s", TimeToString(from), TimeToString(to));
      return;
     }

   double hi = rates[0].high, lo = rates[0].low;
   for(int i = 1; i < n; i++)
     {
      hi = MathMax(hi, rates[i].high);
      lo = MathMin(lo, rates[i].low);
     }
   g_rangeHigh = hi;
   g_rangeLow  = lo;

   double rangePts = (hi - lo) / _Point;
   if(rangePts < MinRangePoints || rangePts > MaxRangePoints)
     {
      PrintFormat("Range %.0f pts outside [%d, %d]; no trade today.", rangePts, MinRangePoints, MaxRangePoints);
      return;
     }

   long spread = SymbolInfoInteger(_Symbol, SYMBOL_SPREAD);
   if(spread > MaxSpreadPoints)
     {
      PrintFormat("Spread %d pts above max %d; no trade today.", spread, MaxSpreadPoints);
      return;
     }

   double buffer   = BufferPoints * _Point;
   double buyPrice = NormalizePrice(hi + buffer);
   double sellPrice= NormalizePrice(lo - buffer);
   double mid      = (hi + lo) / 2.0;

   double buySL  = NormalizePrice(StopMode == SL_OPPOSITE_SIDE ? lo - buffer : mid);
   double sellSL = NormalizePrice(StopMode == SL_OPPOSITE_SIDE ? hi + buffer : mid);
   double buyTP  = NormalizePrice(buyPrice  + (buyPrice - buySL)   * RewardRisk);
   double sellTP = NormalizePrice(sellPrice - (sellSL - sellPrice) * RewardRisk);

   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double minDist = (SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) + 1) * _Point;
   string cmt = "LondonBO " + TimeToString(today, TIME_DATE);

   // Buy Stop: only if price has not already broken above the level
   if(buyPrice - ask > minDist)
     {
      double lots = LotsForRisk(buyPrice - buySL);
      if(lots > 0 && !trade.BuyStop(lots, buyPrice, _Symbol, buySL, buyTP, ORDER_TIME_GTC, 0, cmt))
         PrintFormat("BuyStop failed: %d %s", trade.ResultRetcode(), trade.ResultRetcodeDescription());
     }
   else
      Print("Price already above range high; Buy Stop skipped.");

   // Sell Stop: only if price has not already broken below the level
   if(bid - sellPrice > minDist)
     {
      double lots = LotsForRisk(sellSL - sellPrice);
      if(lots > 0 && !trade.SellStop(lots, sellPrice, _Symbol, sellSL, sellTP, ORDER_TIME_GTC, 0, cmt))
         PrintFormat("SellStop failed: %d %s", trade.ResultRetcode(), trade.ResultRetcodeDescription());
     }
   else
      Print("Price already below range low; Sell Stop skipped.");

   PrintFormat("Range %s: high=%s low=%s (%.0f pts)", TimeToString(today, TIME_DATE),
               DoubleToString(hi, _Digits), DoubleToString(lo, _Digits), rangePts);
  }

//+------------------------------------------------------------------+
//| Lot size so that hitting the stop loses RiskPercent of balance    |
//+------------------------------------------------------------------+
double LotsForRisk(double stopDistance)
  {
   if(stopDistance <= 0)
      return(0);

   double tickValue = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE_LOSS);
   if(tickValue <= 0)
      tickValue = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
   double tickSize  = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   if(tickValue <= 0 || tickSize <= 0)
      return(0);

   double riskMoney   = AccountInfoDouble(ACCOUNT_BALANCE) * RiskPercent / 100.0;
   double lossPerLot  = stopDistance / tickSize * tickValue;
   double lots        = riskMoney / lossPerLot;

   double step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   double vmin = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double vmax = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);

   lots = MathFloor(lots / step) * step;
   if(lots < vmin)
     {
      PrintFormat("Risk %.2f too small for min lot %.2f; order skipped.", riskMoney, vmin);
      return(0);
     }
   lots = MathMin(lots, vmax);
   int volDigits = (int)MathMax(0, MathCeil(-MathLog10(step)));
   return(NormalizeDouble(lots, volDigits));
  }

//+------------------------------------------------------------------+
//| One-cancels-other: once a position exists, delete our pendings    |
//+------------------------------------------------------------------+
void ManageOco()
  {
   if(CountOurPositions() > 0)
      DeletePendings();
  }

//+------------------------------------------------------------------+
//| Move stop to entry once price has moved BreakEvenAtR x risk       |
//+------------------------------------------------------------------+
void ManageBreakEven()
  {
   if(BreakEvenAtR <= 0)
      return;

   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0 || !IsOurPosition())
         continue;

      double open = PositionGetDouble(POSITION_PRICE_OPEN);
      double sl   = PositionGetDouble(POSITION_SL);
      double tp   = PositionGetDouble(POSITION_TP);
      long   type = PositionGetInteger(POSITION_TYPE);
      if(sl == 0)
         continue;

      if(type == POSITION_TYPE_BUY && sl < open)
        {
         double risk = open - sl;
         double bid  = SymbolInfoDouble(_Symbol, SYMBOL_BID);
         if(bid - open >= risk * BreakEvenAtR)
            trade.PositionModify(ticket, NormalizePrice(open), tp);
        }
      else if(type == POSITION_TYPE_SELL && sl > open)
        {
         double risk = sl - open;
         double ask  = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
         if(open - ask >= risk * BreakEvenAtR)
            trade.PositionModify(ticket, NormalizePrice(open), tp);
        }
     }
  }

//+------------------------------------------------------------------+
void DeletePendings()
  {
   for(int i = OrdersTotal() - 1; i >= 0; i--)
     {
      ulong ticket = OrderGetTicket(i);
      if(ticket == 0)
         continue;
      if(OrderGetString(ORDER_SYMBOL) != _Symbol || (ulong)OrderGetInteger(ORDER_MAGIC) != MagicNumber)
         continue;
      long type = OrderGetInteger(ORDER_TYPE);
      if(type == ORDER_TYPE_BUY_STOP || type == ORDER_TYPE_SELL_STOP)
         trade.OrderDelete(ticket);
     }
  }

//+------------------------------------------------------------------+
void ClosePositions()
  {
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong ticket = PositionGetTicket(i);
      if(ticket != 0 && IsOurPosition())
         trade.PositionClose(ticket);
     }
  }

//+------------------------------------------------------------------+
//| Helpers                                                           |
//+------------------------------------------------------------------+
bool IsOurPosition()   // assumes the position is already selected
  {
   return(PositionGetString(POSITION_SYMBOL) == _Symbol &&
          (ulong)PositionGetInteger(POSITION_MAGIC) == MagicNumber);
  }

int CountOurPositions()
  {
   int c = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
      if(PositionGetTicket(i) != 0 && IsOurPosition())
         c++;
   return(c);
  }

bool HasOurOrdersOrPositions()
  {
   if(CountOurPositions() > 0)
      return(true);
   for(int i = OrdersTotal() - 1; i >= 0; i--)
     {
      ulong ticket = OrderGetTicket(i);
      if(ticket != 0 && OrderGetString(ORDER_SYMBOL) == _Symbol &&
         (ulong)OrderGetInteger(ORDER_MAGIC) == MagicNumber)
         return(true);
     }
   return(false);
  }

// True if this EA already had a deal today (protects against re-entry after a restart)
bool TradedToday(datetime today)
  {
   if(!HistorySelect(today, TimeCurrent()))
      return(false);
   for(int i = HistoryDealsTotal() - 1; i >= 0; i--)
     {
      ulong deal = HistoryDealGetTicket(i);
      if(deal != 0 && HistoryDealGetString(deal, DEAL_SYMBOL) == _Symbol &&
         (ulong)HistoryDealGetInteger(deal, DEAL_MAGIC) == MagicNumber)
         return(true);
     }
   return(false);
  }

double NormalizePrice(double price)
  {
   double tick = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   if(tick <= 0)
      return(NormalizeDouble(price, _Digits));
   return(NormalizeDouble(MathRound(price / tick) * tick, _Digits));
  }

datetime DayStart(datetime t)
  {
   return(t - (t % 86400));
  }

int HourOf(datetime t)
  {
   MqlDateTime dt;
   TimeToStruct(t, dt);
   return(dt.hour);
  }

bool TradingDayAllowed(datetime t)
  {
   MqlDateTime dt;
   TimeToStruct(t, dt);
   switch(dt.day_of_week)
     {
      case 1: return(TradeMonday);
      case 2: return(TradeTuesday);
      case 3: return(TradeWednesday);
      case 4: return(TradeThursday);
      case 5: return(TradeFriday);
     }
   return(false);
  }
//+------------------------------------------------------------------+
