# BCI Pagos por cable — rama de validación

No se ha publicado un release de esta integración. El transporte de hardware
todavía requiere el kit serial oficial de BCI; el APK candidato no demuestra
que un cobro físico funcione. No se simulan aprobaciones en el gateway BCI de
la app. Si falta el transporte nativo, se informa que no se envió un cobro.

## Implementado

- Selección Getnet / BCI Pagos por cable / simulador en Configuración → Operación.
- MID, puerto, venta AFECTA/EXENTA y elección de impresión del voucher en el POS.
- Solicitud SALE con monto en pesos, ticket del pedido, propina 0, una cuota y
  UUID de la transacción en metadata.
- Validación de aprobación contra MID, monto, ticket, metadata si se devuelve,
  autorización, operación, tipo de venta, propina y cuotas.
- Respuestas incompletas, contradictorias o agotamiento de espera quedan por
  conciliar. No hay reenvío automático de una venta.
- Auditoría y comprobante identifican BCI; no se guardan BIN ni respuesta cruda.
- Prueba CONNTEST sin venta y sin monto, preparada para el adaptador serial.
- Compilación candidata aislada del actualizador de producción.

## Documentación utilizada

- [Guía POS integrado por cable](https://developers.pagofacil.cl/docs/integraci%C3%B3n-con-pos-integrado-de-bcipagos)
- [Mensajes JSON](https://developers.pagofacil.cl/docs/mensajer%C3%ADa-json-especificaci%C3%B3n-completa)
- [API serial](https://developers.pagofacil.cl/docs/interfazapi-de-comunicaci%C3%B3n-serial)
- [Encuadre serial](https://developers.pagofacil.cl/docs/protocolo-de-mensajes)
- [Ejemplo de detección de puertos](https://developers.pagofacil.cl/docs/ejemplo-para-reconocimiento-de-puertos-com)

La guía de cable marca `responseCode = -1` como aprobación de SALE. El código
0 del ejemplo CONNTEST no se acepta como aprobación de una venta. La guía JSON
y el ejemplo de puertos difieren en el código de éxito del diagnóstico; la
prueba de conexión reconoce ambos códigos y no produce un pago aprobado.

`CANCELLATION` requiere una operación y autorización previas: no se usa para
interrumpir la espera de tarjeta. Durante una venta BCI se indica cancelar en
el terminal y esperar su respuesta.

## Pendiente del proveedor

La API pública delega comunicación y encuadre en MiDLL / SerialPOS / libserial.
No se encontró un paquete de descarga en las páginas facilitadas. La referencia
al CRC16 no identifica variante, inicialización ni bytes cubiertos; no alcanza
para sustituir la biblioteca por una implementación propia comprobada.

Se necesita el SDK serial, manual y ejemplo correspondientes al modelo y
firmware del POS:

1. Bibliotecas y headers para Windows x64 y para Android/ABI del tótem, o la
   especificación completa para implementar el transporte en ambos sistemas.
2. Configuración serial oficial, archivo WSSPOSINT.INI y cómo localizarlo.
3. Semántica de timeout, reintentos y consulta de resultado después de perder
   una respuesta. Confirmación de los códigos de respuesta de la versión usada.
4. MID del comercio y modo POS integrado por cable habilitado en el terminal.
5. Si se va a probar el POS directamente desde el Mac, SDK o transporte
   oficialmente soportado para ese sistema.

El canal previsto es `cl.gournet.kiosk/bci`, independiente de Getnet:

- `sale`: `{request: JSON, port: string}` → `{code, delivered, response, message}`.
- `probe`: mismo contrato, solamente CONNTEST, sin iniciar una venta.
- `listPorts`: lista de puertos detectados, sin lista fija de modelos.

`code = 0` significa transporte completo, no aprobación financiera. La respuesta
JSON decide el resultado. `delivered = false` solo se debe informar cuando el
adaptador puede demostrar que la solicitud no salió al POS. Ante duda se debe
conservar el resultado incierto. No hay adaptador serial nativo BCI implementado
ni biblioteca incluida en esta rama: debe completarse con el kit confirmado,
sin reutilizar el transporte Getnet ni adivinar el checksum BCI.

## APK candidato y ADB

Desde esta rama, el workflow **Verify Android and Windows** admite ejecución
manual con `candidate_apk=true`. Usa la firma Android existente, conserva el
versionCode de la última estable y produce un artefacto `bci-android-candidate-*`.
No crea tags, releases ni manifiestos públicos. `POS_TEST_BUILD=true` suspende
las actualizaciones hasta instalar una compilación estable.

Para actualizar conservando datos desde el Mac, con la app cerrada desde
Configuración y el serial correcto obtenido de `adb devices -l`:

```sh
bash scripts/android/install-test-apk.sh SERIAL_DEL_TOTEM ruta/app-release.apk
```

El script no desinstala ni elimina datos. Si la firma no coincide, se debe
detener y obtener una candidata con la firma instalada. No usar `adb uninstall`
para forzar la instalación. El script exige serial explícito porque el POS BCI
y el tótem pueden aparecer como dispositivos Android diferentes.

Antes de instalar, también comprueba el paquete, verifica criptográficamente
ambos APK y compara sus certificados SHA-256 y versionCode. Rechaza otra app,
una firma distinta, un downgrade o una instalación anterior que no pueda
identificar. Vuelve a comprobar que Gour-net esté cerrada justo antes de
actualizar. No firma APK ni termina procesos automáticamente.

Necesita `aapt`, `apksigner` y Java. Detecta Android build-tools desde
`ANDROID_SDK_ROOT`, `ANDROID_HOME` o las rutas habituales del SDK en Mac/Linux.
Se pueden indicar rutas explícitas con `ADB_BIN`, `AAPT_BIN`, `APKSIGNER_BIN`
y `JAVA_HOME` (por ejemplo, el JBR de Android Studio).

Los controles de instalación se prueban sin dispositivos ni claves con:

```sh
python3 scripts/android/test_install_test_apk.py
```

Cerrar la actividad puede dejar un proceso vacío en caché en Android. El
instalador también lo detecta y se detiene. Antes de terminar ese proceso para
mantenimiento, confirmar el cierre con el operador y revisar que no exista
una actividad, servicio ni pago en curso. No usar el cierre forzado como forma
de resolver una operación incierta.

Para la venta desde la app, el cable del POS debe conectarse al USB host del
tótem. El enlace Mac → tótem por ADB permite instalar y diagnosticar; no reenvía
automáticamente al tótem otro dispositivo USB conectado al Mac.

Antes de publicar: integrar el SDK, comprobar CONNTEST real, monto/ticket en el
POS, aprobación y rechazo, cancelación desde el terminal, desconexión/timeout,
ausencia de doble cobro, comprobante y pedido en Gour-net, y regresión Getnet.
La publicación sigue pendiente de confirmación del usuario después de estas
pruebas. Los tests con el canal nativo simulado no sustituyen estas pruebas.

## Comprobación local del 30 de noviembre de 2026

Se detectaron por USB/ADB un SUNMI K2 (Android 7.1.2, ABI arm64-v8a y
armeabi-v7a) y un PAX A920Pro con `cl.bci.bcipagos.dev` versión `2.4.0p2`
(versionCode 186). El A920Pro está conectado al Mac, no al USB host del K2.
El Mac expone tres puertos seriales para ese POS; enumerarlos no identifica
cuál usa BCI ni demuestra una conexión `CONNTEST`.

El K2 tenía Gour-net 1.0.0 (versionCode 1) con una firma de desarrollo distinta
de la candidata de Actions. Se verificó que la clave de desarrollo local sí
coincidía con la instalación. Se firmó una copia exclusivamente local de la
candidata 24 con esa misma clave y se comprobó que sus archivos de aplicación
eran idénticos a los del artefacto original. Tras confirmar el cierre y revisar
el proceso vacío en caché, se actualizó con `adb install -r --no-streaming`.
La versión instalada es 1.0.6-bci-test.24 (1000006), conservando el directorio
de datos. Se comprobó su arranque. No se publicó ningún release.

Esta copia mantiene `POS_TEST_BUILD=true` y no incluye el transporte nativo.
No se ha comprobado `CONNTEST` real ni se ha ejecutado una venta BCI. Las
pruebas físicas siguen pendientes del kit serial y de coordinar monto y tarjeta
con el operador. La candidata firmada con la clave de producción no debe
usarse para actualizar este tótem sin resolver antes la compatibilidad de firma.

Con el operador dentro de Configuración → Operación se seleccionó BCI
temporalmente, sin guardar el cambio de proveedor. El botón **Probar conexión
sin cobro** mostró: «Falta el SDK serial BCI para este sistema. La conexión aún
no está verificada». Esto verifica el aviso de transporte ausente en el K2;
no verifica comunicación con el A920Pro. No se ingresó un MID de ejemplo ni se
inició una venta. Los 16 tests de los controles del instalador y su comprobación
de sintaxis Bash pasaron; no se repitieron los checks Flutter al no modificar
el código de la app.

La revisión de la guía, sus secciones de arquitectura, estructura, API serial,
flujo, errores y patrones, y el índice oficial `llms.txt` no localizó un enlace
al SDK serial. La biblioteca AAR de la sección A2A corresponde a otra modalidad;
no acredita soporte serial en un tótem separado.

### Información a solicitar a BCI / Pago Fácil

Texto preparado para el contacto del proveedor (sin envío automático):

[Solicitud lista para copiar a BCI](bci-provider-request.txt).

> Necesitamos completar POS integrado por cable entre Gour-net en un SUNMI K2
> con Android 7.1.2 (API 25, arm64-v8a / armeabi-v7a) y un PAX A920Pro con
> BciPagos 2.4.0p2 (`cl.bci.bcipagos.dev`, versionCode 186). Recibimos los
> enlaces de documentación, pero no el kit de comunicación. ¿Pueden entregar
> el SDK serial oficial para Android y Windows x64, sus headers, manual,
> ejemplo funcional de CONNTEST y WSSPOSINT.INI? Confirmar compatibilidad del
> firmware, habilitación del modo integrado por cable, interfaz USB/puerto,
> parámetros seriales y control de flujo. Si no hay SDK Android, necesitamos
> la especificación completa de encuadre y CRC16 (variante, polinomio,
> inicialización, reflexión, XOR final, bytes cubiertos y vectores de prueba),
> ACK/NAK, límites, timeouts y reglas de reintento/consulta de resultado que
> eviten cobros duplicados. Confirmar también los códigos de CONNTEST y SALE
> para esta versión. No iniciaremos cobros hasta validar CONNTEST sin venta.
