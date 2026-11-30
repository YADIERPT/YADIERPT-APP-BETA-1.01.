import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../../Modelos/producto.dart';
import '../../Servicios/servicio_almacenamiento_imagenes.dart';
import '../../Tema/app_svg_icons.dart';
import '../../Tema/app_theme.dart';

/// Widget unificado y optimizado (Anti-OOM / 60 FPS) para imágenes de productos.
///
/// Prioridad Offline-First:
/// 1. Activos empaquetados (`assets/`).
/// 2. Caché local permanente en disco (`imagenes_productos/`) resuelta de forma
///    síncrona en memoria sin `FutureBuilder` en cada reconstrucción.
/// 3. URL remota (Supabase Storage) servida una sola vez con `CachedNetworkImage`
///    (caché persistente en disco + decodificación acotada `memCacheWidth`/`memCacheHeight`).
/// 4. Archivo local con existencia memoizada en memoria y decodificación acotada.
/// 5. Fallback limpio a ícono botánico SVG.
class ImagenProductoWidget extends StatefulWidget {
  final Producto? producto;
  final List<String>? imagenes;
  final String? productoUuid;
  final bool esPlanta;
  final double? width;
  final double? height;
  final BorderRadius? borderRadius;
  final BoxFit fit;
  final bool usarMiniatura;
  final Widget? placeholder;
  final int? cacheWidth;
  final int? cacheHeight;

  const ImagenProductoWidget({
    super.key,
    this.producto,
    this.imagenes,
    this.productoUuid,
    this.esPlanta = true,
    this.width,
    this.height,
    this.borderRadius,
    this.fit = BoxFit.cover,
    this.usarMiniatura = true,
    this.placeholder,
    this.cacheWidth,
    this.cacheHeight,
  });

  @override
  State<ImagenProductoWidget> createState() => _ImagenProductoWidgetState();
}

class _ImagenProductoWidgetState extends State<ImagenProductoWidget> {
  File? _archivoLocalResuelto;
  bool _resolviendoLocal = false;
  bool _falloRedIntentado = false;
  bool _archivoLocalFallo = false;
  String _claveActual = '';
  int _revisionResuelta = 0;

  String _normalizarRuta(String ruta) =>
      ServicioAlmacenamientoImagenes.normalizarRutaLocal(ruta);

  String _resolverRutaCandidata() {
    final lista = (widget.imagenes ?? widget.producto?.imagenes ?? const [])
        .map(_normalizarRuta)
        .where((e) => e.isNotEmpty)
        .toList();
    if (lista.isEmpty) return '';
    if (widget.usarMiniatura && lista.length > 1) {
      return lista[1];
    }
    return lista.first;
  }

  String _resolverUuid() => widget.productoUuid ?? widget.producto?.uuid ?? '';

  bool _esUrlRemota(String ruta) =>
      ruta.startsWith('http://') || ruta.startsWith('https://');

  int _calcularDecodePx(double? dimension, int? explicit, int defecto) {
    if (explicit != null && explicit > 0) return explicit;
    if (dimension != null && dimension.isFinite && dimension > 0) {
      return (dimension * 2)
          .round()
          .clamp(96, widget.usarMiniatura ? 320 : 960);
    }
    return defecto;
  }

  @override
  void initState() {
    super.initState();
    _sincronizarResolucion(forzar: true);
  }

  @override
  void didUpdateWidget(covariant ImagenProductoWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sincronizarResolucion();
  }

  void _sincronizarResolucion({bool forzar = false}) {
    final servicio = ServicioAlmacenamientoImagenes.instancia;
    final ruta = _resolverRutaCandidata();
    final uuid = _resolverUuid();
    final revision = servicio.obtenerRevisionCache();
    final nuevaClave = '$uuid|$ruta|${widget.usarMiniatura}|$revision';
    if (!forzar && nuevaClave == _claveActual) return;
    _claveActual = nuevaClave;
    _revisionResuelta = revision;
    _falloRedIntentado = false;
    _archivoLocalFallo = false;

    if (ruta.isEmpty || ruta.startsWith('assets/')) {
      _archivoLocalResuelto = null;
      _resolviendoLocal = false;
      return;
    }

    // 1. Si es ruta local explícita, priorizar confirmación en memoria de esa ruta
    if (!_esUrlRemota(ruta)) {
      final estadoMemo = servicio.verificarArchivoLocalEnMemoria(ruta);
      if (estadoMemo == true) {
        _archivoLocalResuelto = File(ruta);
        _resolviendoLocal = false;
        return;
      }
    }

    // 2. Revisión síncrona en caché de disco/memoria por UUID (para URLs remotas o respaldos)
    if (uuid.isNotEmpty && _esUrlRemota(ruta)) {
      final cacheSincrono = servicio.obtenerArchivoCacheSincrono(
        uuid,
        esMiniatura: widget.usarMiniatura,
      );
      if (cacheSincrono != null) {
        _archivoLocalResuelto = cacheSincrono;
        _resolviendoLocal = false;
        return;
      }
    }

    // 3. Resolución asíncrona única (solo cuando aún no está memoizada)
    _archivoLocalResuelto = null;
    _resolviendoLocal = !_esUrlRemota(ruta);
    _resolverEnSegundoPlano(nuevaClave, ruta, uuid);
  }

