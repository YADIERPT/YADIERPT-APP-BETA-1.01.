import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../BaseDatos/base_datos.dart';
import 'servicio_conectividad.dart';
import 'servicio_supabase.dart';

/// Resultado del procesamiento y compresión de imagen de catálogo botánico.
class ImagenProcesada {
  final File archivoPrincipal;
  final File archivoMiniatura;
  final String? urlRemotaPrincipal;
  final String? urlRemotaMiniatura;

  ImagenProcesada({
    required this.archivoPrincipal,
    required this.archivoMiniatura,
    this.urlRemotaPrincipal,
    this.urlRemotaMiniatura,
  });
}

/// Servicio encargado del ciclo de vida de imágenes: compresión en dispositivo,
/// almacenamiento en caché local, cola outbox y sincronización con Supabase Storage (Fase 6).
class ServicioAlmacenamientoImagenes {
  static final ServicioAlmacenamientoImagenes instancia =
      ServicioAlmacenamientoImagenes._();
  ServicioAlmacenamientoImagenes._();

  static const String bucketProductos = 'productos';

  Directory? _mockDirectorio;
  Directory? _directorioCacheMemoria;
  SupabaseClient? _mockClient;
  bool _procesandoCola = false;
  int _revisionCache = 0;
  final Map<String, File> _cacheArchivosResueltos = {};

  int obtenerRevisionCache() => _revisionCache;
  final Map<String, bool> _existenciaRutasLocales = {};
  final Map<String, Future<File?>> _descargasEnCurso = {};
  final Queue<({String uuid, String url, bool forzar})> _colaPrecarga = Queue();
  final Set<String> _uuidsEnColaPrecarga = {};
  int _descargasPrecargaActivas = 0;
  static const int _maxPrecargasConcurrentes = 4;

  static String _claveCache(String productoUuid, bool esMiniatura) =>
      '$productoUuid:${esMiniatura ? 'thumb' : 'principal'}';

  /// Retorna `true` si la existencia de [ruta] ya fue confirmada en memoria.
  bool? verificarArchivoLocalEnMemoria(String ruta) =>
      _existenciaRutasLocales[ruta] == true ? true : null;

  /// Verifica de forma asíncrona si [ruta] existe y tiene contenido.
  /// Memoiza confirmaciones positivas para acelerar renderizados repetidos sin
  /// bloquear permanentemente rutas recién escritas.
  Future<bool> verificarArchivoLocal(String ruta) async {
    if (_existenciaRutasLocales[ruta] == true) return true;

    try {
      final file = File(ruta);
      final existe = await file.exists() && await file.length() > 0;
      if (existe) {
        _existenciaRutasLocales[ruta] = true;
      } else {
        _existenciaRutasLocales.remove(ruta);
      }
      return existe;
    } catch (_) {
      _existenciaRutasLocales.remove(ruta);
      return false;
    }
  }

  void _registrarArchivoEnCache(
    String productoUuid,
    bool esMiniatura,
    File archivo, {
    bool invalidarImageCache = false,
  }) {
    if (productoUuid.isNotEmpty) {
      _cacheArchivosResueltos[_claveCache(productoUuid, esMiniatura)] = archivo;
    }
    _existenciaRutasLocales[archivo.path] = true;
    if (invalidarImageCache) {
      _revisionCache++;
      _evictarImageCache(archivo);
    }
  }

  void _evictarImageCache([File? archivo]) {
    try {
      if (archivo != null) {
        FileImage(archivo).evict();
      }
      // ResizeImage (usado por Image.file con cacheWidth) utiliza su propia clave en ImageCache.
      // Limpiar la caché en memoria al reemplazar/eliminar garantiza refresco inmediato.
      PaintingBinding.instance.imageCache.clear();
    } catch (_) {}
  }

