import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';

import '../Modelos/producto.dart';
import '../Modelos/venta.dart';
import '../Modelos/abono.dart';
import '../Modelos/finanzas.dart';
import '../Modelos/movimiento_inventario.dart';
import '../BaseDatos/base_datos.dart';
import '../IA/Controladores/controlador_ia_compras.dart';
import '../Servicios/servicio_ticket_pdf.dart';
import '../Servicios/sync_service.dart';
import 'controlador_inventario.dart';
import 'controlador_finanzas.dart';
import 'controlador_perfil.dart';

class ControladorVentas extends ChangeNotifier {
  final ControladorInventario controladorInventario;
  final ControladorFinanzas controladorFinanzas;
  final ControladorPerfil controladorPerfil;
  ControladorIACompras? controladorIA;
  final List<Venta> _ventas = [];

  Venta? _ventaActual;

  ControladorVentas({
    required this.controladorInventario,
    required this.controladorFinanzas,
    required this.controladorPerfil,
    this.controladorIA,
  });

  List<Venta> get ventas => _ventas;
  Venta? get ventaActual => _ventaActual;

  int _offsetVentas = 0;
  bool _hayMasVentas = true;
  bool _cargandoPaginaVentas = false;

  bool get hayMasVentas => _hayMasVentas;
  bool get cargandoPaginaVentas => _cargandoPaginaVentas;

  /// Cantidad total de unidades añadidas al carrito actual
  int get totalArticulosEnCarrito =>
      _ventaActual?.articulos.fold<int>(0, (sum, a) => sum + a.cantidad) ?? 0;

  /// Monto monetario total calculado del carrito actual
  double get totalVentaActual => _ventaActual?.total ?? 0.0;

  /// Carga y restaura el historial de ventas desde la base de datos SQLite con paginación.
  Future<List<Venta>> cargarVentasHistorial({
    int limite = 50,
    int offset = 0,
  }) async {
    _offsetVentas = offset;
    return await cargarVentas(
      limite: limite,
      offset: offset,
      anexar: offset > 0,
    );
  }

  /// Carga ventas registradas con soporte de paginación por lotes (LIMIT y OFFSET).
  ///
  /// Si [limite] y [offset] son provistos, se ejecuta una consulta optimizada que
  /// delimita la subconsulta de ventas en SQLite antes de resolver el LEFT JOIN,
  /// evitando cargar miles de registros en memoria y protegiendo el heap de RAM.
  ///
  /// Si [anexar] es true, los resultados se agregan a [_ventas]; de lo contrario,
  /// se reinicia la lista desde el inicio (página 0).
  Future<List<Venta>> cargarVentas({
    int? limite,
    int? offset,
    bool anexar = false,
  }) async {
    try {
      final db = await BaseDeDatos.instancia.database;

      final bool tienePaginacion = limite != null;
      final int off = offset ?? 0;
      final int lim = limite ?? 50;

      final String sql = tienePaginacion
          ? '''
            SELECT 
              v.id AS v_id,
              v.uuid AS v_uuid,
              v.fecha AS v_fecha,
              v.estado AS v_estado,
              v.porcentajeIva AS v_porcentajeIva,
              v.aplicarIva AS v_aplicarIva,
              v.cliente AS v_cliente,
              v.montoPagado AS v_montoPagado,
              v.notas AS v_notas,
              a.id AS a_id,
              a.uuid AS a_uuid,
              a.venta_id AS a_venta_id,
              a.venta_uuid AS a_venta_uuid,
              a.cantidad AS a_cantidad,
              a.precioUnitario AS a_precioUnitario,
              a.producto_id AS a_producto_id,
              a.producto_uuid AS a_producto_uuid,
              p.id AS p_id,
              p.uuid AS p_uuid,
              p.nombre AS p_nombre,
              p.notas AS p_notas,
              p.precioVenta AS p_precioVenta,
              p.costo AS p_costo,
              p.cantidadEnInventario AS p_cantidadEnInventario,
              p.imagenes AS p_imagenes,
              p.umbralStockCritico AS p_umbralStockCritico,
              p.tipo AS p_tipo,
              p.activo AS p_activo
            FROM (
              SELECT * FROM ventas ORDER BY fecha DESC LIMIT ? OFFSET ?
            ) v
            LEFT JOIN articulos_venta a ON (
              v.id = a.venta_id 
              OR (v.uuid IS NOT NULL AND (v.uuid = a.venta_uuid OR v.uuid = a.venta_id))
              OR (a.venta_uuid IS NOT NULL AND v.id = a.venta_uuid)
            )
            LEFT JOIN productos p ON (
              a.producto_id = p.id 
              OR (a.producto_uuid IS NOT NULL AND (a.producto_uuid = p.uuid OR a.producto_uuid = p.id))
              OR (p.uuid IS NOT NULL AND a.producto_id = p.uuid)
            )
            ORDER BY v.fecha DESC, a.id ASC
          '''
          : '''
            SELECT 
              v.id AS v_id,
              v.uuid AS v_uuid,
              v.fecha AS v_fecha,
              v.estado AS v_estado,
              v.porcentajeIva AS v_porcentajeIva,
              v.aplicarIva AS v_aplicarIva,
              v.cliente AS v_cliente,
              v.montoPagado AS v_montoPagado,
              v.notas AS v_notas,
              a.id AS a_id,
              a.uuid AS a_uuid,
              a.venta_id AS a_venta_id,
              a.venta_uuid AS a_venta_uuid,
              a.cantidad AS a_cantidad,
              a.precioUnitario AS a_precioUnitario,
              a.producto_id AS a_producto_id,
              a.producto_uuid AS a_producto_uuid,
              p.id AS p_id,
              p.uuid AS p_uuid,
              p.nombre AS p_nombre,
              p.notas AS p_notas,
              p.precioVenta AS p_precioVenta,
              p.costo AS p_costo,
              p.cantidadEnInventario AS p_cantidadEnInventario,
              p.imagenes AS p_imagenes,
              p.umbralStockCritico AS p_umbralStockCritico,
              p.tipo AS p_tipo,
              p.activo AS p_activo
            FROM ventas v
            LEFT JOIN articulos_venta a ON (
              v.id = a.venta_id 
              OR (v.uuid IS NOT NULL AND (v.uuid = a.venta_uuid OR v.uuid = a.venta_id))
              OR (a.venta_uuid IS NOT NULL AND v.id = a.venta_uuid)
            )
            LEFT JOIN productos p ON (
              a.producto_id = p.id 
              OR (a.producto_uuid IS NOT NULL AND (a.producto_uuid = p.uuid OR a.producto_uuid = p.id))
              OR (p.uuid IS NOT NULL AND a.producto_id = p.uuid)
            )
            ORDER BY v.fecha DESC, a.id ASC
          ''';

      final filas = tienePaginacion
          ? await db.rawQuery(sql, [lim, off])
          : await db.rawQuery(sql);

      final ventasCargadas = _agruparVentasDesdeFilasJoin(filas);

      if (tienePaginacion) {
        _hayMasVentas = ventasCargadas.length >= lim;
        _offsetVentas = off + ventasCargadas.length;
      }

      if (anexar) {
        final idsExistentes = _ventas.map((v) => v.id).toSet();
        for (final nuevaVenta in ventasCargadas) {
          if (!idsExistentes.contains(nuevaVenta.id)) {
            _ventas.add(nuevaVenta);
          }
        }
      } else {
        _ventas.clear();
        _ventas.addAll(ventasCargadas);
      }

      notifyListeners();
      return ventasCargadas;
    } catch (e, stackTrace) {
      debugPrint('CRÍTICO: Error al cargar ventas desde SQLite con LEFT JOIN: $e\n$stackTrace');
      rethrow;
    }
  }

