//+------------------------------------------------------------------------+
//| CazadorAlertas.mq5                                                      |
//| Puerto a MQL5 del motor cuantitativo de analisis_diario.py (Panel       |
//| Inversiones). Corre DENTRO de MT5 (sin Python externo, sin IPC) para    |
//| vigilar 5 activos en vivo y avisar a Telegram cuando el gatillo de      |
//| entrada ya fue confirmado por una vela cerrada, con el mismo filtro de  |
//| ADX/volumen y el mismo modelo de probabilidad que la version Python.   |
//+------------------------------------------------------------------------+
#property copyright "Panel Inversiones"
#property version   "1.00"
#property strict

//--- Credenciales: se configuran al adjuntar el EA al grafico, nunca en el codigo
input string InpTelegramBotToken = "";
input string InpTelegramChatId   = "";
input int    InpIntervaloSondeoSeg = 30;
input bool   InpModoPrueba = false; // true = al cargar, dispara UNA alerta sintetica (Oro) para probar el formato de Telegram

//--- Activos vigilados (mismo mapeo confirmado contra Pepperstone)
#define NUM_ACTIVOS 5
string ActivoNombre[NUM_ACTIVOS]  = {"Oro", "Petroleo WTI", "Gas Natural", "Indice Dolar", "Bitcoin"};
string ActivoSimbolo[NUM_ACTIVOS] = {"XAUUSD", "WTOIL-PERP", "NatGas", "USDX", "BTCUSD"};

//--- Temporalidades (mismas 4 que la version Python)
#define NUM_TF 4
ENUM_TIMEFRAMES TFs[NUM_TF] = {PERIOD_D1, PERIOD_H4, PERIOD_H1, PERIOD_M15};
string TFNombres[NUM_TF]   = {"1D", "4H", "1H", "15M"};
// Indices de TFs[] para acceso directo por nombre en la logica de senales
#define TF_D1  0
#define TF_H4  1
#define TF_H1  2
#define TF_M15 3

//--- Parametros de indicadores (identicos a analisis_diario.py)
int    EMA_RAPIDA = 50;
int    EMA_LENTA  = 200;
int    MACD_RAPIDA = 12, MACD_LENTA = 26, MACD_SENAL = 9;
int    RSI_PERIODO = 14;
double RSI_SOBRECOMPRA = 65.0, RSI_SOBREVENTA = 35.0;
int    BB_PERIODO = 20; double BB_DESV = 2.0;
int    ATR_PERIODO = 14;
int    VENTANA_SOPORTE_RESISTENCIA = 20;
int    ADX_PERIODO = 14;
int    VOLUMEN_PERIODO = 20;

//--- Parametros del modelo de probabilidad
double PROB_ORDEN_DIRECTA = 75.0;
double PROB_ALERTA        = 70.0;
double REBOTE_DISTANCIA_ATR = 0.5;

//--- Gestion de riesgo intradia
double SL_ATR_FACTOR  = 0.65;
double SP1_ATR_FACTOR = 0.55;
double PASO_ATR_FACTOR = 0.65;
int    NUM_STOP_PROFITS = 5;

//--- Patron Doble Suelo/Techo
int    VENTANA_EXTREMO_PATRON = 3;
int    VELAS_PATRON_DOBLE     = 40;
double TOLERANCIA_DOBLE_PCT   = 0.004;
double BONO_PATRON_DOBLE      = 15.0;

//--- Filtro de calidad del gatillo (volumen + ADX)
double VOLUMEN_MINIMO_RELATIVO = 1.0;
double ADX_MINIMO_TENDENCIA    = 18.0;

//--- Handles de indicadores: un set por cada combinacion activo x temporalidad
int hEMA50[NUM_ACTIVOS * NUM_TF];
int hEMA200[NUM_ACTIVOS * NUM_TF];
int hMACD[NUM_ACTIVOS * NUM_TF];
int hRSI[NUM_ACTIVOS * NUM_TF];
int hBB[NUM_ACTIVOS * NUM_TF];
int hATR[NUM_ACTIVOS * NUM_TF];
int hADX[NUM_ACTIVOS * NUM_TF];

//--- Estado de deduplicacion: ultima vela (por tiempo) ya alertada por activo
datetime UltimaVelaAlertada[NUM_ACTIVOS];

//+------------------------------------------------------------------------+
//| Snapshot de un (activo, temporalidad): valores ya calculados del ultimo |
//| bloque de velas CERRADAS (siempre se salta la vela en formacion, shift |
//| 1 en adelante) -- equivalente a una fila de calcular_indicadores().     |
//+------------------------------------------------------------------------+
struct Snapshot
  {
   bool     ok;
   datetime tiempoVela;
   double   close, closeAnt;
   double   open, low, high;
   double   ema50, ema200;
   double   macdHist;
   double   rsiActual, rsiAnterior, rsiMin6, rsiMax6;
   double   bbSup, bbInf, bbSupAnt, bbInfAnt;
   double   atr;
   double   adx;
   double   volRel;
   double   maximo20, minimo20;
  };

