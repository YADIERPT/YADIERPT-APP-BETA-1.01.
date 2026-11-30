import 'package:flutter/material.dart';

import '../../Modelos/producto.dart';
import 'imagen_producto_widget.dart';

/// Componente especializado de miniatura de producto (150px por defecto).
/// Delega en [ImagenProductoWidget] para aprovechar la caché síncrona en disco,
/// la memoización de rutas locales y la decodificación acotada anti-OOM.
class MiniaturaProductoWidget extends StatelessWidget {
  final Producto? producto;
  final String? rutaImagen;
  final bool esPlanta;
  final double? width;
  final double? height;
  final BorderRadius? borderRadius;
  final BoxFit fit;
  final int cacheWidth;
  final int cacheHeight;
  final Widget? placeholder;

  const MiniaturaProductoWidget({
    super.key,
    this.producto,
    this.rutaImagen,
    this.esPlanta = true,
    this.width,
    this.height,
    this.borderRadius,
    this.fit = BoxFit.cover,
    this.cacheWidth = 150,
    this.cacheHeight = 150,
    this.placeholder,
  });

  @override
  Widget build(BuildContext context) {
    final rutaOverride = rutaImagen?.trim();
    final List<String>? imagenes =
        (rutaOverride != null && rutaOverride.isNotEmpty)
            ? [rutaOverride]
            : null;

    return ImagenProductoWidget(
      producto: producto,
      imagenes: imagenes,
      productoUuid: producto?.uuid,
      esPlanta: producto?.esPlanta ?? esPlanta,
      width: width,
      height: height,
      borderRadius: borderRadius,
      fit: fit,
      usarMiniatura: true,
      cacheWidth: cacheWidth,
      cacheHeight: cacheHeight,
      placeholder: placeholder,
    );
  }
}
