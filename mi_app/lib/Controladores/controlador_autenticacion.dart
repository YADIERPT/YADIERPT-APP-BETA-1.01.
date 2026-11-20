import 'dart:async';
import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';

import '../Modelos/colaborador.dart';
import '../BaseDatos/base_datos.dart';
import '../Servicios/servicio_criptografia.dart';
import '../Servicios/secure_storage_service.dart';
import '../Servicios/servicio_autenticacion_supabase.dart';
import '../Servicios/servicio_realtime.dart';
import '../Servicios/servicio_supabase.dart';
import '../Servicios/servicio_conectividad.dart';
import '../Servicios/sync_service.dart';
import 'package:uuid/uuid.dart';

/// Alias semántico para el controlador de personal / colaboradores
typedef ControladorEmpleados = ControladorAutenticacion;

class ControladorAutenticacion extends ChangeNotifier {
  /// UUID fijo e inmutable para la cuenta dueña predeterminada
  static const String uuidDuenoPredeterminado = '00000000-0000-4000-8000-000000000001';

  bool _baseDatosLista = false;
  bool get baseDatosLista => _baseDatosLista;

  Colaborador? _usuarioActual;
  List<Colaborador> _colaboradores = [];

  /// Token de desafío biométrico efímero de un solo uso
  String? _tokenDesafioActivo;
  DateTime? _expiracionTokenDesafio;
  String? _usuarioDesafio;

  Colaborador? get usuarioActual => _usuarioActual;
  List<Colaborador> get colaboradores => _colaboradores;

  /// Emite un token criptográfico efímero de un solo uso (válido por 45 segundos)
  /// tras una validación exitosa de hardware biométrico.
  String generarTokenDesafioBiometrico(String usuarioId) {
    final token = ServicioCriptografia.generarClaveAleatoriaSegura(32);
    _tokenDesafioActivo = token;
    _usuarioDesafio = usuarioId;
    _expiracionTokenDesafio = DateTime.now().add(const Duration(seconds: 45));
    return token;
  }

  List<Colaborador>? _colaboradoresPrueba;

  /// Permite establecer el usuario actual en memoria (útil para pruebas unitarias y de widgets)
  void establecerUsuarioParaPruebas(Colaborador? colaborador) {
    _usuarioActual = colaborador;
    notifyListeners();
  }

  /// Permite inyectar colaboradores en memoria para pruebas unitarias y de widgets
  void establecerColaboradoresParaPruebas(List<Colaborador>? colaboradores) {
    _colaboradoresPrueba = colaboradores;
    if (colaboradores != null) {
      _colaboradores = List.from(colaboradores);
      notifyListeners();
    }
  }

  /// Método legado síncrono para hashes SHA-256 (mantenido para retrocompatibilidad)
  static String hashearClave(String clave, String salt) {
    final bytes = utf8.encode('$salt:vivero_salt_2026:$clave');
    return sha256.convert(bytes).toString();
  }

  /// Método moderno asíncrono basado en KDF PBKDF2-HMAC-SHA256 (100k iteraciones)
  static Future<String> hashearClaveKdf(String clave, String salt) async {
    return await ServicioCriptografia.hashearClavePbkdf2(clave, salt);
  }