//+------------------------------------------------------------------------+
//| OnInit                                                                  |
//+------------------------------------------------------------------------+
int OnInit()
  {
   for(int a = 0; a < NUM_ACTIVOS; a++)
     {
      if(!SymbolSelect(ActivoSimbolo[a], true))
         Print("No se pudo seleccionar el simbolo ", ActivoSimbolo[a], "; se omitira en esta sesion.");

      for(int t = 0; t < NUM_TF; t++)
        {
         int idx = a * NUM_TF + t;
         string sym = ActivoSimbolo[a];
         ENUM_TIMEFRAMES tf = TFs[t];

         hEMA50[idx]  = iMA(sym, tf, EMA_RAPIDA, 0, MODE_EMA, PRICE_CLOSE);
         hEMA200[idx] = iMA(sym, tf, EMA_LENTA, 0, MODE_EMA, PRICE_CLOSE);
         hMACD[idx]   = iMACD(sym, tf, MACD_RAPIDA, MACD_LENTA, MACD_SENAL, PRICE_CLOSE);
         hRSI[idx]    = iRSI(sym, tf, RSI_PERIODO, PRICE_CLOSE);
         hBB[idx]     = iBands(sym, tf, BB_PERIODO, 0, BB_DESV, PRICE_CLOSE);
         hATR[idx]    = iATR(sym, tf, ATR_PERIODO);
         hADX[idx]    = iADX(sym, tf, ADX_PERIODO);
        }
     }

   for(int a = 0; a < NUM_ACTIVOS; a++)
     {
      string nombreGV = "CazadorAlertas_UltimaVela_" + ActivoNombre[a];
      if(GlobalVariableCheck(nombreGV))
         UltimaVelaAlertada[a] = (datetime)GlobalVariableGet(nombreGV);
      else
         UltimaVelaAlertada[a] = 0;
     }

   EventSetTimer(InpIntervaloSondeoSeg);

   EnviarTelegramTexto("<b>Vigilancia MQL5 en vivo iniciada</b> - sondeando cada " +
                       IntegerToString(InpIntervaloSondeoSeg) + "s.");

   if(InpModoPrueba)
      EjecutarPruebaAlerta();

   return(INIT_SUCCEEDED);
  }

//+------------------------------------------------------------------------+
//| Modo prueba: dispara UNA alerta sintetica (con precio/ATR/soporte reales|
//| de Oro en H1) para validar de punta a punta Groq->Gemini->Telegram sin  |
//| esperar a que el mercado cumpla las 3 condiciones del gatillo real.     |
//+------------------------------------------------------------------------+
void EjecutarPruebaAlerta()
  {
   Snapshot h1;
   if(!ObtenerSnapshot(0, TF_H1, h1))
     {
      Print("Modo prueba: no se pudo obtener snapshot de ", ActivoNombre[0], " para la prueba.");
      return;
     }

   string direccion = (h1.ema50 > h1.ema200) ? "BUY" : "SELL";
   double precio = SymbolInfoDouble(ActivoSimbolo[0], SYMBOL_BID);
   if(precio <= 0) precio = h1.close;

   double sl; double sps[];
   CalcularNivelesIntradia(precio, h1.atr, direccion, h1.minimo20, h1.maximo20, sl, sps);

   Print("Modo prueba: disparando alerta sintetica (", direccion, ") para ", ActivoNombre[0]);
   EnviarAlertaEntraAhora(0, direccion, precio, sl, sps, "Prueba de modo diagnostico", "", h1.adx, h1.volRel,
                          SesgoEma(h1), SesgoEma(h1), h1.rsiActual, h1.minimo20, false);
  }

//+------------------------------------------------------------------------+
//| OnDeinit                                                                |
//+------------------------------------------------------------------------+
void OnDeinit(const int reason)
  {
   EventKillTimer();

   for(int i = 0; i < NUM_ACTIVOS * NUM_TF; i++)
     {
      if(hEMA50[i]  != INVALID_HANDLE) IndicatorRelease(hEMA50[i]);
      if(hEMA200[i] != INVALID_HANDLE) IndicatorRelease(hEMA200[i]);
      if(hMACD[i]   != INVALID_HANDLE) IndicatorRelease(hMACD[i]);
      if(hRSI[i]    != INVALID_HANDLE) IndicatorRelease(hRSI[i]);
      if(hBB[i]     != INVALID_HANDLE) IndicatorRelease(hBB[i]);
      if(hATR[i]    != INVALID_HANDLE) IndicatorRelease(hATR[i]);
      if(hADX[i]    != INVALID_HANDLE) IndicatorRelease(hADX[i]);
     }

   EnviarTelegramTexto("<b>Vigilancia MQL5 detenida.</b>");
  }

//+------------------------------------------------------------------------+
//| OnTimer: un ciclo de sondeo sobre los 5 activos                        |
//+------------------------------------------------------------------------+
void OnTimer()
  {
   for(int a = 0; a < NUM_ACTIVOS; a++)
      ProcesarActivo(a);
  }

//+------------------------------------------------------------------------+
//| Helpers de lectura de buffers (shift=1 => siempre vela YA cerrada,      |
//| nunca la que esta en formacion)                                         |
//+------------------------------------------------------------------------+
bool LeerUltimo(int handle, int bufferIdx, int shift, double &valor)
  {
   double buf[];
   ArraySetAsSeries(buf, true);
   if(CopyBuffer(handle, bufferIdx, shift, 1, buf) < 1)
      return(false);
   valor = buf[0];
   return(true);
  }

bool LeerVentana(int handle, int bufferIdx, int shift, int cantidad, double &valores[])
  {
   ArraySetAsSeries(valores, true);
   if(CopyBuffer(handle, bufferIdx, shift, cantidad, valores) < cantidad)
      return(false);
   return(true);
  }

