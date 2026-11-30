import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import 'Tema/app_theme.dart';
import 'Vista/splash_vista.dart';

import 'BaseDatos/base_datos.dart';
import 'Servicios/motor_feedback.dart';
import 'Servicios/secure_storage_service.dart';
import 'Controladores/controlador_inicio.dart';
import 'Controladores/controlador_inventario.dart';
import 'Controladores/controlador_ventas.dart';
import 'Controladores/controlador_finanzas.dart';
import 'Controladores/controlador_perfil.dart';
import 'Controladores/controlador_autenticacion.dart';
import 'Controladores/controlador_biometrico.dart';
import 'Controladores/controlador_hardware.dart';
import 'Controladores/controlador_cuentas_por_cobrar.dart';
import 'Controladores/controlador_sincronizacion.dart';
import 'Controladores/controlador_actualizacion.dart';
import 'Servicios/servicio_supabase.dart';
import 'Servicios/servicio_realtime.dart';
import 'Servicios/servicio_almacenamiento_imagenes.dart';
import 'IA/Controladores/controlador_ia_compras.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // En modo Release se inhabilitan los logs de depuración para prevenir fugas de datos en Logcat
  if (kReleaseMode) {
    debugPrint = (String? message, {int? wrapWidth}) {};
  }

  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.dark,
    ),
  );

  // Instanciación de servicios y controladores principales
  final secureStorage = SecureStorageService.instancia;
  final baseDeDatos = BaseDeDatos.instancia;

  // Inicialización explícita y completa de la base de datos SQLite antes de lógica de negocio
  try {
    await baseDeDatos.database;
  } catch (e, stack) {
    debugPrint('Error al inicializar BaseDeDatos en arranque: $e\n$stack');
  }

  // Pre-inicializar el directorio de caché de imágenes para que el primer frame
  // ya tenga el directorio resuelto en memoria y obtenerArchivoCacheSincrono funcione.
  ServicioAlmacenamientoImagenes.instancia
      .obtenerDirectorioImagenesLocal()
      .ignore();

  final controladorInventario = ControladorInventario();
  final controladorFinanzas = ControladorFinanzas();
  final controladorPerfil = ControladorPerfil();
  final controladorAutenticacion = ControladorAutenticacion();
  final controladorBiometrico = ControladorBiometrico();
  final controladorHardware = ControladorHardware();
  final controladorIA = ControladorIACompras(
    controladorInventario: controladorInventario,
  );

  final controladorVentas = ControladorVentas(
    controladorInventario: controladorInventario,
    controladorFinanzas: controladorFinanzas,
    controladorPerfil: controladorPerfil,
    controladorIA: controladorIA,
  );

  final controladorCuentasPorCobrar = ControladorCuentasPorCobrar(
    controladorVentas: controladorVentas,
    controladorFinanzas: controladorFinanzas,
  );

  final controladorInicio = ControladorInicio(
    controladorInventario: controladorInventario,
    controladorVentas: controladorVentas,
    controladorFinanzas: controladorFinanzas,
    controladorPerfil: controladorPerfil,
    controladorIA: controladorIA,
    controladorBiometrico: controladorBiometrico,
  );

  // Inicialización de cliente Supabase (silencioso en modo local puro si no hay llaves)
  try {
    await ServicioSupabase.instancia.inicializar();
  } catch (e) {
    debugPrint('Aviso en inicialización de Supabase: $e');
  }

  final controladorSincronizacion = ControladorSincronizacion();
  final controladorActualizacion = ControladorActualizacion();

  // Inicializar servicio de Realtime para sincronización multi-dispositivo (Fase 4b)
  ServicioRealtime.instancia.inicializar();

  // Cargar siempre la cuenta administradora por defecto en un bloque aislado
  try {
    await controladorAutenticacion.cargarUsuariosPorDefecto();
  } catch (e, stack) {
    debugPrint('Aviso al cargar usuarios por defecto: $e\n$stack');
  }

  try {
    await controladorInicio.inicializarDatosOffline();
    await ThemeManager.instance.inicializar();
    await ServicioAlmacenamientoImagenes.instancia
        .obtenerDirectorioImagenesLocal();
    await MotorFeedback.precargar();
    unawaited(MotorFeedback.reproducirStartupUnaVez());
    await controladorActualizacion.cargarVersionLocal();
    unawaited(controladorActualizacion.buscarActualizacion(silencioso: true));
  } catch (e, stack) {
    debugPrint('Aviso de inicialización offline: $e\n$stack');
  }

  runApp(
    MultiProvider(
      providers: [
        // Servicios de infraestructura y persistencia
        Provider<BaseDeDatos>.value(value: baseDeDatos),
        Provider<SecureStorageService>.value(value: secureStorage),

        // Controladores de lógica de negocio y repositorios
        ChangeNotifierProvider<ControladorInventario>.value(value: controladorInventario),
        ChangeNotifierProvider<ControladorFinanzas>.value(value: controladorFinanzas),
        Provider<ControladorPerfil>.value(value: controladorPerfil),
        ChangeNotifierProvider<ControladorAutenticacion>.value(value: controladorAutenticacion),
        ChangeNotifierProvider<ControladorVentas>.value(value: controladorVentas),
        ChangeNotifierProvider<ControladorCuentasPorCobrar>.value(value: controladorCuentasPorCobrar),
        ChangeNotifierProvider<ControladorInicio>.value(value: controladorInicio),
        ChangeNotifierProvider<ControladorIACompras>.value(value: controladorIA),
        ChangeNotifierProvider<ControladorHardware>.value(value: controladorHardware),
        Provider<ControladorBiometrico>.value(value: controladorBiometrico),
        ChangeNotifierProvider<ControladorSincronizacion>.value(value: controladorSincronizacion),
        ChangeNotifierProvider<ControladorActualizacion>.value(value: controladorActualizacion),
      ],
      child: const ViverApp(),
    ),
  );
}

class ViverApp extends StatelessWidget {
  const ViverApp({super.key});

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: ThemeManager.instance,
      builder: (context, _) {
        return MaterialApp(
          scaffoldMessengerKey: ControladorHardware.scaffoldMessengerKey,
          title: 'ViverApp POS',
          debugShowCheckedModeBanner: false,
          theme: AppTheme.lightTheme,
          darkTheme: AppTheme.darkTheme,
          themeMode: ThemeManager.instance.themeMode,
          builder: (context, child) {
            return MediaQuery.withClampedTextScaling(
              maxScaleFactor: 1.1,
              child: Container(
                color: AppColors.appBackground,
                child: child ?? const SizedBox.shrink(),
              ),
            );
          },
          home: const SplashVista(),
        );
      },
    );
  }
}