  /// Carga la siguiente página de ventas históricas (bloques de 50 en 50) para scroll infinito
  Future<bool> cargarSiguientePaginaVentas({int tamanoPagina = 50}) async {
    if (_cargandoPaginaVentas || !_hayMasVentas) return false;

    _cargandoPaginaVentas = true;
    notifyListeners();

    try {
      final nuevas = await cargarVentas(
        limite: tamanoPagina,
        offset: _offsetVentas,
        anexar: true,
      );
      return nuevas.isNotEmpty;
    } finally {
      _cargandoPaginaVentas = false;
      notifyListeners();
    }
  }

  /// Reinicia y recarga la primera página del historial de ventas
  Future<void> refrescarVentasHistorial({int tamanoPagina = 50}) async {
    _offsetVentas = 0;
    _hayMasVentas = true;
    await cargarVentas(
      limite: tamanoPagina,
      offset: 0,
      anexar: false,
    );
  }

  /// Consulta en SQLite las últimas ventas registradas con orden descendente (más reciente arriba)
  /// y límite configurable en un solo viaje optimizado mediante subconsulta y LEFT JOIN.
  Future<List<Venta>> cargarUltimasVentas({int limite = 5}) async {
    try {
      final db = await BaseDeDatos.instancia.database;
      const sql = '''
        SELECT 
          v.id AS v_id,
          v.uuid AS v_uuid,
          v.fecha AS v_fecha,
          v.estado AS v_estado,
          v.porcentajeIva AS v_porcentajeIva,
          v.aplicarIva AS v_aplicarIva,
          v.cliente AS v_cliente,
          v.montoPagado AS v_montoPagado,
          v.notas AS v_notas,
          a.id AS a_id,
          a.uuid AS a_uuid,
          a.venta_id AS a_venta_id,
          a.venta_uuid AS a_venta_uuid,
          a.cantidad AS a_cantidad,
          a.precioUnitario AS a_precioUnitario,
          a.producto_id AS a_producto_id,
          a.producto_uuid AS a_producto_uuid,
          p.id AS p_id,
          p.uuid AS p_uuid,
          p.nombre AS p_nombre,
          p.notas AS p_notas,
          p.precioVenta AS p_precioVenta,
          p.costo AS p_costo,
          p.cantidadEnInventario AS p_cantidadEnInventario,
          p.imagenes AS p_imagenes,
          p.umbralStockCritico AS p_umbralStockCritico,
          p.tipo AS p_tipo,
          p.activo AS p_activo
        FROM (
          SELECT * FROM ventas ORDER BY fecha DESC LIMIT ?
        ) v
        LEFT JOIN articulos_venta a ON (
          v.id = a.venta_id 
          OR (v.uuid IS NOT NULL AND (v.uuid = a.venta_uuid OR v.uuid = a.venta_id))
          OR (a.venta_uuid IS NOT NULL AND v.id = a.venta_uuid)
        )
        LEFT JOIN productos p ON (
          a.producto_id = p.id 
          OR (a.producto_uuid IS NOT NULL AND (a.producto_uuid = p.uuid OR a.producto_uuid = p.id))
          OR (p.uuid IS NOT NULL AND a.producto_id = p.uuid)
        )
        ORDER BY v.fecha DESC, a.id ASC
      ''';

      final filas = await db.rawQuery(sql, [limite]);
      return _agruparVentasDesdeFilasJoin(filas);
    } catch (e, stackTrace) {
      debugPrint('Error al consultar últimas ventas en SQLite con LEFT JOIN: $e\n$stackTrace');
      return _ventas.take(limite).toList();
    }
  }