  Future<void> _resolverEnSegundoPlano(
    String claveSolicitada,
    String ruta,
    String uuid,
  ) async {
    final servicio = ServicioAlmacenamientoImagenes.instancia;
    File? encontrado;

    // 1. Si es ruta local explícita, verificar directamente en disco
    if (!_esUrlRemota(ruta)) {
      final existe = await servicio.verificarArchivoLocal(ruta);
      if (existe) {
        encontrado = File(ruta);
      }
    }

    // 2. Si aún no se resuelve (URL remota o ruta temporal expirada), intentar desde caché por UUID
    if (encontrado == null && uuid.isNotEmpty) {
      encontrado = await servicio.obtenerArchivoCache(
        uuid,
        esMiniatura: widget.usarMiniatura,
      );
    }

    // 3. Si es URL remota y no está cacheada localmente todavía, precargar miniatura para uso offline
    if (encontrado == null &&
        _esUrlRemota(ruta) &&
        uuid.isNotEmpty &&
        widget.usarMiniatura) {
      servicio.encolarPrecargaMiniatura(uuid: uuid, url: ruta);
    }

    if (!mounted || claveSolicitada != _claveActual) return;

    setState(() {
      _archivoLocalResuelto = encontrado;
      _resolviendoLocal = false;
    });
  }

  Future<void> _intentarRespaldoHttpDirecto(
    String claveSolicitada,
    String url,
    String uuid,
  ) async {
    final servicio = ServicioAlmacenamientoImagenes.instancia;
    File? archivo;
    if (uuid.isNotEmpty) {
      archivo = await servicio.cachearImagenRemota(
        url: url,
        productoUuid: uuid,
        esMiniatura: widget.usarMiniatura,
      );
      if (archivo == null && !widget.usarMiniatura) {
        archivo = await servicio.obtenerArchivoCache(uuid, esMiniatura: true);
      }
    }
    if (!mounted || claveSolicitada != _claveActual || archivo == null) return;
    setState(() {
      _archivoLocalResuelto = archivo;
      _resolviendoLocal = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final ruta = _resolverRutaCandidata();
    final uuid = _resolverUuid();
    final bool planta = widget.producto?.esPlanta ?? widget.esPlanta;
    final int defectoDecode = widget.usarMiniatura ? 300 : 900;
    final int decodeW =
        _calcularDecodePx(widget.width, widget.cacheWidth, defectoDecode);

    if (ruta.isEmpty) {
      return _envolverConBorde(_construirPlaceholder(planta));
    }

    // 1. Activos locales empaquetados (assets/)
    if (ruta.startsWith('assets/')) {
      return _envolverConBorde(
        Image.asset(
          ruta,
          width: widget.width,
          height: widget.height,
          fit: widget.fit,
          cacheWidth: decodeW,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => _construirPlaceholder(planta),
        ),
      );
    }

    // 2. Archivo local o caché en disco ya resuelto (0ms desde disco)
    final archivo = _archivoLocalResuelto;
    if (archivo != null && !_archivoLocalFallo) {
      final claveCapture = _claveActual;
      return _envolverConBorde(
        Image.file(
          archivo,
          key: ValueKey('file_${archivo.path}_$_revisionResuelta'),
          width: widget.width,
          height: widget.height,
          fit: widget.fit,
          cacheWidth: decodeW,
          gaplessPlayback: true,
          errorBuilder: (_, error, _) {
            debugPrint('ImagenProductoWidget: Error decodificando archivo ${archivo.path}: $error');
            if (!_archivoLocalFallo) {
              Future.microtask(() async {
                if (_esUrlRemota(ruta) && uuid.isNotEmpty) {
                  await ServicioAlmacenamientoImagenes.instancia
                      .limpiarImagenLocal(uuid, eliminarColaPendiente: false);
                }
                if (mounted && claveCapture == _claveActual) {
                  setState(() {
                    _archivoLocalFallo = true;
                    _archivoLocalResuelto = null;
                  });
                }
              });
            }
            return _construirPlaceholder(planta);
          },
        ),
      );
    }

    // 3. URL remota de Supabase Storage (CachedNetworkImage + respaldo HttpClient directo)
    if (_esUrlRemota(ruta)) {
      final claveCapture = _claveActual;
      return _envolverConBorde(
        CachedNetworkImage(
          key: ValueKey('net_${ruta}_$_revisionResuelta'),
          imageUrl: ruta,
          width: widget.width,
          height: widget.height,
          fit: widget.fit,
          memCacheWidth: decodeW,
          fadeInDuration: const Duration(milliseconds: 120),
          placeholder: (_, _) => _construirPlaceholder(planta),
          errorWidget: (_, _, error) {
            debugPrint('ImagenProductoWidget: Error cargando URL ($ruta): $error');
            if (!_falloRedIntentado) {
              _falloRedIntentado = true;
              Future.microtask(
                () => _intentarRespaldoHttpDirecto(claveCapture, ruta, uuid),
              );
            }
            return _construirPlaceholder(planta);
          },
        ),
      );
    }

    // 4. Archivo local aún verificándose por primera vez o inexistente
    return _envolverConBorde(
      _construirPlaceholder(planta, cargando: _resolviendoLocal),
    );
  }

  Widget _envolverConBorde(Widget child) {
    if (widget.borderRadius != null) {
      return ClipRRect(
        borderRadius: widget.borderRadius!,
        child: child,
      );
    }
    return child;
  }

  Widget _construirPlaceholder(bool esPlanta, {bool cargando = false}) {
    if (widget.placeholder != null) return widget.placeholder!;

    final double iconSize =
        (widget.width != null && widget.width!.isFinite && widget.width! < 45)
            ? 18.0
            : 28.0;

    return Container(
      width: widget.width,
      height: widget.height,
      color: AppColors.secondarySurface,
      alignment: Alignment.center,
      child: cargando
          ? SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: AppColors.primary.withValues(alpha: 0.7),
              ),
            )
          : SvgIconWidget(
              esPlanta ? AppSvgIcons.planta : AppSvgIcons.articulo,
              size: iconSize,
              color: AppColors.primary,
            ),
    );
  }
}
