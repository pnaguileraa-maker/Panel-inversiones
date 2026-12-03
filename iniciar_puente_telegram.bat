@echo off
chcp 65001 >nul
cd /d "%~dp0"

:loop
py -u puente_telegram.py >> puente_telegram.log 2>&1
echo El puente Telegram se detuvo (codigo %errorlevel%); reiniciando en 5s... >> puente_telegram.log
timeout /t 5 /nobreak >nul
goto loop
