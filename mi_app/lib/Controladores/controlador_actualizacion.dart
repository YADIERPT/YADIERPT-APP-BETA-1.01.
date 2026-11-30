import 'dart:io';

import 'package:flutter/foundation.dart';

import '../Modelos/actualizacion_app.dart';
import '../Servicios/servicio_actualizacion.dart';

/// Estados explícitos del flujo de actualización OTA de Planteapp.
enum EstadoActualizacion {
  inicial,
  verificando,
  actualizada,
  disponible,
  descargando,
  verificandoIntegridad,
  listoParaInstalar,
  error,
}

/// Controlador reactivo que coordina la detección, descarga e instalación de actualizaciones.
class ControladorActualizacion extends ChangeNotifier {
  final ServicioActualizacion _servicio;

  ControladorActualizacion({ServicioActualizacion? servicio})
      : _servicio = servicio ?? ServicioActualizacion.instancia;

  InfoVersionLocal _versionLocal =
      const InfoVersionLocal(versionName: '1.0.0', buildNumber: 1);
  ActualizacionApp? _actualizacionDisponible;
  EstadoActualizacion _estado = EstadoActualizacion.inicial;
  double _progreso = 0.0;
  int _bytesRecibidos = 0;
  int _bytesTotales = 0;
  String? _mensajeError;
  bool _requierePermisoInstalacion = false;
  File? _archivoApkDescargado;
  bool _cancelado = false;
  bool _disposed = false;

  InfoVersionLocal get versionLocal => _versionLocal;
  ActualizacionApp? get actualizacionDisponible => _actualizacionDisponible;
  EstadoActualizacion get estado => _estado;
  double get progreso => _progreso;
  int get bytesRecibidos => _bytesRecibidos;
  int get bytesTotales => _bytesTotales;
  String? get mensajeError => _mensajeError;
  bool get requierePermisoInstalacion => _requierePermisoInstalacion;
  File? get archivoApkDescargado => _archivoApkDescargado;

  bool get hayActualizacionDisponible =>
      _actualizacionDisponible != null &&
      _actualizacionDisponible!.esMasRecienteQue(_versionLocal);

  Future<void> cargarVersionLocal() async {
    _versionLocal = await _servicio.obtenerVersionLocal();
    _notificar();
  }

  /// Consulta GitHub Releases en busca de una versión superior a la instalada.
  /// En modo [silencioso], errores de red o falta de releases no muestran error en UI.
  Future<void> buscarActualizacion({bool silencioso = false}) async {
    if (_estado == EstadoActualizacion.verificando ||
        _estado == EstadoActualizacion.descargando ||
        _estado == EstadoActualizacion.verificandoIntegridad) {
      return;
    }

    if (!silencioso) {
      _estado = EstadoActualizacion.verificando;
      _mensajeError = null;
      _requierePermisoInstalacion = false;
      _notificar();
    }

    try {
      _versionLocal = await _servicio.obtenerVersionLocal();
      final release = await _servicio.consultarUltimaVersion();

      if (release != null && release.esMasRecienteQue(_versionLocal)) {
        _actualizacionDisponible = release;
        _estado = EstadoActualizacion.disponible;
      } else {
        _actualizacionDisponible = null;
        _estado = silencioso
            ? EstadoActualizacion.inicial
            : EstadoActualizacion.actualizada;
      }
      _mensajeError = null;
    } on ExcepcionActualizacion catch (e) {
      if (silencioso) {
        _estado = EstadoActualizacion.inicial;
      } else {
        _estado = EstadoActualizacion.error;
        _mensajeError = e.mensaje;
      }
    } catch (e) {
      if (silencioso) {
        _estado = EstadoActualizacion.inicial;
      } else {
        _estado = EstadoActualizacion.error;
        _mensajeError = 'Error al comprobar actualizaciones: $e';
      }
    }

    _notificar();
  }

  /// Descarga el APK remoto, verifica su integridad y lanza el instalador de Android.
  Future<void> descargarEInstalar() async {
    final release = _actualizacionDisponible;
    if (release == null) return;
    if (_estado == EstadoActualizacion.descargando ||
        _estado == EstadoActualizacion.verificandoIntegridad) {
      return;
    }

    // Si ya fue descargado y validado previamente (p. ej. tras otorgar permiso), instalar directo
    if (_archivoApkDescargado != null && await _archivoApkDescargado!.exists()) {
      await reintentarInstalacion();
      return;
    }

    _cancelado = false;
    _estado = EstadoActualizacion.descargando;
    _progreso = 0.0;
    _bytesRecibidos = 0;
    _bytesTotales = release.tamanoBytes;
    _mensajeError = null;
    _requierePermisoInstalacion = false;
    _notificar();

    try {
      final apk = await _servicio.descargarYVerificarApk(
        release,
        cancelado: () => _cancelado,
        onProgreso: (recibidos, totales) {
          _bytesRecibidos = recibidos;
          _bytesTotales = totales;
          _progreso = totales > 0 ? (recibidos / totales).clamp(0.0, 1.0) : 0.0;
          if (!_cancelado && _bytesRecibidos >= _bytesTotales && totales > 0) {
            _estado = EstadoActualizacion.verificandoIntegridad;
          }
          _notificar();
        },
      );

      _archivoApkDescargado = apk;
      _estado = EstadoActualizacion.listoParaInstalar;
      _notificar();

      await _servicio.instalarApk(apk);
    } on ExcepcionActualizacion catch (e) {
      _estado = EstadoActualizacion.error;
      _mensajeError = e.mensaje;
      _requierePermisoInstalacion = e.requierePermisoInstalacion;
      _notificar();
    } catch (e) {
      _estado = EstadoActualizacion.error;
      _mensajeError = 'No se pudo completar la actualización: $e';
      _requierePermisoInstalacion = false;
      _notificar();
    }
  }

  /// Reintenta abrir el instalador usando el APK ya descargado en caché.
  Future<void> reintentarInstalacion() async {
    final apk = _archivoApkDescargado;
    if (apk == null) {
      await descargarEInstalar();
      return;
    }

    _mensajeError = null;
    _requierePermisoInstalacion = false;
    _estado = EstadoActualizacion.listoParaInstalar;
    _notificar();

    try {
      await _servicio.instalarApk(apk);
    } on ExcepcionActualizacion catch (e) {
      _estado = EstadoActualizacion.error;
      _mensajeError = e.mensaje;
      _requierePermisoInstalacion = e.requierePermisoInstalacion;
      _notificar();
    } catch (e) {
      _estado = EstadoActualizacion.error;
      _mensajeError = 'No se pudo abrir el instalador: $e';
      _notificar();
    }
  }

  Future<void> abrirAjustesInstalacion() async {
    await _servicio.abrirAjustesInstalacion();
  }

  void cancelarDescarga() {
    if (_estado == EstadoActualizacion.descargando) {
      _cancelado = true;
      _estado = _actualizacionDisponible != null
          ? EstadoActualizacion.disponible
          : EstadoActualizacion.inicial;
      _progreso = 0.0;
      _notificar();
    }
  }

  void _notificar() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
