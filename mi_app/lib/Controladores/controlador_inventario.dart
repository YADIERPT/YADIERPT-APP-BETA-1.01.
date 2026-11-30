import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import '../Modelos/producto.dart';
import '../Modelos/movimiento_inventario.dart';
import '../BaseDatos/base_datos.dart';
import '../Servicios/servicio_almacenamiento_imagenes.dart';
import '../Servicios/sync_service.dart';

/// Controlador reactivo de inventario para Planteapp.
///
/// Gestiona el catálogo de plantas y artículos botánicos, notificando a todos
/// los observadores (`ChangeNotifier`) ante cualquier alta, baja o ajuste de existencias.
class ControladorInventario extends ChangeNotifier {
  List<Producto> _productos = [];
  bool _filtroSoloActivos = true;
  bool _modoPruebas = false;
  String? _highlightProductId;

  List<Producto> get productos => _productos;

  /// ID del producto actualmente enfocado para auto-scroll y resplandor.
  String? get highlightProductId => _highlightProductId;

  /// Asigna el ID del producto que debe ser enfocado con auto-scroll y resplandor en InventarioVista.
  /// Fuerza una reconstrucción de la vista INMEDIATAMENTE mediante `notifyListeners()`.
  void asignarHighlightProductId(String? id) {
    _highlightProductId = id;
    notifyListeners();
  }

  /// Limpia la selección del producto enfocado una vez que el resplandor visual ha concluido exitosamente
  /// o si el producto ya no existe en el catálogo.
  void limpiarHighlightProductId() {
    if (_highlightProductId != null) {
      _highlightProductId = null;
      notifyListeners();
    }
  }

  /// Ordena una lista de productos con criterio jerárquico UX:
  /// - Prioridad 1 (Arriba): Productos con existencias (`cantidadEnInventario > 0`).
  /// - Prioridad 2 (Abajo): Productos agotados (`cantidadEnInventario == 0`).
  /// - Prioridad secundaria: Orden alfabético por nombre dentro de cada grupo.
  static void ordenarProductosJerarquico(List<Producto> lista) {
    lista.sort((a, b) {
      final bool aTieneStock = a.cantidadEnInventario > 0;
      final bool bTieneStock = b.cantidadEnInventario > 0;

      // 1. Prioridad por existencias: los disponibles se sitúan antes que los agotados
      if (aTieneStock && !bTieneStock) return -1;
      if (!aTieneStock && bTieneStock) return 1;

      // 2. Prioridad secundaria: Orden alfabético por nombre (case-insensitive)
      return a.nombre.toLowerCase().compareTo(b.nombre.toLowerCase());
    });
  }

  /// Inyecta productos en memoria exclusivamente para pruebas unitarias y de widgets,
  /// evitando operaciones asíncronas sobre SQLite y bloqueos de temporizadores.
  @visibleForTesting
  void establecerProductosParaPruebas(List<Producto> nuevos) {
    _modoPruebas = true;
    _productos = List.of(nuevos);
    ordenarProductosJerarquico(_productos);
    notifyListeners();
  }

  /// Indica si el catálogo actualmente cargado corresponde a productos activos (`true`)
  /// o a productos ocultos / deshabilitados (`false`).
  bool get filtroSoloActivos => _filtroSoloActivos;

  /// Recarga el inventario de productos desde SQLite con soporte de filtro de estado,
  /// paginación y auto-recuperación de esquema.
  ///
  /// Parámetros:
  /// - [soloActivos]: `true` por defecto para mostrar únicamente productos operativos (`activo = 1`).
  ///   Si se especifica `false`, consulta y carga exclusivamente los productos deshabilitados (`activo = 0`),
  ///   permitiendo al dueño auditar artículos ocultos para restaurarlos o eliminarlos definitivamente.
  /// - [limite] y [offset]: Soporte opcional de paginación de registros.
  Future<void> cargarProductos({
    bool soloActivos = true,
    int? limite,
    int offset = 0,
  }) async {
    _filtroSoloActivos = soloActivos;
    if (_modoPruebas) return;
    final db = await BaseDeDatos.instancia.database;
    try {
      await db.execute(
        'ALTER TABLE productos ADD COLUMN activo INTEGER NOT NULL DEFAULT 1',
      );
    } catch (_) {
      // La columna ya existe o ya fue migrada
    }
    final mapas = await db.query(
      'productos',
      where: 'activo = ? AND deleted_at IS NULL',
      whereArgs: [soloActivos ? 1 : 0],
      orderBy:
          'CASE WHEN cantidadEnInventario > 0 THEN 0 ELSE 1 END, nombre COLLATE NOCASE ASC',
      limit: limite,
      offset: offset > 0 ? offset : null,
    );
    _productos = mapas.map((mapa) => Producto.fromMap(mapa)).toList();
    ordenarProductosJerarquico(_productos);
    notifyListeners();
  }

