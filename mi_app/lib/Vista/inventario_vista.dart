import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'nuevo_lote.dart';
import 'sugerencias_ia_vista.dart';
import 'Widgets/ajuste_stock_sheet.dart';
import 'Widgets/editar_producto_sheet.dart';
import 'Widgets/tarjeta_producto_inventario.dart';
import 'Widgets/resumen_inventario_header.dart';
import '../Controladores/controlador_inventario.dart';
import '../Controladores/controlador_ventas.dart';
import '../Controladores/controlador_autenticacion.dart';
import '../IA/Controladores/controlador_ia_compras.dart';
import '../Modelos/producto.dart';
import '../Servicios/motor_feedback.dart';
import '../Servicios/sync_service.dart';
import '../Servicios/servicio_conectividad.dart';
import '../Tema/app_theme.dart';
import '../Utilidades/debouncer.dart';

class InventarioVista extends StatefulWidget {
  final String? highlightProductId;
  final VoidCallback? onHighlightConsumido;

  const InventarioVista({
    super.key,
    this.highlightProductId,
    this.onHighlightConsumido,
  });

  @override
  State<InventarioVista> createState() => _InventarioVistaState();
}

class _InventarioVistaState extends State<InventarioVista> {
  String _busqueda = '';
  String _filtroActivo = 'todos'; // 'todos', 'plantas', 'articulos', 'critico'
  bool _verDeshabilitados = false;
  final TextEditingController _busquedaController = TextEditingController();
  final Debouncer _busquedaDebouncer =
      Debouncer(delay: const Duration(milliseconds: 300));
  final ScrollController _scrollController = ScrollController();
  final Map<String, GlobalKey> _cardKeys = {};
  bool _autoScrollEjecutado = false;

  // 1. Variable mutable dentro del State para controlar el ID a resaltar
  String? highlightProductId;

  @override
  void initState() {
    super.initState();
    final cInv = context.read<ControladorInventario>();
    highlightProductId = widget.highlightProductId ?? cInv.highlightProductId;
    _cargarInventario().then((_) {
      if (highlightProductId != null && mounted) {
        _iniciarAutoScrollHaciaProducto(highlightProductId!);
      }
    });
  }