//+------------------------------------------------------------------------+
//| Construye el snapshot de un (activo, temporalidad)                     |
//+------------------------------------------------------------------------+
bool ObtenerSnapshot(int a, int t, Snapshot &s)
  {
   s.ok = false;
   int idx = a * NUM_TF + t;
   string sym = ActivoSimbolo[a];
   ENUM_TIMEFRAMES tf = TFs[t];

   MqlRates velas[];
   ArraySetAsSeries(velas, true);
   int copiadas = CopyRates(sym, tf, 1, 2, velas);
   if(copiadas < 2)
     {
      Print("DIAG ", ActivoNombre[a], " ", TFNombres[t], ": CopyRates devolvio ", copiadas, " GetLastError=", GetLastError());
      return(false);
     }

   s.tiempoVela = velas[0].time;
   s.close    = velas[0].close;
   s.closeAnt = velas[1].close;
   s.open     = velas[0].open;
   s.low      = velas[0].low;
   s.high     = velas[0].high;

   double macdMain, macdSignal;
   if(!LeerUltimo(hEMA50[idx], 0, 1, s.ema50))
     { Print("DIAG ", ActivoNombre[a], " ", TFNombres[t], ": fallo EMA50, handle=", hEMA50[idx], " GetLastError=", GetLastError()); return(false); }
   if(!LeerUltimo(hEMA200[idx], 0, 1, s.ema200))
     { Print("DIAG ", ActivoNombre[a], " ", TFNombres[t], ": fallo EMA200, handle=", hEMA200[idx], " GetLastError=", GetLastError()); return(false); }
   if(!LeerUltimo(hMACD[idx], 0, 1, macdMain))
     { Print("DIAG ", ActivoNombre[a], " ", TFNombres[t], ": fallo MACD main, GetLastError=", GetLastError()); return(false); }
   if(!LeerUltimo(hMACD[idx], 1, 1, macdSignal))
     { Print("DIAG ", ActivoNombre[a], " ", TFNombres[t], ": fallo MACD signal, GetLastError=", GetLastError()); return(false); }
   s.macdHist = macdMain - macdSignal;

   double rsiVentana[];
   if(!LeerVentana(hRSI[idx], 0, 1, 6, rsiVentana))
     {
      Print("DIAG ", ActivoNombre[a], " ", TFNombres[t], ": fallo ventana RSI, GetLastError=", GetLastError());
      return(false);
     }
   s.rsiActual   = rsiVentana[0];
   s.rsiAnterior = rsiVentana[1];
   s.rsiMin6 = rsiVentana[0];
   s.rsiMax6 = rsiVentana[0];
   for(int i = 1; i < 6; i++)
     {
      if(rsiVentana[i] < s.rsiMin6) s.rsiMin6 = rsiVentana[i];
      if(rsiVentana[i] > s.rsiMax6) s.rsiMax6 = rsiVentana[i];
     }

   double bbVentana[];
   if(!LeerVentana(hBB[idx], 1, 1, 2, bbVentana))
     { Print("DIAG ", ActivoNombre[a], " ", TFNombres[t], ": fallo BB superior, GetLastError=", GetLastError()); return(false); }
   s.bbSup = bbVentana[0]; s.bbSupAnt = bbVentana[1];
   if(!LeerVentana(hBB[idx], 2, 1, 2, bbVentana))
     { Print("DIAG ", ActivoNombre[a], " ", TFNombres[t], ": fallo BB inferior, GetLastError=", GetLastError()); return(false); }
   s.bbInf = bbVentana[0]; s.bbInfAnt = bbVentana[1];

   if(!LeerUltimo(hATR[idx], 0, 1, s.atr))
     { Print("DIAG ", ActivoNombre[a], " ", TFNombres[t], ": fallo ATR, GetLastError=", GetLastError()); return(false); }
   if(!LeerUltimo(hADX[idx], 0, 1, s.adx))
     { Print("DIAG ", ActivoNombre[a], " ", TFNombres[t], ": fallo ADX, GetLastError=", GetLastError()); return(false); }

   double volVentana[];
   ArraySetAsSeries(volVentana, true);
   long volLong[];
   ArraySetAsSeries(volLong, true);
   int copiadasVol = CopyTickVolume(sym, tf, 1, VOLUMEN_PERIODO, volLong);
   if(copiadasVol < VOLUMEN_PERIODO)
     {
      Print("DIAG ", ActivoNombre[a], " ", TFNombres[t], ": CopyTickVolume devolvio ", copiadasVol, " GetLastError=", GetLastError());
      return(false);
     }
   double sumaVol = 0;
   for(int i = 0; i < VOLUMEN_PERIODO; i++)
      sumaVol += (double)volLong[i];
   double promedioVol = sumaVol / VOLUMEN_PERIODO;
   s.volRel = (promedioVol > 0) ? ((double)volLong[0] / promedioVol) : 1.0;

   double highVentana[], lowVentana[];
   ArraySetAsSeries(highVentana, true);
   ArraySetAsSeries(lowVentana, true);
   int copiadasHigh = CopyHigh(sym, tf, 1, VENTANA_SOPORTE_RESISTENCIA, highVentana);
   if(copiadasHigh < VENTANA_SOPORTE_RESISTENCIA)
     {
      Print("DIAG ", ActivoNombre[a], " ", TFNombres[t], ": CopyHigh devolvio ", copiadasHigh, " GetLastError=", GetLastError());
      return(false);
     }
   int copiadasLow = CopyLow(sym, tf, 1, VENTANA_SOPORTE_RESISTENCIA, lowVentana);
   if(copiadasLow < VENTANA_SOPORTE_RESISTENCIA)
     {
      Print("DIAG ", ActivoNombre[a], " ", TFNombres[t], ": CopyLow devolvio ", copiadasLow, " GetLastError=", GetLastError());
      return(false);
     }
   s.maximo20 = highVentana[0];
   s.minimo20 = lowVentana[0];
   for(int i = 1; i < VENTANA_SOPORTE_RESISTENCIA; i++)
     {
      if(highVentana[i] > s.maximo20) s.maximo20 = highVentana[i];
      if(lowVentana[i]  < s.minimo20) s.minimo20 = lowVentana[i];
     }

   s.ok = true;
   return(true);
  }