  /// Elimina los archivos cacheados e invalidaciones en memoria de un producto.
  Future<void> limpiarImagenLocal(
    String productoUuid, {
    bool eliminarColaPendiente = true,
  }) async {
    if (productoUuid.isEmpty) return;

    for (final esMin in [false, true]) {
      final key = _claveCache(productoUuid, esMin);
      final prev = _cacheArchivosResueltos.remove(key);
      if (prev != null) {
        _existenciaRutasLocales.remove(prev.path);
        _evictarImageCache(prev);
      }
      try {
        final ruta = await obtenerRutaEsperadaLocal(
          productoUuid,
          esMiniatura: esMin,
        );
        _existenciaRutasLocales.remove(ruta);
        final file = File(ruta);
        if (await file.exists()) {
          _evictarImageCache(file);
          await file.delete();
        }
      } catch (_) {}
    }

    _revisionCache++;
    _evictarImageCache();

    if (eliminarColaPendiente) {
      await eliminarDeCola(productoUuid);
    }
  }

  /// Elimina entradas pendientes en `cola_imagenes` para [productoUuid].
  Future<void> eliminarDeCola(String productoUuid) async {
    if (productoUuid.isEmpty) return;
    try {
      final db = await BaseDeDatos.instancia.database;
      await db.delete(
        'cola_imagenes',
        where: 'producto_uuid = ?',
        whereArgs: [productoUuid],
      );
    } catch (_) {}
  }

  @visibleForTesting
  void setMockClient(SupabaseClient? client) {
    _mockClient = client;
  }

  @visibleForTesting
  void setMockDirectorio(Directory? dir) {
    _mockDirectorio = dir;
    _directorioCacheMemoria = dir;
    _cacheArchivosResueltos.clear();
    _existenciaRutasLocales.clear();
  }

  SupabaseClient? get _client => _mockClient ?? ServicioSupabase.instancia.client;

  /// Obtiene o crea el directorio local de almacenamiento en caché para imágenes de plantas
  Future<Directory> obtenerDirectorioImagenesLocal() async {
    if (_mockDirectorio != null) {
      if (!await _mockDirectorio!.exists()) {
        await _mockDirectorio!.create(recursive: true);
      }
      _directorioCacheMemoria = _mockDirectorio;
      return _mockDirectorio!;
    }

    if (_directorioCacheMemoria != null && await _directorioCacheMemoria!.exists()) {
      return _directorioCacheMemoria!;
    }

    Directory baseDir;
    try {
      baseDir = await getApplicationDocumentsDirectory();
    } catch (_) {
      baseDir = Directory.systemTemp;
    }
    final dir = Directory(p.join(baseDir.path, 'imagenes_productos'));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    _directorioCacheMemoria = dir;
    return dir;
  }

  /// Retorna la ruta esperada del archivo en el caché local sin bloquear con llamadas de disco
  Future<String> obtenerRutaEsperadaLocal(
    String productoUuid, {
    bool esMiniatura = false,
  }) async {
    final dir = await obtenerDirectorioImagenesLocal();
    final extension = esMiniatura ? '_thumb.webp' : '_principal.webp';
    return p.join(dir.path, '$productoUuid$extension');
  }

  /// Retorna el archivo en caché de forma síncrona si el directorio base ya está resuelto en memoria
  File? obtenerArchivoCacheSincrono(
    String productoUuid, {
    bool esMiniatura = false,
  }) {
    if (productoUuid.isEmpty) return null;
    final key = _claveCache(productoUuid, esMiniatura);
    final enMemoria = _cacheArchivosResueltos[key];
    if (enMemoria != null) {
      if (_existenciaRutasLocales[enMemoria.path] == true) {
        return enMemoria;
      }
      _cacheArchivosResueltos.remove(key);
    }

    final dir = _mockDirectorio ?? _directorioCacheMemoria;
    if (dir == null) return null;
    final extension = esMiniatura ? '_thumb.webp' : '_principal.webp';
    final archivo = File(p.join(dir.path, '$productoUuid$extension'));
    if (archivo.existsSync() && archivo.lengthSync() > 0) {
      _registrarArchivoEnCache(productoUuid, esMiniatura, archivo);
      return archivo;
    }
    return null;
  }

  /// Retorna el archivo en caché si existe en el sistema de archivos local
  Future<File?> obtenerArchivoCache(
    String productoUuid, {
    bool esMiniatura = false,
  }) async {
    final sincrono = obtenerArchivoCacheSincrono(productoUuid, esMiniatura: esMiniatura);
    if (sincrono != null) return sincrono;
    if (productoUuid.isEmpty) return null;

    final ruta = await obtenerRutaEsperadaLocal(productoUuid, esMiniatura: esMiniatura);
    final archivo = File(ruta);
    if (await archivo.exists() && await archivo.length() > 0) {
      _registrarArchivoEnCache(productoUuid, esMiniatura, archivo);
      return archivo;
    }
    return null;
  }

