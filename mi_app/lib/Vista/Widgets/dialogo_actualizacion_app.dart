import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../Controladores/controlador_actualizacion.dart';
import '../../Controladores/controlador_sincronizacion.dart';
import '../../Tema/app_theme.dart';

/// Diálogo interactivo para buscar, descargar e instalar actualizaciones OTA de Planteapp.
class DialogoActualizacionApp extends StatefulWidget {
  const DialogoActualizacionApp({super.key});

  static Future<void> mostrar(BuildContext context) {
    return showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (_) => const DialogoActualizacionApp(),
    );
  }

  @override
  State<DialogoActualizacionApp> createState() =>
      _DialogoActualizacionAppState();
}

class _DialogoActualizacionAppState extends State<DialogoActualizacionApp> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final ctrl = context.read<ControladorActualizacion>();
      if (ctrl.estado == EstadoActualizacion.inicial ||
          ctrl.estado == EstadoActualizacion.actualizada ||
          ctrl.estado == EstadoActualizacion.error) {
        ctrl.buscarActualizacion();
      }
    });
  }

  String _formatearMb(int bytes) {
    if (bytes <= 0) return 'Tamaño desconocido';
    final mb = bytes / (1024 * 1024);
    return '${mb.toStringAsFixed(1)} MB';
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = context.watch<ControladorActualizacion>();
    int cambiosPendientes = 0;
    try {
      cambiosPendientes = context.watch<ControladorSincronizacion>().cambiosPendientes;
    } catch (_) {}

    final bool bloqueadoCierre =
        ctrl.estado == EstadoActualizacion.descargando ||
        ctrl.estado == EstadoActualizacion.verificandoIntegridad;

    return PopScope(
      canPop: !bloqueadoCierre,
      child: Dialog(
        backgroundColor: AppColors.card,
        elevation: 8,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(24),
          side: BorderSide(color: AppColors.border, width: 1),
        ),
        insetPadding: const EdgeInsets.symmetric(horizontal: 22, vertical: 24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 22, 20, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildEncabezado(ctrl),
                const SizedBox(height: 16),
                _buildContenidoEstado(ctrl, cambiosPendientes),
                const SizedBox(height: 18),
                _buildAcciones(context, ctrl),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildEncabezado(ControladorActualizacion ctrl) {
    final bool hayNueva = ctrl.hayActualizacionDisponible;
    return Row(
      children: [
        Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: hayNueva ? AppColors.subtleGreen : AppColors.primaryContainer,
            shape: BoxShape.circle,
          ),
          child: Icon(
            hayNueva ? Icons.system_update_rounded : Icons.verified_outlined,
            color: hayNueva ? AppColors.brightGreen : AppColors.primary,
            size: 24,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Actualización de Planteapp',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.bold,
                  color: AppColors.textPrimary,
                ),
              ),
              Text(
                'Versión instalada: v${ctrl.versionLocal.etiqueta}',
                style: TextStyle(
                  fontSize: 12.5,
                  color: AppColors.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildContenidoEstado(
    ControladorActualizacion ctrl,
    int cambiosPendientes,
  ) {
    switch (ctrl.estado) {
      case EstadoActualizacion.inicial:
      case EstadoActualizacion.verificando:
        return Container(
          padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 16),
          decoration: BoxDecoration(
            color: AppColors.secondarySurface,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Row(
            children: [
              SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(
                  strokeWidth: 2.5,
                  color: AppColors.primary,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Text(
                  'Buscando la última versión publicada...',
                  style: TextStyle(
                    fontSize: 13.5,
                    color: AppColors.textPrimary,
                  ),
                ),
              ),
            ],
          ),
        );

      case EstadoActualizacion.actualizada:
        return Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: AppColors.subtleGreen,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: AppColors.brightGreen.withValues(alpha: 0.35),
            ),
          ),
          child: Row(
            children: [
              Icon(Icons.check_circle_outline, color: AppColors.brightGreen),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Tu aplicación ya está actualizada a la versión más reciente.',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w500,
                    color: AppColors.textPrimary,
                  ),
                ),
              ),
            ],
          ),
        );

      case EstadoActualizacion.disponible:
      case EstadoActualizacion.listoParaInstalar:
        final rel = ctrl.actualizacionDisponible!;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: AppColors.secondarySurface,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AppColors.border, width: 0.8),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: AppColors.subtleGreen,
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Text(
                          'Nueva: v${rel.etiquetaVersion}',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.bold,
                            color: AppColors.brightGreen,
                          ),
                        ),
                      ),
                      Text(
                        _formatearMb(rel.tamanoBytes),
                        style: TextStyle(
                          fontSize: 12,
                          color: AppColors.textSecondary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                  if (rel.notasLanzamiento.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Text(
                      'Novedades:',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        color: AppColors.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 4),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 140),
                      child: SingleChildScrollView(
                        child: Text(
                          rel.notasLanzamiento,
                          style: TextStyle(
                            fontSize: 13,
                            color: AppColors.textPrimary,
                            height: 1.35,
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (cambiosPendientes > 0) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: AppColors.subtleAmber,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    Icon(Icons.info_outline, size: 18, color: AppColors.amber),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Tienes $cambiosPendientes cambios locales pendientes de subir a la nube. Tus datos se conservan al actualizar, pero se recomienda sincronizar antes.',
                        style: TextStyle(
                          fontSize: 12,
                          color: AppColors.textPrimary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            if (ctrl.estado == EstadoActualizacion.listoParaInstalar) ...[
              const SizedBox(height: 10),
              Text(
                'Paquete verificado. Si no se abrió el instalador automáticamente, presiona "Instalar ahora".',
                style: TextStyle(
                  fontSize: 12.5,
                  color: AppColors.brightGreen,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ],
        );

      case EstadoActualizacion.descargando:
      case EstadoActualizacion.verificandoIntegridad:
        final esVerificacion =
            ctrl.estado == EstadoActualizacion.verificandoIntegridad;
        final pct = (ctrl.progreso * 100).toStringAsFixed(0);
        return Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: AppColors.secondarySurface,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    esVerificacion
                        ? 'Verificando integridad del archivo...'
                        : 'Descargando actualización...',
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textPrimary,
                    ),
                  ),
                  if (!esVerificacion)
                    Text(
                      '$pct%',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.bold,
                        color: AppColors.primary,
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: LinearProgressIndicator(
                  value: esVerificacion || ctrl.bytesTotales <= 0
                      ? null
                      : ctrl.progreso,
                  minHeight: 8,
                  color: AppColors.primary,
                  backgroundColor: AppColors.border,
                ),
              ),
              if (!esVerificacion && ctrl.bytesTotales > 0) ...[
                const SizedBox(height: 8),
                Text(
                  '${_formatearMb(ctrl.bytesRecibidos)} de ${_formatearMb(ctrl.bytesTotales)}',
                  textAlign: TextAlign.right,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ],
          ),
        );

      case EstadoActualizacion.error:
        return Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: AppColors.error.withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: AppColors.error.withValues(alpha: 0.35),
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(Icons.error_outline, color: AppColors.error, size: 20),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  ctrl.mensajeError ?? 'Ocurrió un error inesperado.',
                  style: TextStyle(
                    fontSize: 13,
                    color: AppColors.textPrimary,
                  ),
                ),
              ),
            ],
          ),
        );
    }
  }

  Widget _buildAcciones(
    BuildContext context,
    ControladorActualizacion ctrl,
  ) {
    switch (ctrl.estado) {
      case EstadoActualizacion.verificando:
      case EstadoActualizacion.inicial:
        return SizedBox(
          height: 44,
          child: TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(
              'Cerrar',
              style: TextStyle(color: AppColors.textSecondary),
            ),
          ),
        );

      case EstadoActualizacion.descargando:
        return SizedBox(
          height: 44,
          child: OutlinedButton(
            onPressed: ctrl.cancelarDescarga,
            style: OutlinedButton.styleFrom(
              side: BorderSide(color: AppColors.border),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            child: Text(
              'Cancelar descarga',
              style: TextStyle(color: AppColors.textSecondary),
            ),
          ),
        );

      case EstadoActualizacion.verificandoIntegridad:
        return const SizedBox(height: 8);

      case EstadoActualizacion.disponible:
        return Row(
          children: [
            Expanded(
              child: SizedBox(
                height: 44,
                child: TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(
                    'Más tarde',
                    style: TextStyle(color: AppColors.textSecondary),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              flex: 2,
              child: SizedBox(
                height: 44,
                child: ElevatedButton.icon(
                  icon: const Icon(Icons.download_rounded, size: 18),
                  label: const Text('Actualizar ahora'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.primary,
                    foregroundColor: Colors.white,
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  onPressed: ctrl.descargarEInstalar,
                ),
              ),
            ),
          ],
        );

      case EstadoActualizacion.listoParaInstalar:
        return Row(
          children: [
            Expanded(
              child: SizedBox(
                height: 44,
                child: TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(
                    'Cerrar',
                    style: TextStyle(color: AppColors.textSecondary),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              flex: 2,
              child: SizedBox(
                height: 44,
                child: ElevatedButton.icon(
                  icon: const Icon(Icons.install_mobile_rounded, size: 18),
                  label: const Text('Instalar ahora'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.brightGreen,
                    foregroundColor: Colors.white,
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  onPressed: ctrl.reintentarInstalacion,
                ),
              ),
            ),
          ],
        );

      case EstadoActualizacion.actualizada:
        return Row(
          children: [
            Expanded(
              child: SizedBox(
                height: 44,
                child: OutlinedButton(
                  onPressed: ctrl.buscarActualizacion,
                  style: OutlinedButton.styleFrom(
                    side: BorderSide(color: AppColors.border),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: Text(
                    'Volver a comprobar',
                    style: TextStyle(color: AppColors.textPrimary),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: SizedBox(
                height: 44,
                child: ElevatedButton(
                  onPressed: () => Navigator.pop(context),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.primary,
                    foregroundColor: Colors.white,
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: const Text('Listo'),
                ),
              ),
            ),
          ],
        );

      case EstadoActualizacion.error:
        return Row(
          children: [
            Expanded(
              child: SizedBox(
                height: 44,
                child: TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(
                    'Cerrar',
                    style: TextStyle(color: AppColors.textSecondary),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              flex: 2,
              child: SizedBox(
                height: 44,
                child: ElevatedButton(
                  onPressed: ctrl.requierePermisoInstalacion
                      ? () async {
                          await ctrl.abrirAjustesInstalacion();
                          if (context.mounted) {
                            await ctrl.reintentarInstalacion();
                          }
                        }
                      : () {
                          if (ctrl.archivoApkDescargado != null) {
                            ctrl.reintentarInstalacion();
                          } else if (ctrl.actualizacionDisponible != null) {
                            ctrl.descargarEInstalar();
                          } else {
                            ctrl.buscarActualizacion();
                          }
                        },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.primary,
                    foregroundColor: Colors.white,
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: Text(
                    ctrl.requierePermisoInstalacion
                        ? 'Ir a Ajustes e Instalar'
                        : 'Reintentar',
                  ),
                ),
              ),
            ),
          ],
        );
    }
  }
}