  /// Alias de compatibilidad semántica para recargar el inventario
  Future<void> cargarInventario() async {
    await cargarProductos();
  }

  /// Agrega un nuevo producto persistiendo de forma robusta e inmediata en SQLite
  /// y notificando a los listeners para actualización instantánea de la UI.
  Future<void> agregarProducto(Producto nuevoProducto) async {
    if (_productos.any((p) => p.id == nuevoProducto.id)) {
      throw Exception('El producto con este ID ya existe.');
    }

    try {
      final db = await BaseDeDatos.instancia.database;

      // Sanitización ultra-defensiva para asegurar campos no nulos y requeridos
      final String uuidValido = (nuevoProducto.uuid.isNotEmpty)
          ? nuevoProducto.uuid
          : const Uuid().v4();
      nuevoProducto.uuid = uuidValido;
      nuevoProducto.activo = true;
      nuevoProducto.isSynced = false;
      nuevoProducto.syncEstado = 'pendiente';

      final mapaProducto = nuevoProducto.toMap();
      mapaProducto['uuid'] = uuidValido;
      mapaProducto['precioVenta'] = nuevoProducto.precioVenta;
      mapaProducto['costo'] = nuevoProducto.costo;
      mapaProducto['cantidadEnInventario'] = nuevoProducto.cantidadEnInventario;
      mapaProducto['activo'] = 1;
      mapaProducto['is_synced'] = 0;
      mapaProducto['sync_estado'] = 'pendiente';

      final coincidentes = await db.query(
        'productos',
        where: 'id = ? OR uuid = ?',
        whereArgs: [nuevoProducto.id, uuidValido],
      );

      await db.transaction((txn) async {
        if (coincidentes.isNotEmpty) {
          await txn.update(
            'productos',
            mapaProducto,
            where: 'id = ? OR uuid = ?',
            whereArgs: [nuevoProducto.id, uuidValido],
          );
        } else {
          await txn.insert('productos', mapaProducto);
          if (nuevoProducto.cantidadEnInventario > 0) {
            final mov = MovimientoInventario(
              productoUuid: uuidValido,
              tipo: TipoMovimientoInventario.ajuste,
              cantidad: nuevoProducto.cantidadEnInventario,
              motivo: 'Inventario inicial',
            );
            await txn.insert('movimientos_inventario', mov.toMap());
          }
        }
      });

      // Actualizar estado en memoria inmediatamente
      _productos.removeWhere((p) => p.id == nuevoProducto.id || p.uuid == uuidValido);
      _productos.add(nuevoProducto);
      ordenarProductosJerarquico(_productos);
      notifyListeners();

      // Disparar sincronización en segundo plano: subir imágenes primero y luego datos
      SyncService.instancia.pushConImagenes().ignore();
    } catch (e, stack) {
      debugPrint('ControladorInventario.agregarProducto: Error crítico al guardar en SQLite: $e\n$stack');
      _productos.removeWhere((p) => p.id == nuevoProducto.id);
      notifyListeners();
      rethrow;
    }
  }

  /// Deshabilita un producto (Soft Delete) ejecutando `UPDATE productos SET activo = 0 WHERE id = ?`.
  ///
  /// Disponible para ambos roles ('empleado' y 'dueño').
  /// Permite ocultar un producto registrado por equivocación sin romper la integridad referencial
  /// en SQLite ni causar errores `FOREIGN KEY constraint failed (code 787)` con ventas históricas.
  Future<void> deshabilitarProducto(dynamic id) async {
    final db = await BaseDeDatos.instancia.database;
    final idParam = id.toString();
    final nowIso = DateTime.now().toUtc().toIso8601String();
    await db.update(
      'productos',
      {
        'activo': 0,
        'is_synced': 0,
        'sync_estado': 'pendiente',
        'updated_at': nowIso,
      },
      where: 'id = ?',
      whereArgs: [idParam],
    );

    // Actualización reactiva en memoria
    final prod = _productos.where((p) => p.id == idParam).firstOrNull;
    if (prod != null) {
      prod.activo = false;
      // Si la vista actual muestra solo productos activos, retirarlo de la lista visible
      if (_filtroSoloActivos) {
        _productos.removeWhere((p) => p.id == idParam);
      }
    }
    notifyListeners();
    SyncService.instancia.pushLocalChanges().ignore();
  }

