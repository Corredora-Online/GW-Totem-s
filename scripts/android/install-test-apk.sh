#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 2 ]]; then
  printf 'Uso: bash %s SERIAL_DEL_TOTEM ruta/app-release.apk\n' "$0" >&2
  exit 2
fi
candidate_serial=$1
candidate_apk=$2
candidate_adb=${ADB_BIN:-adb}
if [[ ! -f "$candidate_apk" ]]; then
  printf 'No existe el APK: %s\n' "$candidate_apk" >&2
  exit 2
fi
if ! command -v "$candidate_adb" >/dev/null 2>&1; then
  printf 'No se encuentra adb. Configura ADB_BIN con la ruta a platform-tools/adb.\n' >&2
  exit 2
fi
if [[ $("$candidate_adb" -s "$candidate_serial" get-state) != device ]]; then
  printf 'El tótem no está conectado o autorizado por ADB.\n' >&2
  exit 1
fi
candidate_model=$("$candidate_adb" -s "$candidate_serial" shell getprop ro.product.model | tr -d '\r')
printf 'Destino ADB: %s · modelo: %s\n' "$candidate_serial" "$candidate_model"
candidate_pid=$("$candidate_adb" -s "$candidate_serial" shell pidof cl.gournet.kiosk 2>/dev/null | tr -d '\r' || true)
if [[ -n "$candidate_pid" ]]; then
  printf 'Cierra Gour-net desde Configuración antes de instalar. No se detendrá un pago en curso.\n' >&2
  exit 1
fi
if ! "$candidate_adb" -s "$candidate_serial" install -r --no-streaming "$candidate_apk"; then
  printf 'No se forzará una reinstalación ni se borrarán datos. Revisa conexión, firma y versión.\n' >&2
  exit 1
fi
"$candidate_adb" -s "$candidate_serial" shell am start -n cl.gournet.kiosk/.MainActivity
