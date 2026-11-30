@echo off
chcp 65001 >nul
cd /d "%~dp0"

echo Antes de continuar, asegurate de tener MetaTrader 5 abierto y logueado en tu cuenta de Pepperstone.
pause

call venv_mt5\Scripts\activate.bat
python vigilancia_mt5.py