  /// Agrupa en memoria en O(n) los registros planos obtenidos de la consulta LEFT JOIN
  /// para reconstruir la lista de objetos [Venta] con sus correspondientes [ArticuloVenta].
  /// No realiza ninguna llamada asíncrona ni consulta adicional a SQLite dentro del bucle.
  List<Venta> _agruparVentasDesdeFilasJoin(
    List<Map<String, dynamic>> filas,
  ) {
    // LinkedHashMap preserva estrictamente el orden de inserción de las ventas (fecha DESC)
    final Map<String, Venta> mapaVentas = {};

    for (final fila in filas) {
      final ventaId = fila['v_id']?.toString() ?? '';
      if (ventaId.isEmpty) continue;

      if (!mapaVentas.containsKey(ventaId)) {
        final estadoRaw =
            fila['v_estado']?.toString().toLowerCase().trim() ?? '';
        final estado = EstadoVenta.values.firstWhere(
          (e) => e.name.toLowerCase() == estadoRaw,
          orElse: () => EstadoVenta.enProceso,
        );

        mapaVentas[ventaId] = Venta(
          id: ventaId,
          uuid: fila['v_uuid']?.toString() ?? ventaId,
          fecha: fila['v_fecha'] != null
              ? DateTime.tryParse(fila['v_fecha'].toString()) ?? DateTime.now()
              : DateTime.now(),
          estado: estado,
          porcentajeIva:
              (fila['v_porcentajeIva'] as num?)?.toDouble() ?? 0.16,
          aplicarIva:
              fila['v_aplicarIva'] != null ? fila['v_aplicarIva'] == 1 : true,
          cliente: fila['v_cliente']?.toString() ?? 'Cliente Mostrador',
          montoPagado:
              (fila['v_montoPagado'] as num?)?.toDouble() ?? 0.0,
          notas: fila['v_notas']?.toString() ?? '',
          articulos: [],
        );
      }

      // Procesar artículo si la fila contiene uno (LEFT JOIN puede retornar nulo si la venta no tuvo artículos)
      final dynamic articuloId = fila['a_id'] ?? fila['a_uuid'];
      if (articuloId != null) {
        final dynamic productoId = fila['a_producto_id'] ?? fila['a_producto_uuid'] ?? fila['p_id'];
        final pIdStr = productoId?.toString() ?? 'sin_id';

        Producto producto;
        if (fila['p_id'] != null) {
          producto = Producto(
            id: fila['p_id'].toString(),
            uuid: fila['p_uuid']?.toString() ?? fila['p_id'].toString(),
            nombre: fila['p_nombre']?.toString() ?? 'Producto #$pIdStr',
            notas: fila['p_notas']?.toString() ?? '',
            precioVenta: (fila['p_precioVenta'] as num?)?.toDouble() ??
                (fila['a_precioUnitario'] as num?)?.toDouble() ??
                0.0,
            costo: (fila['p_costo'] as num?)?.toDouble() ?? 0.0,
            cantidadEnInventario:
                (fila['p_cantidadEnInventario'] as num?)?.toInt() ?? 0,
            umbralStockCritico:
                (fila['p_umbralStockCritico'] as num?)?.toInt() ?? 5,
            tipo: (fila['p_tipo']?.toString().toLowerCase() == 'articulo')
                ? 'articulo'
                : 'planta',
            imagenes: fila['p_imagenes'] != null &&
                    fila['p_imagenes'].toString().trim().isNotEmpty
                ? fila['p_imagenes']
                    .toString()
                    .split(',')
                    .map((e) => e.trim())
                    .where((e) => e.isNotEmpty)
                    .toList()
                : [],
            activo: fila['p_activo'] == null
                ? true
                : (fila['p_activo'] == 1 || fila['p_activo'] == true),
          );
        } else {
          // Fallback en caso de inconsistencia referencial previa
          final enMemoria = controladorInventario.obtenerProducto(pIdStr);
          producto = enMemoria ??
              Producto(
                id: pIdStr,
                uuid: fila['a_producto_uuid']?.toString() ?? pIdStr,
                nombre: 'Producto #$pIdStr',
                precioVenta:
                    (fila['a_precioUnitario'] as num?)?.toDouble() ?? 0.0,
                costo: 0.0,
                cantidadEnInventario: 0,
                tipo: 'articulo',
              );
        }

        final articulo = ArticuloVenta(
          id: articuloId.toString(),
          uuid: fila['a_uuid']?.toString() ?? articuloId.toString(),
          ventaUuid: fila['a_venta_uuid']?.toString() ?? fila['v_uuid']?.toString(),
          productoUuid: fila['a_producto_uuid']?.toString() ?? producto.uuid,
          producto: producto,
          cantidad: (fila['a_cantidad'] as num?)?.toInt() ?? 1,
          precioUnitario: (fila['a_precioUnitario'] as num?)?.toDouble() ??
              producto.precioVenta,
        );

        mapaVentas[ventaId]!.articulos.add(articulo);
      }
    }

    return mapaVentas.values.toList();
  }