  /// Restaura un producto deshabilitado ejecutando `UPDATE productos SET activo = 1 WHERE id = ?`.
  ///
  /// Acción reservada para el rol 'dueño'.
  /// Reactiva el producto para que vuelva a estar disponible en el Punto de Venta (POS) y catálogo.
  Future<void> restaurarProducto(dynamic id) async {
    final db = await BaseDeDatos.instancia.database;
    final idParam = id.toString();
    final nowIso = DateTime.now().toUtc().toIso8601String();
    await db.update(
      'productos',
      {
        'activo': 1,
        'deleted_at': null,
        'is_synced': 0,
        'sync_estado': 'pendiente',
        'updated_at': nowIso,
      },
      where: 'id = ?',
      whereArgs: [idParam],
    );

    // Actualización reactiva en memoria
    final prod = _productos.where((p) => p.id == idParam).firstOrNull;
    if (prod != null) {
      prod.activo = true;
      prod.deletedAt = null;
      // Si la vista actual muestra solo deshabilitados, retirarlo de la lista de ocultos
      if (!_filtroSoloActivos) {
        _productos.removeWhere((p) => p.id == idParam);
      }
    } else if (_filtroSoloActivos) {
      // Si estamos en la vista de activos y el producto no estaba en memoria, recargar
      await cargarProductos(soloActivos: true);
      return;
    }
    notifyListeners();
    SyncService.instancia.pushLocalChanges().ignore();
  }

  /// Realiza el borrado lógico (Tombstone) de un producto para arquitectura Offline-First.
  ///
  /// En lugar de un DELETE físico que rompería la sincronización multi-dispositivo,
  /// marca 'activo = 0', 'deleted_at = now()', 'is_synced = 0' y 'sync_estado = pendiente'
  /// para que el motor de Push propague la eliminación hacia Supabase y otras terminales.
  Future<void> eliminarProductoDefinitivamente(dynamic id) async {
    final db = await BaseDeDatos.instancia.database;
    final idParam = id.toString();
    final nowIso = DateTime.now().toUtc().toIso8601String();

    await db.update(
      'productos',
      {
        'activo': 0,
        'deleted_at': nowIso,
        'is_synced': 0,
        'sync_estado': 'pendiente',
        'updated_at': nowIso,
      },
      where: 'id = ?',
      whereArgs: [idParam],
    );

    _productos.removeWhere((p) => p.id == idParam);
    notifyListeners();
    SyncService.instancia.pushLocalChanges().ignore();
  }

  /// Alias de retrocompatibilidad con llamadas preexistentes que ejecutan el borrado lógico (Soft Delete).
  Future<void> eliminarProducto(String id) async {
    await deshabilitarProducto(id);
  }

  Future<void> registrarMerma(String productoId, int cantidad) async {
    final producto = obtenerProducto(productoId);
    if (producto != null) {
      producto.reducirInventario(cantidad);
      ordenarProductosJerarquico(_productos);
      final db = await BaseDeDatos.instancia.database;
      await db.transaction((txn) async {
        await txn.update(
          'productos',
          producto.toMap(),
          where: 'id = ?',
          whereArgs: [producto.id],
        );
        final mov = MovimientoInventario(
          productoUuid: producto.uuid,
          tipo: TipoMovimientoInventario.ajuste,
          cantidad: -cantidad,
          motivo: 'Merma botánica',
        );
        await txn.insert('movimientos_inventario', mov.toMap());
      });
      notifyListeners();
      SyncService.instancia.pushLocalChanges().ignore();
    } else {
      throw Exception('Producto no encontrado');
    }
  }