//+------------------------------------------------------------------------+
//| Sesgo EMA200: "alcista"/"bajista"/"" (sin datos)                       |
//+------------------------------------------------------------------------+
string SesgoEma(const Snapshot &s)
  {
   if(!s.ok) return("");
   return(s.ema50 > s.ema200 ? "alcista" : "bajista");
  }

bool MacdFavorable(const Snapshot &s, string direccion)
  {
   if(!s.ok) return(false);
   return(direccion == "BUY" ? (s.macdHist > 0) : (s.macdHist < 0));
  }

bool RsiRebote(const Snapshot &s, string direccion)
  {
   if(!s.ok) return(false);
   if(direccion == "BUY")
      return(s.rsiMin6 < RSI_SOBREVENTA && s.rsiActual > s.rsiAnterior);
   return(s.rsiMax6 > RSI_SOBRECOMPRA && s.rsiActual < s.rsiAnterior);
  }

//+------------------------------------------------------------------------+
//| Rebote tecnico (EMA200 / Banda de Bollinger / Soporte-Resistencia)      |
//| Devuelve puntaje 0.0-1.0 y etiqueta de estructura                      |
//+------------------------------------------------------------------------+
double ReboteTecnico(const Snapshot &s, string direccion, string &etiqueta)
  {
   etiqueta = "";
   if(!s.ok || s.atr <= 0) return(0.0);

   double mejor = 0.0;
   string mejorEtiqueta = "";

   if(MathAbs(s.close - s.ema200) / s.atr <= REBOTE_DISTANCIA_ATR)
     {
      if(direccion == "BUY" && s.close >= s.ema200)
        { if(1.0 > mejor) { mejor = 1.0; mejorEtiqueta = "Rebote en EMA200"; } }
      else if(direccion == "SELL" && s.close <= s.ema200)
        { if(1.0 > mejor) { mejor = 1.0; mejorEtiqueta = "Rechazo en EMA200"; } }
      else
        { if(0.5 > mejor) { mejor = 0.5; mejorEtiqueta = "Testeo de EMA200"; } }
     }

   if(direccion == "BUY")
     {
      if(s.closeAnt <= s.bbInfAnt && s.close > s.bbInf)
         if(1.0 > mejor) { mejor = 1.0; mejorEtiqueta = "Reingreso desde Banda Inferior"; }
     }
   else
     {
      if(s.closeAnt >= s.bbSupAnt && s.close < s.bbSup)
         if(1.0 > mejor) { mejor = 1.0; mejorEtiqueta = "Reingreso desde Banda Superior"; }
     }

   if(direccion == "BUY" && MathAbs(s.close - s.minimo20) / s.atr <= REBOTE_DISTANCIA_ATR)
      if(0.8 > mejor) { mejor = 0.8; mejorEtiqueta = "Rebote en Soporte"; }
   if(direccion == "SELL" && MathAbs(s.close - s.maximo20) / s.atr <= REBOTE_DISTANCIA_ATR)
      if(0.8 > mejor) { mejor = 0.8; mejorEtiqueta = "Rechazo en Resistencia"; }

   etiqueta = mejorEtiqueta;
   return(mejor);
  }

//+------------------------------------------------------------------------+
//| Patron Doble Suelo (W) / Doble Techo (M) con divergencia de RSI        |
//+------------------------------------------------------------------------+
void EncontrarExtremosLocales(double &valores[], int n, int ventana, bool buscarMinimo, int &posiciones[], int &cantidad)
  {
   cantidad = 0;
   ArrayResize(posiciones, n);
   for(int i = ventana; i < n - ventana; i++)
     {
      bool esExtremo = true;
      for(int j = i - ventana; j <= i + ventana; j++)
        {
         if(j == i) continue;
         if(buscarMinimo && valores[j] < valores[i]) { esExtremo = false; break; }
         if(!buscarMinimo && valores[j] > valores[i]) { esExtremo = false; break; }
        }
      if(esExtremo)
        {
         posiciones[cantidad] = i;
         cantidad++;
        }
     }
   ArrayResize(posiciones, cantidad);
  }