  void iniciarVenta() {
    final nuevoUuid = const Uuid().v4();
    _ventaActual = Venta(
      id: nuevoUuid,
      uuid: nuevoUuid,
      fecha: DateTime.now(),
      porcentajeIva: controladorPerfil.configuracion.porcentajeIvaDefecto,
      aplicarIva: controladorPerfil.configuracion.aplicarIva,
    );
  }

  /// Obtiene la cantidad de unidades de un producto actualmente añadidas al ticket
  int obtenerCantidadEnCarrito(String productoId) {
    if (_ventaActual == null) return 0;
    for (final art in _ventaActual!.articulos) {
      if (art.producto.id == productoId) return art.cantidad;
    }
    return 0;
  }

  /// Agrega un producto al ticket validando stock disponible y notificando listeners
  void agregarArticulo(Producto producto, [int cantidad = 1]) {
    if (_ventaActual == null) {
      iniciarVenta();
    }

    final int cantidadActual = obtenerCantidadEnCarrito(producto.id);
    final int nuevaCantidadTotal = cantidadActual + cantidad;

    // Validación rigurosa de inventario disponible
    final prodInventario =
        controladorInventario.obtenerProducto(producto.id) ?? producto;
    if (prodInventario.cantidadEnInventario < nuevaCantidadTotal) {
      throw Exception(
        'Stock insuficiente para "${producto.nombre}". '
        'Disponible: ${prodInventario.cantidadEnInventario}, En carrito: $cantidadActual.',
      );
    }

    _ventaActual!.agregarArticulo(producto, cantidad);
    notifyListeners();
  }

  /// Agrega un producto al ticket resolviéndolo por su ID (retrocompatible)
  void agregarProductoAVentaActual(String productoId, int cantidad) {
    final producto = controladorInventario.obtenerProducto(productoId);
    if (producto == null) {
      throw Exception('Producto no encontrado en el inventario.');
    }
    agregarArticulo(producto, cantidad);
  }

  /// Actualiza la cantidad de un artículo existente en el carrito validando existencias
  void actualizarCantidadArticulo(int index, int nuevaCantidad) {
    if (_ventaActual == null) {
      throw Exception('No hay una venta en proceso.');
    }
    if (index < 0 || index >= _ventaActual!.articulos.length) {
      throw RangeError('Índice de artículo fuera de rango: $index');
    }

    if (nuevaCantidad <= 0) {
      eliminarArticulo(index);
      return;
    }

    final art = _ventaActual!.articulos[index];
    final prodInventario =
        controladorInventario.obtenerProducto(art.producto.id) ?? art.producto;

    if (nuevaCantidad > prodInventario.cantidadEnInventario) {
      throw Exception(
        'Stock insuficiente para "${art.producto.nombre}". '
        'Disponible: ${prodInventario.cantidadEnInventario}, Solicitado: $nuevaCantidad.',
      );
    }

    art.cantidad = nuevaCantidad;
    notifyListeners();
  }

  /// Reduce en 1 la cantidad de un producto en el carrito o lo remueve si llega a 0
  void decrementarArticulo(String productoId) {
    if (_ventaActual == null) return;
    final int idx = _ventaActual!.articulos.indexWhere(
      (art) => art.producto.id == productoId,
    );
    if (idx != -1) {
      final actual = _ventaActual!.articulos[idx].cantidad;
      if (actual > 1) {
        _ventaActual!.articulos[idx].cantidad = actual - 1;
        notifyListeners();
      } else {
        eliminarArticulo(idx);
      }
    }
  }

  /// Remueve un artículo del carrito según su índice en el ticket
  void eliminarArticulo(int index) {
    if (_ventaActual == null) return;
    if (index >= 0 && index < _ventaActual!.articulos.length) {
      _ventaActual!.articulos.removeAt(index);
      notifyListeners();
    }
  }

  /// Inserta un artículo en una posición específica del ticket (soporte Deshacer)
  void insertarArticulo(int index, ArticuloVenta articulo) {
    if (_ventaActual == null) {
      iniciarVenta();
    }
    if (index <= _ventaActual!.articulos.length) {
      _ventaActual!.articulos.insert(index, articulo);
    } else {
      _ventaActual!.articulos.add(articulo);
    }
    notifyListeners();
  }

  Future<void> cancelarVentaActual() async {
    if (_ventaActual != null) {
      _ventaActual!.cancelarVenta();
      await _guardarVentaEnBD(_ventaActual!);
      _ventas.insert(0, _ventaActual!);
      _ventaActual = null;
      notifyListeners();
    }
  }