  /// Comprime una imagen original local produciendo la versión principal (800-1000px)
  /// y una miniatura (300px) en formato WebP.
  /// Cumple estrictamente el Criterio de Aceptación de la Fase 6.
  Future<ImagenProcesada> procesarYGuardarLocal({
    required File archivoOriginal,
    required String productoUuid,
  }) async {
    final dir = await obtenerDirectorioImagenesLocal();
    final rutaPrincipal = p.join(dir.path, '${productoUuid}_principal.webp');
    final rutaMiniatura = p.join(dir.path, '${productoUuid}_thumb.webp');
    final tmpPrincipal = p.join(dir.path, '${productoUuid}_principal.tmp.webp');
    final tmpMiniatura = p.join(dir.path, '${productoUuid}_thumb.tmp.webp');

    final File principal = File(rutaPrincipal);
    final File miniatura = File(rutaMiniatura);

    Future<void> guardarArchivoSeguro(String? generadoPath, File destino) async {
      final File? generado = (generadoPath != null && generadoPath.isNotEmpty)
          ? File(generadoPath)
          : null;
      if (generado != null &&
          await generado.exists() &&
          await generado.length() > 0) {
        if (generado.absolute.path != destino.absolute.path) {
          if (await destino.exists()) {
            await destino.delete();
          }
          await generado.rename(destino.path);
        }
        return;
      }

      if (archivoOriginal.absolute.path != destino.absolute.path) {
        await archivoOriginal.copy(destino.path);
      }
    }

    try {
      // 1. Compresión imagen principal: máx 1000px, 80% calidad, formato WebP
      final resultPrincipal = await FlutterImageCompress.compressAndGetFile(
        archivoOriginal.absolute.path,
        tmpPrincipal,
        minWidth: 1000,
        minHeight: 1000,
        quality: 80,
        format: CompressFormat.webp,
      );

      // 2. Compresión miniatura: máx 300px, 75% calidad, formato WebP
      final resultMiniatura = await FlutterImageCompress.compressAndGetFile(
        archivoOriginal.absolute.path,
        tmpMiniatura,
        minWidth: 300,
        minHeight: 300,
        quality: 75,
        format: CompressFormat.webp,
      );

      await guardarArchivoSeguro(resultPrincipal?.path, principal);
      await guardarArchivoSeguro(resultMiniatura?.path, miniatura);
    } catch (e) {
      debugPrint(
        'Aviso en compresión de imagen ($e). Usando archivo original con copia segura.',
      );
      await guardarArchivoSeguro(null, principal);
      await guardarArchivoSeguro(null, miniatura);
    } finally {
      for (final tmpPath in [tmpPrincipal, tmpMiniatura]) {
        try {
          final tmp = File(tmpPath);
          if (await tmp.exists()) {
            await tmp.delete();
          }
        } catch (_) {}
      }
    }

    _registrarArchivoEnCache(
      productoUuid,
      false,
      principal,
      invalidarImageCache: true,
    );
    _registrarArchivoEnCache(
      productoUuid,
      true,
      miniatura,
      invalidarImageCache: true,
    );

    return ImagenProcesada(
      archivoPrincipal: principal,
      archivoMiniatura: miniatura,
    );
  }

  /// Procesa una imagen nueva para un producto: comprime en local (principal y miniatura),
  /// resguarda en el caché local permanente y encola para subida asíncrona a Supabase Storage (Offline-First).
  /// Normaliza rutas de imagen eliminando espacios y esquemas `file://`.
  static String normalizarRutaLocal(String ruta) {
    final trimmed = ruta.trim();
    if (trimmed.startsWith('file://')) {
      try {
        return Uri.parse(trimmed).toFilePath();
      } catch (_) {
        final sinEsquema = trimmed.replaceFirst(RegExp(r'^file://+'), '');
        if (!Platform.isWindows && !sinEsquema.startsWith('/')) {
          return '/$sinEsquema';
        }
        return sinEsquema;
      }
    }
    return trimmed;
  }

