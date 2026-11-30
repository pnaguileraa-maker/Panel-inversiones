"""Vigilancia "cazador" con precios en vivo de MT5/Pepperstone.

Complemento LOCAL (no reemplaza) al bot de GitHub Actions: ese sigue corriendo en la nube con
yfinance (rezago de ~11 min en Oro/WTI/Gas Natural por licencia del exchange para datos gratis).
Este script corre en el notebook del usuario mientras tenga MetaTrader 5 abierto y logueado en su
cuenta de Pepperstone, y reutiliza el 100% del motor cuantitativo de analisis_diario.py (ADX,
volumen, confirmación por vela cerrada, veto institucional Groq->Gemini) alimentado con precios
reales en vivo y un sondeo mucho más corto (30s en vez de cada 5-60 min).

MetaTrader5 es una librería exclusiva de Windows (requiere el terminal MT5 corriendo en la misma
máquina) — por eso esto NO puede vivir en GitHub Actions (runners Linux), solo local.
"""
import datetime
import json
import os
import sys
import time

# La consola de Windows (cp1252) no soporta los emojis que usan los prints de este
# script y de analisis_diario.py; se fuerza UTF-8 para que corra sin importar cómo se
# invoque (doble clic en el .bat, o directo con `python`).
sys.stdout.reconfigure(encoding="utf-8", errors="replace")
sys.stderr.reconfigure(encoding="utf-8", errors="replace")

from dotenv import load_dotenv

load_dotenv()

import MetaTrader5 as mt5
import pandas as pd

import analisis_diario as motor

MT5_LOGIN = os.getenv("MT5_LOGIN")
MT5_PASSWORD = os.getenv("MT5_PASSWORD")
MT5_SERVER = os.getenv("MT5_SERVER")
# Ruta al terminal64.exe de MT5 (opcional). Si se define, mt5.initialize() LANZA el
# terminal solo si no está corriendo (sin ventana visible que alguien tenga que abrir a
# mano) y se loguea con las credenciales de abajo — necesario para que esto corra
# desatendido en un VPS. Si se deja vacío, se asume que el terminal ya está abierto
# (comportamiento original en el notebook).
MT5_TERMINAL_PATH = os.getenv("MT5_TERMINAL_PATH") or None

# Cuántos ciclos de sondeo seguidos sin poder descargar datos de ningún activo antes de
# asumir que se perdió la sesión con MT5 y forzar una reconexión.
CICLOS_SIN_DATOS_PARA_RECONECTAR = 3

SIMBOLOS_MT5 = {
    "Oro": "XAUUSD",
    "Petróleo WTI": "WTOIL-PERP",
    "Gas Natural": "NatGas",
    "Índice Dólar": "USDX",
    "Bitcoin": "BTCUSD",
}

TIMEFRAMES_MT5 = {
    "1D": (mt5.TIMEFRAME_D1, 220),
    "4H": (mt5.TIMEFRAME_H4, 220),
    "1H": (mt5.TIMEFRAME_H1, 220),
    "15M": (mt5.TIMEFRAME_M15, 220),
}

INTERVALO_SONDEO_SEGUNDOS = 30
ARCHIVO_ESTADO = "estado_vigilancia_mt5.json"


def conectar_mt5(reintentos=5, espera_seg=10):
    """Inicializa la sesión de MT5; reintenta con espera si el terminal está cerrado o la
    conexión falla, en vez de morir en el primer intento. Si MT5_TERMINAL_PATH está
    definido, mt5.initialize() lanza el terminal solo (sin que nadie lo abra a mano) y se
    loguea con las credenciales — lo que permite correr esto desatendido en un VPS."""
    kwargs = dict(login=int(MT5_LOGIN), password=MT5_PASSWORD, server=MT5_SERVER)
    if MT5_TERMINAL_PATH:
        kwargs["path"] = MT5_TERMINAL_PATH

    for intento in range(1, reintentos + 1):
        mt5.shutdown()  # por si quedó una sesión previa a medio caer
        if mt5.initialize(**kwargs):
            info = mt5.account_info()
            print(f"✅ Conectado a MT5. Cuenta {info.login} ({info.company}), balance {info.balance} {info.currency}.")
            return True
        print(f"⚠️ Intento {intento}/{reintentos} de conexión a MT5 falló: {mt5.last_error()}")
        time.sleep(espera_seg)
    return False


def _rates_a_dataframe(simbolo, timeframe_mt5, cantidad):
    rates = mt5.copy_rates_from_pos(simbolo, timeframe_mt5, 0, cantidad)
    if rates is None or len(rates) == 0:
        return None
    df = pd.DataFrame(rates)
    df["time"] = pd.to_datetime(df["time"], unit="s")
    df = df.set_index("time")
    df = df.rename(columns={
        "open": "Open", "high": "High", "low": "Low", "close": "Close", "tick_volume": "Volume",
    })
    return df[["Open", "High", "Low", "Close", "Volume"]]


def descargar_multitemporal_mt5(simbolo):
    """Misma forma de salida que analisis_diario.descargar_multitemporal (dict por
    timeframe con los indicadores ya calculados), pero leyendo precios en vivo de MT5 en vez
    de yfinance."""
    datos = {}
    for tf, (timeframe_mt5, cantidad) in TIMEFRAMES_MT5.items():
        try:
            df = _rates_a_dataframe(simbolo, timeframe_mt5, cantidad)
            if df is not None and not df.empty:
                datos[tf] = motor.calcular_indicadores(df)
        except Exception as e:
            print(f"⚠️ No se pudo obtener temporalidad {tf} de {simbolo}: {e}")
    return datos


