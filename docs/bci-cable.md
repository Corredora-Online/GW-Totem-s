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

Para la venta desde la app, el cable del POS debe conectarse al USB host del
tótem. El enlace Mac → tótem por ADB permite instalar y diagnosticar; no reenvía
automáticamente al tótem otro dispositivo USB conectado al Mac.

Antes de publicar: integrar el SDK, comprobar CONNTEST real, monto/ticket en el
POS, aprobación y rechazo, cancelación desde el terminal, desconexión/timeout,
ausencia de doble cobro, comprobante y pedido en Gour-net, y regresión Getnet.
La publicación sigue pendiente de confirmación del usuario después de estas
pruebas. Los tests con el canal nativo simulado no sustituyen estas pruebas.