  Future<List<String>> prepararImagenParaProducto({
    required String rutaOriginal,
    required String productoUuid,
    bool dispararSubidaInmediata = false,
  }) async {
    final rutaLimpia = normalizarRutaLocal(rutaOriginal);
    if (rutaLimpia.isEmpty) return [];

    if (rutaLimpia.startsWith('assets/') ||
        rutaLimpia.startsWith('http://') ||
        rutaLimpia.startsWith('https://')) {
      return [rutaLimpia];
    }

    if (rutaLimpia.contains('${productoUuid}_principal.webp')) {
      final rutaThumb =
          await obtenerRutaEsperadaLocal(productoUuid, esMiniatura: true);
      final thumbFile = File(rutaThumb);
      return await thumbFile.exists() && await thumbFile.length() > 0
          ? [rutaLimpia, rutaThumb]
          : [rutaLimpia];
    }

    final file = File(rutaLimpia);
    if (!await file.exists() || await file.length() == 0) {
      return [rutaLimpia];
    }

    try {
      final procesada = await procesarYGuardarLocal(
        archivoOriginal: file,
        productoUuid: productoUuid,
      );
      await encolarSubida(
        productoUuid: productoUuid,
        rutaPrincipal: procesada.archivoPrincipal.path,
        rutaMiniatura: procesada.archivoMiniatura.path,
        dispararSubida: dispararSubidaInmediata,
      );
      return [
        procesada.archivoPrincipal.path,
        procesada.archivoMiniatura.path,
      ];
    } catch (e) {
      debugPrint('Aviso al preparar imagen de producto: $e');
      return [rutaLimpia];
    }
  }

  static String _agregarVersionUrl(String url, String version) {
    if (url.isEmpty) return url;
    final separador = url.contains('?') ? '&' : '?';
    return '$url${separador}v=$version';
  }

  /// Sube la imagen principal y su miniatura a Supabase Storage (Bucket 'productos').
  /// Retorna las URLs públicas generadas con versión anti-caché.
  Future<ImagenProcesada> subirAStorage({
    required File archivoPrincipal,
    required File archivoMiniatura,
    required String productoUuid,
    SupabaseClient? clientOverride,
  }) async {
    final client = clientOverride ?? _client;
    if (client == null) {
      return ImagenProcesada(
        archivoPrincipal: archivoPrincipal,
        archivoMiniatura: archivoMiniatura,
      );
    }

    String? urlPrincipal;
    String? urlMiniatura;

    try {
      final storage = client.storage.from(bucketProductos);
      final version = DateTime.now().millisecondsSinceEpoch.toString();

      final pathPrincipal = '$productoUuid/principal.webp';
      await storage.upload(
        pathPrincipal,
        archivoPrincipal,
        fileOptions: const FileOptions(upsert: true, contentType: 'image/webp'),
      );
      urlPrincipal = _agregarVersionUrl(
        storage.getPublicUrl(pathPrincipal),
        version,
      );

      final pathMiniatura = '$productoUuid/miniatura.webp';
      await storage.upload(
        pathMiniatura,
        archivoMiniatura,
        fileOptions: const FileOptions(upsert: true, contentType: 'image/webp'),
      );
      urlMiniatura = _agregarVersionUrl(
        storage.getPublicUrl(pathMiniatura),
        version,
      );
    } catch (e) {
      debugPrint('Aviso al subir imagen a Supabase Storage: $e. Permanecerá en caché local.');
    }

    return ImagenProcesada(
      archivoPrincipal: archivoPrincipal,
      archivoMiniatura: archivoMiniatura,
      urlRemotaPrincipal: urlPrincipal,
      urlRemotaMiniatura: urlMiniatura,
    );
  }

  /// Encola una imagen en cola_imagenes para subida asíncrona (Offline-First)
  Future<void> encolarSubida({
    required String productoUuid,
    required String rutaPrincipal,
    required String rutaMiniatura,
    bool dispararSubida = false,
  }) async {
    try {
      final db = await BaseDeDatos.instancia.database;
      await db.transaction((txn) async {
        await txn.delete(
          'cola_imagenes',
          where: 'producto_uuid = ?',
          whereArgs: [productoUuid],
        );
        await txn.insert('cola_imagenes', {
          'producto_uuid': productoUuid,
          'ruta_local_principal': rutaPrincipal,
          'ruta_local_miniatura': rutaMiniatura,
          'intentos': 0,
          'created_at': DateTime.now().toUtc().toIso8601String(),
        });
      });
      if (dispararSubida) {
        procesarColaSubida().ignore();
      }
    } catch (e) {
      debugPrint('Aviso al encolar imagen en cola_imagenes: $e');
    }
  }