def enviar_alerta_entra_ahora_en_vivo(r):
    """Igual que analisis_diario.enviar_alerta_entra_ahora, pero etiqueta el mensaje como
    proveniente de precio en vivo MT5/Pepperstone (se replica aquí en vez de modificar el
    archivo compartido, para no afectar el formato del bot de la nube)."""
    texto_ia = motor.generar_analisis_institucional(motor.construir_datos_senal(r))
    if not texto_ia:
        print(f"⚠️ Gatillo confirmado (MT5) para {r['nombre']} pero el análisis institucional no estuvo disponible; no se envía la alerta.")
        return
    if texto_ia.strip().upper() == "DESCARTAR":
        print(f"🚫 Gatillo confirmado (MT5) para {r['nombre']}, pero el filtro de calidad institucional lo descartó.")
        return
    etiqueta = "⚡ <i>(precio en vivo vía MT5/Pepperstone)</i>\n\n"
    mensaje = etiqueta + motor.construir_mensaje_entra_ahora(r, texto_ia)
    motor.enviar_telegram_mensaje(mensaje, parse_mode="HTML")
    print(f"🟢 Alerta ENTRA AHORA (MT5 en vivo) enviada para {r['nombre']}.")


def cargar_estado():
    if not os.path.exists(ARCHIVO_ESTADO):
        return {}
    try:
        with open(ARCHIVO_ESTADO, "r", encoding="utf-8") as f:
            return json.load(f)
    except Exception:
        return {}


def guardar_estado(estado):
    with open(ARCHIVO_ESTADO, "w", encoding="utf-8") as f:
        json.dump(estado, f, ensure_ascii=False, indent=2)


def _vela_actual_id(datos_tf):
    """Identificador de la última vela de 15M (o 1H si 15M no está disponible), para no
    reenviar la misma alerta mientras siga vigente la misma vela ya confirmada."""
    df = datos_tf.get("15M")
    if df is None or df.empty:
        df = datos_tf.get("1H")
    if df is None or df.empty:
        return None
    return df.index[-1].isoformat()


def ciclo_vigilancia(estado):
    """Devuelve cuántos de los 5 activos SÍ se pudieron procesar (sirve para que main()
    detecte una sesión de MT5 caída: si ninguno responde durante varios ciclos seguidos,
    no es que el mercado esté cerrado, es que se perdió la conexión)."""
    procesados_ok = 0
    for nombre, simbolo in SIMBOLOS_MT5.items():
        try:
            datos_tf = descargar_multitemporal_mt5(simbolo)
            senal = motor.generar_senal(nombre, simbolo, datos_tf)
        except Exception as e:
            print(f"⚠️ Error procesando {nombre} ({simbolo}): {e}")
            continue

        if senal is None:
            continue

        procesados_ok += 1
        vela_id = _vela_actual_id(datos_tf)
        print(
            f"   {nombre:15s} precio={senal['precio']:.4f} prob={senal['probabilidad']:.0f}% "
            f"confirmado={senal['pre_alerta_inminente']}"
        )

        if not senal["pre_alerta_inminente"] or vela_id is None:
            continue
        if estado.get(nombre) == vela_id:
            continue  # ya se alertó esta misma vela

        enviar_alerta_entra_ahora_en_vivo(senal)
        estado[nombre] = vela_id
        guardar_estado(estado)

    return procesados_ok


def main():
    if not MT5_LOGIN or not MT5_PASSWORD or not MT5_SERVER:
        print("⚠️ Faltan MT5_LOGIN / MT5_PASSWORD / MT5_SERVER en .env")
        return

    if not conectar_mt5():
        print("⚠️ No se pudo conectar a MT5 tras varios intentos. ¿Está el terminal abierto y logueado?")
        return

    motor.enviar_telegram_mensaje("🎯 *Vigilancia MT5 en vivo iniciada* — sondeando cada 30s.")
    estado = cargar_estado()
    ciclos_sin_datos = 0

    try:
        while True:
            ahora = datetime.datetime.now(motor.ZONA_CHILE).strftime("%H:%M:%S")
            print(f"\n🔎 Sondeo {ahora} (Chile)")
            procesados_ok = ciclo_vigilancia(estado)

            if procesados_ok == 0:
                ciclos_sin_datos += 1
            else:
                ciclos_sin_datos = 0

            if ciclos_sin_datos >= CICLOS_SIN_DATOS_PARA_RECONECTAR:
                print("⚠️ Varios ciclos seguidos sin datos de ningún activo; se asume sesión de MT5 caída. Reconectando...")
                if conectar_mt5():
                    ciclos_sin_datos = 0
                else:
                    motor.enviar_telegram_mensaje("🛑 *Vigilancia MT5: se perdió la conexión y no se pudo reconectar.* Revisa el VPS/terminal.")
                    break

            time.sleep(INTERVALO_SONDEO_SEGUNDOS)
    except KeyboardInterrupt:
        print("\n🛑 Detenido por el usuario.")
        motor.enviar_telegram_mensaje("🛑 *Vigilancia MT5 detenida.*")
    finally:
        mt5.shutdown()


if __name__ == "__main__":
    main()
