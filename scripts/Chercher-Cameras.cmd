@echo off
chcp 65001 >nul
cd /d "%~dp0"
echo Recherche automatique des cameras (ajouter --simuler pour ne rien ajouter) ...
python -I chercher_cameras.py %*
echo.
pause