  /// Procesa los elementos pendientes en la cola outbox de imágenes hacia Supabase Storage.
  Future<int> procesarColaSubida({SupabaseClient? clientOverride}) async {
    if (_procesandoCola) return 0;
    final client = clientOverride ?? _client;
    if (client == null) {
      return 0; // Modo local puro
    }

    final conectado = await ServicioConectividad.instancia.tieneConexion();
    if (!conectado) {
      return 0; // Sin red, conserva en cola
    }

    _procesandoCola = true;
    int subidasExitosas = 0;

    try {
      final db = await BaseDeDatos.instancia.database;
      final pendientes = await db.query(
        'cola_imagenes',
        orderBy: 'created_at ASC',
        limit: 15,
      );

      if (pendientes.isEmpty) return 0;

      for (final item in pendientes) {
        final id = item['id'] as int;
        final productoUuid = item['producto_uuid'] as String;
        final rutaPrincipal = item['ruta_local_principal'] as String;
        final rutaMiniatura = item['ruta_local_miniatura'] as String;
        final intentos = (item['intentos'] as num?)?.toInt() ?? 0;

        final filePrincipal = File(rutaPrincipal);
        final fileMiniatura = File(rutaMiniatura);

        if (!filePrincipal.existsSync() || filePrincipal.lengthSync() == 0) {
          // Si el archivo físico ya no existe en el almacenamiento, retirar de la cola
          await db.delete('cola_imagenes', where: 'id = ?', whereArgs: [id]);
          continue;
        }

        try {
          final procesada = await subirAStorage(
            archivoPrincipal: filePrincipal,
            archivoMiniatura:
                fileMiniatura.existsSync() && fileMiniatura.lengthSync() > 0
                    ? fileMiniatura
                    : filePrincipal,
            productoUuid: productoUuid,
            clientOverride: client,
          );

          if (procesada.urlRemotaPrincipal != null) {
            final urlPrincipal = procesada.urlRemotaPrincipal!;
            final urlMiniatura = procesada.urlRemotaMiniatura ?? urlPrincipal;
            final nowIso = DateTime.now().toUtc().toIso8601String();
            final imagenesStr = urlPrincipal != urlMiniatura
                ? '$urlPrincipal,$urlMiniatura'
                : urlPrincipal;

            // 1. Actualizar URLs remotas en SQLite local para evitar re-subidas y mantener consistencia
            try {
              await db.update(
                'productos',
                {
                  'imagenes': imagenesStr,
                  'updated_at': nowIso,
                  'is_synced': 0,
                  'sync_estado': 'pendiente',
                },
                where: 'uuid = ? AND (deleted_at IS NULL OR deleted_at = \'\')',
                whereArgs: [productoUuid],
              );
            } catch (e) {
              debugPrint('Aviso al actualizar URLs locales del producto: $e');
            }

            // 2. Actualizar URLs remotas en Supabase tabla productos si ya existe en remoto
            try {
              await client.from('productos').update({
                'imagen_url': urlPrincipal,
                'miniatura_url': urlMiniatura,
                'updated_at': nowIso,
              }).eq('uuid', productoUuid);
            } catch (e) {
              debugPrint('Aviso al actualizar URLs remotas del producto: $e');
            }

            // 3. Retirar de la cola outbox
            await db.delete('cola_imagenes', where: 'id = ?', whereArgs: [id]);
            subidasExitosas++;
          } else {
            await db.update(
              'cola_imagenes',
              {
                'intentos': intentos + 1,
                'ultimo_error': 'No se obtuvieron URLs remotas de Storage',
              },
              where: 'id = ?',
              whereArgs: [id],
            );
          }
        } catch (e) {
          await db.update(
            'cola_imagenes',
            {
              'intentos': intentos + 1,
              'ultimo_error': e.toString(),
            },
            where: 'id = ?',
            whereArgs: [id],
          );
        }
      }
    } finally {
      _procesandoCola = false;
    }

    return subidasExitosas;
  }

