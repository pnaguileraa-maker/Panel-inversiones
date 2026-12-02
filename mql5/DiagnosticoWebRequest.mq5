//+------------------------------------------------------------------------+
//| DiagnosticoWebRequest.mq5                                               |
//| Script de un solo uso para aislar por que WebRequest falla: prueba      |
//| conectividad general, luego el dominio de Telegram, luego el POST real.|
//+------------------------------------------------------------------------+
#property script_show_inputs

input string InpTelegramBotToken = "";
input string InpTelegramChatId   = "";

void Probar(string etiqueta, string metodo, string url, string headers, string body)
  {
   char data[];
   if(body != "")
     {
      int len = StringToCharArray(body, data, 0, StringLen(body), CP_UTF8);
      if(len > 0) ArrayResize(data, len - 1);
     }

   char result[];
   string resultHeaders;

   ResetLastError();
   int status = WebRequest(metodo, url, headers, 10000, data, result, resultHeaders);
   int err = GetLastError();
   string cuerpo = CharArrayToString(result, 0, WHOLE_ARRAY, CP_UTF8);

   Print("=== ", etiqueta, " === status=", status, " GetLastError=", err,
         " bytesResp=", ArraySize(result), " cuerpo=[", cuerpo, "]");
  }

void OnStart()
  {
   Print("Iniciando diagnostico de WebRequest...");

   Probar("1) Conectividad general (GET google.com)", "GET", "https://www.google.com", "", "");

   Probar("2) Dominio Telegram (GET api.telegram.org, sin token)", "GET", "https://api.telegram.org", "", "");

   if(InpTelegramBotToken != "")
     {
      string urlGetMe = "https://api.telegram.org/bot" + InpTelegramBotToken + "/getMe";
      Probar("3) getMe (GET, valida el token)", "GET", urlGetMe, "", "");
     }
   else
      Print("3) Omitido: no se dio InpTelegramBotToken.");

   if(InpTelegramBotToken != "" && InpTelegramChatId != "")
     {
      string urlSend = "https://api.telegram.org/bot" + InpTelegramBotToken + "/sendMessage";
      string body = "{\"chat_id\":\"" + InpTelegramChatId + "\",\"text\":\"Prueba de diagnostico CazadorAlertas\"}";
      string headers = "Content-Type: application/json\r\n";
      Probar("4) sendMessage real (POST)", "POST", urlSend, headers, body);
     }
   else
      Print("4) Omitido: faltan InpTelegramBotToken/InpTelegramChatId.");

   Probar("5) Dominio Groq (GET api.groq.com)", "GET", "https://api.groq.com", "", "");
   Probar("6) Dominio Gemini (GET generativelanguage.googleapis.com)", "GET",
          "https://generativelanguage.googleapis.com", "", "");
   Probar("7) Otro dominio no-Google (GET api.github.com)", "GET", "https://api.github.com", "", "");

   Print("Diagnostico terminado.");
  }
//+------------------------------------------------------------------------+