  Future<void> descontarInventarioPorVenta(
    String productoId,
    int cantidad,
  ) async {
    final producto = obtenerProducto(productoId);
    if (producto != null) {
      producto.reducirInventario(cantidad);
      ordenarProductosJerarquico(_productos);
      final db = await BaseDeDatos.instancia.database;
      await db.transaction((txn) async {
        await txn.update(
          'productos',
          producto.toMap(),
          where: 'id = ?',
          whereArgs: [producto.id],
        );
        final mov = MovimientoInventario(
          productoUuid: producto.uuid,
          tipo: TipoMovimientoInventario.venta,
          cantidad: -cantidad,
          motivo: 'Descuento por venta',
        );
        await txn.insert('movimientos_inventario', mov.toMap());
      });
      notifyListeners();
    }
  }

  Future<void> adjuntarImagenAProducto(
    String productoId,
    String rutaImagen,
  ) async {
    final producto = obtenerProducto(productoId);
    if (producto != null) {
      final rutasPreparadas = await ServicioAlmacenamientoImagenes.instancia
          .prepararImagenParaProducto(
        rutaOriginal: rutaImagen,
        productoUuid: producto.uuid,
      );
      if (rutasPreparadas.isNotEmpty) {
        producto.imagenes = rutasPreparadas;
      } else {
        producto.agregarImagen(rutaImagen);
      }
      await _actualizarProducto(producto);
    } else {
      throw Exception('Producto no encontrado');
    }
  }

  Future<void> actualizarNombreProducto(
    String productoId,
    String nuevoNombre,
  ) async {
    final producto = obtenerProducto(productoId);
    if (producto != null) {
      producto.nombre = nuevoNombre;
      await _actualizarProducto(producto);
    } else {
      throw Exception('Producto no encontrado');
    }
  }

  Future<void> actualizarProductoCompleto(Producto productoActualizado) async {
    final index = _productos.indexWhere((p) => p.id == productoActualizado.id);
    if (index != -1) {
      if (productoActualizado.cantidadEnInventario < 0) {
        productoActualizado.cantidadEnInventario = 0;
      }
      productoActualizado.isSynced = false;
      productoActualizado.syncEstado = 'pendiente';
      productoActualizado.updatedAt = DateTime.now().toUtc().toIso8601String();
      final anterior = _productos[index];
      final diff = productoActualizado.cantidadEnInventario - anterior.cantidadEnInventario;
      _productos[index] = productoActualizado;
      ordenarProductosJerarquico(_productos);
      final db = await BaseDeDatos.instancia.database;
      await db.transaction((txn) async {
        await txn.update(
          'productos',
          productoActualizado.toMap(),
          where: 'id = ?',
          whereArgs: [productoActualizado.id],
        );
        if (diff != 0) {
          final mov = MovimientoInventario(
            productoUuid: productoActualizado.uuid,
            tipo: TipoMovimientoInventario.ajuste,
            cantidad: diff,
            motivo: 'Ajuste en edición completa de producto',
          );
          await txn.insert('movimientos_inventario', mov.toMap());
        }
      });
      notifyListeners();
      SyncService.instancia.pushConImagenes().ignore();
    } else {
      throw Exception('Producto no encontrado');
    }
  }

  Future<void> actualizarNotasProducto(
    String productoId,
    String nuevasNotas,
  ) async {
    final producto = obtenerProducto(productoId);
    if (producto != null) {
      producto.notas = nuevasNotas;
      await _actualizarProducto(producto);
    } else {
      throw Exception('Producto no encontrado');
    }
  }

  Future<void> actualizarExistenciasYUmbral(
    String productoId,
    int nuevaCantidad,
    int nuevoUmbral,
  ) async {
    final producto = obtenerProducto(productoId);
    if (producto != null) {
      final int cantidadSaneada = nuevaCantidad < 0 ? 0 : nuevaCantidad;
      final int anterior = producto.cantidadEnInventario;
      final int diff = cantidadSaneada - anterior;
      producto.cantidadEnInventario = cantidadSaneada;
      producto.umbralStockCritico = nuevoUmbral;
      ordenarProductosJerarquico(_productos);
      final db = await BaseDeDatos.instancia.database;
      await db.transaction((txn) async {
        await txn.update(
          'productos',
          producto.toMap(),
          where: 'id = ?',
          whereArgs: [producto.id],
        );
        if (diff != 0) {
          final mov = MovimientoInventario(
            productoUuid: producto.uuid,
            tipo: TipoMovimientoInventario.ajuste,
            cantidad: diff,
            motivo: 'Ajuste manual de existencias',
          );
          await txn.insert('movimientos_inventario', mov.toMap());
        }
      });
      notifyListeners();
      SyncService.instancia.pushLocalChanges().ignore();
    } else {
      throw Exception('Producto no encontrado');
    }
  }