  /// Encola la descarga en segundo plano de una miniatura remota sin saturar conexiones.
  void encolarPrecargaMiniatura({
    required String uuid,
    required String url,
    bool forzar = false,
  }) {
    if (uuid.isEmpty ||
        (!url.startsWith('http://') && !url.startsWith('https://'))) {
      return;
    }
    if (!forzar && obtenerArchivoCacheSincrono(uuid, esMiniatura: true) != null) {
      return;
    }
    if (!_uuidsEnColaPrecarga.add(uuid)) {
      return;
    }
    _colaPrecarga.add((uuid: uuid, url: url, forzar: forzar));
    _bombearColaPrecarga();
  }

  void _bombearColaPrecarga() {
    while (_descargasPrecargaActivas < _maxPrecargasConcurrentes &&
        _colaPrecarga.isNotEmpty) {
      final item = _colaPrecarga.removeFirst();
      _descargasPrecargaActivas++;
      cachearImagenRemota(
        url: item.url,
        productoUuid: item.uuid,
        esMiniatura: true,
        forzar: item.forzar,
      ).whenComplete(() {
        _descargasPrecargaActivas--;
        _uuidsEnColaPrecarga.remove(item.uuid);
        _bombearColaPrecarga();
      });
    }
  }

  /// Descarga una imagen remota y la resguarda en el almacenamiento local para consultas 100% offline.
  /// Deduplica peticiones simultáneas para el mismo producto y variante.
  Future<File?> cachearImagenRemota({
    required String url,
    required String productoUuid,
    bool esMiniatura = false,
    bool forzar = false,
  }) async {
    if (!url.startsWith('http://') && !url.startsWith('https://')) return null;

    if (!forzar) {
      final existente =
          obtenerArchivoCacheSincrono(productoUuid, esMiniatura: esMiniatura);
      if (existente != null) return existente;
    } else if (productoUuid.isNotEmpty) {
      _cacheArchivosResueltos.remove(_claveCache(productoUuid, esMiniatura));
    }

    final key = _claveCache(productoUuid, esMiniatura);
    final enCurso = _descargasEnCurso[key];
    if (enCurso != null) return enCurso;

    final futuro = _descargarImagenRemotaInterna(
      url: url,
      productoUuid: productoUuid,
      esMiniatura: esMiniatura,
      forzar: forzar,
    );
    _descargasEnCurso[key] = futuro;
    try {
      return await futuro;
    } finally {
      _descargasEnCurso.remove(key);
    }
  }

  Future<File?> _descargarImagenRemotaInterna({
    required String url,
    required String productoUuid,
    required bool esMiniatura,
    bool forzar = false,
  }) async {
    HttpClient? httpClient;
    try {
      final dir = await obtenerDirectorioImagenesLocal();
      final extension = esMiniatura ? '_thumb.webp' : '_principal.webp';
      final archivoDestino = File(p.join(dir.path, '$productoUuid$extension'));

      if (!forzar &&
          await archivoDestino.exists() &&
          await archivoDestino.length() > 0) {
        _registrarArchivoEnCache(productoUuid, esMiniatura, archivoDestino);
        return archivoDestino;
      }

      httpClient = HttpClient()..connectionTimeout = const Duration(seconds: 10);
      final request = await httpClient
          .getUrl(Uri.parse(url))
          .timeout(const Duration(seconds: 10));
      final response = await request.close().timeout(const Duration(seconds: 15));

      if (response.statusCode == 200) {
        final bytes = await consolidateHttpClientResponseBytes(response)
            .timeout(const Duration(seconds: 15));
        if (bytes.isNotEmpty) {
          final archivoTemp = File('${archivoDestino.path}.part');
          await archivoTemp.writeAsBytes(bytes, flush: true);
          if (await archivoDestino.exists()) {
            await archivoDestino.delete();
          }
          await archivoTemp.rename(archivoDestino.path);
          _registrarArchivoEnCache(
            productoUuid,
            esMiniatura,
            archivoDestino,
            invalidarImageCache: forzar,
          );
          return archivoDestino;
        }
      }
    } catch (e) {
      debugPrint('Aviso al cachear imagen remota: $e');
    } finally {
      httpClient?.close(force: true);
    }
    return null;
  }
}
