# Zapatos y Calzado para Android

Proyecto Java + WebView local. Conserva el HTML proporcionado y añade guardado de JSON/Excel mediante el selector de documentos, importación JSON, impresión/PDF del sistema y apertura externa de WhatsApp y catálogos. Funciona sin Internet para el registro local. Los enlaces externos requieren conexión y una aplicación compatible.

## Abrir y generar APK

1. Extrae el ZIP y abre la carpeta `android-app` en Android Studio Meerkat o posterior.
2. Usa el JDK integrado de Android Studio (17 o posterior). Instala Android SDK Platform 35 cuando se solicite y sincroniza Gradle. La primera sincronización necesita Internet para Google Maven, Maven Central y Gradle.
3. Ejecuta `app` en un emulador o teléfono con Android 8.0/API 26 o posterior.
4. Usa Build > Build App Bundle(s) / APK(s) > Build APK(s). El APK de depuración queda en `app/build/outputs/apk/debug/app-debug.apk`. Para distribuir, genera un APK firmado y conserva tu clave de firma.

Con el SDK configurado también puedes ejecutar `./gradlew assembleDebug` (Windows: `gradlew.bat assembleDebug`).

## Datos y comprobación en teléfono

Los registros se guardan en el almacenamiento local de la app. No se migran automáticamente desde el navegador. Exporta un respaldo JSON en la versión anterior y usa CARGAR RESPALDO en Android. Desinstalar la app o borrar sus datos elimina los registros; guarda respaldos periódicos. No hay sincronización en la nube. El respaldo original incluye clientes, sucursales y ventas; los catálogos y preferencias no están incluidos por la lógica original del HTML.

Comprueba: crear un cliente y venta; cerrar y reabrir; exportar y cargar JSON; abrir el XLSX; imprimir un reporte/ticket o guardarlo como PDF; abrir WhatsApp y catálogos. Las exportaciones tienen un límite de 20 MB. Usa una sola exportación a la vez. Los diálogos abiertos no se conservan al recrear la actividad.

## Validación de esta entrega

Se revisó la estructura del proyecto y la sintaxis JavaScript. No se compiló el APK ni se ejecutó en un emulador: el entorno de conversión no dispone del SDK Android. Las integraciones nativas y la impresión requieren la comprobación indicada en un dispositivo.