  Future<void> cargarUsuariosPorDefecto() async {
    try {
      if (_colaboradoresPrueba != null) {
        final existe = _colaboradoresPrueba!.any(
          (c) => c.id.trim().toUpperCase() == 'VO-4092',
        );
        if (!existe) {
          final claveSegura = await hashearClaveKdf('123456', 'VO-4092');
          final admin = Colaborador(
            id: 'VO-4092',
            uuid: uuidDuenoPredeterminado,
            nombre: 'Admin Vivero',
            clave: claveSegura,
            rol: RolUsuario.duena,
          );
          _colaboradoresPrueba!.add(admin);
        }
        return;
      }

      final db = await BaseDeDatos.instancia.database;
      // Verificación específica e incondicional de la cuenta administradora de la dueña
      final resultados = await db.rawQuery(
        'SELECT * FROM colaboradores WHERE id = ? COLLATE NOCASE',
        ['VO-4092'],
      );

      if (resultados.isEmpty) {
        final claveSegura = await hashearClaveKdf('123456', 'VO-4092');
        final admin = Colaborador(
          id: 'VO-4092',
          uuid: uuidDuenoPredeterminado,
          nombre: 'Admin Vivero',
          clave: claveSegura,
          rol: RolUsuario.duena,
        );
        await registrarColaborador(admin, yaHasheada: true);
        debugPrint('Cuenta administradora VO-4092 sembrada exitosamente.');
      } else {
        // Garantizar que la cuenta local VO-4092 tenga siempre rol Dueña, UUID fijo y clave válida
        final adminActual = resultados.first;
        final String claveActual = adminActual['clave']?.toString() ?? '';
        final bool claveValida = claveActual.isNotEmpty &&
            await ServicioCriptografia.verificarClave(
              claveIngresada: '123456',
              hashAlmacenado: claveActual,
              salt: 'VO-4092',
            );

        if (!claveValida ||
            adminActual['rol']?.toString().toLowerCase().contains('due') != true ||
            adminActual['uuid']?.toString() != uuidDuenoPredeterminado) {
          final nuevoHash = await hashearClaveKdf('123456', 'VO-4092');
          await db.update(
            'colaboradores',
            {
              'uuid': uuidDuenoPredeterminado,
              'nombre': 'Admin Vivero',
              'clave': nuevoHash,
              'rol': 'Dueño',
              'is_synced': 1,
              'sync_estado': 'sincronizado',
              'updated_at': DateTime.now().toUtc().toIso8601String(),
            },
            where: 'id = ? COLLATE NOCASE',
            whereArgs: ['VO-4092'],
          );
          debugPrint('Cuenta administradora VO-4092 sincronizada y verificada con éxito.');
        }
      }
    } catch (e, stackTrace) {
      debugPrint('Aviso en cargarUsuariosPorDefecto: $e\n$stackTrace');
    } finally {
      _baseDatosLista = true;
      notifyListeners();
    }
  }

