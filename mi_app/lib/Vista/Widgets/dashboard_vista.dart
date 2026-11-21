import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../Controladores/controlador_inicio.dart';
import '../../Controladores/controlador_inventario.dart';
import '../../Controladores/controlador_ventas.dart';
import '../../Controladores/controlador_autenticacion.dart';
import '../../Modelos/venta.dart';
import '../../Modelos/colaborador.dart';
import '../../Tema/app_theme.dart';
import '../historial_ventas_vista.dart';
import '../deudores_vista.dart';
import '../inventario_vista.dart';
import '../../Controladores/controlador_cuentas_por_cobrar.dart';
import '../../Servicios/motor_feedback.dart';
import '../../Servicios/servicio_conectividad.dart';
import '../../Servicios/sync_service.dart';
import '../../Utilidades/formateador.dart';

class DashboardVista extends StatefulWidget {
  final Function? alNavegar;

  const DashboardVista({
    super.key,
    this.alNavegar,
  });

  @override
  State<DashboardVista> createState() => _DashboardVistaState();
}

class _DashboardVistaState extends State<DashboardVista> {
  bool _expandirStockBajo = false;
  int? _indiceHoraSeleccionada;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      MotorFeedback.reproducirStartupUnaVez();
    });
  }

  void _navegarA(int indice, {String? highlightProductId}) {
    if (widget.alNavegar != null) {
      if (highlightProductId != null) {
        try {
          Function.apply(widget.alNavegar!, [indice], {#highlightProductId: highlightProductId});
          return;
        } catch (_) {}
      }
      try {
        Function.apply(widget.alNavegar!, [indice]);
        return;
      } catch (_) {}
    }
    if (indice == 2 && mounted) {
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (context) => InventarioVista(highlightProductId: highlightProductId),
        ),
      );
    }
  }

  Future<void> _handleRefresh() async {
    final cInicio = context.read<ControladorInicio>();
    final cInv = context.read<ControladorInventario>();
    final cVentas = context.read<ControladorVentas>();

    // 1. Ejecutar ciclo completo de sincronización secuencial en orden estricto (Fase 5)
    final syncService = SyncService.instancia;
    final resPush = await syncService.pushLocalChanges();
    final resImages = await syncService.syncImages();
    final resPull = await syncService.pullCloudChanges();

    debugPrint('Dashboard [_handleRefresh]: resPush.exitoso=${resPush.exitoso} (error: ${resPush.error})');
    debugPrint('Dashboard [_handleRefresh]: resImages.exitoso=${resImages.exitoso} (error: ${resImages.error})');
    debugPrint('Dashboard [_handleRefresh]: resPull.exitoso=${resPull.exitoso} (error: ${resPull.error})');

    // 2. Recargar modelos y métricas locales en memoria tras el Pull
    await cInv.cargarProductos();
    await cVentas.cargarVentas();
    await cInicio.inicializarDatosOffline();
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
            backgroundColor: const Color(0xFF1565C0),
            behavior: SnackBarBehavior.floating,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            duration: const Duration(seconds: 3),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    // 1. Inyección declarativa y escucha reactiva vía context.watch
    final cInicio = context.watch<ControladorInicio>();
    final cAuth = context.watch<ControladorAutenticacion>();

    return AnimatedBuilder(
      animation: ThemeManager.instance,
      builder: (context, _) {
        // Consumo directo de métricas precomputadas en O(1) desde el controlador
        final metricas = cInicio.metricasDashboard;
        final productosBajoStock = metricas.productosBajoStock;
        final totalVentas = metricas.totalVentas;
        final cantidadVentas = metricas.cantidadVentas;
        final ticketPromedio = metricas.ticketPromedio;
        final ventasRecientes = metricas.ventasRecientes;
        final deudoresPendientes = metricas.deudoresPendientes;
        final totalPorCobrar = metricas.totalPorCobrar;
        final deudoresRecientes = metricas.deudoresRecientes;
        final puntosGrafico = metricas.puntosGrafico;
        final maxMonto = metricas.maxMonto;
        final horaTooltip = metricas.horaTooltip;
        final montoTooltip = metricas.montoTooltip;
        final ventasTooltip = metricas.ventasTooltip;
        final idxDestacado = metricas.idxDestacado;
        final periodoSeleccionado = cInicio.periodoSeleccionado;

        final usuarioActual = cAuth.usuarioActual;
        final bool esEmpleado = usuarioActual?.rol == RolUsuario.empleado;
        final bool tienePermisoFinanzas = usuarioActual?.rol.puedeVerFinanzas ?? false;
        final bool isDark = Theme.of(context).brightness == Brightness.dark;

        return Scaffold(
          resizeToAvoidBottomInset: false,
          backgroundColor: AppColors.surface,
          body: RefreshIndicator(
            color: AppColors.primary,
            backgroundColor: AppColors.card,
            strokeWidth: 2.5,
            displacement: 40.0,
            onRefresh: _handleRefresh,
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(
                parent: BouncingScrollPhysics(),
              ),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            children: [
                if (!esEmpleado) ...[
                  // Tarjeta Financiera de Ingresos y Gráficos (Oculta para Rol Empleado)
                  Material(
                    color: Colors.transparent,
                    child: Ink(
                      decoration: BoxDecoration(
                        color: AppColors.homeCardBackground,
                        gradient: AppColors.homeCardGradient,
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: AppColors.homeCardBorder, width: 1),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(
                              alpha: isDark ? 0.25 : 0.04,
                            ),
                            blurRadius: 10,
                            offset: const Offset(0, 4),
                          ),
                        ],
                      ),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(20),
                        splashColor: AppColors.primary.withValues(alpha: 0.12),
                        highlightColor: AppColors.primary.withValues(alpha: 0.06),
                        onTap: tienePermisoFinanzas
                            ? () {
                                MotorFeedback.feedbackIngresos();
                                Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (context) => HistorialVentasVista(
                                      controladorVentas: context.read<ControladorVentas>(),
                                    ),
                                  ),
                                );
                              }
                            : () {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    backgroundColor: AppColors.error,
                                    behavior: SnackBarBehavior.floating,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                    content: const Text(
                                      'Acceso restringido: Solo la Dueña y Gerencia pueden consultar el reporte detallado.',
                                      style: TextStyle(color: Colors.white),
                                    ),
                                  ),
                                );
                              },
                        child: Column(
                          children: [
                            Padding(
                              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Text(
                                              'Ingresos Totales',
                                              style: TextStyle(
                                                fontSize: 12,
                                                color: AppColors.textSecondary,
                                                fontWeight: FontWeight.w500,
                                              ),
                                            ),
                                            const SizedBox(width: 4),
                                            Icon(
                                              Icons.arrow_forward_ios_rounded,
                                              size: 11,
                                              color: AppColors.textSecondary,
                                            ),
                                          ],
                                        ),
                                const SizedBox(height: 4),
                                FittedBox(
                                  fit: BoxFit.scaleDown,
                                  alignment: Alignment.centerLeft,
                                  child: Row(
                                    children: [
                                      Text(
                                        formatoMoneda(totalVentas),
                                        style: TextStyle(
                                          fontSize: 24,
                                          fontWeight: FontWeight.w900,
                                          color: AppColors.brightGreen,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.all(2),
                            decoration: BoxDecoration(
                              color: AppColors.secondarySurface,
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: ['Hoy', 'Semana', 'Mes'].map((opcion) {
                                final bool activa = periodoSeleccionado == opcion;
                                return GestureDetector(
                                  onTap: () {
                                    context.read<ControladorInicio>().cambiarPeriodo(opcion);
                                  },
                                  child: AnimatedContainer(
                                    duration: const Duration(milliseconds: 150),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 4,
                                    ),
                                    decoration: BoxDecoration(
                                      color: activa
                                          ? AppColors.primary
                                          : Colors.transparent,
                                      borderRadius: BorderRadius.circular(16),
                                    ),
                                    child: Text(
                                      opcion,
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: activa
                                            ? FontWeight.bold
                                            : FontWeight.w500,
                                        color: activa
                                            ? Colors.white
                                            : AppColors.textSecondary,
                                      ),
                                    ),
                                  ),
                                );
                              }).toList(),
                            ),
                          ),
                        ],
                      ),
                    ),

                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                      child: Builder(
                        builder: (context) {
                          final int idxFinal = (_indiceHoraSeleccionada != null &&
                                  _indiceHoraSeleccionada! >= 0 &&
                                  _indiceHoraSeleccionada! < puntosGrafico.length)
                              ? _indiceHoraSeleccionada!
                              : idxDestacado;

                          final pSel = (idxFinal >= 0 && idxFinal < puntosGrafico.length)
                              ? puntosGrafico[idxFinal]
                              : null;
                          final String dHora = pSel?['hora'] ?? horaTooltip;
                          final double dMonto =
                              (pSel?['monto'] as num?)?.toDouble() ?? montoTooltip;
                          final int dVentas =
                              (pSel?['conteo'] as num?)?.toInt() ?? ventasTooltip;

                          return Column(
                            children: [
                              Center(
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 4,
                                  ),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF1E2421),
                                    borderRadius: BorderRadius.circular(8),
                                    border: Border.all(
                                      color:
                                          AppColors.brightGreen.withOpacity(0.5),
                                      width: 1,
                                    ),
                                    boxShadow: [
                                      BoxShadow(
                                        color: Colors.black.withOpacity(0.25),
                                        blurRadius: 4,
                                        offset: const Offset(0, 2),
                                      ),
                                    ],
                                  ),
                                  child: Text(
                                    '$dHora • ${formatoMoneda(dMonto)} ($dVentas ventas)',
                                    style: const TextStyle(
                                      color: Color(0xFFF0F4F1),
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                      letterSpacing: 0.2,
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(height: 8),
                              SizedBox(
                                height: 72,
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.end,
                                  mainAxisAlignment:
                                      MainAxisAlignment.spaceBetween,
                                  children:
                                      puntosGrafico.asMap().entries.map((entry) {
                                    final idx = entry.key;
                                    final p = entry.value;
                                    final bool isDestacado = idx == idxFinal;
                                    final double monto =
                                        (p['monto'] as num).toDouble();
                                    double factor = maxMonto > 0
                                        ? (monto / maxMonto)
                                        : 0.0;
                                    double factorAltura = monto > 0
                                        ? math.max(0.15, factor)
                                        : 0.06;
                                    final String etiqueta = p['etiqueta'] ?? '';

                                    return Expanded(
                                      child: GestureDetector(
                                        behavior: HitTestBehavior.opaque,
                                        onTap: () {
                                          setState(() {
                                            _indiceHoraSeleccionada = idx;
                                          });
                                        },
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 2.0),
                                          child: Column(
                                            mainAxisAlignment:
                                                MainAxisAlignment.end,
                                            children: [
                                              Expanded(
                                                child: Align(
                                                  alignment:
                                                      Alignment.bottomCenter,
                                                  child: FractionallySizedBox(
                                                    heightFactor: factorAltura,
                                                    child: Container(
                                                      decoration: BoxDecoration(
                                                        color: isDestacado && monto > 0
                                                            ? AppColors.brightGreen
                                                            : (monto > 0
                                                                ? AppColors.brightGreen
                                                                    .withOpacity(0.6)
                                                                : (ThemeManager.instance.isDarkMode
                                                                    ? const Color(
                                                                        0xFF2C2C2E)
                                                                    : AppColors
                                                                        .secondarySurface)),
                                                        borderRadius:
                                                            const BorderRadius
                                                                .vertical(
                                                          top: Radius.circular(3),
                                                        ),
                                                        border: isDestacado
                                                            ? Border.all(
                                                                color: Colors.white
                                                                    .withOpacity(
                                                                        0.5),
                                                                width: 1,
                                                              )
                                                            : null,
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              ),
                                              const SizedBox(height: 4),
                                              SizedBox(
                                                height: 12,
                                                child: Text(
                                                  etiqueta,
                                                  maxLines: 1,
                                                  softWrap: false,
                                                  overflow: TextOverflow.visible,
                                                  style: TextStyle(
                                                    color: isDestacado && monto > 0
                                                        ? AppColors.brightGreen
                                                        : AppColors.textSecondary,
                                                    fontSize: 8.5,
                                                    fontWeight: isDestacado && monto > 0
                                                        ? FontWeight.bold
                                                        : FontWeight.normal,
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    );
                                  }).toList(),
                                ),
                              ),
                            ],
                          );
                        },
                      ),
                    ),

                    const SizedBox(height: 8),

                    Divider(height: 1, color: AppColors.border),

                    Container(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              children: [
                                Text(
                                  '$cantidadVentas',
                                  style: TextStyle(
                                    color: AppColors.turquoise,
                                    fontSize: 16,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  'Ventas',
                                  style: TextStyle(
                                    color: AppColors.textSecondary,
                                    fontSize: 11,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Container(
                            height: 28,
                            width: 1,
                            color: AppColors.border,
                          ),
                          Expanded(
                            child: Column(
                              children: [
                                Text(
                                  formatoMoneda(ticketPromedio),
                                  style: TextStyle(
                                    color: AppColors.amber,
                                    fontSize: 16,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  'Ticket prom.',
                                  style: TextStyle(
                                    color: AppColors.textSecondary,
                                    fontSize: 11,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Container(
                            height: 28,
                            width: 1,
                            color: AppColors.border,
                          ),
                          Expanded(
                            child: Column(
                              children: [
                                Text(
                                  '${productosBajoStock.length}',
                                  style: TextStyle(
                                    color: productosBajoStock.isNotEmpty
                                        ? AppColors.warning
                                        : AppColors.textPrimary,
                                    fontSize: 16,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  'Stock bajo',
                                  style: TextStyle(
                                    color: AppColors.textSecondary,
                                    fontSize: 11,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 20),
            ] else ...[
              // Banner Operativo para Rol Empleado (Métricas financieras ocultadas)
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: AppColors.homeCardBackground,
                  gradient: AppColors.homeCardGradient,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: AppColors.homeCardBorder, width: 1),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: isDark ? 0.25 : 0.04),
                      blurRadius: 10,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: AppColors.subtleGreen,
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            Icons.badge_outlined,
                            color: AppColors.brightGreen,
                            size: 24,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Terminal Operativo • Modo Empleado',
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.bold,
                                  color: AppColors.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                'Sesión activa de ${usuarioActual?.nombre ?? "Operador"}. Módulo de cobro, inventario y cuentas.',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: AppColors.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        Expanded(
                          child: ElevatedButton.icon(
                            onPressed: () => _navegarA(1),
                            icon: const Icon(Icons.point_of_sale_rounded, size: 18),
                            label: const Text('Ir al POS'),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: AppColors.primary,
                              foregroundColor: Colors.white,
                              elevation: 0,
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () => _navegarA(2),
                            icon: const Icon(Icons.spa_outlined, size: 18),
                            label: const Text('Inventario'),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: AppColors.textPrimary,
                              side: BorderSide(color: AppColors.border),
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 20),
            ],

              if (productosBajoStock.isNotEmpty) ...[
                Container(
                  decoration: BoxDecoration(
                    color: AppColors.subtleAmber,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: AppColors.amber.withValues(alpha: 0.3),
                      width: 1,
                    ),
                  ),
                  child: Column(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: AppColors.subtleAmber,
                          borderRadius: const BorderRadius.vertical(
                            top: Radius.circular(16),
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.warning_amber_rounded,
                              color: AppColors.amber,
                              size: 18,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Alerta: Productos con stock bajo',
                                style: TextStyle(
                                  color: AppColors.textPrimary,
                                  fontSize: 13,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: AppColors.amber,
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: Text(
                                '${productosBajoStock.length}',
                                style: TextStyle(
                                  color: AppColors.onWarning,
                                  fontSize: 11,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      ListView.builder(
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        itemCount: _expandirStockBajo
                            ? productosBajoStock.length
                            : math.min(productosBajoStock.length, 3),
                        itemBuilder: (context, index) {
                          final prod = productosBajoStock[index];
                          final bool esUltimo = index ==
                              (_expandirStockBajo
                                  ? productosBajoStock.length - 1
                                  : math.min(productosBajoStock.length, 3) - 1);
                          return Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 10,
                            ),
                            decoration: BoxDecoration(
                              border: esUltimo && productosBajoStock.length <= 3
                                  ? null
                                  : Border(
                                      bottom: BorderSide(
                                        color: AppColors.border,
                                        width: 0.5,
                                      ),
                                    ),
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  Icons.spa_outlined,
                                  color: AppColors.primary,
                                  size: 20,
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        prod.nombre,
                                        style: TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.bold,
                                          color: AppColors.textPrimary,
                                        ),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      Text(
                                        '${prod.cantidadEnInventario} u. disponibles',
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: AppColors.warning,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                ElevatedButton(
                                  onPressed: () {
                                    MotorFeedback.vibracionLigera();
                                    _navegarA(2, highlightProductId: prod.id);
                                  },
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: AppColors.warning,
                                    foregroundColor: AppColors.onWarning,
                                    elevation: 0,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 4,
                                    ),
                                    minimumSize: const Size(60, 28),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                  ),
                                  child: const Text(
                                    'Reponer',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
                      if (productosBajoStock.length > 3)
                        InkWell(
                          onTap: () {
                            MotorFeedback.vibracionLigera();
                            setState(() {
                              _expandirStockBajo = !_expandirStockBajo;
                            });
                          },
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 10),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Text(
                                  _expandirStockBajo
                                      ? 'Mostrar menos'
                                      : 'Ver todos (${productosBajoStock.length})',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.bold,
                                    color: AppColors.primary,
                                  ),
                                ),
                                const SizedBox(width: 4),
                                Icon(
                                  _expandirStockBajo
                                      ? Icons.keyboard_arrow_up_rounded
                                      : Icons.keyboard_arrow_down_rounded,
                                  size: 18,
                                  color: AppColors.primary,
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 20),
              ],

              // ==========================================
              // TARJETA DE DEUDORES Y APARTADOS EN INICIO
              // ==========================================
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.account_balance_wallet_outlined,
                        size: 18,
                        color: AppColors.amber,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        'Cuentas por Cobrar',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.bold,
                          color: AppColors.textPrimary,
                        ),
                      ),
                      if (deudoresPendientes.isNotEmpty) ...[
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: AppColors.subtleAmber,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: AppColors.amber.withValues(alpha: 0.3),
                              width: 0.8,
                            ),
                          ),
                          child: Text(
                            '${deudoresPendientes.length}',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                              color: AppColors.amber,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  InkWell(
                    onTap: () {
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (context) => DeudoresVista(
                            controladorCuentasPorCobrar:
                                context.read<ControladorCuentasPorCobrar>(),
                          ),
                        ),
                      );
                    },
                    borderRadius: BorderRadius.circular(8),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 4,
                      ),
                      child: Row(
                        children: [
                          Text(
                            'Ver todos',
                            style: TextStyle(
                              fontSize: 12,
                              color: AppColors.primary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(width: 2),
                          Icon(
                            Icons.chevron_right,
                            size: 16,
                            color: AppColors.primary,
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),

              Container(
                decoration: BoxDecoration(
                  color: AppColors.homeCardBackground,
                  gradient: AppColors.homeCardGradient,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: AppColors.homeCardBorder, width: 1),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: isDark ? 0.20 : 0.04),
                      blurRadius: 8,
                      offset: const Offset(0, 3),
                    ),
                  ],
                ),
                child: deudoresPendientes.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16.0,
                          vertical: 20.0,
                        ),
                        child: Row(
                          children: [
                            Container(
                              width: 36,
                              height: 36,
                              decoration: BoxDecoration(
                                color: AppColors.subtleGreen,
                                shape: BoxShape.circle,
                              ),
                              child: Icon(
                                Icons.check_circle_outline,
                                color: AppColors.brightGreen,
                                size: 20,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Sin deudas pendientes',
                                    style: TextStyle(
                                      color: AppColors.textPrimary,
                                      fontSize: 13,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                  Text(
                                    'Todas las ventas y apartados están al día.',
                                    style: TextStyle(
                                      color: AppColors.textSecondary,
                                      fontSize: 11,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      )
                    : Column(
                        children: [
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'Total por Cobrar',
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: AppColors.textSecondary,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      formatoMoneda(totalPorCobrar),
                                      style: TextStyle(
                                        fontSize: 18,
                                        fontWeight: FontWeight.w900,
                                        color: AppColors.amber,
                                      ),
                                    ),
                                  ],
                                ),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 4,
                                  ),
                                  decoration: BoxDecoration(
                                    color: AppColors.subtleAmber,
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: Text(
                                    '${deudoresPendientes.length} ${deudoresPendientes.length == 1 ? "cuenta" : "cuentas"}',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.bold,
                                      color: AppColors.amber,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Divider(height: 1, color: AppColors.homeCardBorder),
                          ...deudoresRecientes.asMap().entries.map((entry) {
                            final idx = entry.key;
                            final venta = entry.value;
                            final String folio = venta.id.length > 5
                                ? venta.id.substring(venta.id.length - 5)
                                : venta.id;
                            final bool esApartado =
                                venta.estado == EstadoVenta.apartada;

                            return InkWell(
                              onTap: () {
                                Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (context) => DeudoresVista(
                                      controladorCuentasPorCobrar: context
                                          .read<ControladorCuentasPorCobrar>(),
                                    ),
                                  ),
                                );
                              },
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 11,
                                ),
                                decoration: BoxDecoration(
                                  border: idx < deudoresRecientes.length - 1
                                      ? Border(
                                          bottom: BorderSide(
                                            color: AppColors.border,
                                            width: 0.5,
                                          ),
                                        )
                                      : null,
                                ),
                                child: Row(
                                  children: [
                                    Container(
                                      width: 36,
                                      height: 36,
                                      decoration: BoxDecoration(
                                        color: esApartado
                                            ? AppColors.subtleTurquoise
                                            : AppColors.subtleAmber,
                                        shape: BoxShape.circle,
                                      ),
                                      child: Icon(
                                        esApartado
                                            ? Icons.bookmark_border_rounded
                                            : Icons.person_outline,
                                        color: esApartado
                                            ? AppColors.turquoise
                                            : AppColors.amber,
                                        size: 18,
                                      ),
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            venta.cliente.isNotEmpty
                                                ? venta.cliente
                                                : 'Cliente Mostrador',
                                            style: TextStyle(
                                              color: AppColors.textPrimary,
                                              fontSize: 13,
                                              fontWeight: FontWeight.bold,
                                            ),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                          Text(
                                            'Venta #$folio · ${venta.fecha.day.toString().padLeft(2, '0')}/${venta.fecha.month.toString().padLeft(2, '0')}',
                                            style: TextStyle(
                                              color: AppColors.textSecondary,
                                              fontSize: 11,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.end,
                                      children: [
                                        Text(
                                          formatoMoneda(venta.saldoPendiente),
                                          style: TextStyle(
                                            color: AppColors.amber,
                                            fontSize: 13,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                        Text(
                                          'de ${formatoMoneda(venta.total)}',
                                          style: TextStyle(
                                            color: AppColors.textSecondary,
                                            fontSize: 10,
                                          ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(width: 4),
                                    Icon(
                                      Icons.chevron_right,
                                      size: 16,
                                      color: AppColors.textSecondary,
                                    ),
                                  ],
                                ),
                              ),
                            );
                          }),
                        ],
                      ),
              ),
              const SizedBox(height: 20),

              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Últimas ventas',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.bold,
                      color: AppColors.textPrimary,
                    ),
                  ),
                  InkWell(
                    onTap: () {
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (context) => HistorialVentasVista(
                            controladorVentas: context.read<ControladorVentas>(),
                          ),
                        ),
                      );
                    },
                    borderRadius: BorderRadius.circular(8),
                    child: Padding(
                      padding:
                          const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                      child: Row(
                        children: [
                          Text(
                            'Ver historial',
                            style: TextStyle(
                              fontSize: 12,
                              color: AppColors.primary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(width: 2),
                          Icon(
                            Icons.chevron_right,
                            size: 16,
                            color: AppColors.primary,
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),

              Container(
                decoration: BoxDecoration(
                  color: AppColors.homeCardBackground,
                  gradient: AppColors.homeCardGradient,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: AppColors.homeCardBorder, width: 1),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: isDark ? 0.20 : 0.04),
                      blurRadius: 8,
                      offset: const Offset(0, 3),
                    ),
                  ],
                ),
                child: ventasRecientes.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16.0,
                          vertical: 28.0,
                        ),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              Icons.receipt_long_outlined,
                              size: 40,
                              color: AppColors.textSecondary,
                            ),
                            const SizedBox(height: 10),
                            Text(
                              'Aún no hay ventas el día de hoy',
                              style: TextStyle(
                                color: AppColors.textPrimary,
                                fontSize: 13,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'Cuando registres una venta, aparecerá aquí.',
                              style: TextStyle(
                                color: AppColors.textSecondary,
                                fontSize: 12,
                              ),
                              textAlign: TextAlign.center,
                            ),
                          ],
                        ),
                      )
                    : Column(
                        children: ventasRecientes.asMap().entries.map((entry) {
                          int idx = entry.key;
                          var venta = entry.value;
                          int cantidadArticulos = venta.articulos.fold(
                            0,
                            (sum, art) => sum + art.cantidad,
                          );
                          final String folio = venta.id.length > 5
                              ? venta.id.substring(venta.id.length - 5)
                              : venta.id;
                          final String hora =
                              '${venta.fecha.hour.toString().padLeft(2, '0')}:${venta.fecha.minute.toString().padLeft(2, '0')} hrs';

                          return Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 12,
                            ),
                            decoration: BoxDecoration(
                              border: idx < ventasRecientes.length - 1
                                  ? Border(
                                      bottom: BorderSide(
                                        color: AppColors.border,
                                        width: 0.5,
                                      ),
                                    )
                                  : null,
                            ),
                            child: Row(
                              children: [
                                Container(
                                  width: 38,
                                  height: 38,
                                  decoration: BoxDecoration(
                                    color: AppColors.subtleGreen,
                                    shape: BoxShape.circle,
                                  ),
                                  child: Icon(
                                    Icons.payments_outlined,
                                    color: AppColors.brightGreen,
                                    size: 20,
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        'Venta #$folio',
                                        style: TextStyle(
                                          color: AppColors.textPrimary,
                                          fontSize: 13,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                      Text(
                                        '$cantidadArticulos artículos · $hora',
                                        style: TextStyle(
                                          color: AppColors.textSecondary,
                                          fontSize: 11,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                Text(
                                  formatoMoneda(venta.total),
                                  style: TextStyle(
                                    color: AppColors.brightGreen,
                                    fontSize: 14,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ],
                            ),
                          );
                        }).toList(),
                      ),
              ),
              const SizedBox(height: 24),
              ],
            ),
          ),
        );
      },
    );
  }
}