bool DetectarPatronDoble(string simbolo, ENUM_TIMEFRAMES tf, string direccion, double &nivelCuello, string &etiqueta)
  {
   nivelCuello = 0; etiqueta = "";
   int minimoBarras = VENTANA_EXTREMO_PATRON * 2 + 10;
   int total = VELAS_PATRON_DOBLE + 5;
   if(total < minimoBarras) total = minimoBarras;

   double rsiArr[], highArr[], lowArr[];
   ArraySetAsSeries(rsiArr, false);
   ArraySetAsSeries(highArr, false);
   ArraySetAsSeries(lowArr, false);

   int hRsiTmp = iRSI(simbolo, tf, RSI_PERIODO, PRICE_CLOSE);
   if(hRsiTmp == INVALID_HANDLE) return(false);
   if(CopyBuffer(hRsiTmp, 0, 1, VELAS_PATRON_DOBLE, rsiArr) < VELAS_PATRON_DOBLE)
      return(false);

   if(CopyHigh(simbolo, tf, 1, VELAS_PATRON_DOBLE, highArr) < VELAS_PATRON_DOBLE) return(false);
   if(CopyLow(simbolo, tf, 1, VELAS_PATRON_DOBLE, lowArr)  < VELAS_PATRON_DOBLE) return(false);

   int n = VELAS_PATRON_DOBLE;
   if(n < minimoBarras) return(false);

   double valores[];
   ArrayResize(valores, n);
   bool buscarMinimo = (direccion == "BUY");
   for(int i = 0; i < n; i++)
      valores[i] = buscarMinimo ? lowArr[i] : highArr[i];

   int posiciones[]; int cantidad;
   EncontrarExtremosLocales(valores, n, VENTANA_EXTREMO_PATRON, buscarMinimo, posiciones, cantidad);
   if(cantidad < 2) return(false);

   int pos1 = posiciones[cantidad - 2];
   int pos2 = posiciones[cantidad - 1];
   if(pos2 - pos1 < VENTANA_EXTREMO_PATRON * 2) return(false);

   double precio1 = valores[pos1];
   double precio2 = valores[pos2];
   if(precio1 == 0 || MathAbs(precio2 - precio1) / MathAbs(precio1) > TOLERANCIA_DOBLE_PCT) return(false);

   double rsi1 = rsiArr[pos1];
   double rsi2 = rsiArr[pos2];

   if(buscarMinimo)
     {
      if(rsi2 <= rsi1) return(false);
      double maxH = highArr[pos1];
      for(int i = pos1; i <= pos2; i++) if(highArr[i] > maxH) maxH = highArr[i];
      nivelCuello = maxH;
      etiqueta = "Doble Suelo (W) con divergencia alcista de RSI";
     }
   else
     {
      if(rsi2 >= rsi1) return(false);
      double minL = lowArr[pos1];
      for(int i = pos1; i <= pos2; i++) if(lowArr[i] < minL) minL = lowArr[i];
      nivelCuello = minL;
      etiqueta = "Doble Techo (M) con divergencia bajista de RSI";
     }

   return(true);
  }

//+------------------------------------------------------------------------+
//| Confirmacion de entrada por vela cerrada, con filtro ADX/volumen        |
//+------------------------------------------------------------------------+
bool ConfirmacionDebil(const Snapshot &s)
  {
   return(s.volRel < VOLUMEN_MINIMO_RELATIVO && s.adx < ADX_MINIMO_TENDENCIA);
  }

bool DetectarActivacionConfirmada(const Snapshot &s, double zonaActivacion, string direccion, bool patronDetectado)
  {
   if(!s.ok || zonaActivacion == 0) return(false);

   bool confirmado = false;
   if(patronDetectado)
     {
      if(direccion == "BUY")
         confirmado = (s.closeAnt <= zonaActivacion && zonaActivacion < s.close);
      else
         confirmado = (s.closeAnt >= zonaActivacion && zonaActivacion > s.close);
     }
   else
     {
      double margen = s.atr * 0.1;
      if(direccion == "BUY")
        {
         bool tocoSoporte = (s.low <= zonaActivacion + margen);
         bool reboto = (s.close > zonaActivacion && s.close > s.open);
         confirmado = (tocoSoporte && reboto);
        }
      else
        {
         bool tocoResistencia = (s.high >= zonaActivacion - margen);
         bool reboto = (s.close < zonaActivacion && s.close < s.open);
         confirmado = (tocoResistencia && reboto);
        }
     }

   if(confirmado && ConfirmacionDebil(s))
      return(false);

   return(confirmado);
  }

//+------------------------------------------------------------------------+
//| Niveles intradia: SL y SP1-SP5                                         |
//+------------------------------------------------------------------------+
void CalcularNivelesIntradia(double precio, double atr, string direccion, double soporte, double resistencia,
                              double &sl, double &sps[])
  {
   double signo = (direccion == "BUY") ? 1.0 : -1.0;
   double distanciaSl = SL_ATR_FACTOR * atr;
   sl = precio - signo * distanciaSl;

   if(direccion == "BUY" && soporte > 0 && soporte < precio)
      sl = MathMin(sl, soporte - atr * 0.1);
   else if(direccion == "SELL" && resistencia > 0 && resistencia > precio)
      sl = MathMax(sl, resistencia + atr * 0.1);

   ArrayResize(sps, NUM_STOP_PROFITS);
   double acumulado = SP1_ATR_FACTOR * atr;
   for(int i = 0; i < NUM_STOP_PROFITS; i++)
     {
      sps[i] = precio + signo * acumulado;
      acumulado += PASO_ATR_FACTOR * atr;
     }
  }

