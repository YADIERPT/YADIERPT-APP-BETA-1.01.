import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:intl/intl.dart';

import '../Tema/app_theme.dart';
import '../Controladores/controlador_sincronizacion.dart';
import '../Controladores/controlador_autenticacion.dart';
import '../Modelos/colaborador.dart';

/// Pantalla limpia y segura de Sincronización y Respaldo.
/// Accesible para Empleados y Dueños, sin exposición de datos técnicos sensibles.
class SincronizacionVista extends StatefulWidget {
  final ControladorSincronizacion? controladorSincronizacion;

  const SincronizacionVista({
    super.key,
    this.controladorSincronizacion,
  });

  @override
  State<SincronizacionVista> createState() => _SincronizacionVistaState();
}

class _SincronizacionVistaState extends State<SincronizacionVista> {
  ControladorSincronizacion? _controladorLocal;

  ControladorSincronizacion _obtenerControlador(BuildContext context) {
    if (widget.controladorSincronizacion != null) {
      return widget.controladorSincronizacion!;
    }
    if (_controladorLocal != null) {
      return _controladorLocal!;
    }
    try {
      return Provider.of<ControladorSincronizacion>(context);
    } catch (_) {
      _controladorLocal = ControladorSincronizacion();
      return _controladorLocal!;
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final ctrl = _obtenerControlador(context);
      ctrl.cargarDetallesCompletos();
    });
  }

  String _formatearFecha(DateTime? fecha) {
    if (fecha == null) return 'Sin registros de sincronización';
    final formato = DateFormat('dd/MM/yyyy HH:mm');
    final ahora = DateTime.now();
    final diferencia = ahora.difference(fecha.toLocal());

    String tiempoRelativo;
    if (diferencia.inSeconds < 60) {
      tiempoRelativo = 'hace unos momentos';
    } else if (diferencia.inMinutes < 60) {
      tiempoRelativo = 'hace ${diferencia.inMinutes} min';
    } else if (diferencia.inHours < 24) {
      tiempoRelativo = 'hace ${diferencia.inHours} h';
    } else {
      tiempoRelativo = 'hace ${diferencia.inDays} d';
    }

    return '${formato.format(fecha.toLocal())} ($tiempoRelativo)';
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = _obtenerControlador(context);
    RolUsuario? rolActual;
    try {
      rolActual = context.watch<ControladorAutenticacion>().usuarioActual?.rol;
    } catch (_) {}

    final bool esDuena = rolActual?.esDuena ?? false;

    return AnimatedBuilder(
      animation: ThemeManager.instance,
      builder: (context, _) {
        return ListenableBuilder(
          listenable: ctrl,
          builder: (context, _) {
            return Scaffold(
              backgroundColor: AppColors.surface,
              appBar: AppBar(
                backgroundColor: AppColors.surface,
                elevation: 0,
                iconTheme: IconThemeData(color: AppColors.textPrimary),
                title: Text(
                  'Sincronización y Respaldo',
                  style: TextStyle(
                    color: AppColors.textPrimary,
                    fontWeight: FontWeight.bold,
                    fontSize: 18,
                  ),
                ),
                actions: [
                  IconButton(
                    icon: const Icon(Icons.refresh_rounded),
                    tooltip: 'Actualizar estado',
                    onPressed: () async {
                      await ctrl.cargarDetallesCompletos();
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).hideCurrentSnackBar();
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('Estado de sincronización actualizado'),
                            behavior: SnackBarBehavior.floating,
                            duration: Duration(seconds: 1),
                          ),
                        );
                      }
                    },
                  ),
                ],
              ),
              body: SafeArea(
                child: ListView(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
                  children: [
                    // 1. Tarjeta Limpia de Estado de Conexión y Nube
                    _construirTarjetaEstado(ctrl),
                    const SizedBox(height: 16),

                    // 2. Botón Principal: Sincronizar Ahora
                    _construirBotonSincronizar(ctrl),

                    // 3. Switch de Sincronización Automática (Solo visible para la Dueña/Admin)
                    if (esDuena) ...[
                      const SizedBox(height: 16),
                      _construirTarjetaSwitchAutoSync(ctrl),
                    ],

                    const SizedBox(height: 24),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  /// Tarjeta visual limpia del estado actual de red y sincronización (Sin fugas de datos técnicos)
  Widget _construirTarjetaEstado(ControladorSincronizacion ctrl) {
    IconData iconoPrincipal;
    Color colorIcono;
    Color fondoIcono;
    String tituloEstado;
    String descripcionEstado;

    if (!ctrl.enLinea) {
      iconoPrincipal = Icons.wifi_off_rounded;
      colorIcono = AppColors.textSecondary;
      fondoIcono = AppColors.secondarySurface;
      tituloEstado = 'Sin conexión a internet';
      descripcionEstado =
          'Tus ventas y cambios se guardan de forma segura en este teléfono y se respaldarán automáticamente al recuperar la señal.';
    } else if (ctrl.sincronizando) {
      iconoPrincipal = Icons.sync_rounded;
      colorIcono = AppColors.brightGreen;
      fondoIcono = AppColors.subtleGreen;
      tituloEstado = 'Sincronizando...';
      descripcionEstado =
          'Actualizando ventas, productos y catálogo con la nube...';
    } else if (ctrl.cambiosPendientes > 0) {
      iconoPrincipal = Icons.cloud_upload_outlined;
      colorIcono = AppColors.primary;
      fondoIcono = AppColors.primaryContainer;
      final int pendientes = ctrl.cambiosPendientes;
      tituloEstado = '$pendientes ${pendientes == 1 ? 'cambio pendiente' : 'cambios pendientes'}';
      descripcionEstado =
          'Hay información local lista para respaldar. Presiona "Sincronizar Ahora" para enviar tus cambios.';
    } else if (ctrl.estadoUI == EstadoSincronizacionUI.error) {
      iconoPrincipal = Icons.info_outline_rounded;
      colorIcono = AppColors.amber;
      fondoIcono = AppColors.subtleAmber;
      tituloEstado = 'Pendiente de sincronizar';
      descripcionEstado =
          'Hay cambios pendientes por enviar. Verifica tu conexión a internet y presiona "Sincronizar Ahora".';
    } else {
      iconoPrincipal = Icons.cloud_done_rounded;
      colorIcono = AppColors.brightGreen;
      fondoIcono = AppColors.subtleGreen;
      tituloEstado = 'Todo sincronizado';
      descripcionEstado =
          'Tus ventas, catálogo y clientes están completamente al día y respaldados.';
    }

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.border, width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: fondoIcono,
                  shape: BoxShape.circle,
                ),
                child: Icon(iconoPrincipal, color: colorIcono, size: 28),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      tituloEstado,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Row(
                      children: [
                        Container(
                          width: 8,
                          height: 8,
                          decoration: BoxDecoration(
                            color: ctrl.enLinea ? AppColors.brightGreen : AppColors.textSecondary,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          ctrl.enLinea ? 'En línea' : 'Sin conexión',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: ctrl.enLinea ? AppColors.brightGreen : AppColors.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Text(
            descripcionEstado,
            style: TextStyle(
              fontSize: 13,
              color: AppColors.textSecondary,
              height: 1.4,
            ),
          ),
          const SizedBox(height: 14),
          Divider(height: 1, color: AppColors.border),
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.access_time_rounded, size: 16, color: AppColors.textSecondary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Última sincronización:\n${_formatearFecha(ctrl.ultimaSyncExitosa)}',
                  style: TextStyle(
                    fontSize: 12,
                    color: AppColors.textSecondary,
                    height: 1.35,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// Botón principal de sincronización manual con feedback limpio y sanitizado
  Widget _construirBotonSincronizar(ControladorSincronizacion ctrl) {
    return SizedBox(
      width: double.infinity,
      height: 50,
      child: ElevatedButton.icon(
        key: const ValueKey('boton_sincronizar_ahora'),
        onPressed: ctrl.sincronizando
            ? null
            : () async {
                final res = await ctrl.sincronizarManual();
                if (!mounted) return;
                ScaffoldMessenger.of(context).hideCurrentSnackBar();

                if (res.exitoso) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: const Text('Sincronización completada con éxito.'),
                      backgroundColor: AppColors.primary,
                      behavior: SnackBarBehavior.floating,
                      duration: const Duration(seconds: 3),
                    ),
                  );
                } else {
                  // Mensaje amigable y sanitizado para el usuario; detalles técnicos a log de desarrollo
                  debugPrint('Aviso técnico de sincronización: ${res.error}');
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: const Text(
                        'No se pudo sincronizar en este momento. Revisa tu conexión a internet e intenta de nuevo.',
                      ),
                      backgroundColor: AppColors.coral,
                      behavior: SnackBarBehavior.floating,
                      duration: const Duration(seconds: 4),
                    ),
                  );
                }
              },
        icon: ctrl.sincronizando
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: Colors.white,
                ),
              )
            : const Icon(Icons.sync_rounded),
        label: Text(
          ctrl.sincronizando ? 'Sincronizando...' : 'Sincronizar Ahora',
          style: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.bold,
          ),
        ),
        style: ElevatedButton.styleFrom(
          backgroundColor: AppColors.primary,
          foregroundColor: Colors.white,
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
    );
  }

  /// Switch de sincronización automática exclusivo para el Dueño/Admin
  Widget _construirTarjetaSwitchAutoSync(ControladorSincronizacion ctrl) {
    return Material(
      color: AppColors.card,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: AppColors.border, width: 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: SwitchListTile(
        key: const ValueKey('switch_sincronizacion_activa'),
        activeThumbColor: AppColors.primary,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        title: Text(
          'Sincronización Automática',
          style: TextStyle(
            color: AppColors.textPrimary,
            fontWeight: FontWeight.bold,
            fontSize: 14,
          ),
        ),
        subtitle: Text(
          'Respaldar datos en segundo plano automáticamente',
          style: TextStyle(
            color: AppColors.textSecondary,
            fontSize: 12,
          ),
        ),
        value: ctrl.syncHabilitada,
        onChanged: (habilitar) async {
          await ctrl.alternarSyncHabilitada(habilitar);
          if (mounted) {
            ScaffoldMessenger.of(context).hideCurrentSnackBar();
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  habilitar
                      ? 'Sincronización automática activada'
                      : 'Sincronización automática pausada',
                ),
                behavior: SnackBarBehavior.floating,
                duration: const Duration(seconds: 2),
              ),
            );
          }
        },
      ),
    );
  }
}