  /// Registra la venta actual bajo modalidad de apartado / cuenta por cobrar,
  /// garantizando integridad relacional en la tabla 'deudores' (FK venta_id)
  /// y generando de forma automática el ticket de crédito / apartado con saldo pendiente.
  Future<Venta?> apartarVentaActual({
    String cliente = 'Cliente Mostrador',
    double montoAbonoInicial = 0.0,
    String notas = '',
    String metodoPagoAbono = 'Efectivo',
  }) async {
    if (_ventaActual != null) {
      final venta = _ventaActual!;
      venta.apartarVenta(
        abonoInicial: montoAbonoInicial,
        nombreCliente: cliente,
      );
      venta.notas = notas;

      final db = await BaseDeDatos.instancia.database;
      await db.transaction((txn) async {
        // 1. Descuento atómico de existencias dentro de la transacción
        for (var articulo in venta.articulos) {
          final List<Map<String, dynamic>> res = await txn.query(
            'productos',
            columns: ['cantidadEnInventario', 'nombre'],
            where: 'id = ?',
            whereArgs: [articulo.producto.id],
          );

          if (res.isNotEmpty) {
            final int stockActual =
                (res.first['cantidadEnInventario'] as int?) ?? 0;

            if (stockActual < articulo.cantidad) {
              throw Exception(
                'Stock insuficiente para apartar "${articulo.producto.nombre}". '
                'Disponible: $stockActual, Requerido: ${articulo.cantidad}.',
              );
            }

            // Decremento atómico en SQL para prevenir condiciones de carrera (Lost Updates)
            final int filasAfectadas = await txn.rawUpdate('''
              UPDATE productos 
              SET cantidadEnInventario = cantidadEnInventario - ?
              WHERE id = ? AND cantidadEnInventario >= ?
            ''', [articulo.cantidad, articulo.producto.id, articulo.cantidad]);

            if (filasAfectadas == 0) {
              throw Exception(
                'Conflicto de concurrencia: Stock insuficiente para apartar "${articulo.producto.nombre}". '
                'Disponible: $stockActual, Requerido: ${articulo.cantidad}.',
              );
            }
          } else {
            final prod = controladorInventario.obtenerProducto(articulo.producto.id) ?? articulo.producto;
            final mapProd = prod.toMap();
            mapProd['cantidadEnInventario'] = (prod.cantidadEnInventario - articulo.cantidad).clamp(0, 999999);
            await txn.insert('productos', mapProd);
          }

          // Registrar movimiento de salida por venta apartada (Append-Only)
          final mov = MovimientoInventario(
            productoUuid: articulo.producto.uuid,
            tipo: TipoMovimientoInventario.venta,
            cantidad: -articulo.cantidad,
            referenciaUuid: venta.uuid,
            motivo: 'Apartado Folio #${venta.id}',
          );
          await txn.insert(
            'movimientos_inventario',
            mov.toMap(),
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }

        // 2. Inserción de la venta
        await txn.insert('ventas', venta.toMap());

        // 3. Inserción de los artículos
        for (var articulo in venta.articulos) {
          await txn.insert(
            'articulos_venta',
            articulo.toMap(venta.id, ventaUuidParam: venta.uuid),
          );
        }

        final String deudorUuid = const Uuid().v4();

        // 4. Inserción de abono inicial y asiento financiero
        if (montoAbonoInicial > 0) {
          final String abonoUuid = const Uuid().v4();
          final String transaccionUuid = const Uuid().v4();
          final abono = Abono(
            id: abonoUuid,
            uuid: abonoUuid,
            ventaId: venta.id,
            ventaUuid: venta.uuid,
            deudorUuid: deudorUuid,
            monto: montoAbonoInicial,
            fecha: DateTime.now(),
            metodoPago: metodoPagoAbono,
          );
          await txn.insert('abonos_venta', abono.toMap(), conflictAlgorithm: ConflictAlgorithm.replace);
          final String localFecha = DateTime.now().toIso8601String();
          final String nowUtc = DateTime.now().toUtc().toIso8601String();
          final String descripcionEnganche = 'Abono Folio #${venta.id} (Enganche: $cliente)';
          await txn.insert('transacciones', {
            'id': transaccionUuid,
            'uuid': transaccionUuid,
            'tipo': TipoTransaccion.ingreso.name,
            'monto': montoAbonoInicial,
            'fecha': localFecha,
            'descripcion': descripcionEnganche,
            'concepto': descripcionEnganche,
            'is_synced': 0,
            'sync_estado': 'pendiente',
            'created_at': nowUtc,
            'updated_at': nowUtc,
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }

        // 5. Integridad Relacional: Sincronización en tabla 'deudores' vinculada por FK a 'ventas(id)'
        final double saldoPendiente = (venta.total - montoAbonoInicial).clamp(0.0, double.infinity);
        await txn.insert('deudores', {
          'id': 'deu_${venta.id}',
          'uuid': deudorUuid,
          'venta_id': venta.id,
          'venta_uuid': venta.uuid,
          'cliente': cliente.isNotEmpty ? cliente : 'Cliente Mostrador',
          'telefono': '',
          'montoTotal': venta.total,
          'montoPagado': montoAbonoInicial,
          'saldoPendiente': saldoPendiente,
          'fechaRegistro': venta.fecha.toIso8601String(),
          'fechaLimite': null,
          'estado': saldoPendiente <= 0.01 ? 'LIQUIDADA' : 'PENDIENTE',
          'updated_at': DateTime.now().toUtc().toIso8601String(),
          'sync_estado': 'pendiente',
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      });

      // 6. Actualizar inventario en memoria tras éxito del commit
      for (var articulo in venta.articulos) {
        final prodMemoria =
            controladorInventario.obtenerProducto(articulo.producto.id);
        prodMemoria?.reducirInventario(articulo.cantidad);
      }

      _ventaActual = null;
      // Optimización O(1): Insertar la venta apartada directamente al inicio de la lista local
      _ventas.removeWhere((v) => v.id == venta.id);
      _ventas.insert(0, venta);
      if (montoAbonoInicial > 0) {
        await controladorFinanzas.cargarTransacciones();
      }

      // Auto-generación offline de Ticket de Crédito / Apartado con desglose de plantas y saldo pendiente
      try {
        await ServicioTicketPdf.instancia.generarYGuardarTicketPdf(
          venta,
          esCredito: true,
        );
      } catch (e) {
        debugPrint('Aviso al auto-generar ticket de crédito PDF: $e');
      }

      notifyListeners();
      SyncService.instancia.pushLocalChanges().ignore();
      return venta;
    }
    return null;
  }

  Future<void> completarVentaActual() async {
    if (_ventaActual != null) {
      final ventaTerminada = _ventaActual!;

      try {
        ventaTerminada.completarVenta();

        // Guarda la venta, descuenta inventario y asienta el ingreso en un único escudo atómico ACID
        await _guardarVentaYDescontarStockEnBD(ventaTerminada);

        // Optimización O(1): Insertar la venta completada directamente al inicio del historial local
        // sin recargar innecesariamente toda la base de datos desde SQLite.
        _ventas.removeWhere((v) => v.id == ventaTerminada.id);
        _ventas.insert(0, ventaTerminada);

        _ventaActual = null;

        // Calibración reactiva local de la IA de compras
        if (controladorIA != null) {
          try {
            await controladorIA!.recalibrarPorVenta(
              venta: ventaTerminada,
              todasLasVentas: _ventas,
            );
          } catch (e) {
            debugPrint('Aviso: recalibración IA completada con fallback: $e');
          }
        }

        notifyListeners();
      } catch (e, stack) {
        debugPrint('CRÍTICO: Error al completar venta: $e\n$stack');
        rethrow;
      }
    }
  }

  /// Retorna la lista de todas las cuentas por cobrar (tanto activas con saldo como liquidadas)
  Future<List<Venta>> obtenerCuentasPorCobrar({bool recargar = true}) async {
    if (recargar) {
      await cargarVentas();
    }
    final db = await BaseDeDatos.instancia.database;

    // Consulta los IDs de todas las ventas que tienen historial de abonos en SQLite
    final rawAbonos = await db.query(
      'abonos_venta',
      columns: ['venta_id'],
      distinct: true,
    );
    final Set<String> idsConAbonos =
        rawAbonos.map((r) => r['venta_id'].toString().trim()).toSet();

    return _ventas.where((v) {
      if (v.estado == EstadoVenta.cancelada) return false;
      return v.estado == EstadoVenta.apartada ||
          v.estado == EstadoVenta.liquidada ||
          idsConAbonos.contains(v.id.trim()) ||
          v.tieneSaldoPendiente;
    }).toList();
  }

  /// Consulta el historial cronológico de abonos vinculados a una venta
  Future<List<Abono>> obtenerAbonosDeVenta(String ventaId) async {
    final db = await BaseDeDatos.instancia.database;
    final resultados = await db.query(
      'abonos_venta',
      where: 'venta_id = ?',
      whereArgs: [ventaId],
      orderBy: 'fecha DESC',
    );
    return resultados.map((mapa) => Abono.fromMap(mapa)).toList();
  }

  /// Registra un abono parcial o abono final a una venta apartada en SQLite
  /// ejecutando todas las mutaciones dentro de una transacción segura ACID (txn).
  Future<void> registrarAbono({
    required String ventaId,
    required double monto,
    String metodoPago = 'Efectivo',
    String notas = '',
  }) async {
    if (monto <= 0) {
      throw ArgumentError('El monto del abono debe ser mayor a 0');
    }

    final db = await BaseDeDatos.instancia.database;
    await db.transaction((txn) async {
      // 1. Manejo seguro de tipos para whereArgs (compatibilidad String vs int)
      final String idStr = ventaId.trim();
      final int? idInt = int.tryParse(idStr);

      final String whereClause = idInt != null ? 'id = ? OR id = ?' : 'id = ?';
      final List<dynamic> whereArgs = idInt != null ? [idStr, idInt] : [idStr];

      final List<Map<String, dynamic>> ventasQuery = await txn.query(
        'ventas',
        where: whereClause,
        whereArgs: whereArgs,
      );

      // 2. Extracción segura sin lanzar 'Bad state: No element'
      final Map<String, dynamic>? mapaVenta =
          ventasQuery.isNotEmpty ? ventasQuery.first : null;

      // 3. Validación de nulidad controlada
      if (mapaVenta == null) {
        throw Exception('No se encontró el folio o registro de la venta #$ventaId');
      }

      // Consulta de artículos vinculados con compatibilidad de tipo
      final String artWhere = idInt != null ? 'venta_id = ? OR venta_id = ?' : 'venta_id = ?';
      final List<dynamic> artArgs = idInt != null ? [idStr, idInt] : [idStr];

      final List<Map<String, dynamic>> articulosQuery = await txn.query(
        'articulos_venta',
        where: artWhere,
        whereArgs: artArgs,
      );

      double subtotalVenta = 0.0;
      for (var art in articulosQuery) {
        final cant = (art['cantidad'] as num?)?.toDouble() ?? 0.0;
        final precio = (art['precioUnitario'] as num?)?.toDouble() ?? 0.0;
        subtotalVenta += cant * precio;
      }
      final bool aplicarIva = mapaVenta['aplicarIva'] == 1;
      final double pctIva = (mapaVenta['porcentajeIva'] as num?)?.toDouble() ?? 0.16;
      final double totalVenta =
          subtotalVenta + (aplicarIva ? subtotalVenta * pctIva : 0.0);

      final double montoPagadoActual =
          (mapaVenta['montoPagado'] as num?)?.toDouble() ?? 0.0;
      final double saldoPendiente =
          (totalVenta - montoPagadoActual).clamp(0.0, double.infinity);

      if (monto > saldoPendiente + 0.01) {
        throw ArgumentError(
          'El abono (\$${monto.toStringAsFixed(2)}) supera el saldo pendiente (\$${saldoPendiente.toStringAsFixed(2)})',
        );
      }

      final double nuevoMontoPagado = montoPagadoActual + monto;
      final bool liquidada = nuevoMontoPagado >= (totalVenta - 0.01);
      final double nuevoSaldoRestante =
          (totalVenta - nuevoMontoPagado).clamp(0.0, double.infinity);
      final String nuevoEstado =
          liquidada ? EstadoVenta.completada.name : EstadoVenta.apartada.name;
      final String cliente = mapaVenta['cliente']?.toString() ?? 'Cliente';

      final String? deudorUuid = (await txn.query('deudores', columns: ['uuid'], where: 'venta_id = ? OR id = ?', whereArgs: [idStr, 'deu_$idStr'])).firstOrNull?['uuid']?.toString();
      final String? ventaUuid = mapaVenta['uuid']?.toString() ?? mapaVenta['id']?.toString();
      final String nowIso = DateTime.now().toUtc().toIso8601String();

      final String nuevoAbonoUuid = const Uuid().v4();
      final abono = Abono(
        id: nuevoAbonoUuid,
        uuid: nuevoAbonoUuid,
        ventaId: idStr,
        ventaUuid: ventaUuid,
        deudorUuid: deudorUuid,
        monto: monto,
        fecha: DateTime.now(),
        metodoPago: metodoPago,
        updatedAt: nowIso,
        syncEstado: 'pendiente',
      );

      // 4. Insertar el abono en el registro histórico
      final Map<String, dynamic> mapaAbono = abono.toMap();
      mapaAbono['is_synced'] = 0;
      mapaAbono['created_at'] = nowIso;
      mapaAbono['updated_at'] = nowIso;
      mapaAbono['sync_estado'] = 'pendiente';
      await txn.insert('abonos_venta', mapaAbono, conflictAlgorithm: ConflictAlgorithm.replace);

      // 5. Actualizar monto acumulado y estado de la venta
      await txn.update(
        'ventas',
        {
          'montoPagado': nuevoMontoPagado,
          'estado': nuevoEstado,
          'is_synced': 0,
          'sync_estado': 'pendiente',
          'updated_at': nowIso,
        },
        where: whereClause,
        whereArgs: whereArgs,
      );

      // 6. Sincronizar tabla relacional deudores
      await txn.update(
        'deudores',
        {
          'montoPagado': nuevoMontoPagado,
          'saldoPendiente': nuevoSaldoRestante,
          'estado': liquidada ? 'LIQUIDADA' : 'PENDIENTE',
          'is_synced': 0,
          'sync_estado': 'pendiente',
          'updated_at': nowIso,
        },
        where: 'venta_id = ? OR id = ?',
        whereArgs: [idStr, 'deu_$idStr'],
      );

      // 7. Registrar el ingreso financiero correspondiente con UUID v4 único
      final String descripcionTransaccion = liquidada
          ? 'Abono Folio #$idStr (Liquidación: $cliente)'
          : 'Abono Folio #$idStr ($cliente)';

      final String transaccionUuid = const Uuid().v4();
      await txn.insert('transacciones', {
        'id': transaccionUuid,
        'uuid': transaccionUuid,
        'tipo': TipoTransaccion.ingreso.name,
        'monto': monto,
        'fecha': nowIso,
        'descripcion': descripcionTransaccion,
        'concepto': descripcionTransaccion,
        'is_synced': 0,
        'sync_estado': 'pendiente',
        'created_at': nowIso,
        'updated_at': nowIso,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    });

    // Refrescar estado local y financiero en memoria
    await cargarVentas();
    await controladorFinanzas.cargarTransacciones();
    SyncService.instancia.pushLocalChanges().ignore();
  }

  /// Liquida la totalidad del saldo pendiente de una venta de forma atómica y actualiza finanzas
  Future<void> liquidarDeuda({
    required String ventaId,
    String metodoPago = 'Efectivo',
    String notas = 'Liquidación total de deuda',
  }) async {
    final venta = _ventas.where((v) => v.id == ventaId).firstOrNull;
    if (venta == null) {
      throw Exception('Cuenta de deudor no encontrada en el sistema');
    }
    if (venta.saldoPendiente <= 0) return;
    await registrarAbono(
      ventaId: ventaId,
      monto: venta.saldoPendiente,
      metodoPago: metodoPago,
      notas: notas,
    );
  }

  /// Alias de compatibilidad semántica con llamadas existentes a liquidarDeudaTotal
  Future<void> liquidarDeudaTotal({
    required String ventaId,
    String metodoPago = 'Efectivo',
  }) async {
    await liquidarDeuda(
      ventaId: ventaId,
      metodoPago: metodoPago,
    );
  }

  /// Inserta una venta sin alterar el inventario (ej. ventas canceladas).
  Future<void> _guardarVentaEnBD(Venta venta) async {
    final db = await BaseDeDatos.instancia.database;
    try {
      await db.transaction((txn) async {
        await txn.insert(
          'ventas',
          venta.toMap(),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        for (var articulo in venta.articulos) {
          await txn.insert(
            'articulos_venta',
            articulo.toMap(venta.id, ventaUuidParam: venta.uuid),
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
      });
      debugPrint('Venta guardada en SQLite (sin alterar stock): ${venta.id}');
      SyncService.instancia.pushLocalChanges().ignore();
    } catch (e, stackTrace) {
      debugPrint('CRÍTICO: Error al insertar venta en SQLite (_guardarVentaEnBD): $e\n$stackTrace');
      rethrow;
    }
  }

  /// Guarda la venta y descuenta el stock de inventario de forma estrictamente atómica.
  /// Si cualquier inserción o actualización falla, SQLite revierte automáticamente (rollback)
  /// todas las operaciones dentro de la transacción, previniendo datos corruptos o desincronizados.
  Future<void> _guardarVentaYDescontarStockEnBD(Venta venta) async {
    final db = await BaseDeDatos.instancia.database;

    try {
      await db.transaction((txn) async {
        // 1. Descontar el stock de cada producto dentro de la transacción
        for (var articulo in venta.articulos) {
          final List<Map<String, dynamic>> res = await txn.query(
            'productos',
            columns: ['cantidadEnInventario', 'nombre'],
            where: 'id = ?',
            whereArgs: [articulo.producto.id],
          );

          if (res.isNotEmpty) {
            final int stockActual =
                (res.first['cantidadEnInventario'] as int?) ?? 0;

            if (stockActual < articulo.cantidad) {
              throw Exception(
                'Stock insuficiente para "${articulo.producto.nombre}". '
                'Disponible: $stockActual, Solicitado: ${articulo.cantidad}.',
              );
            }

            // Decremento atómico en SQL para prevenir condiciones de carrera (Lost Updates)
            final int filasAfectadas = await txn.rawUpdate('''
              UPDATE productos 
              SET cantidadEnInventario = cantidadEnInventario - ?
              WHERE id = ? AND cantidadEnInventario >= ?
            ''', [articulo.cantidad, articulo.producto.id, articulo.cantidad]);

            if (filasAfectadas == 0) {
              throw Exception(
                'Conflicto de concurrencia: Stock insuficiente para "${articulo.producto.nombre}". '
                'Disponible: $stockActual, Solicitado: ${articulo.cantidad}.',
              );
            }
          } else {
            final prod = controladorInventario.obtenerProducto(articulo.producto.id) ?? articulo.producto;
            final mapProd = prod.toMap();
            mapProd['cantidadEnInventario'] = (prod.cantidadEnInventario - articulo.cantidad).clamp(0, 999999);
            await txn.insert(
              'productos',
              mapProd,
              conflictAlgorithm: ConflictAlgorithm.replace,
            );
          }

          // Registrar movimiento de salida por venta completada (Append-Only)
          final mov = MovimientoInventario(
            productoUuid: articulo.producto.uuid,
            tipo: TipoMovimientoInventario.venta,
            cantidad: -articulo.cantidad,
            referenciaUuid: venta.uuid,
            motivo: 'Venta Folio #${venta.id}',
          );
          await txn.insert(
            'movimientos_inventario',
            mov.toMap(),
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }

        // 2. Registrar la venta en la tabla principal con validación explícita
        final int rowIdVenta = await txn.insert(
          'ventas',
          venta.toMap(),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        debugPrint('Venta insertada en SQLite: ${venta.id} (Row ID: $rowIdVenta)');

        // 3. Registrar los artículos de la venta
        for (var articulo in venta.articulos) {
          final int rowIdArticulo = await txn.insert(
            'articulos_venta',
            articulo.toMap(venta.id, ventaUuidParam: venta.uuid),
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
          debugPrint('Artículo de venta insertado: ${articulo.producto.nombre} x${articulo.cantidad} (Row ID: $rowIdArticulo)');
        }

        // 4. Registro atómico del ingreso financiero dentro de la misma transacción (ACID)
        // Garantiza que la venta, el inventario y el balance financiero se comprometan o reviertan juntos.
        if (venta.total > 0) {
          await controladorFinanzas.registrarIngreso(
            'Venta completada: ${venta.id}',
            venta.total,
            executor: txn,
          );
          debugPrint('Ingreso financiero registrado en SQLite (ACID): \$${venta.total.toStringAsFixed(2)}');
        }
      });

      // 4. Tras confirmarse el COMMIT exitoso de la transacción, sincronizamos la memoria local
      for (var articulo in venta.articulos) {
        final prodMemoria =
            controladorInventario.obtenerProducto(articulo.producto.id);
        prodMemoria?.reducirInventario(articulo.cantidad);
      }
      SyncService.instancia.pushLocalChanges().ignore();
    } catch (e, stackTrace) {
      debugPrint('CRÍTICO: Fallo al guardar venta en SQLite: $e\n$stackTrace');
      rethrow;
    }
  }
}