//+------------------------------------------------------------------------+
//| Probabilidad de confluencia para una direccion (BUY/SELL)               |
//+------------------------------------------------------------------------+
double CalcularProbabilidad(int a, string direccion, const Snapshot &d1, const Snapshot &h4, const Snapshot &h1,
                             const Snapshot &m15, string &estructuraLabel, bool &patronDetectado,
                             double &nivelCuelloPatron, string &etiquetaPatron)
  {
   string objetivo = (direccion == "BUY") ? "alcista" : "bajista";

   string sesgo1d = SesgoEma(d1);
   string sesgo1h = SesgoEma(h1);
   double alineacion = 0;
   if(sesgo1d == objetivo) alineacion += 0.5;
   if(sesgo1h == objetivo) alineacion += 0.5;
   double puntajeTendencia = alineacion * 25.0;

   double momentum = 0;
   if(MacdFavorable(h1, direccion)) momentum += 0.5;
   if(MacdFavorable(m15, direccion)) momentum += 0.5;
   double puntajeMomentum = momentum * 20.0;

   double rebote = 0;
   if(RsiRebote(h1, direccion)) rebote += 0.5;
   if(RsiRebote(m15, direccion)) rebote += 0.5;
   double puntajeRsi = rebote * 20.0;

   string etiquetaH1, etiqueta15m;
   double scoreH1  = ReboteTecnico(h1, direccion, etiquetaH1);
   double score15m = ReboteTecnico(m15, direccion, etiqueta15m);
   double puntajeEstructuraRaw; string estructuraEtiqueta;
   if(scoreH1 >= score15m) { puntajeEstructuraRaw = scoreH1; estructuraEtiqueta = etiquetaH1; }
   else                    { puntajeEstructuraRaw = score15m; estructuraEtiqueta = etiqueta15m; }
   double puntajeEstructura = puntajeEstructuraRaw * 15.0;

   int coincidencias = 0;
   if(SesgoEma(d1)  == objetivo) coincidencias++;
   if(SesgoEma(h4)  == objetivo) coincidencias++;
   if(SesgoEma(h1)  == objetivo) coincidencias++;
   if(SesgoEma(m15) == objetivo) coincidencias++;
   double puntajeConfluencia = (coincidencias / 4.0) * 20.0;

   patronDetectado = DetectarPatronDoble(ActivoSimbolo[a], PERIOD_H1, direccion, nivelCuelloPatron, etiquetaPatron);
   if(!patronDetectado)
      patronDetectado = DetectarPatronDoble(ActivoSimbolo[a], PERIOD_M15, direccion, nivelCuelloPatron, etiquetaPatron);
   double bonoPatron = patronDetectado ? BONO_PATRON_DOBLE : 0.0;

   double total = puntajeTendencia + puntajeMomentum + puntajeRsi + puntajeEstructura + puntajeConfluencia + bonoPatron;
   if(total < 0) total = 0;
   if(total > 100) total = 100;

   estructuraLabel = (estructuraEtiqueta == "") ? "Confluencia tecnica general (sin rebote puntual detectado)" : estructuraEtiqueta;

   return(total);
  }

//+------------------------------------------------------------------------+
//| Procesa un activo: calcula senal, aplica confirmacion y dispara alerta |
//+------------------------------------------------------------------------+
void ProcesarActivo(int a)
  {
   Snapshot d1, h4, h1, m15;
   bool okD1  = ObtenerSnapshot(a, TF_D1, d1);
   bool okH4  = ObtenerSnapshot(a, TF_H4, h4);
   bool okH1  = ObtenerSnapshot(a, TF_H1, h1);
   bool okM15 = ObtenerSnapshot(a, TF_M15, m15);

   if(!okH1 && !okM15)
     {
      Print("Sin datos suficientes para ", ActivoNombre[a]);
      return;
     }

   string estrB, patronEtiquetaB, estrS, patronEtiquetaS;
   bool patronB = false, patronS = false;
   double cuelloB = 0, cuelloS = 0;

   double probBuy  = CalcularProbabilidad(a, "BUY",  d1, h4, h1, m15, estrB, patronB, cuelloB, patronEtiquetaB);
   double probSell = CalcularProbabilidad(a, "SELL", d1, h4, h1, m15, estrS, patronS, cuelloS, patronEtiquetaS);

   string direccion; double probabilidad; string estructuraLabel; bool patronDetectado;
   double nivelCuelloPatron; string etiquetaPatron;

   if(probBuy >= probSell)
     {
      direccion = "BUY"; probabilidad = probBuy; estructuraLabel = estrB;
      patronDetectado = patronB; nivelCuelloPatron = cuelloB; etiquetaPatron = patronEtiquetaB;
     }
   else
     {
      direccion = "SELL"; probabilidad = probSell; estructuraLabel = estrS;
      patronDetectado = patronS; nivelCuelloPatron = cuelloS; etiquetaPatron = patronEtiquetaS;
     }

   if(probabilidad < PROB_ALERTA)
      return; // Igual que Python: por debajo de 70% no entra a la logica de alerta destacada

   string simbolo = ActivoSimbolo[a];
   double precio = SymbolInfoDouble(simbolo, SYMBOL_BID);
   if(precio <= 0) precio = (okM15 ? m15.close : h1.close);

   double atr = okH1 ? h1.atr : (okM15 ? m15.atr : (okD1 ? d1.atr : 0));
   if(atr <= 0) atr = precio * 0.01;

   double soporte     = okH1 ? h1.minimo20 : (okM15 ? m15.minimo20 : 0);
   double resistencia = okH1 ? h1.maximo20 : (okM15 ? m15.maximo20 : 0);

   double zonaActivacion = (nivelCuelloPatron != 0) ? nivelCuelloPatron :
                            (direccion == "BUY" ? soporte : resistencia);

   Snapshot gatillo = okM15 ? m15 : h1;
   bool confirmado = DetectarActivacionConfirmada(gatillo, zonaActivacion, direccion, patronDetectado);
   if(!confirmado)
      return;

   // Deduplicacion: no reenviar mientras siga vigente la misma vela ya alertada
   if(UltimaVelaAlertada[a] == gatillo.tiempoVela)
      return;

   double sl; double sps[];
   CalcularNivelesIntradia(precio, atr, direccion, soporte, resistencia, sl, sps);

   string sesgo1d = SesgoEma(d1);
   string sesgo1h = SesgoEma(h1);

   EnviarAlertaEntraAhora(a, direccion, precio, sl, sps, estructuraLabel, etiquetaPatron,
                          gatillo.adx, gatillo.volRel, sesgo1d, sesgo1h, gatillo.rsiActual,
                          zonaActivacion, patronDetectado);

   UltimaVelaAlertada[a] = gatillo.tiempoVela;
   GlobalVariableSet("CazadorAlertas_UltimaVela_" + ActivoNombre[a], (double)gatillo.tiempoVela);
  }

