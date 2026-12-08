@echo off
rem Kit de instalação do AcquaHub Rastreio: dois cliques aqui. A política de execução só vale para esta janela.
chcp 65001 >nul
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Instalar.ps1"
echo.
pause
