import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:latlong2/latlong.dart';

import '../mapa/zona_servicio.dart';

/// Un lugar encontrado: nombre corto para mostrar y coordenadas.
class Lugar {
  const Lugar({
    required this.nombre,
    required this.detalle,
    required this.punto,
  });

  final String nombre;
  final String detalle;
  final LatLng punto;
}

/// Búsqueda de direcciones (geocodificación) y su inversa.
abstract interface class GeocodingService {
  /// Busca [consulta] solo dentro de la zona de servicio (Cartagena). [cerca]
  /// es la posición del usuario (se priorizan los lugares cercanos y la
  /// pantalla muestra a cuántos km queda cada uno). [alEscribir] marca las
  /// búsquedas automáticas mientras se escribe (sugerencias).
  Future<List<Lugar>> buscar(
    String consulta, {
    LatLng? cerca,
    bool alEscribir = false,
  });

  /// Nombre legible de un punto del mapa, o `null` si no se encuentra.
  Future<String?> nombreDe(LatLng punto);
}

/// Implementación con Nominatim (OpenStreetMap): gratuita y sin API key.
///
/// Política de uso: https://operations.osmfoundation.org/policies/nominatim/
/// (máx. 1 petición/segundo, User-Agent identificable y sin autocompletar).
/// Por eso solo hace la geocodificación inversa y el respaldo de una búsqueda
/// confirmada; las sugerencias al escribir van por [PhotonGeocoding].
/// Pide solo el rectángulo de la zona
/// (`bounded=1`, filtro estricto) y descarta lo que quede fuera del polígono.
/// Usa su propio [Dio]: nunca debe enviarse el token de NEXA a terceros.
class NominatimGeocoding implements GeocodingService {
  NominatimGeocoding([Dio? dio])
    : _dio =
          dio ??
          Dio(
            BaseOptions(
              baseUrl: 'https://nominatim.openstreetmap.org',
              connectTimeout: const Duration(seconds: 8),
              receiveTimeout: const Duration(seconds: 8),
              headers: {
                'User-Agent': 'NEXA-Mobile/1.0 (com.nexa.nexa_mobile)',
                'Accept-Language': 'es',
              },
            ),
          );

  final Dio _dio;

  @override
  Future<List<Lugar>> buscar(
    String consulta, {
    LatLng? cerca,
    bool alEscribir = false,
  }) async {
    final q = consulta.trim();
    if (q.length < 3) return const [];
    try {
      final r = await _dio.get<List<dynamic>>(
        '/search',
        queryParameters: {
          'format': 'jsonv2',
          'q': q,
          // Más de los que se muestran: el polígono descarta los del borde.
          'limit': 10,
          'countrycodes': 'co',
          'addressdetails': 0,
          // Solo el rectángulo de Cartagena: con bounded=1 es un filtro, no
          // una preferencia (antes salían lugares de otras ciudades).
          'viewbox':
              '${ZonaServicio.oeste},${ZonaServicio.norte},'
              '${ZonaServicio.este},${ZonaServicio.sur}',
          'bounded': 1,
        },
      );
      return filtrarEnZona([
        for (final e in r.data ?? const <dynamic>[])
          if (e is Map<String, dynamic>) _aLugar(e),
      ]);
    } on DioException {
      return const [];
    }
  }

  /// Deja solo los lugares dentro de la zona (el rectángulo deja pasar, p. ej.,
  /// Turbaco), sin repetir el mismo lugar, en el orden de relevancia del
  /// buscador y como mucho [maximo].
  static List<Lugar> filtrarEnZona(List<Lugar> lugares, {int maximo = 6}) {
    final vistos = <String>{};
    final enZona = [
      for (final l in lugares)
        if (ZonaServicio.contiene(l.punto) &&
            vistos.add(
              '${l.nombre.toLowerCase()}|'
              '${l.punto.latitude.toStringAsFixed(4)},'
              '${l.punto.longitude.toStringAsFixed(4)}',
            ))
          l,
    ];
    return enZona.take(maximo).toList();
  }

  @override
  Future<String?> nombreDe(LatLng punto) async {
    try {
      final r = await _dio.get<Map<String, dynamic>>(
        '/reverse',
        queryParameters: {
          'format': 'jsonv2',
          'lat': punto.latitude,
          'lon': punto.longitude,
          'zoom': 18,
        },
      );
      final nombre = r.data?['display_name'] as String?;
      return nombre == null ? null : _corto(nombre);
    } on DioException {
      return null;
    }
  }

  static Lugar _aLugar(Map<String, dynamic> e) {
    final completo = (e['display_name'] as String?) ?? '';
    final partes = completo.split(',').map((p) => p.trim()).toList();
    return Lugar(
      nombre: (e['name'] as String?)?.isNotEmpty ?? false
          ? e['name'] as String
          : (partes.isEmpty ? completo : partes.first),
      detalle: partes.length > 1 ? partes.skip(1).take(3).join(', ') : '',
      punto: LatLng(
        double.parse(e['lat'].toString()),
        double.parse(e['lon'].toString()),
      ),
    );
  }