  @override
  void didUpdateWidget(covariant InventarioVista oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.highlightProductId != null &&
        widget.highlightProductId != highlightProductId) {
      setHighlightProductId(widget.highlightProductId);
    }
  }

  /// 1. Asigna forzosamente el highlightProductId en el State y fuerza una reconstrucción inmediata
  void setHighlightProductId(String? id) {
    if (!mounted) return;
    setState(() {
      highlightProductId = id;
      _autoScrollEjecutado = false;
    });
    if (id != null) {
      _iniciarAutoScrollHaciaProducto(id);
    }
  }

  /// 2. Limpieza que ocurre ÚNICAMENTE cuando TweenAnimationBuilder confirma onEnd
  void _limpiarHighlight() {
    if (mounted && (highlightProductId != null || context.read<ControladorInventario>().highlightProductId != null)) {
      setState(() {
        highlightProductId = null;
        _autoScrollEjecutado = false;
      });
      context.read<ControladorInventario>().limpiarHighlightProductId();
      widget.onHighlightConsumido?.call();
    }
  }

  @override
  void dispose() {
    _busquedaDebouncer.dispose();
    _busquedaController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  /// Auto-Scroll suave y nativo hacia la tarjeta del producto usando GlobalKey y Scrollable.ensureVisible
  void _iniciarAutoScrollHaciaProducto(String prodId) {
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      await Future.delayed(const Duration(milliseconds: 150));
      if (!mounted) return;

      final key = _cardKeys[prodId];
      if (key?.currentContext != null) {
        Scrollable.ensureVisible(
          key!.currentContext!,
          duration: const Duration(milliseconds: 500),
          alignment: 0.5,
          curve: Curves.easeInOutCubic,
        );
      }
    });
  }

  /// Efecto Debounce de 300 ms: cancela temporizadores previos y solo filtra
  /// el catálogo cuando el usuario detiene la escritura durante 300 ms.
  void _onBusquedaChanged(String val) {
    _busquedaDebouncer.run(() {
      if (mounted) {
        setState(() {
          _busqueda = val.trim();
        });
      }
    });
  }

  void _limpiarBusqueda() {
    _busquedaDebouncer.cancel();
    _busquedaController.clear();
    setState(() {
      _busqueda = '';
    });
  }

  Future<void> _cargarInventario() async {
    final rolActual = context.read<ControladorAutenticacion>().usuarioActual?.rol;
    final bool esDueno = rolActual?.esDuena ?? false;
    final soloActivos = !(esDueno && _verDeshabilitados);
    await context.read<ControladorInventario>().cargarProductos(soloActivos: soloActivos);
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _handleRefresh() async {
    final cAuth = context.read<ControladorAutenticacion>();
    final cInv = context.read<ControladorInventario>();
    final cIA = context.read<ControladorIACompras>();
    final cVentas = context.read<ControladorVentas>();

    // 1. Ejecutar secuencia completa de sincronización con la nube (Imágenes -> Push -> Pull)
    final syncService = SyncService.instancia;
    final resImages = await syncService.syncImages();
    final resPush = await syncService.pushLocalChanges();
    final resPull = await syncService.pullCloudChanges();

    debugPrint('Inventario [_handleRefresh]: resPush.exitoso=${resPush.exitoso} (error: ${resPush.error})');
    debugPrint('Inventario [_handleRefresh]: resImages.exitoso=${resImages.exitoso} (error: ${resImages.error})');
    debugPrint('Inventario [_handleRefresh]: resPull.exitoso=${resPull.exitoso} (error: ${resPull.error})');

    // 2. Recargar catálogo y modelos locales en memoria
    final rolActual = cAuth.usuarioActual?.rol;
    final bool esDueno = rolActual?.esDuena ?? false;
    final soloActivos = !(esDueno && _verDeshabilitados);
    await cInv.cargarProductos(soloActivos: soloActivos);
    await cIA.inicializar(cVentas.ventas);
    await Future.delayed(const Duration(milliseconds: 300));

    if (!mounted) return;
    setState(() {});

      // 3. Feedback Visual mediante SnackBar
      final bool exito = resPush.exitoso && resImages.exitoso && resPull.exitoso;
      ScaffoldMessenger.of(context).hideCurrentSnackBar();

      if (exito) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Row(
              children: [
                Icon(Icons.check_circle_outline_rounded, color: Colors.white, size: 20),
                SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Sincronización completada',
                    style: TextStyle(fontWeight: FontWeight.w500),
                  ),
                ),
              ],
            ),
            backgroundColor: const Color(0xFF2E7D32),
            behavior: SnackBarBehavior.floating,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            duration: const Duration(seconds: 3),
          ),
        );
      } else {
        final bool hayConexion = await ServicioConectividad.instancia.tieneConexion();
        if (!mounted) return;
        if (!hayConexion) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: const Row(
                children: [
                  Icon(Icons.cloud_off_rounded, color: Colors.white, size: 20),
                  SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Trabajando sin conexión (Offline)',
                      style: TextStyle(fontWeight: FontWeight.w500),
                    ),
                  ),
                ],
              ),
              backgroundColor: const Color(0xFFEF6C00),
              behavior: SnackBarBehavior.floating,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              duration: const Duration(seconds: 3),
            ),
          );
        } else {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: const Row(
                children: [
                  Icon(Icons.sync_problem_rounded, color: Colors.white, size: 20),
                  SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Sincronización pendiente: cambios guardados en el dispositivo',
                      style: TextStyle(fontWeight: FontWeight.w500),
                    ),
                  ),
                ],
              ),
              backgroundColor: const Color(0xFF0288D1),
              behavior: SnackBarBehavior.floating,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              duration: const Duration(seconds: 3),
            ),
          );
        }
      }
  }

  void _cambiarFiltro(String filtro) {
    setState(() {
      if (_filtroActivo == filtro) {
        _filtroActivo = 'todos';
      } else {
        _filtroActivo = filtro;
      }
    });
  }

  void _mostrarToast(String mensaje) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Row(
          children: [
            const Icon(Icons.check_circle, color: Colors.white),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                mensaje,
                style: const TextStyle(color: Colors.white),
              ),
            ),
          ],
        ),
        backgroundColor: AppColors.primary,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      ),
    );
  }

  void _abrirEditarProducto(Producto producto) {
    final rolActual = context.read<ControladorAutenticacion>().usuarioActual?.rol;
    if (rolActual != null && !rolActual.puedeModificarInventario) {
      _mostrarToast('Acceso restringido: no tienes permisos de edición');
      return;
    }
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) => EditarProductoSheet(
        producto: producto,
        controladorInventario: context.read<ControladorInventario>(),
        rolActual: rolActual,
        onDeshabilitar: () => _abrirDeshabilitarProducto(producto),
        onEliminarDefinitivamente: (rolActual?.puedeEliminarDefinitivamente ?? false)
            ? () => _abrirEliminarDefinitivamente(producto)
            : null,
        onActualizado: () {
          _cargarInventario();
          _mostrarToast('Producto actualizado correctamente');
        },
      ),
    );
  }

  void _abrirAjuste(Producto producto) {
    final rolActual = context.read<ControladorAutenticacion>().usuarioActual?.rol;
    if (rolActual != null && !rolActual.puedeModificarInventario) {
      _mostrarToast('Acceso restringido: no puedes realizar ajustes de existencias');
      return;
    }
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) => AjusteStockSheet(
        producto: producto,
        controladorInventario: context.read<ControladorInventario>(),
        onActualizado: () {
          _cargarInventario();
          _mostrarToast('Existencias y umbral actualizados');
        },
      ),
    );
  }

  void _abrirSugerenciasIA() {
    MotorFeedback.dobleVibracion();
    MotorFeedback.reproducirAiBoot();
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (ctx) => SugerenciasIAVista(
          controladorIA: context.read<ControladorIACompras>(),
          controladorInventario: context.read<ControladorInventario>(),
          controladorVentas: context.read<ControladorVentas>(),
        ),
      ),
    ).then((_) {
      _cargarInventario();
    });
  }

  void _abrirDeshabilitarProducto(Producto producto) {
    showDialog(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        backgroundColor: AppColors.card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text(
          'Deshabilitar Producto',
          style: TextStyle(
            color: AppColors.textPrimary,
            fontWeight: FontWeight.bold,
          ),
        ),
        content: Text(
          '¿Deseas deshabilitar "${producto.nombre}"? El producto se ocultará del Punto de Venta y no podrá venderse.',
          style: TextStyle(color: AppColors.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx),
            child: Text(
              'Cancelar',
              style: TextStyle(color: AppColors.textSecondary),
            ),
          ),
          ElevatedButton(
            onPressed: () async {
              try {
                await context.read<ControladorInventario>().deshabilitarProducto(producto.id);
                await _cargarInventario();
                if (dialogCtx.mounted) Navigator.pop(dialogCtx);
                if (mounted) _mostrarToast('Producto deshabilitado correctamente');
              } catch (e) {
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text('Error: $e'), backgroundColor: AppColors.error),
                  );
                }
              }
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.amber,
              foregroundColor: Colors.white,
            ),
            child: const Text('Deshabilitar'),
          ),
        ],
      ),
    );
  }

  Future<void> _restaurarProducto(Producto producto) async {
    final rolActual = context.read<ControladorAutenticacion>().usuarioActual?.rol;
    if (rolActual != null && !rolActual.esDuena) {
      _mostrarToast('Acceso denegado: Solo el dueño puede restaurar productos');
      return;
    }
    try {
      await context.read<ControladorInventario>().restaurarProducto(producto.id);
      await _cargarInventario();
      if (mounted) _mostrarToast('Producto "${producto.nombre}" restaurado al catálogo activo');
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error al restaurar: $e'), backgroundColor: AppColors.error),
        );
      }
    }
  }

  void _abrirEliminarDefinitivamente(Producto producto) {
    final rolActual = context.read<ControladorAutenticacion>().usuarioActual?.rol;
    if (rolActual != null && !rolActual.esDuena) {
      _mostrarToast('Acceso denegado: Solo el dueño puede eliminar definitivamente');
      return;
    }
    showDialog(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        backgroundColor: AppColors.card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: AppColors.error, size: 24),
            const SizedBox(width: 8),
            Text(
              'Eliminar Definitivamente',
              style: TextStyle(
                color: AppColors.textPrimary,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
        content: Text(
          '¿Estás seguro de que deseas eliminar permanentemente "${producto.nombre}" de la base de datos SQLite? Esta acción es irreversible.',
          style: TextStyle(color: AppColors.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx),
            child: Text(
              'Cancelar',
              style: TextStyle(color: AppColors.textSecondary),
            ),
          ),
          ElevatedButton(
            onPressed: () async {
              try {
                await context.read<ControladorInventario>().eliminarProductoDefinitivamente(producto.id);
                await _cargarInventario();
                if (dialogCtx.mounted) Navigator.pop(dialogCtx);
                if (mounted) _mostrarToast('Producto eliminado definitivamente');
              } catch (e) {
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text('Error: $e'), backgroundColor: AppColors.error),
                  );
                }
              }
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.error,
              foregroundColor: Colors.white,
            ),
            child: const Text('Eliminar Definitivamente'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool isLandscape =
        MediaQuery.of(context).orientation == Orientation.landscape;

    final cInv = context.watch<ControladorInventario>();
    final cAuth = context.watch<ControladorAutenticacion>();
    final cIA = context.watch<ControladorIACompras>();

    return AnimatedBuilder(
      animation: ThemeManager.instance,
      builder: (context, _) {
        return Selector<ControladorInventario, List<Producto>>(
          selector: (context, cInv) =>
              cInv.productos.map((p) => p.copyWith()).toList(),
          shouldRebuild: (previous, next) {
            if (previous.length != next.length) return true;
            return !listEquals(previous, next);
          },
          builder: (context, productosInventario, _) {
            // 3. Validación de integridad al inicio del renderizado del catálogo:
            // Si el ID ya no existe en la base de datos o en la lista actual de productos,
            // limpia la variable inmediatamente para evitar errores nulos o auto-scrolls fantasma.
            final String? idObjetivo =
                cInv.highlightProductId ?? highlightProductId;
            if (idObjetivo != null &&
                !productosInventario.any((p) => p.id == idObjetivo)) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                _limpiarHighlight();
              });
              highlightProductId = null;
            } else if (idObjetivo != null && idObjetivo != highlightProductId) {
              highlightProductId = idObjetivo;
              _autoScrollEjecutado = false;
            }

            // Si el producto a resaltar está oculto por filtros activos, reseteamos a 'todos'
            if (highlightProductId != null && _filtroActivo != 'todos') {
              final prodResaltar = productosInventario
                  .where((p) => p.id == highlightProductId)
                  .firstOrNull;
              if (prodResaltar != null) {
                if (_filtroActivo == 'critico' && !prodResaltar.esStockCritico) {
                  _filtroActivo = 'todos';
                } else if (_filtroActivo == 'plantas' && !prodResaltar.esPlanta) {
                  _filtroActivo = 'todos';
                } else if (_filtroActivo == 'articulos' && !prodResaltar.esArticulo) {
                  _filtroActivo = 'todos';
                }
              }
            }

            List<Producto> productos = _busqueda.isEmpty
                ? List.of(productosInventario)
                : productosInventario
                    .where((p) => p.coincideConBusqueda(_busqueda))
                    .toList();

            int totalPlantas = 0;
            int stockCritico = 0;
            int totalArticulos = 0;
            for (final p in productosInventario) {
              if (p.esPlanta) totalPlantas++;
              if (p.esArticulo) totalArticulos++;
              if (p.esStockCritico) stockCritico++;
            }

            // Aplicar filtro de los 3 botones superiores
            if (_filtroActivo == 'critico') {
              productos = productos.where((p) => p.esStockCritico).toList();
            } else if (_filtroActivo == 'plantas') {
              productos = productos.where((p) => p.esPlanta).toList();
            } else if (_filtroActivo == 'articulos') {
              productos = productos.where((p) => p.esArticulo).toList();
            }

            // Regla de ordenamiento jerárquico UX:
            // 1. Prioridad 1: Productos con existencias disponibles (cantidad > 0) arriba
            // 2. Prioridad 2: Productos agotados (cantidad == 0) abajo
            // 3. Prioridad secundaria: Orden alfabético por nombre dentro de cada segmento
            ControladorInventario.ordenarProductosJerarquico(productos);

            if (highlightProductId != null && !_autoScrollEjecutado) {
              _autoScrollEjecutado = true;
              _iniciarAutoScrollHaciaProducto(highlightProductId!);
            }

            String tituloLista =
                'Catálogo · Todos los Productos (${productos.length})';
            if (_filtroActivo == 'critico') {
              tituloLista = 'Catálogo · Stock Crítico ($stockCritico)';
            } else if (_filtroActivo == 'plantas') {
              tituloLista = 'Catálogo · Plantas ($totalPlantas)';
            } else if (_filtroActivo == 'articulos') {
              tituloLista = 'Catálogo · Artículos ($totalArticulos)';
            }

            final rolActual = cAuth.usuarioActual?.rol;
            final bool puedeModificar =
                rolActual?.puedeModificarInventario ?? true;
            // Si está embebido en InicioVista, InicioVista ya provee el FAB central para evitar FABs duplicados;
            // si InventarioVista se monta de forma independiente, provee su propio FAB para Dueño y Empleado.
            final bool sinScaffoldPadre = Scaffold.maybeOf(context) == null;

            return Scaffold(
          resizeToAvoidBottomInset: false,
          backgroundColor: AppColors.surface,
          floatingActionButton: (sinScaffoldPadre && puedeModificar)
              ? FloatingActionButton(
                  key: const ValueKey('fab_inventario_standalone'),
                  heroTag: 'fab_inventario_standalone',
                  tooltip: 'Crear Nuevo Producto',
                  onPressed: () {
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (ctx) => NuevoLoteVista(
                          controladorInventario: context.read<ControladorInventario>(),
                        ),
                      ),
                    ).then((_) => _cargarInventario());
                  },
                  backgroundColor: AppColors.secondary,
                  foregroundColor: AppColors.onSecondary,
                  elevation: 3,
                  shape: const CircleBorder(),
                  child: const Icon(Icons.add, size: 28),
                )
              : null,
          body: SafeArea(
            left: false,
            right: false,
            top: true,
            bottom: true,
            child: RefreshIndicator(
              color: AppColors.primary,
              backgroundColor: AppColors.card,
              strokeWidth: 2.5,
              displacement: 40.0,
              onRefresh: _handleRefresh,
              child: SingleChildScrollView(
                controller: _scrollController,
                physics: const AlwaysScrollableScrollPhysics(
                  parent: BouncingScrollPhysics(),
                ),
                padding: const EdgeInsets.only(bottom: 110),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: EdgeInsets.fromLTRB(16, isLandscape ? 4 : 12, 16, 0),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // 1. Buscador con Debounce de 300 ms y aislamiento RepaintBoundary
                          RepaintBoundary(
                            child: TextField(
                              controller: _busquedaController,
                              onChanged: _onBusquedaChanged,
                              style: TextStyle(color: AppColors.textPrimary, fontSize: 14),
                              decoration: InputDecoration(
                                hintText: 'Buscar planta o artículo...',
                                hintStyle:
                                    TextStyle(color: AppColors.textSecondary, fontSize: 14),
                                prefixIcon: Icon(
                                  Icons.search,
                                  color: AppColors.textSecondary,
                                  size: 20,
                                ),
                                suffixIcon: _busqueda.isNotEmpty || _busquedaController.text.isNotEmpty
                                    ? IconButton(
                                        icon: Icon(Icons.clear,
                                            color: AppColors.textSecondary, size: 18),
                                        onPressed: _limpiarBusqueda,
                                      )
                                    : null,
                                filled: true,
                                fillColor: AppColors.secondarySurface,
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(12),
                                  borderSide: BorderSide.none,
                                ),
                                contentPadding: EdgeInsets.symmetric(
                                  vertical: isLandscape ? 6 : 12,
                                  horizontal: 14,
                                ),
                              ),
                            ),
                          ),
                          SizedBox(height: isLandscape ? 4 : 12),

                          // 2. Resumen Inventario & Filtros (Plantas, Stock Crítico, Artículos)
                          RepaintBoundary(
                            child: ResumenInventarioHeader(
                              totalPlantas: totalPlantas,
                              stockCritico: stockCritico,
                              totalSkus: totalArticulos,
                              filtroActivo: _filtroActivo,
                              onFiltroSeleccionado: _cambiarFiltro,
                              controladorIA: cIA,
                              onVerSugerencias: _abrirSugerenciasIA,
                            ),
                          ),
                          SizedBox(height: isLandscape ? 4 : 16),

                          // 2.5. Escudo del Catálogo: Switch para ver productos deshabilitados (Solo Dueño)
                          if (rolActual != null && (rolActual.esDuena || rolActual.esDueno)) ...[
                            Container(
                              margin: EdgeInsets.only(bottom: isLandscape ? 4 : 12),
                              padding: EdgeInsets.symmetric(horizontal: 14, vertical: isLandscape ? 2 : 4),
                              decoration: BoxDecoration(
                                color: _verDeshabilitados
                                    ? AppColors.subtleAmber
                                    : AppColors.secondarySurface,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: _verDeshabilitados
                                      ? AppColors.amber
                                      : AppColors.border,
                                  width: 1,
                                ),
                              ),
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                children: [
                                  Row(
                                    children: [
                                      Icon(
                                        _verDeshabilitados
                                            ? Icons.visibility_off
                                            : Icons.visibility_outlined,
                                        size: 18,
                                        color: _verDeshabilitados
                                            ? AppColors.amber
                                            : AppColors.textSecondary,
                                      ),
                                      const SizedBox(width: 10),
                                      Text(
                                        'Ver productos deshabilitados',
                                        style: TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.bold,
                                          color: _verDeshabilitados
                                              ? AppColors.amber
                                              : AppColors.textPrimary,
                                        ),
                                      ),
                                    ],
                                  ),
                                  Switch(
                                    value: _verDeshabilitados,
                                    activeColor: AppColors.amber,
                                    onChanged: (val) async {
                                      MotorFeedback.vibracionLigera();
                                      setState(() => _verDeshabilitados = val);
                                      await context.read<ControladorInventario>().cargarProductos(
                                        soloActivos: !val,
                                      );
                                    },
                                  ),
                                ],
                              ),
                            ),
                          ],

                          // 3. Encabezado de la lista con indicador de filtro
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(
                                tituloLista,
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.bold,
                                  color: AppColors.textPrimary,
                                ),
                              ),
                              if (_filtroActivo != 'todos')
                                GestureDetector(
                                  onTap: () => _cambiarFiltro('todos'),
                                  child: Text(
                                    'Ver todos',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.bold,
                                      color: AppColors.primary,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          SizedBox(height: isLandscape ? 4 : 8),
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),

                    // 4. Catálogo de productos con ListView unificado
                    if (productos.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 16, vertical: 12),
                        child: Container(
                          padding: const EdgeInsets.all(24),
                          decoration: BoxDecoration(
                            color: AppColors.card,
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(
                                color: AppColors.border, width: 1),
                          ),
                          child: Center(
                            child: Text(
                              'No se encontraron productos para el filtro seleccionado.',
                              style: TextStyle(
                                color: AppColors.textSecondary,
                                fontSize: 13,
                              ),
                            ),
                          ),
                        ),
                      )
                    else
                      ListView.builder(
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        itemCount: productos.length,
                        itemBuilder: (context, index) {
                          final prod = productos[index];
                          final cardKey = _cardKeys.putIfAbsent(
                              prod.id, () => GlobalKey());
                          return Padding(
                            key: cardKey,
                            padding: const EdgeInsets.only(bottom: 12),
                            child: Center(
                              child: ConstrainedBox(
                                constraints:
                                    const BoxConstraints(maxWidth: 800),
                                child: TarjetaProductoInventario(
                                  prod: prod,
                                  rolActual: rolActual,
                                  puedeModificar: puedeModificar,
                                  resaltado:
                                      prod.id == highlightProductId,
                                  highlightProductId: highlightProductId,
                                  onResplandorTerminado: () {
                                    // 2. Limpieza que ocurre ÚNICAMENTE cuando TweenAnimationBuilder
                                    // en su callback onEnd confirma que el brillo ha concluido
                                    _limpiarHighlight();
                                  },
                                  onEditar: () =>
                                      _abrirEditarProducto(prod),
                                  onAjustar: () => _abrirAjuste(prod),
                                  onBorrar: () =>
                                      _abrirDeshabilitarProducto(prod),
                                  onDeshabilitar: () =>
                                      _abrirDeshabilitarProducto(prod),
                                  onRestaurar: () =>
                                      _restaurarProducto(prod),
                                  onEliminarDefinitivamente: () =>
                                      _abrirEliminarDefinitivamente(
                                          prod),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  },
);
  }
}
