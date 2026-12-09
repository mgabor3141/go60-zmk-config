@echo off

setlocal enabledelayedexpansion

set IMAGE=go60-zmk-config-docker

:: Set revision from first parameter, default to the reviewed pin if not provided
if "%~1"=="" (
	set REVISION=b5743e1825ec8b1478bb910c0c4e59ec8f3ccd66
) else (
	set REVISION=%~1
)

:: Build Docker image
docker build -t "%IMAGE%" .

:: Run Docker container
docker run --rm -v "%cd%:/config" -v go60-zmk-src:/zmk -v go60-build-cache:/build -e UID=0 -e GID=0 -e REVISION="%REVISION%" "%IMAGE%"

endlocal