  static String _corto(String displayName) =>
      displayName.split(',').map((p) => p.trim()).take(3).join(', ');
}

/// Sugerencias mientras se escribe con Photon (komoot, datos de
/// OpenStreetMap): hecho para «buscar mientras escribes», gratuito y sin API
/// key; su uso justo pide no abusar, así que la pantalla espera a que se deje
/// de escribir y guarda lo ya buscado. Solo el rectángulo de la zona y luego
/// el polígono, igual que [NominatimGeocoding].
///
/// Sin `lang`: el servidor público solo traduce a de/en/fr y por defecto da el
/// nombre local (en español).
class PhotonGeocoding {
  PhotonGeocoding([Dio? dio])
    : _dio =
          dio ??
          Dio(
            BaseOptions(
              baseUrl: 'https://photon.komoot.io',
              connectTimeout: const Duration(seconds: 6),
              receiveTimeout: const Duration(seconds: 6),
              headers: {'User-Agent': 'NEXA-Mobile/1.0 (com.nexa.nexa_mobile)'},
            ),
          );

  final Dio _dio;
  CancelToken? _anterior;

  /// Busca [consulta]; lanza [DioException] si el servicio falla (para que
  /// quien llama decida el respaldo). Cancela la petición anterior que siga en
  /// curso: solo importa lo último que se escribió.
  Future<List<Lugar>> consultar(String consulta, {LatLng? cerca}) async {
    final q = consulta.trim();
    if (q.length < 3) return const [];
    _anterior?.cancel();
    final token = _anterior = CancelToken();
    final r = await _dio.get<Map<String, dynamic>>(
      '/api',
      cancelToken: token,
      queryParameters: {
        'q': q,
        'limit': 10,
        'bbox':
            '${ZonaServicio.oeste},${ZonaServicio.sur},'
            '${ZonaServicio.este},${ZonaServicio.norte}',
        if (cerca != null) ...{
          'lat': cerca.latitude,
          'lon': cerca.longitude,
          'zoom': 13,
        },
      },
    );
    final features = r.data?['features'];
    return NominatimGeocoding.filtrarEnZona([
      if (features is List)
        for (final f in features)
          if (f is Map<String, dynamic>) ?_aLugar(f),
    ]);
  }

  static Lugar? _aLugar(Map<String, dynamic> f) {
    final geometria = f['geometry'];
    final coords = geometria is Map ? geometria['coordinates'] : null;
    if (coords is! List || coords.length < 2) return null;
    final lon = coords[0];
    final lat = coords[1];
    if (lon is! num || lat is! num) return null;
    final p = f['properties'];
    final props = p is Map<String, dynamic> ? p : const <String, dynamic>{};
    String? texto(String clave) {
      final v = props[clave];
      return v is String && v.trim().isNotEmpty ? v.trim() : null;
    }

    final calle = [
      texto('street'),
      texto('housenumber'),
    ].whereType<String>().join(' ');
    final nombre = texto('name') ?? (calle.isEmpty ? null : calle);
    if (nombre == null) return null;
    final detalle = <String>{
      if (texto('name') != null && calle.isNotEmpty) calle,
      ?(texto('district') ?? texto('locality')),
      ?(texto('city') ?? texto('county')),
    }..remove(nombre);
    return Lugar(
      nombre: nombre,
      detalle: detalle.take(3).join(', '),
      punto: LatLng(lat.toDouble(), lon.toDouble()),
    );
  }
}

/// Lo que usa la app: sugerencias con Photon y, si Photon falla en una
/// búsqueda confirmada (tecla «Buscar»), respaldo con Nominatim. Al escribir
/// nunca se llama a Nominatim (su política lo prohíbe). La inversa (nombre de
/// un punto del mapa) sigue con Nominatim.
class GeocodingNexa implements GeocodingService {
  GeocodingNexa({PhotonGeocoding? photon, NominatimGeocoding? nominatim})
    : _photon = photon ?? PhotonGeocoding(),
      _nominatim = nominatim ?? NominatimGeocoding();

  final PhotonGeocoding _photon;
  final NominatimGeocoding _nominatim;

  @override
  Future<List<Lugar>> buscar(
    String consulta, {
    LatLng? cerca,
    bool alEscribir = false,
  }) async {
    try {
      return await _photon.consultar(consulta, cerca: cerca);
    } on DioException catch (e) {
      if (alEscribir || e.type == DioExceptionType.cancel) return const [];
      return _nominatim.buscar(consulta, cerca: cerca);
    }
  }

  @override
  Future<String?> nombreDe(LatLng punto) => _nominatim.nombreDe(punto);
}

final geocodingProvider = Provider<GeocodingService>((ref) => GeocodingNexa());
