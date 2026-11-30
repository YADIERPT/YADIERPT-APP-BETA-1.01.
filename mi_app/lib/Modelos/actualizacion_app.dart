/// Información de la versión instalada actualmente en el dispositivo.
class InfoVersionLocal {
  final String versionName;
  final int buildNumber;

  const InfoVersionLocal({
    required this.versionName,
    required this.buildNumber,
  });

  String get etiqueta => '$versionName+$buildNumber';
}

/// Metadatos de una actualización publicada en GitHub Releases.
class ActualizacionApp {
  final String tagName;
  final String versionName;
  final int? versionCode;
  final String apkUrl;
  final String nombreArchivo;
  final int tamanoBytes;
  final String? sha256;
  final String notasLanzamiento;
  final DateTime? fechaPublicacion;

  const ActualizacionApp({
    required this.tagName,
    required this.versionName,
    this.versionCode,
    required this.apkUrl,
    required this.nombreArchivo,
    required this.tamanoBytes,
    this.sha256,
    this.notasLanzamiento = '',
    this.fechaPublicacion,
  });

  /// Construye un [ActualizacionApp] desde la respuesta JSON de GitHub Releases API.
  /// Retorna `null` si el release es borrador o no contiene ningún archivo `.apk`.
  static ActualizacionApp? fromGitHubRelease(
    Map<String, dynamic> json, {
    List<String> abisPreferidas = const [],
  }) {
    if (json['draft'] == true || json['prerelease'] == true) {
      return null;
    }

    final assets = json['assets'];
    if (assets is! List || assets.isEmpty) return null;

    final assetSeleccionado = _seleccionarAssetApk(assets, abisPreferidas);
    if (assetSeleccionado == null) return null;

    final tag = (json['tag_name'] ?? '').toString().trim();
    final notas = (json['body'] ?? '').toString().trim();
    final versionInfo = _extraerVersionYBuild(tag, notas);

    final apkUrl = (assetSeleccionado['browser_download_url'] ?? '').toString().trim();
    final nombreArchivo = (assetSeleccionado['name'] ?? 'planteapp-update.apk').toString().trim();
    if (apkUrl.isEmpty) return null;

    final tamano = (assetSeleccionado['size'] as num?)?.toInt() ?? 0;
    final sha256 = _extraerSha256(assetSeleccionado, notas);
    final publishedAtRaw = json['published_at']?.toString();

    return ActualizacionApp(
      tagName: tag,
      versionName: versionInfo.versionName,
      versionCode: versionInfo.buildNumber,
      apkUrl: apkUrl,
      nombreArchivo: nombreArchivo,
      tamanoBytes: tamano,
      sha256: sha256,
      notasLanzamiento: notas,
      fechaPublicacion: publishedAtRaw != null ? DateTime.tryParse(publishedAtRaw) : null,
    );
  }

  /// Determina si esta versión remota es más nueva que [local].
  bool esMasRecienteQue(InfoVersionLocal local) {
    final cmp = _compararSemver(versionName, local.versionName);
    if (cmp > 0) return true;
    if (cmp < 0) return false;
    if (versionCode != null) {
      return versionCode! > local.buildNumber;
    }
    return false;
  }

  String get etiquetaVersion =>
      versionCode != null ? '$versionName+$versionCode' : versionName;

  static Map<String, dynamic>? _seleccionarAssetApk(
    List<dynamic> assets,
    List<String> abisPreferidas,
  ) {
    final apks = assets
        .whereType<Map>()
        .map((a) => Map<String, dynamic>.from(a))
        .where((a) {
          final nombre = (a['name'] ?? '').toString().toLowerCase();
          final url = (a['browser_download_url'] ?? '').toString().trim();
          return nombre.endsWith('.apk') && url.isNotEmpty;
        })
        .toList();

    if (apks.isEmpty) return null;

    // 1. Si hay splits por ABI, priorizar la ABI principal soportada por el dispositivo
    for (final abi in abisPreferidas) {
      final abiLower = abi.toLowerCase();
      for (final apk in apks) {
        final nombre = (apk['name'] ?? '').toString().toLowerCase();
        if (nombre.contains(abiLower)) {
          return apk;
        }
      }
    }

    // 2. Buscar APK universal (que no contenga nombres de ABI específicos incompatibles)
    const abisConocidas = ['arm64-v8a', 'armeabi-v7a', 'x86_64', 'x86'];
    for (final apk in apks) {
      final nombre = (apk['name'] ?? '').toString().toLowerCase();
      final tieneAbiEspecifica = abisConocidas.any(nombre.contains);
      if (!tieneAbiEspecifica) {
        return apk;
      }
    }

    return apks.first;
  }

  static ({String versionName, int? buildNumber}) _extraerVersionYBuild(
    String tag,
    String notas,
  ) {
    final limpio = tag.replaceFirst(RegExp(r'^[vV]'), '').trim();
    final partes = limpio.split('+');
    final versionName = partes.first.trim().isNotEmpty ? partes.first.trim() : '0.0.0';
    int? buildNumber = partes.length > 1 ? int.tryParse(partes[1].trim()) : null;

    if (buildNumber == null && notas.isNotEmpty) {
      final match = RegExp(
        r'(?:versionCode|build|version_code)\s*[:=]\s*(\d+)',
        caseSensitive: false,
      ).firstMatch(notas);
      if (match != null) {
        buildNumber = int.tryParse(match.group(1)!);
      }
    }

    return (versionName: versionName, buildNumber: buildNumber);
  }

  static String? _extraerSha256(Map<String, dynamic> asset, String notas) {
    final digest = asset['digest']?.toString().trim();
    if (digest != null && digest.toLowerCase().startsWith('sha256:')) {
      final hash = digest.substring(7).trim().toLowerCase();
      if (RegExp(r'^[a-f0-9]{64}$').hasMatch(hash)) {
        return hash;
      }
    }

    if (notas.isNotEmpty) {
      final match = RegExp(
        r'sha256\s*[:=]\s*([a-fA-F0-9]{64})',
        caseSensitive: false,
      ).firstMatch(notas);
      if (match != null) {
        return match.group(1)!.toLowerCase();
      }
    }

    return null;
  }

  static int _compararSemver(String a, String b) {
    final pa = _parsearSegmentos(a);
    final pb = _parsearSegmentos(b);
    final maxLen = pa.length > pb.length ? pa.length : pb.length;
    for (int i = 0; i < maxLen; i++) {
      final va = i < pa.length ? pa[i] : 0;
      final vb = i < pb.length ? pb[i] : 0;
      if (va != vb) return va.compareTo(vb);
    }
    return 0;
  }

  static List<int> _parsearSegmentos(String version) {
    final base = version.split('-').first.split('+').first;
    return base
        .split('.')
        .map((s) => int.tryParse(s.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0)
        .toList();
  }
}
