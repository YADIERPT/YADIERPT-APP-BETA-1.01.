import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../Tema/app_theme.dart';
import 'inicio.dart';
import 'Widgets/app_logo.dart';
import 'Widgets/logo_biznaga.dart';
import '../Controladores/controlador_inicio.dart';
import '../Controladores/controlador_inventario.dart';
import '../Controladores/controlador_ventas.dart';
import '../Controladores/controlador_autenticacion.dart';
import '../Controladores/controlador_biometrico.dart';
import '../Servicios/secure_storage_service.dart';
import '../Servicios/servicio_criptografia.dart';

class LoginVista extends StatefulWidget {
  const LoginVista({super.key});

  @override
  State<LoginVista> createState() => _LoginVistaState();
}

class _LoginVistaState extends State<LoginVista> {
  final _usuarioController = TextEditingController();
  final _claveController = TextEditingController();
  bool _ocultarClave = true;
  bool _recordarTerminal = false;
  bool _isLoading = false;
  bool _isSuccess = false;

  /// Acceso reactivo a la paleta botánica inyectada en el árbol de contexto
  BotanicalThemeColors get _colors => context.botanicalColors;
  bool get _isDark => context.isDarkMode;

  @override
  void initState() {
    super.initState();
    _cargarUltimoUsuario();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        context
            .read<ControladorAutenticacion>()
            .sincronizarColaboradoresDesdeNubeSilencioso();
      }
    });
  }

  Future<void> _cargarUltimoUsuario() async {
    try {
      final secureStorage = SecureStorageService.instancia;
      final ultimoId = await secureStorage.leer('planteapp_ultimo_usuario_id');
      final recordar = await secureStorage.leer('planteapp_recordar_sesion');
      if (mounted) {
        setState(() {
          if (ultimoId != null && ultimoId.isNotEmpty) {
            _usuarioController.text = ultimoId;
          }
          _recordarTerminal = (recordar == 'true');
        });
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    _usuarioController.dispose();
    _claveController.dispose();
    super.dispose();
  }

  Future<void> _iniciarSesion() async {
    final authCtrl = context.read<ControladorAutenticacion>();
    if (!authCtrl.baseDatosLista) {
      await authCtrl.cargarUsuariosPorDefecto();
    }

    setState(() {
      _isLoading = true;
    });

    final id = _usuarioController.text.trim();
    final clave = _claveController.text.trim();
    final exito = await authCtrl.iniciarSesion(
      id,
      clave,
    );

    if (!mounted) return;

    if (exito) {
      final secureStorage = SecureStorageService.instancia;
      final authCtrl = context.read<ControladorAutenticacion>();
      final idGuardado = authCtrl.usuarioActual?.id ?? id.toUpperCase();
      if (_recordarTerminal) {
        await secureStorage.guardar('planteapp_recordar_sesion', 'true');
        await secureStorage.guardar('planteapp_ultimo_usuario_id', idGuardado);
        final tokenSesion = ServicioCriptografia.generarClaveAleatoriaSegura(32);
        await secureStorage.guardar('planteapp_token_sesion_recordada', tokenSesion);
      } else {
        await secureStorage.guardar('planteapp_recordar_sesion', 'false');
        await secureStorage.eliminar('planteapp_token_sesion_recordada');
      }

      setState(() {
        _isLoading = false;
        _isSuccess = true;
      });
      await Future.delayed(const Duration(milliseconds: 600));

      if (mounted) {
        Navigator.pushReplacement(
          context,
          MaterialPageRoute(
            builder: (context) => const InicioVista(),
          ),
        );
      }
    } else {
      setState(() {
        _isLoading = false;
      });
      showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: _colors.card,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
          ),
          title: Row(
            children: [
              Icon(Icons.error_outline, color: _colors.error),
              const SizedBox(width: 8),
              Text('Error de Acceso', style: TextStyle(color: _colors.error)),
            ],
          ),
          content: Text(
            'Usuario o PIN incorrectos. Por favor, intenta de nuevo.',
            style: TextStyle(color: _colors.textPrimary),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(
                'Entendido',
                style: TextStyle(
                  color: _colors.primary,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
      );
    }
  }

  Future<void> _iniciarSesionConHuella() async {
    final bioCtrl = context.read<ControladorBiometrico>();
    if (!bioCtrl.tieneHuellaRegistrada) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text(
            'No hay ninguna huella configurada. Inicia sesión con tus credenciales y configúrala en Cuenta > Lector de Huellas.',
          ),
          backgroundColor: _colors.amber,
        ),
      );
      return;
    }

    final authCtrl = context.read<ControladorAutenticacion>();
    if (!authCtrl.baseDatosLista) {
      await authCtrl.cargarUsuariosPorDefecto();
    }

    setState(() => _isLoading = true);
    final String? usuarioId = await bioCtrl.autenticarAcceso();

    if (usuarioId != null) {
      final tokenDesafio = authCtrl.generarTokenDesafioBiometrico(usuarioId);
      final bool exito = await authCtrl.iniciarSesionPorId(
        id: usuarioId,
        tokenVerificacion: tokenDesafio,
      );

      if (!mounted) return;

      if (exito) {
        setState(() {
          _isLoading = false;
          _isSuccess = true;
        });
        await Future.delayed(const Duration(milliseconds: 500));
        if (mounted) {
          Navigator.pushReplacement(
            context,
            MaterialPageRoute(
              builder: (context) => const InicioVista(),
            ),
          );
        }
        return;
      }
    }

    if (mounted) {
      setState(() => _isLoading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Huella no reconocida o autenticación cancelada.'),
          backgroundColor: _colors.error,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness:
            _isDark ? Brightness.light : Brightness.dark,
        statusBarBrightness:
            _isDark ? Brightness.dark : Brightness.light,
      ),
      child: Scaffold(
        backgroundColor: _colors.surface,
        body: SafeArea(
          child: CustomScrollView(
            slivers: [
              SliverFillRemaining(
                hasScrollBody: false,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 24.0,
                    vertical: 24.0,
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Column(
                        children: [
                          const SizedBox(height: 20),
                          _buildEmblemAndTitle(),
                          const SizedBox(height: 32),
                          _buildLoginForm(),
                          const SizedBox(height: 24),
                          _buildDivider(),
                        ],
                      ),
                      _buildFooter(),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildEmblemAndTitle() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        const LogoBiznaga(size: 140.0),
        const SizedBox(height: 10),
        Text(
          'Terminal de Punto de Venta • Iniciar Sesión',
          textAlign: TextAlign.center,
          style: TextStyle(
            color: _colors.textSecondary,
            fontSize: 13,
            fontWeight: FontWeight.w400,
            letterSpacing: 0.2,
          ),
        ),
      ],
    );
  }

  Widget _buildLoginForm() {
    return Container(
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        color: _colors.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: _colors.border, width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Usuario o correo',
            style: TextStyle(
              color: _colors.textSecondary,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          Container(
            height: 48,
            decoration: BoxDecoration(
              color: _colors.secondarySurface,
              borderRadius: BorderRadius.circular(12),
            ),
            child: TextField(
              controller: _usuarioController,
              decoration: InputDecoration(
                prefixIcon: Icon(
                  Icons.badge_outlined,
                  color: _colors.textSecondary,
                  size: 20,
                ),
                hintText: 'Ej. VO-8421 o ana@vivero.pe',
                hintStyle: TextStyle(color: _colors.textSecondary, fontSize: 13),
                border: InputBorder.none,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 14,
                ),
              ),
              style: TextStyle(color: _colors.textPrimary, fontSize: 14),
            ),
          ),
          const SizedBox(height: 18),
          Text(
            'PIN de acceso o clave',
            style: TextStyle(
              color: _colors.textSecondary,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          Container(
            height: 48,
            decoration: BoxDecoration(
              color: _colors.secondarySurface,
              borderRadius: BorderRadius.circular(12),
            ),
            child: TextField(
              controller: _claveController,
              obscureText: _ocultarClave,
              obscuringCharacter: '•',
              decoration: InputDecoration(
                prefixIcon: Icon(
                  Icons.lock_outline,
                  color: _colors.textSecondary,
                  size: 20,
                ),
                hintText: 'PIN o contraseña',
                hintStyle: TextStyle(
                  color: _colors.textSecondary,
                  fontSize: 13,
                  letterSpacing: 0,
                ),
                suffixIcon: IconButton(
                  icon: Icon(
                    _ocultarClave ? Icons.visibility : Icons.visibility_off,
                    color: _colors.textSecondary,
                    size: 20,
                  ),
                  onPressed: () =>
                      setState(() => _ocultarClave = !_ocultarClave),
                ),
                border: InputBorder.none,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 14,
                ),
              ),
              style: TextStyle(
                color: _colors.textPrimary,
                fontSize: 14,
                letterSpacing: 2,
              ),
            ),
          ),
          const SizedBox(height: 18),
          GestureDetector(
            onTap: () => setState(() => _recordarTerminal = !_recordarTerminal),
            child: Row(
              children: [
                Container(
                  width: 20,
                  height: 20,
                  decoration: BoxDecoration(
                    color: _recordarTerminal
                        ? _colors.primary
                        : _colors.secondarySurface,
                    borderRadius: BorderRadius.circular(5),
                    border: Border.all(
                      color: _recordarTerminal
                          ? _colors.primary
                          : _colors.border,
                      width: 1,
                    ),
                  ),
                  child: _recordarTerminal
                      ? const Icon(
                          Icons.check,
                          size: 14,
                          color: Colors.white,
                        )
                      : null,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Recordar datos en este dispositivo',
                    style: TextStyle(color: _colors.textPrimary, fontSize: 13),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 24),
          SizedBox(
            width: double.infinity,
            height: 50,
            child: ElevatedButton(
              onPressed: _isLoading || _isSuccess || !context.watch<ControladorAutenticacion>().baseDatosLista
                  ? null
                  : _iniciarSesion,
              style: ElevatedButton.styleFrom(
                backgroundColor: _colors.primary,
                disabledBackgroundColor:
                    _colors.primary.withValues(alpha: 0.7),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                elevation: 0,
              ),
              child: _buildButtonContent(),
            ),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(child: Divider(color: _colors.border)),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: Text(
                  'o ingresa biométricamente',
                  style: TextStyle(
                    color: _colors.textSecondary,
                    fontSize: 11,
                  ),
                ),
              ),
              Expanded(child: Divider(color: _colors.border)),
            ],
          ),
          const SizedBox(height: 14),
          SizedBox(
            width: double.infinity,
            height: 48,
            child: OutlinedButton.icon(
              onPressed:
                  _isLoading || _isSuccess ? null : _iniciarSesionConHuella,
              icon: Icon(Icons.fingerprint, color: _colors.primary, size: 22),
              label: Text(
                'Acceder con Huella Digital',
                style: TextStyle(
                  color: _colors.primary,
                  fontWeight: FontWeight.bold,
                  fontSize: 14,
                ),
              ),
              style: OutlinedButton.styleFrom(
                side: BorderSide(
                  color: context.read<ControladorBiometrico>()
                          .tieneHuellaRegistrada
                      ? _colors.primary
                      : _colors.border,
                  width: 1.5,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildButtonContent() {
    final bool dbLista = context.watch<ControladorAutenticacion>().baseDatosLista;
    if (!dbLista) {
      return Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: const [
          SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(
              color: Colors.white,
              strokeWidth: 2,
            ),
          ),
          SizedBox(width: 8),
          Text(
            'Iniciando sistema...',
            style: TextStyle(
              color: Colors.white,
              fontSize: 14,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      );
    }
    if (_isLoading) {
      return Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: const [
          SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(
              color: Colors.white,
              strokeWidth: 2,
            ),
          ),
          SizedBox(width: 8),
          Text(
            'Ingresando...',
            style: TextStyle(
              color: Colors.white,
              fontSize: 14,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      );
    } else if (_isSuccess) {
      return Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: const [
          Icon(Icons.check_circle, color: Colors.white, size: 20),
          SizedBox(width: 8),
          Text(
            '¡Bienvenido!',
            style: TextStyle(
              color: Colors.white,
              fontSize: 14,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      );
    } else {
      return Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: const [
          Text(
            'Ingresar',
            style: TextStyle(
              color: Colors.white,
              fontSize: 15,
              fontWeight: FontWeight.bold,
            ),
          ),
          SizedBox(width: 8),
          Icon(Icons.arrow_forward, color: Colors.white, size: 18),
        ],
      );
    }
  }

  Widget _buildDivider() {
    return Row(
      children: [
        Expanded(
          child: Divider(color: _colors.border, thickness: 1),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Text(
            'punto de venta',
            style: TextStyle(
              color: _colors.textSecondary,
              fontSize: 11,
            ),
          ),
        ),
        Expanded(
          child: Divider(color: _colors.border, thickness: 1),
        ),
      ],
    );
  }

  Widget _buildFooter() {
    return Column(
      children: [
        Text(
          'VIVERO • PLANTEAPP',
          style: TextStyle(
            color: _colors.textSecondary,
            fontSize: 11,
            letterSpacing: 1.2,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 8),
      ],
    );
  }
}
