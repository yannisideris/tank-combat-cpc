@echo off
rem Build build\tank.dsk and build\Tank.html. Needs Python 3 (with Pillow for the preview, optional).
python "%~dp0tools\build.py" %*