//+------------------------------------------------------------------------+
//| Construye y envia la alerta ENTRA AHORA: un solo mensaje, inmediato,    |
//| sin IA (Groq/Gemini via WebRequest no es confiable en esta maquina --  |
//| ver nota historica mas abajo) -- la prioridad es la oportunidad, no la |
//| prosa. Formato calcado del canal de referencia que el usuario pidio    |
//| seguir: circulo BUY/SELL, niveles secos, una linea de motivo citada.   |
//+------------------------------------------------------------------------+
void EnviarAlertaEntraAhora(int a, string direccion, double precio, double sl, double &sps[],
                             string estructuraLabel, string patronLabel, double adx, double volRel,
                             string sesgo1d, string sesgo1h, double rsiGatillo, double zonaActivacion,
                             bool patronDetectado)
  {
   string mensaje = ConstruirMensajeAlerta(a, direccion, precio, sl, sps, estructuraLabel, patronLabel,
                                            adx, volRel, sesgo1d, sesgo1h, rsiGatillo, zonaActivacion,
                                            patronDetectado);
   EnviarTelegramTexto(mensaje);
   Print("Alerta ENTRA AHORA enviada para ", ActivoNombre[a]);
  }

//+------------------------------------------------------------------------+
//| Motivo profesional ("por que ahora"), 100% determinista -- se arma con |
//| datos que el EA ya calculo (tendencia, RSI, nivel exacto del gatillo,  |
//| ADX, volumen), sin ninguna llamada a IA/internet: cero demora y cero   |
//| riesgo de que el mensaje llegue tarde o no llegue.                     |
//+------------------------------------------------------------------------+
string ConstruirMotivo(string direccion, string sesgo1d, string sesgo1h, double rsiGatillo,
                        bool patronDetectado, string patronLabel, string estructuraLabel,
                        double zonaActivacion, double adx, double volRel)
  {
   string objetivo = (direccion == "BUY") ? "alcista" : "bajista";

   string tendencia;
   if(sesgo1d == objetivo && sesgo1h == objetivo)
      tendencia = "Tendencia 1D y 1H alineadas a favor";
   else if(sesgo1h == objetivo)
      tendencia = "Tendencia 1H a favor (1D mixta)";
   else
      tendencia = "Momentum de corto plazo a favor pese a 1D mixto";

   string gatillo;
   if(patronDetectado)
      gatillo = "Ruptura confirmada por vela cerrada (" + EscaparHTML(patronLabel) + ") en " +
                DoubleToString(NumeroSeguro(zonaActivacion), 4);
   else
      gatillo = "Rebote confirmado por vela cerrada en " + EscaparHTML(estructuraLabel) + " (" +
                DoubleToString(NumeroSeguro(zonaActivacion), 4) + ")";

   return(tendencia + ". " + gatillo + ". RSI " + DoubleToString(NumeroSeguro(rsiGatillo), 1) +
          ". ADX " + DoubleToString(NumeroSeguro(adx), 1) + ", volumen " +
          DoubleToString(NumeroSeguro(volRel), 2) + "x promedio.");
  }

//+------------------------------------------------------------------------+
//| Mensaje de alerta: circulo + accion + simbolo, entrada, SL, TP1-5, y   |
//| un breve motivo profesional citado (por que entrar ahora).             |
//+------------------------------------------------------------------------+
string ConstruirMensajeAlerta(int a, string direccion, double precio, double sl, double &sps[],
                               string estructuraLabel, string patronLabel, double adx, double volRel,
                               string sesgo1d, string sesgo1h, double rsiGatillo, double zonaActivacion,
                               bool patronDetectado)
  {
   string circulo = (direccion == "BUY") ? "🟢" : "🔴";
   string msg = circulo + " <b>" + direccion + " " + EscaparHTML(ActivoSimbolo[a]) + "</b>\n\n";
   msg += "🚀 " + DoubleToString(NumeroSeguro(precio), 4) + "\n";
   msg += "SL: " + DoubleToString(NumeroSeguro(sl), 4) + "\n";
   for(int i = 0; i < NUM_STOP_PROFITS; i++)
      msg += "TP " + IntegerToString(i + 1) + ": " + DoubleToString(NumeroSeguro(sps[i]), 4) + "\n";

   string motivo = ConstruirMotivo(direccion, sesgo1d, sesgo1h, rsiGatillo, patronDetectado,
                                    patronLabel, estructuraLabel, zonaActivacion, adx, volRel);
   msg += "\n🎯 <b>Por que ahora:</b>\n<blockquote>" + motivo + "</blockquote>";
   return(msg);
  }

