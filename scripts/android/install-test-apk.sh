#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 2 ]]; then
  printf 'Uso: bash %s SERIAL_DEL_TOTEM ruta/app-release.apk\n' "$0" >&2
  exit 2
fi
candidate_serial=$1
candidate_apk=$2
candidate_adb=${ADB_BIN:-adb}
candidate_package=cl.gournet.kiosk
if [[ ! -f "$candidate_apk" ]]; then
  printf 'No existe el APK: %s\n' "$candidate_apk" >&2
  exit 2
fi
if ! command -v "$candidate_adb" >/dev/null 2>&1; then
  printf 'No se encuentra adb. Configura ADB_BIN con la ruta a platform-tools/adb.\n' >&2
  exit 2
fi

# Verify the actual APKs before asking Android to replace an installation.
# An explicit tool override is useful on Macs where build-tools is not in PATH.
find_android_tool() {
  local tool=$1 override=$2 sdk path found=''
  if [[ -n "$override" ]]; then
    command -v "$override"
    return
  fi
  if command -v "$tool" >/dev/null 2>&1; then
    command -v "$tool"
    return
  fi
  for sdk in "${ANDROID_SDK_ROOT:-}" "${ANDROID_HOME:-}" \
    "$HOME/Library/Android/sdk" "$HOME/Android/Sdk"; do
    [[ -n "$sdk" ]] || continue
    for path in "$sdk"/build-tools/*/"$tool"; do
      [[ -x "$path" ]] && found=$path
    done
    if [[ -n "$found" ]]; then
      printf '%s\n' "$found"
      return
    fi
  done
  return 1
}
candidate_aapt=$(find_android_tool aapt "${AAPT_BIN:-}") || {
  printf 'Falta aapt. Configura AAPT_BIN con la ruta de Android build-tools.\n' >&2
  exit 2
}
candidate_apksigner=$(find_android_tool apksigner "${APKSIGNER_BIN:-}") || {
  printf 'Falta apksigner. Configura APKSIGNER_BIN y JAVA_HOME para verificar las firmas.\n' >&2
  exit 2
}
candidate_badging=$("$candidate_aapt" dump badging "$candidate_apk")
candidate_apk_package=$(printf '%s\n' "$candidate_badging" | sed -n "s/^package: name='\([^']*\)'.*/\1/p")
candidate_apk_version=$(printf '%s\n' "$candidate_badging" | sed -n "s/^package: .*versionCode='\([0-9]*\)'.*/\1/p")
if [[ "$candidate_apk_package" != "$candidate_package" || ! "$candidate_apk_version" =~ ^[0-9]+$ ]]; then
  printf 'El APK no es una candidata válida de %s.\n' "$candidate_package" >&2
  exit 1
fi

apk_certificates() {
  "$candidate_apksigner" verify --print-certs "$1" |
    awk '/^(Signer #[0-9]+|V[0-9.]+ Signer:) certificate SHA-256 digest: / {print $NF}' | sort -u
}
app_processes() {
  # pidof exits 1 for a closed app. Handle that on the device so an ADB
  # connection error remains fatal instead of looking like a closed app.
  "$candidate_adb" -s "$candidate_serial" shell \
    "pidof $candidate_package || [ \$? -eq 1 ]" | tr -d '\r'
}
candidate_certificates=$(apk_certificates "$candidate_apk")
if [[ -z "$candidate_certificates" ]]; then
  printf 'No se pudo verificar el certificado del APK candidato.\n' >&2
  exit 1
fi
if [[ $("$candidate_adb" -s "$candidate_serial" get-state) != device ]]; then
  printf 'El tótem no está conectado o autorizado por ADB.\n' >&2
  exit 1
fi
candidate_model=$("$candidate_adb" -s "$candidate_serial" shell getprop ro.product.model | tr -d '\r')
printf 'Destino ADB: %s · modelo: %s\n' "$candidate_serial" "$candidate_model"
candidate_pid=$(app_processes)
if [[ -n "$candidate_pid" ]]; then
  printf 'Cierra Gour-net desde Configuración antes de instalar. No se detendrá un pago en curso.\n' >&2
  exit 1
fi
candidate_installed_path=$("$candidate_adb" -s "$candidate_serial" shell pm path "$candidate_package" | tr -d '\r' | sed -n 's/^package:\(.*\/base\.apk\)$/\1/p')
if [[ -z "$candidate_installed_path" || "$candidate_installed_path" == *$'\n'* ]]; then
  printf 'No se identificó un único APK instalado. Se requiere una actualización conservando datos.\n' >&2
  exit 1
fi
candidate_installed_version=$("$candidate_adb" -s "$candidate_serial" shell dumpsys package "$candidate_package" | tr -d '\r' | sed -n 's/^[[:space:]]*versionCode=\([0-9]*\).*/\1/p')
if [[ ! "$candidate_installed_version" =~ ^[0-9]+$ ]]; then
  printf 'No se pudo leer la versión instalada.\n' >&2
  exit 1
fi
if (( 10#$candidate_apk_version < 10#$candidate_installed_version )); then
  printf 'La candidata tiene un versionCode inferior al instalado. No se forzará un downgrade.\n' >&2
  exit 1
fi
candidate_tmp=$(mktemp -d "${TMPDIR:-/tmp}/gournet-apk-check.XXXXXX")
trap 'rm -rf "$candidate_tmp"' EXIT
"$candidate_adb" -s "$candidate_serial" pull "$candidate_installed_path" "$candidate_tmp/installed.apk" >/dev/null
candidate_installed_certificates=$(apk_certificates "$candidate_tmp/installed.apk")
if [[ -z "$candidate_installed_certificates" || "$candidate_certificates" != "$candidate_installed_certificates" ]]; then
  printf 'La firma candidata no coincide con la instalada. Obtén una candidata con la misma clave; no se desinstalará ni borrará configuración.\n' >&2
  exit 1
fi
printf 'Firma verificada. versionCode instalado: %s · candidato: %s\n' "$candidate_installed_version" "$candidate_apk_version"
# Recheck after pulling/verifying: the app may have reopened during preflight.
if [[ $("$candidate_adb" -s "$candidate_serial" get-state) != device ]]; then
  printf 'Se perdió la conexión ADB antes de instalar.\n' >&2
  exit 1
fi
candidate_pid=$(app_processes)
if [[ -n "$candidate_pid" ]]; then
  printf 'Gour-net volvió a abrirse durante la verificación. Ciérrala desde Configuración.\n' >&2
  exit 1
fi
if ! "$candidate_adb" -s "$candidate_serial" install -r --no-streaming "$candidate_apk"; then
  printf 'No se forzará una reinstalación ni se borrarán datos. Revisa conexión, firma y versión.\n' >&2
  exit 1
fi
"$candidate_adb" -s "$candidate_serial" shell am start -n cl.gournet.kiosk/.MainActivity
