import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:open_filex/open_filex.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';

import '../Configuracion/actualizacion_config.dart';
import '../Modelos/actualizacion_app.dart';

/// Excepción de dominio para errores controlados durante el flujo OTA.
class ExcepcionActualizacion implements Exception {
  final String mensaje;
  final bool requierePermisoInstalacion;

  const ExcepcionActualizacion(
    this.mensaje, {
    this.requierePermisoInstalacion = false,
  });

  @override
  String toString() => mensaje;
}

/// Servicio encargado de consultar, descargar, verificar e instalar actualizaciones OTA (.apk).
class ServicioActualizacion {
  static final ServicioActualizacion instancia = ServicioActualizacion._();
  ServicioActualizacion._();

  static const MethodChannel _channel = MethodChannel('planteapp/actualizacion');

  /// Obtiene la versión instalada actualmente desde los metadatos nativos del paquete.
  Future<InfoVersionLocal> obtenerVersionLocal() async {
    try {
      final info = await PackageInfo.fromPlatform();
      final build = int.tryParse(info.buildNumber.trim()) ?? 1;
      final ver = info.version.trim().isNotEmpty ? info.version.trim() : '1.0.0';
      return InfoVersionLocal(versionName: ver, buildNumber: build);
    } catch (_) {
      return const InfoVersionLocal(versionName: '1.0.0', buildNumber: 1);
    }
  }

  /// Obtiene las ABIs soportadas por el dispositivo Android (ej. arm64-v8a, x86_64).
  Future<List<String>> obtenerAbisDispositivo() async {
    if (kIsWeb || !Platform.isAndroid) return const [];
    try {
      final result = await _channel.invokeListMethod<String>('obtenerAbisSoportadas');
      return result ?? const [];
    } catch (_) {
      return const [];
    }
  }

  /// Verifica si la aplicación tiene permiso del sistema para lanzar instaladores APK.
  Future<bool> puedeInstalarPaquetes() async {
    if (kIsWeb || !Platform.isAndroid) return false;
    try {
      final permitidoNativo =
          await _channel.invokeMethod<bool>('puedeInstalarPaquetes');
      if (permitidoNativo == true) return true;
    } catch (_) {}
    final status = await Permission.requestInstallPackages.status;
    return status.isGranted;
  }

  /// Solicita el permiso de instalación de aplicaciones de fuentes desconocidas.
  Future<bool> solicitarPermisoInstalacion() async {
    if (kIsWeb || !Platform.isAndroid) return false;
    if (await puedeInstalarPaquetes()) return true;

    final status = await Permission.requestInstallPackages.request();
    if (status.isGranted) return true;

    return await puedeInstalarPaquetes();
  }

  /// Abre directamente la pantalla de ajustes de Android para habilitar
  /// "Instalar aplicaciones desconocidas" para Planteapp.
  Future<void> abrirAjustesInstalacion() async {
    if (kIsWeb || !Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<bool>('abrirAjustesInstalacion');
    } catch (_) {
      await openAppSettings();
    }
  }