//+------------------------------------------------------------------------+
//| WebRequest generico (POST), devuelve true si HTTP 200                  |
//+------------------------------------------------------------------------+
bool LlamarWebRequest(string url, string headers, string body, string &respuestaTexto)
  {
   char data[];
   // WHOLE_ARRAY (no StringLen explicito) es obligatorio para que la funcion SI
   // agregue el byte nulo final -- con un conteo explicito no lo agrega, y el
   // ArrayResize(-1) de todas formas recortaba el ULTIMO BYTE REAL del body
   // (confirmado: asi se truncaba el JSON enviado a Groq/Gemini).
   int len = StringToCharArray(body, data, 0, WHOLE_ARRAY, CP_UTF8);
   if(len > 0) ArrayResize(data, len - 1); // recorta el byte nulo final

   char result[];
   string resultHeaders;
   int timeout = 20000;

   ResetLastError();
   int status = WebRequest("POST", url, headers, timeout, data, result, resultHeaders);
   int errorCode = GetLastError();
   string cuerpoRespuesta = CharArrayToString(result, 0, WHOLE_ARRAY, CP_UTF8);
   Print("DIAGNOSTICO WebRequest -> status=", status, " GetLastError=", errorCode,
         " bytesBody=", ArraySize(data), " bytesResp=", ArraySize(result),
         " headersResp=[", resultHeaders, "] cuerpo=[", cuerpoRespuesta, "]");

   if(status == -1)
     {
      Print("WebRequest fallo (", errorCode, ") para ", url,
            " -- revisa que la URL este permitida en Opciones > Asesores Expertos.");
      return(false);
     }
   if(status != 200)
     {
      Print("WebRequest a ", url, " devolvio HTTP ", status);
      return(false);
     }

   respuestaTexto = CharArrayToString(result, 0, WHOLE_ARRAY, CP_UTF8);
   return(true);
  }

//+------------------------------------------------------------------------+
//| Escapa un string para insertarlo como valor JSON                       |
//+------------------------------------------------------------------------+
string EscaparJSON(string texto)
  {
   string r = texto;
   StringReplace(r, "\\", "\\\\");
   StringReplace(r, "\"", "\\\"");
   StringReplace(r, "\n", "\\n");
   StringReplace(r, "\r", "");
   StringReplace(r, "\t", "\\t");
   return(r);
  }

//+------------------------------------------------------------------------+
//| Escapa un string dinamico antes de insertarlo en un mensaje HTML de     |
//| Telegram -- si trae un "<" o "&" sueltos, Telegram rechaza el mensaje   |
//| ENTERO con 400 "can't parse entities" y la alerta real se pierde.       |
//+------------------------------------------------------------------------+
string EscaparHTML(string texto)
  {
   string r = texto;
   StringReplace(r, "&", "&amp;");
   StringReplace(r, "<", "&lt;");
   StringReplace(r, ">", "&gt;");
   return(r);
  }

//+------------------------------------------------------------------------+
//| Devuelve 0 si el valor no es un numero valido (NaN/inf) -- un indicador |
//| con historial insuficiente puede devolver NaN, y DoubleToString(nan,..)|
//| produce texto que rompe el JSON de cola_analisis.txt mas adelante.     |
//+------------------------------------------------------------------------+
double NumeroSeguro(double valor)
  {
   return(MathIsValidNumber(valor) ? valor : 0.0);
  }

//+------------------------------------------------------------------------+
//| Envia un mensaje de texto a Telegram (HTML)                            |
//+------------------------------------------------------------------------+
// Nombre del archivo de cola (vive en MQL5/Files de esta terminal). El puente
// puente_telegram.py (Python, fuera de MT5) lo vigila y reenvia a Telegram -- es
// el respaldo para cuando WebRequest a api.telegram.org falla (ver diagnostico:
// WinINet/MT5 no logra conectar a Telegram en esta maquina, aunque Groq/Gemini/
// cualquier otro dominio SI funcionan; Python ya probo conectar bien a Telegram).
#define ARCHIVO_COLA_TELEGRAM "cola_telegram.txt"

void EncolarMensajeTelegram(string texto)
  {
   uchar textoBytes[];
   // WHOLE_ARRAY (no StringLen explicito): ver nota en LlamarWebRequest -- sin esto
   // se perdia el ultimo caracter de CADA mensaje encolado.
   int n = StringToCharArray(texto, textoBytes, 0, WHOLE_ARRAY, CP_UTF8);
   if(n > 0) ArrayResize(textoBytes, n - 1);

   uchar key[];
   uchar codificado[];
   CryptEncode(CRYPT_BASE64, textoBytes, key, codificado);
   string base64 = CharArrayToString(codificado, 0, WHOLE_ARRAY);

   int handle = FileOpen(ARCHIVO_COLA_TELEGRAM, FILE_READ | FILE_WRITE | FILE_TXT | FILE_ANSI | FILE_SHARE_READ);
   if(handle == INVALID_HANDLE)
     {
      Print("No se pudo abrir ", ARCHIVO_COLA_TELEGRAM, " para encolar el mensaje: ", GetLastError());
      return;
     }
   FileSeek(handle, 0, SEEK_END);
   FileWriteString(handle, base64 + "\n");
   FileClose(handle);
   Print("Mensaje encolado en ", ARCHIVO_COLA_TELEGRAM, " para el puente Python (WebRequest directo a Telegram fallo).");
  }

void EnviarTelegramTexto(string texto)
  {
   if(InpTelegramBotToken == "" || InpTelegramChatId == "")
     {
      Print("Faltan InpTelegramBotToken/InpTelegramChatId; no se envia el mensaje: ", texto);
      return;
     }

   string url = "https://api.telegram.org/bot" + InpTelegramBotToken + "/sendMessage";
   string body = "{\"chat_id\":\"" + InpTelegramChatId + "\",\"text\":\"" + EscaparJSON(texto) +
                 "\",\"parse_mode\":\"HTML\"}";
   string headers = "Content-Type: application/json\r\n";
   string respuesta;
   if(!LlamarWebRequest(url, headers, body, respuesta))
     {
      Print("WebRequest directo a Telegram fallo; se usa el puente Python de respaldo.");
      EncolarMensajeTelegram(texto);
     }
  }
//+------------------------------------------------------------------------+