  Future<void> _actualizarProducto(Producto producto) async {
    producto.isSynced = false;
    producto.syncEstado = 'pendiente';
    producto.updatedAt = DateTime.now().toUtc().toIso8601String();
    final db = await BaseDeDatos.instancia.database;
    await db.update(
      'productos',
      producto.toMap(),
      where: 'id = ?',
      whereArgs: [producto.id],
    );
    notifyListeners();
    SyncService.instancia.pushConImagenes().ignore();
  }

  List<Producto> buscarProductos(String consulta) {
    final List<Producto> resultado = consulta.isEmpty
        ? List<Producto>.from(_productos)
        : _productos.where((p) => p.coincideConBusqueda(consulta)).toList();
    ordenarProductosJerarquico(resultado);
    return resultado;
  }

  /// Búsqueda ultrarrápida mediante el motor de indexación FTS5 (Full-Text Search) de SQLite.
  /// Sustituye el escaneo secuencial O(N) con operador LIKE por una consulta indexada O(1)
  /// mediante sintaxis MATCH con prefijos 'token*' y ordenamiento alfabético.
  Future<List<Producto>> buscarProductosAsync(
    String consulta, {
    int limite = 100,
  }) async {
    final termino = consulta.trim();
    if (termino.isEmpty) {
      return _productos;
    }

    final db = await BaseDeDatos.instancia.database;

    // Sanitizar y extraer palabras/tokens para sintaxis FTS5 segura
    final tokens = termino
        .replaceAll(RegExp(r'[^\w\s\u00C0-\u017F]', unicode: true), ' ')
        .trim()
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty)
        .toList();

    if (tokens.isEmpty) {
      return _productos;
    }

    // Sintaxis FTS5: 'token1* token2*' (conjunción AND con coincidencia por prefijo)
    final ftsQuery = tokens.map((t) => '$t*').join(' ');

    try {
      final res = await db.rawQuery('''
        SELECT p.*
        FROM productos p
        JOIN productos_fts f ON p.rowid = f.rowid
        WHERE p.activo = 1 AND productos_fts MATCH ?
        ORDER BY p.nombre ASC
        LIMIT ?
      ''', [ftsQuery, limite]);

      final resultado = res.map((mapa) => Producto.fromMap(mapa)).toList();
      ordenarProductosJerarquico(resultado);
      return resultado;
    } catch (e) {
      // Fallback defensivo: Si FTS5 no está disponible temporalmente o la migración está pendiente
      final filtro = '%$termino%';
      final mapas = await db.query(
        'productos',
        where: 'activo = 1 AND (nombre LIKE ? OR notas LIKE ? OR tipo LIKE ?)',
        whereArgs: [filtro, filtro, filtro],
        orderBy: 'nombre ASC',
        limit: limite,
      );
      final resultado = mapas.map((mapa) => Producto.fromMap(mapa)).toList();
      ordenarProductosJerarquico(resultado);
      return resultado;
    }
  }

  Producto? obtenerProducto(String id) {
    return _productos.where((p) => p.id == id).firstOrNull;
  }

  /// Obtiene un producto por ID desde SQLite incluyendo aquellos desactivados (`activo = 0`).
  /// Esencial para renderizar con total exactitud detalles de ventas históricas y recibos.
  Future<Producto?> obtenerProductoHistoricoAsync(String id) async {
    final enMemoria = obtenerProducto(id);
    if (enMemoria != null) return enMemoria;

    final db = await BaseDeDatos.instancia.database;
    final int? idInt = int.tryParse(id);
    final res = await db.query(
      'productos',
      where: idInt != null ? 'id = ? OR id = ?' : 'id = ?',
      whereArgs: idInt != null ? [id, idInt] : [id],
      limit: 1,
    );
    if (res.isNotEmpty) {
      return Producto.fromMap(res.first);
    }
    return null;
  }
}