  /// Consulta la última versión publicada en GitHub Releases.
  Future<ActualizacionApp?> consultarUltimaVersion() async {
    if (kIsWeb || !Platform.isAndroid) {
      throw const ExcepcionActualizacion(
        'Las actualizaciones automáticas por APK solo están disponibles en Android.',
      );
    }

    final client = HttpClient()..connectionTimeout = const Duration(seconds: 12);
    try {
      final request = await client
          .getUrl(ActualizacionConfig.latestReleaseUri)
          .timeout(const Duration(seconds: 12));
      request.headers.set(HttpHeaders.acceptHeader, 'application/vnd.github+json');
      request.headers.set(HttpHeaders.userAgentHeader, 'Planteapp-Updater/1.0');

      final response = await request.close().timeout(const Duration(seconds: 15));
      final body = await response.transform(utf8.decoder).join();

      if (response.statusCode == 404) {
        throw const ExcepcionActualizacion(
          'Aún no hay una versión publicada en GitHub Releases.',
        );
      }
      if (response.statusCode == 403) {
        throw const ExcepcionActualizacion(
          'Límite temporal de consultas a GitHub alcanzado. Intenta de nuevo en unos minutos.',
        );
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw ExcepcionActualizacion(
          'No se pudo consultar actualizaciones (HTTP ${response.statusCode}).',
        );
      }

      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) {
        throw const ExcepcionActualizacion(
          'Respuesta inesperada del servidor de actualizaciones.',
        );
      }

      final abis = await obtenerAbisDispositivo();
      return ActualizacionApp.fromGitHubRelease(decoded, abisPreferidas: abis);
    } on SocketException {
      throw const ExcepcionActualizacion(
        'Sin conexión a internet. Verifica tu red e inténtalo de nuevo.',
      );
    } on TimeoutException {
      throw const ExcepcionActualizacion(
        'Tiempo de espera agotado al consultar actualizaciones.',
      );
    } finally {
      client.close(force: true);
    }
  }

  /// Descarga el archivo `.apk` mediante streaming, verifica su cabecera APK y su SHA-256.
  Future<File> descargarYVerificarApk(
    ActualizacionApp release, {
    required void Function(int recibidos, int totales) onProgreso,
    bool Function()? cancelado,
  }) async {
    if (kIsWeb || !Platform.isAndroid) {
      throw const ExcepcionActualizacion(
        'Descarga de APK soportada únicamente en Android.',
      );
    }

    final dirUpdates = await _prepararDirectorioDescarga();
    final nombreSeguro = release.nombreArchivo.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    final archivoFinal = File(p.join(dirUpdates.path, nombreSeguro));
    final archivoTemp = File('${archivoFinal.path}.part');

    if (await archivoTemp.exists()) {
      await archivoTemp.delete();
    }

    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    IOSink? sink;
    try {
      final request = await client
          .getUrl(Uri.parse(release.apkUrl))
          .timeout(const Duration(seconds: 15));
      request.headers.set(HttpHeaders.userAgentHeader, 'Planteapp-Updater/1.0');

      final response = await request.close().timeout(const Duration(seconds: 30));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw ExcepcionActualizacion(
          'Error al descargar el instalador (HTTP ${response.statusCode}).',
        );
      }

      final totalBytes =
          response.contentLength > 0 ? response.contentLength : release.tamanoBytes;
      int recibidos = 0;
      final writer = archivoTemp.openWrite();
      sink = writer;

      await for (final chunk in response) {
        if (cancelado?.call() == true) {
          await writer.close();
          sink = null;
          if (await archivoTemp.exists()) {
            await archivoTemp.delete();
          }
          throw const ExcepcionActualizacion('Descarga cancelada por el usuario.');
        }
        writer.add(chunk);
        recibidos += chunk.length;
        onProgreso(recibidos, totalBytes);
      }

      await writer.flush();
      await writer.close();
      sink = null;

      if (await archivoFinal.exists()) {
        await archivoFinal.delete();
      }
      await archivoTemp.rename(archivoFinal.path);

      // Verificación de integridad (cabecera ZIP/APK y SHA-256) fuera del hilo UI
      final ruta = archivoFinal.path;
      final shaEsperado = release.sha256;
      final errorIntegridad = await Isolate.run(() => _validarApkEnIsolate(ruta, shaEsperado));
      if (errorIntegridad != null) {
        if (await archivoFinal.exists()) {
          await archivoFinal.delete();
        }
        throw ExcepcionActualizacion(errorIntegridad);
      }

      return archivoFinal;
    } on SocketException {
      throw const ExcepcionActualizacion(
        'Se perdió la conexión durante la descarga de la actualización.',
      );
    } on TimeoutException {
      throw const ExcepcionActualizacion(
        'La descarga tardó demasiado y fue interrumpida.',
      );
    } finally {
      if (sink != null) {
        await sink.close();
      }
      if (await archivoTemp.exists()) {
        try {
          await archivoTemp.delete();
        } catch (_) {}
      }
      client.close(force: true);
    }
  }

  /// Solicita permiso de instalación si hace falta y abre el instalador nativo de Android.
  Future<void> instalarApk(File archivoApk) async {
    if (!await archivoApk.exists()) {
      throw const ExcepcionActualizacion(
        'El archivo descargado ya no se encuentra disponible. Descárgalo nuevamente.',
      );
    }

    final tienePermiso = await solicitarPermisoInstalacion();
    if (!tienePermiso) {
      throw const ExcepcionActualizacion(
        'Activa "Instalar aplicaciones desconocidas" para Planteapp y vuelve a presionar Instalar.',
        requierePermisoInstalacion: true,
      );
    }

    final resultado = await OpenFilex.open(
      archivoApk.path,
      type: 'application/vnd.android.package-archive',
    );

    if (resultado.type != ResultType.done) {
      throw ExcepcionActualizacion(
        'No se pudo abrir el instalador de Android: ${resultado.message}',
      );
    }
  }

  Future<Directory> _prepararDirectorioDescarga() async {
    final tempDir = await getTemporaryDirectory();
    final updatesDir = Directory(p.join(tempDir.path, 'updates'));
    if (await updatesDir.exists()) {
      await for (final entity in updatesDir.list()) {
        if (entity is File) {
          try {
            await entity.delete();
          } catch (_) {}
        }
      }
    } else {
      await updatesDir.create(recursive: true);
    }
    return updatesDir;
  }

  static Future<String?> _validarApkEnIsolate(
    String rutaArchivo,
    String? sha256Esperado,
  ) async {
    final file = File(rutaArchivo);
    if (!await file.exists()) {
      return 'No se encontró el archivo APK descargado.';
    }

    final longitud = await file.length();
    if (longitud < 1024 * 100) {
      return 'El archivo descargado está incompleto o es demasiado pequeño.';
    }

    // Verificar firma mágica ZIP/APK (PK\x03\x04)
    final raf = await file.open();
    try {
      final header = await raf.read(4);
      if (header.length < 4 ||
          header[0] != 0x50 ||
          header[1] != 0x4B ||
          header[2] != 0x03 ||
          header[3] != 0x04) {
        return 'El archivo descargado no es un paquete APK válido.';
      }
    } finally {
      await raf.close();
    }

    if (sha256Esperado != null && sha256Esperado.isNotEmpty) {
      final digest = await sha256.bind(file.openRead()).first;
      if (digest.toString().toLowerCase() != sha256Esperado.toLowerCase()) {
        return 'La verificación de integridad (SHA-256) falló. Intenta descargar de nuevo.';
      }
    }

    return null;
  }
}
