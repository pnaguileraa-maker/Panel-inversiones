"""Puente Telegram para CazadorAlertas.mq5.

WebRequest desde MT5 (WinINet) no logra conectar a api.telegram.org en esta
maquina (se probo exhaustivamente: firewall, antivirus, IPv6, TLS, certificados,
DNS, red/ISP -- todo descartado; Groq/Gemini/cualquier otro dominio SI funcionan
desde MT5, solo Telegram falla). Como workaround, el EA escribe cada alerta
(codificada en base64, una por linea) en MQL5/Files/cola_telegram.txt dentro de
la carpeta de datos del terminal, y este script -- que corre fuera de MT5, con
el mismo mecanismo (requests) que ya funciona en analisis_diario.py -- vigila
ese archivo y reenvia cada mensaje a Telegram apenas aparece.
"""
import base64
import os
import time

import requests
from dotenv import load_dotenv

load_dotenv()

TELEGRAM_BOT_TOKEN = os.getenv("TELEGRAM_BOT_TOKEN")
TELEGRAM_CHAT_ID = os.getenv("TELEGRAM_CHAT_ID")

CARPETA_FILES_MT5 = os.getenv(
    "MT5_FILES_PATH",
    r"C:\Users\pnagu\AppData\Roaming\MetaQuotes\Terminal\D0E8209F77C8CF37AD8BF550E51FF075\MQL5\Files",
)
ARCHIVO_COLA = os.path.join(CARPETA_FILES_MT5, "cola_telegram.txt")
ARCHIVO_PROCESANDO = os.path.join(CARPETA_FILES_MT5, "cola_telegram.processing.txt")

INTERVALO_SONDEO_SEGUNDOS = 5


def enviar_telegram_mensaje(texto):
    """Mismo mecanismo que ya usa analisis_diario.py (requests.post), probado
    funcionando en esta maquina."""
    if not TELEGRAM_BOT_TOKEN or not TELEGRAM_CHAT_ID:
        print("Faltan TELEGRAM_BOT_TOKEN/TELEGRAM_CHAT_ID en .env")
        return False

    url = f"https://api.telegram.org/bot{TELEGRAM_BOT_TOKEN}/sendMessage"
    payload = {"chat_id": TELEGRAM_CHAT_ID, "text": texto, "parse_mode": "HTML"}
    try:
        res = requests.post(url, json=payload, timeout=10)
        if res.status_code == 200:
            return True
        print(f"Telegram devolvio {res.status_code}: {res.text}")
        print(f"Texto que se intento enviar: {texto!r}")
        return False
    except Exception as e:
        print(f"Excepcion al enviar a Telegram: {e}")
        return False


def procesar_cola():
    if not os.path.exists(ARCHIVO_COLA) or os.path.getsize(ARCHIVO_COLA) == 0:
        return

    try:
        os.replace(ARCHIVO_COLA, ARCHIVO_PROCESANDO)
    except OSError:
        return  # otro proceso lo esta tocando justo ahora; se reintenta el proximo ciclo

    with open(ARCHIVO_PROCESANDO, "r", encoding="ascii", errors="ignore") as f:
        lineas = [l.strip() for l in f if l.strip()]

    for linea in lineas:
        try:
            texto = base64.b64decode(linea).decode("utf-8")
        except Exception as e:
            print(f"Linea invalida en la cola, se omite: {e}")
            continue

        if enviar_telegram_mensaje(texto):
            print(f"Enviado OK ({len(texto)} caracteres).")
        else:
            print("Fallo el envio; el mensaje se pierde (reintentar no esta implementado).")

    os.remove(ARCHIVO_PROCESANDO)


def main():
    print(f"Puente Telegram iniciado. Vigilando: {ARCHIVO_COLA}")
    if not os.path.isdir(CARPETA_FILES_MT5):
        print(f"ADVERTENCIA: la carpeta {CARPETA_FILES_MT5} no existe todavia.")

    try:
        while True:
            procesar_cola()
            time.sleep(INTERVALO_SONDEO_SEGUNDOS)
    except KeyboardInterrupt:
        print("\nPuente Telegram detenido.")


if __name__ == "__main__":
    main()