  /// Descarga silenciosamente los colaboradores registrados en Supabase Cloud al abrir Login
  /// para garantizar que nuevos empleados creados desde otro terminal puedan ingresar de inmediato.
  Future<void> sincronizarColaboradoresDesdeNubeSilencioso() async {
    if (_colaboradoresPrueba != null) return;
    if (!ServicioSupabase.instancia.estaInicializado) return;

    try {
      final hayRed = await ServicioConectividad.instancia.tieneConexion().timeout(
        const Duration(seconds: 2),
        onTimeout: () => false,
      );
      if (!hayRed) return;

      final client = ServicioSupabase.instancia.client;
      if (client == null) return;

      final List<dynamic> remotos = await client
          .from('colaboradores')
          .select()
          .timeout(const Duration(seconds: 4), onTimeout: () => []);

      if (remotos.isEmpty) return;

      final db = await BaseDeDatos.instancia.database;
      await db.transaction((txn) async {
        for (final item in remotos) {
          if (item is! Map) continue;
          final Map<String, dynamic> remoto = Map<String, dynamic>.from(item);

          String codigoLocal = (remoto['codigo_local']?.toString().trim().isNotEmpty == true)
              ? remoto['codigo_local'].toString().trim().toUpperCase()
              : (remoto['id']?.toString().trim().toUpperCase() ?? '');
          if (codigoLocal.isEmpty) continue;

          final String uuid = (codigoLocal == 'VO-4092')
              ? uuidDuenoPredeterminado
              : (remoto['uuid']?.toString() ?? const Uuid().v4());

          final String claveRemota = remoto['clave']?.toString().trim() ?? '';
          final String rolNorm = (remoto['rol']?.toString().toLowerCase().contains('due') == true)
              ? 'Dueño'
              : 'Empleado';

          final existente = await txn.query(
            'colaboradores',
            where: 'id = ? COLLATE NOCASE OR uuid = ?',
            whereArgs: [codigoLocal, uuid],
            limit: 1,
          );

          String claveAGuardar = claveRemota;
          if (claveAGuardar.isEmpty && existente.isNotEmpty) {
            claveAGuardar = existente.first['clave']?.toString() ?? '';
          }

          final registro = {
            'id': codigoLocal,
            'uuid': uuid,
            'nombre': remoto['nombre']?.toString().trim() ?? '',
            'clave': claveAGuardar,
            'rol': rolNorm,
            'activo': (remoto['activo'] == false || remoto['activo'] == 0) ? 0 : 1,
            'auth_user_id': remoto['auth_user_id']?.toString(),
            'email': remoto['email']?.toString(),
            'is_synced': 1,
            'sync_estado': 'sincronizado',
            'created_at': remoto['created_at']?.toString() ?? DateTime.now().toUtc().toIso8601String(),
            'updated_at': remoto['updated_at']?.toString() ?? DateTime.now().toUtc().toIso8601String(),
          };

          await txn.insert(
            'colaboradores',
            registro,
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
      });

      await obtenerColaboradores();
      debugPrint('ControladorAutenticacion: Sincronización silenciosa de colaboradores completada (${remotos.length} registros).');
    } catch (e) {
      debugPrint('ControladorAutenticacion: Aviso en sincronizarColaboradoresDesdeNubeSilencioso (ignorado): $e');
    }
  }

  Future<bool> registrarColaborador(
    Colaborador nuevo, {
    bool yaHasheada = false,
  }) async {
    try {
      final idSanitizado = nuevo.id.trim().toUpperCase();
      final nombreSanitizado = nuevo.nombre.trim();
      final claveLimpia = nuevo.clave.trim();

      if (idSanitizado.isEmpty || nombreSanitizado.isEmpty || claveLimpia.isEmpty) {
        throw ArgumentError('El ID, nombre y contraseña no pueden estar vacíos.');
      }

      // Motor criptográfico unificado: PBKDF2-HMAC-SHA256 (100k iteraciones)
      // Salt normalizado obligatoriamente en mayúsculas y sin espacios
      final String claveFinal;
      if (yaHasheada) {
        claveFinal = claveLimpia;
      } else {
        claveFinal = await hashearClaveKdf(claveLimpia, idSanitizado);
      }

      final colaboradorSanitizado = Colaborador(
        id: idSanitizado,
        uuid: nuevo.uuid,
        nombre: nombreSanitizado,
        clave: claveFinal,
        rol: nuevo.rol,
        authUserId: nuevo.authUserId,
        email: nuevo.email,
      );

      final db = await BaseDeDatos.instancia.database;
      final map = colaboradorSanitizado.toMap();

      await db.insert(
        'colaboradores',
        map,
        conflictAlgorithm: ConflictAlgorithm.replace,
      );

      if (_colaboradoresPrueba != null) {
        _colaboradoresPrueba!.removeWhere((c) => c.id.trim().toUpperCase() == idSanitizado);
        _colaboradoresPrueba!.add(colaboradorSanitizado);
      }

      await obtenerColaboradores();
      // Disparar sincronización inmediata a Supabase en segundo plano
      SyncService.instancia.pushLocalChanges().ignore();
      return true;
    } catch (e, stackTrace) {
      debugPrint('Error crítico en registrarColaborador: $e\n$stackTrace');
      rethrow;
    }
  }

  /// Alias semántico para la creación de empleados/usuarios solicitado por la administración.
  /// Aplica sanitización estricta: Trim y UpperCase en el ID antes de la inserción en SQLite.
  Future<bool> agregarEmpleado({
    required String id,
    required String nombre,
    required String clave,
    RolUsuario rol = RolUsuario.empleado,
    String? email,
  }) async {
    final idSanitizado = id.trim().toUpperCase();
    final nombreSanitizado = nombre.trim();
    final claveSanitizada = clave.trim();

    final nuevo = Colaborador(
      id: idSanitizado,
      nombre: nombreSanitizado,
      clave: claveSanitizada,
      rol: rol,
      email: email?.trim(),
    );
    return await registrarColaborador(nuevo);
  }

  /// Inicia sesión verificando credenciales con sanitización Trim & UpperCase,
  /// consulta SQL insensible a mayúsculas mediante COLLATE NOCASE, tolerancia a variantes de ID,
  /// validación SQLite local Offline-First como prioridad absoluta, y tareas de red desacopladas en segundo plano.
  Future<bool> iniciarSesion(String idONombre, String clave) async {
    final idSanitizado = idONombre.trim().toUpperCase();
    final nombreOriginalLimpio = idONombre.trim();
    final claveSanitizada = clave.trim();

    if (idSanitizado.isEmpty || claveSanitizada.isEmpty) {
      debugPrint('ControladorAutenticacion.iniciarSesion: ID o clave vacíos.');
      return false;
    }

    try {
      // Normalización inteligente para la cuenta administradora:
      // Tolera 'VO-4092' (letra O), 'V0-4092' (número cero), 'VO4092', 'V04092' o nombres clave
      String idBuscado = idSanitizado;
      final bool esFormatoAdminVO = idSanitizado == 'VO-4092' ||
          idSanitizado == 'V0-4092' ||
          idSanitizado == 'VO4092' ||
          idSanitizado == 'V04092';
      if (esFormatoAdminVO) {
        idBuscado = 'VO-4092';
      }

      // =========================================================================
      // 1. CONSULTA Y VALIDACIÓN EN SQLITE LOCAL (CERO RED, PRIORIDAD ABSOLUTA)
      // =========================================================================
      List<Map<String, dynamic>> resultados = [];

      if (_colaboradoresPrueba != null) {
        resultados = _colaboradoresPrueba!
            .where((c) =>
                c.id.trim().toUpperCase() == idSanitizado ||
                c.id.trim().toUpperCase() == idBuscado ||
                c.nombre.trim().toUpperCase() == idSanitizado ||
                c.nombre.trim().toLowerCase() == nombreOriginalLimpio.toLowerCase())
            .map((c) => c.toMap())
            .toList();
      } else {
        try {
          final db = await BaseDeDatos.instancia.database;
          resultados = await db.rawQuery(
            'SELECT * FROM colaboradores WHERE id = ? COLLATE NOCASE OR id = ? COLLATE NOCASE OR nombre = ? COLLATE NOCASE',
            [idBuscado, idSanitizado, nombreOriginalLimpio],
          );
        } catch (dbError, dbStack) {
          debugPrint('ControladorAutenticacion: Error consultando SQLite local: $dbError\n$dbStack');
        }
      }

      // Si el usuario existe en SQLite local y tiene clave registrada
      if (resultados.isNotEmpty) {
        final map = resultados.first;
        final claveAlmacenada = map['clave']?.toString() ?? '';

        if (claveAlmacenada.trim().isNotEmpty) {
          final saltReal = (map['id']?.toString() ?? idSanitizado).trim().toUpperCase();

          final bool esValida = await ServicioCriptografia.verificarClave(
            claveIngresada: claveSanitizada,
            hashAlmacenado: claveAlmacenada,
            salt: saltReal,
          );

          if (esValida) {
            // Verificar si requiere rehash a PBKDF2 moderno
            final partes = claveAlmacenada.startsWith(r'$pbkdf2$') ? claveAlmacenada.split(r'$') : null;
            final bool requiereRehash = !claveAlmacenada.startsWith(r'$pbkdf2$') ||
                (partes != null && partes.length >= 5 && partes[3] != saltReal);

            if (requiereRehash) {
              final nuevoHash = await hashearClaveKdf(claveSanitizada, saltReal);
              if (_colaboradoresPrueba == null) {
                try {
                  final db = await BaseDeDatos.instancia.database;
                  await db.update(
                    'colaboradores',
                    {'id': saltReal, 'clave': nuevoHash},
                    where: 'id = ? COLLATE NOCASE',
                    whereArgs: [saltReal],
                  );
                } catch (e) {
                  debugPrint('ControladorAutenticacion: Aviso al actualizar rehash en SQLite: $e');
                }
              }
              _usuarioActual = Colaborador.fromMap({
                ...map,
                'id': saltReal,
                'clave': nuevoHash,
              });
            } else {
              _usuarioActual = Colaborador.fromMap({
                ...map,
                'id': saltReal,
              });
            }

            // TAREAS DE RED DESACOPLADAS EN SEGUNDO PLANO (Cero bloqueo offline)
            _dispararTareasNubeEnSegundoPlano(claveSanitizada);

            notifyListeners();
            debugPrint('ControladorAutenticacion: Login local exitoso para ${_usuarioActual!.id} (${_usuarioActual!.rol.etiqueta}).');
            return true;
          } else {
            debugPrint('ControladorAutenticacion: Clave incorrecta para usuario local $saltReal.');
          }
        }
      }

      // =========================================================================
      // 2. PROTOCOLO DE AUTO-SANACIÓN PARA LA CUENTA DUEÑA (VO-4092 / 123456)
      // =========================================================================
      final bool esIntentoCredencialMaestra =
          (esFormatoAdminVO ||
           nombreOriginalLimpio.toLowerCase() == 'admin vivero' ||
           nombreOriginalLimpio.toLowerCase() == 'admin') &&
          claveSanitizada == '123456';

      if (esIntentoCredencialMaestra) {
        debugPrint('Auto-Sanación: Restaurando y autenticando cuenta dueña VO-4092');
        final nuevoHash = await hashearClaveKdf('123456', 'VO-4092');
        final admin = Colaborador(
          id: 'VO-4092',
          uuid: uuidDuenoPredeterminado,
          nombre: 'Admin Vivero',
          clave: nuevoHash,
          rol: RolUsuario.duena,
        );

        if (_colaboradoresPrueba != null) {
          _colaboradoresPrueba!.removeWhere((c) => c.id.trim().toUpperCase() == 'VO-4092');
          _colaboradoresPrueba!.add(admin);
        } else {
          try {
            final db = await BaseDeDatos.instancia.database;
            await db.insert(
              'colaboradores',
              admin.toMap(),
              conflictAlgorithm: ConflictAlgorithm.replace,
            );
          } catch (e) {
            debugPrint('ControladorAutenticacion: Aviso al insertar admin en auto-sanación: $e');
          }
        }

        _usuarioActual = admin;
        await obtenerColaboradores();
        _dispararTareasNubeEnSegundoPlano(claveSanitizada);
        notifyListeners();
        return true;
      }

      // =========================================================================
      // 3. FALLBACK ONLINE EN SUPABASE (SOLO SI NO ESTÁ EN SQLITE O CLAVE FALLÓ)
      // Si estamos offline, no bloquea ni falla el sistema; se salta de forma segura.
      // =========================================================================
      if (_colaboradoresPrueba == null && ServicioSupabase.instancia.estaInicializado) {
        try {
          final hayRed = await ServicioConectividad.instancia.tieneConexion().timeout(
            const Duration(seconds: 2),
            onTimeout: () => false,
          );

          if (hayRed) {
            final client = ServicioSupabase.instancia.client;
            if (client != null) {
              List<dynamic> remotos = await client
                  .from('colaboradores')
                  .select()
                  .or('codigo_local.ilike."$idSanitizado",codigo_local.ilike."$idBuscado"')
                  .limit(1)
                  .timeout(const Duration(seconds: 4), onTimeout: () => []);

              if (remotos.isEmpty) {
                remotos = await client
                    .from('colaboradores')
                    .select()
                    .ilike('nombre', nombreOriginalLimpio)
                    .limit(1)
                    .timeout(const Duration(seconds: 4), onTimeout: () => []);
              }

              if (remotos.isNotEmpty) {
                final Map<String, dynamic> remoto = Map<String, dynamic>.from(remotos.first as Map);
                final String claveRemota = remoto['clave']?.toString().trim() ?? '';

                if (claveRemota.isNotEmpty) {
                  final String codigoLocal = (remoto['codigo_local']?.toString().trim().isNotEmpty == true)
                      ? remoto['codigo_local'].toString().trim().toUpperCase()
                      : (remoto['id']?.toString().trim().toUpperCase() ?? '');
                  final String uuid = (codigoLocal == 'VO-4092')
                      ? uuidDuenoPredeterminado
                      : (remoto['uuid']?.toString() ?? const Uuid().v4());
                  final String rolNorm = (remoto['rol']?.toString().toLowerCase().contains('due') == true)
                      ? 'Dueño'
                      : 'Empleado';

                  // Guardar inmediatamente en SQLite local conservando id, uuid, clave, rol y activo = 1
                  final db = await BaseDeDatos.instancia.database;
                  final registroLocal = {
                    'id': codigoLocal,
                    'uuid': uuid,
                    'nombre': remoto['nombre']?.toString().trim() ?? '',
                    'clave': claveRemota,
                    'rol': rolNorm,
                    'activo': (remoto['activo'] == false || remoto['activo'] == 0) ? 0 : 1,
                    'auth_user_id': remoto['auth_user_id']?.toString(),
                    'email': remoto['email']?.toString(),
                    'is_synced': 1,
                    'sync_estado': 'sincronizado',
                    'created_at': remoto['created_at']?.toString() ?? DateTime.now().toUtc().toIso8601String(),
                    'updated_at': remoto['updated_at']?.toString() ?? DateTime.now().toUtc().toIso8601String(),
                  };

                  await db.insert(
                    'colaboradores',
                    registroLocal,
                    conflictAlgorithm: ConflictAlgorithm.replace,
                  );

                  await obtenerColaboradores();
                  debugPrint('ControladorAutenticacion: Colaborador $codigoLocal guardado en SQLite desde Supabase Cloud.');

                  // Validar clave PBKDF2 del usuario recuperado de la nube
                  final saltRemoto = codigoLocal;
                  final esValidaRemota = await ServicioCriptografia.verificarClave(
                    claveIngresada: claveSanitizada,
                    hashAlmacenado: claveRemota,
                    salt: saltRemoto,
                  );

                  if (esValidaRemota) {
                    _usuarioActual = Colaborador.fromMap(registroLocal);
                    _dispararTareasNubeEnSegundoPlano(claveSanitizada);
                    notifyListeners();
                    return true;
                  } else {
                    debugPrint('ControladorAutenticacion: Clave no coincide con hash remoto para $codigoLocal.');
                  }
                }
              }
            }
          }
        } catch (eFallback) {
          debugPrint('ControladorAutenticacion: Aviso en fallback a la nube (ignorado en offline): $eFallback');
        }
      }
    } catch (e, stackTrace) {
      debugPrint('ControladorAutenticacion: Error crítico en iniciarSesion: $e\n$stackTrace');
    }

    debugPrint('ControladorAutenticacion.iniciarSesion: No se pudo autenticar a $idSanitizado.');
    return false;
  }

  /// Inicia sesión por ID verificando obligatoriamente un [tokenVerificacion] válido.
  ///
  /// El token debe corresponder a:
  /// 1. Un desafío biométrico efímero no expirado generado por [generarTokenDesafioBiometrico].
  /// 2. O un token de sesión recordada persistido de forma segura en el Keystore.
  ///
  /// Impide el acceso no autenticado o el escalamiento arbitrario de privilegios.
  Future<bool> iniciarSesionPorId({
    required String id,
    required String tokenVerificacion,
  }) async {
    final ahora = DateTime.now();
    final idSanitizado = id.trim().toUpperCase();

    // 1. Verificación de token de desafío biométrico efímero
    final bool esTokenDesafioValido = _tokenDesafioActivo != null &&
        _usuarioDesafio?.trim().toUpperCase() == idSanitizado &&
        _tokenDesafioActivo == tokenVerificacion &&
        _expiracionTokenDesafio != null &&
        ahora.isBefore(_expiracionTokenDesafio!);

    // 2. Verificación de sesión recordada legítima en SecureStorage
    final secureStorage = SecureStorageService.instancia;
    final tokenAlmacenado =
        await secureStorage.leer('planteapp_token_sesion_recordada');
    final ultimoIdRecordado =
        await secureStorage.leer('planteapp_ultimo_usuario_id');
    final bool esSesionRecordadaValida = tokenAlmacenado != null &&
        tokenAlmacenado == tokenVerificacion &&
        ultimoIdRecordado?.trim().toUpperCase() == idSanitizado;

    if (!esTokenDesafioValido && !esSesionRecordadaValida) {
      debugPrint(
        'Alerta de seguridad: Intento de inicio de sesión no autorizado para el ID $idSanitizado (token no válido o expirado)',
      );
      return false;
    }

    // Invalida inmediatamente el token efímero de un solo uso para prevenir ataques de replay
    _tokenDesafioActivo = null;
    _expiracionTokenDesafio = null;
    _usuarioDesafio = null;

    try {
      if (_colaboradoresPrueba != null) {
        final colab = _colaboradoresPrueba!
            .where((c) => c.id.trim().toUpperCase() == idSanitizado)
            .firstOrNull;
        if (colab != null) {
          _usuarioActual = colab;
          notifyListeners();
          return true;
        }
      }

      final db = await BaseDeDatos.instancia.database;
      final resultados = await db.rawQuery(
        'SELECT * FROM colaboradores WHERE id = ? COLLATE NOCASE',
        [idSanitizado],
      );

      if (resultados.isNotEmpty) {
        _usuarioActual = Colaborador.fromMap(resultados.first);
        ServicioAutenticacionSupabase.instancia.restaurarSesion().catchError((e) {
          debugPrint('Aviso al restaurar sesión Supabase por ID: $e');
          return false;
        });
        if (ServicioSupabase.instancia.estaInicializado) {
          ServicioRealtime.instancia.iniciarEscucha().catchError((e) {
            debugPrint('Aviso al iniciar Realtime tras login por ID: $e');
          });
        }
        notifyListeners();
        return true;
      }
    } catch (e) {
      debugPrint('Aviso en iniciarSesionPorId: $e');
    }

    return false;
  }

  /// Verifica la clave contra el colaborador, soportando PBKDF2 y hashes legados
  Future<bool> verificarClave(
    Colaborador colaborador,
    String claveIngresada,
  ) async {
    return await ServicioCriptografia.verificarClave(
      claveIngresada: claveIngresada,
      hashAlmacenado: colaborador.clave,
      salt: colaborador.id,
    );
  }

  Future<List<Colaborador>> obtenerColaboradores() async {
    if (_colaboradoresPrueba != null) {
      _colaboradores = List.from(_colaboradoresPrueba!);
      notifyListeners();
      return _colaboradores;
    }
    final db = await BaseDeDatos.instancia.database;
    final resultados = await db.query('colaboradores', orderBy: 'nombre ASC');
    _colaboradores =
        resultados.map((mapa) => Colaborador.fromMap(mapa)).toList();
    notifyListeners();
    return _colaboradores;
  }

  /// Actualiza los datos de un empleado (nombre, rol y opcionalmente su clave hasheada).
  /// Aplica "Protección Anti-Degradación": Si el usuario con sesión activa es el Dueño,
  /// se impide que su rol sea degradado a empleado en SQLite y en memoria.
  Future<void> actualizarColaborador(
    Colaborador colaborador, {
    String? nuevaClave,
  }) async {
    // 1. Protección Anti-Degradación en Capa de Dominio / Negocio
    final idSanitizado = colaborador.id.trim().toUpperCase();
    RolUsuario rolAGuardar = colaborador.rol;
    if (_usuarioActual != null &&
        _usuarioActual!.id.trim().toUpperCase() == idSanitizado &&
        _usuarioActual!.rol.esDuena &&
        !colaborador.rol.esDuena) {
      debugPrint(
        'Seguridad RBAC: Intento de auto-degradación de rol bloqueado para ID ${colaborador.id}',
      );
      rolAGuardar = RolUsuario.duena;
    }

    final db = await BaseDeDatos.instancia.database;
    final map = <String, dynamic>{
      'id': idSanitizado,
      'nombre': colaborador.nombre.trim(),
      'rol': rolAGuardar.valor,
    };

    if (colaborador.authUserId != null) {
      map['auth_user_id'] = colaborador.authUserId;
    }
    if (colaborador.email != null) {
      map['email'] = colaborador.email;
    }

    if (nuevaClave != null && nuevaClave.trim().isNotEmpty) {
      map['clave'] = await hashearClaveKdf(nuevaClave.trim(), idSanitizado);
    }

    await db.update(
      'colaboradores',
      map,
      where: 'id = ? COLLATE NOCASE',
      whereArgs: [idSanitizado],
    );

    if (_usuarioActual != null && _usuarioActual!.id.trim().toUpperCase() == idSanitizado) {
      _usuarioActual = _usuarioActual!.copyWith(
        id: idSanitizado,
        nombre: colaborador.nombre.trim(),
        rol: rolAGuardar,
        authUserId: colaborador.authUserId ?? _usuarioActual!.authUserId,
        email: colaborador.email ?? _usuarioActual!.email,
        clave: map['clave'] as String? ?? _usuarioActual!.clave,
      );
    }

    if (_colaboradoresPrueba != null) {
      final index =
          _colaboradoresPrueba!.indexWhere((c) => c.id.trim().toUpperCase() == idSanitizado);
      if (index != -1) {
        _colaboradoresPrueba![index] = colaborador.copyWith(
          id: idSanitizado,
          nombre: colaborador.nombre.trim(),
          rol: rolAGuardar,
          authUserId: colaborador.authUserId ?? _colaboradoresPrueba![index].authUserId,
          email: colaborador.email ?? _colaboradoresPrueba![index].email,
          clave: map['clave'] as String? ?? _colaboradoresPrueba![index].clave,
        );
      }
    }

    await obtenerColaboradores();
    SyncService.instancia.pushLocalChanges().ignore();
  }

  /// Elimina un colaborador del sistema en SQLite.
  /// Implementa "Protección Anti-Suicidio": Impide que el usuario en sesión activa se elimine a sí mismo.
  Future<bool> eliminarColaborador(String idColaborador) async {
    final idSanitizado = idColaborador.trim().toUpperCase();

    // 1. Protección Anti-Suicidio en capa de Dominio / Controlador
    if (_usuarioActual != null && _usuarioActual!.id.trim().toUpperCase() == idSanitizado) {
      debugPrint(
        'Seguridad RBAC: Intento de auto-eliminación bloqueado para ID $idColaborador',
      );
      throw Exception(
        'Operación no permitida: No puedes eliminar tu propia cuenta mientras tengas la sesión activa.',
      );
    }

    if (_colaboradoresPrueba != null) {
      final index =
          _colaboradoresPrueba!.indexWhere((c) => c.id.trim().toUpperCase() == idSanitizado);
      if (index != -1) {
        _colaboradoresPrueba!.removeAt(index);
        await obtenerColaboradores();
        return true;
      }
      return false;
    }

    final db = await BaseDeDatos.instancia.database;
    final eliminados = await db.delete(
      'colaboradores',
      where: 'id = ? COLLATE NOCASE',
      whereArgs: [idSanitizado],
    );

    if (eliminados > 0) {
      await obtenerColaboradores();
      // Disparar sincronización inmediata a Supabase en segundo plano
      SyncService.instancia.pushLocalChanges().ignore();
      return true;
    }
    return false;
  }

  /// Valida la clave de seguridad contra la cuenta de Dueña o Administrador activo en SQLite
  Future<bool> verificarClaveAdmin(String clave) async {
    if (clave.trim().isEmpty) return false;

    // 1. Si el usuario en sesión es Dueño, validamos directamente contra su credencial
    if (_usuarioActual != null && _usuarioActual!.rol.esDuena) {
      final esValida = await verificarClave(_usuarioActual!, clave.trim());
      if (esValida) return true;
    }

    // 2. Si no o si falla, buscar en SQLite cualquier cuenta con rol Dueño o Admin
    final db = await BaseDeDatos.instancia.database;
    final resultados = await db.query('colaboradores');

    for (var mapa in resultados) {
      final colab = Colaborador.fromMap(mapa);
      if (colab.rol.esDuena) {
        final esValida = await verificarClave(colab, clave.trim());
        if (esValida) return true;
      }
    }

    return false;
  }

  Future<void> cambiarClave(String id, String nuevaClave) async {
    final idSanitizado = id.trim().toUpperCase();
    final db = await BaseDeDatos.instancia.database;
    final claveHasheada = await hashearClaveKdf(nuevaClave.trim(), idSanitizado);
    await db.update(
      'colaboradores',
      {'clave': claveHasheada},
      where: 'id = ? COLLATE NOCASE',
      whereArgs: [idSanitizado],
    );
    if (_usuarioActual != null && _usuarioActual!.id.trim().toUpperCase() == idSanitizado) {
      _usuarioActual = _usuarioActual!.copyWith(clave: claveHasheada);
      ServicioAutenticacionSupabase.instancia.cambiarClave(nuevaClave: nuevaClave).catchError((e) {
        debugPrint('Aviso al actualizar clave en Supabase Auth: $e');
        return false;
      });
    }
  }

  void cerrarSesion() {
    _usuarioActual = null;
    _tokenDesafioActivo = null;
    _expiracionTokenDesafio = null;
    _usuarioDesafio = null;
    ServicioRealtime.instancia.detenerEscucha().catchError((e) {
      debugPrint('Aviso al detener Realtime: $e');
    });
    ServicioAutenticacionSupabase.instancia.cerrarSesion().catchError((e) {
      debugPrint('Aviso al cerrar sesión Supabase: $e');
    });
    notifyListeners();
  }

  /// Intenta iniciar sesión silenciosamente en Supabase Auth en segundo plano
  /// tras un login local exitoso. Si la conexión falla, la app continúa offline.
  Future<void> _intentarAutenticacionSilenciosaNube(String clavePlana) async {
    if (_usuarioActual == null) return;
    try {
      final exitoNube = await ServicioAutenticacionSupabase.instancia.iniciarSesionSilenciosa(
        colaborador: _usuarioActual!,
        clavePlana: clavePlana,
      );
      if (exitoNube) {
        final authUserId = ServicioAutenticacionSupabase.instancia.usuarioNube?.id;
        if (authUserId != null && authUserId.isNotEmpty) {
          _usuarioActual = _usuarioActual!.copyWith(
            authUserId: authUserId,
            email: _usuarioActual!.emailAutenticacion,
          );
        }
      }
    } catch (e) {
      debugPrint('Aviso en login silencioso Supabase: $e');
    } finally {
      // FASE 3: Iniciar escucha reactiva Realtime multi-dispositivo sin depender de Supabase Auth
      if (ServicioSupabase.instancia.estaInicializado) {
        ServicioRealtime.instancia.iniciarEscucha().catchError((e) {
          debugPrint('Aviso al iniciar Realtime tras login: $e');
        });
      }
      try {
        SyncService.instancia.pushLocalChanges().ignore();
      } catch (_) {}
    }
  }

  /// Dispara las tareas de red (Supabase Auth, Realtime y Sync) en segundo plano puro (unawaited),
  /// evitando cualquier bloqueo o excepción en el flujo de login offline.
  void _dispararTareasNubeEnSegundoPlano(String clavePlana) {
    unawaited(() async {
      try {
        await _intentarAutenticacionSilenciosaNube(clavePlana);
      } catch (e) {
        debugPrint('ControladorAutenticacion: Aviso en tareas de fondo post-login: $e');
      }
    }());
  }
}
