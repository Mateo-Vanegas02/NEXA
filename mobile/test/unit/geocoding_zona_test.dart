import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:nexa_mobile/core/geocoding/geocoding_service.dart';

/// Responde como Nominatim y guarda la última petición.
class _Nominatim extends Interceptor {
  _Nominatim(this.respuesta);
  final List<Map<String, Object>> respuesta;
  Map<String, dynamic>? parametros;

  @override
  void onRequest(RequestOptions o, RequestInterceptorHandler h) {
    parametros = o.queryParameters;
    h.resolve(Response(requestOptions: o, data: respuesta, statusCode: 200));
  }
}

/// Responde como Photon (GeoJSON) o falla, y guarda la última petición.
class _Photon extends Interceptor {
  _Photon(this.features, {this.falla = false});
  final List<Map<String, Object>> features;
  final bool falla;
  Map<String, dynamic>? parametros;

  @override
  void onRequest(RequestOptions o, RequestInterceptorHandler h) {
    parametros = o.queryParameters;
    if (falla) {
      h.reject(DioException(requestOptions: o, type: DioExceptionType.unknown));
      return;
    }
    h.resolve(
      Response(
        requestOptions: o,
        data: {'type': 'FeatureCollection', 'features': features},
        statusCode: 200,
      ),
    );
  }
}

Map<String, Object> _rasgo(
  Map<String, Object> propiedades,
  double lat,
  double lon,
) => {
  'type': 'Feature',
  'properties': propiedades,
  'geometry': {
    'type': 'Point',
    'coordinates': [lon, lat],
  },
};

Map<String, Object> _lugar(String nombre, double lat, double lon) => {
  'name': nombre,
  'display_name': '$nombre, Bolívar, Colombia',
  'lat': '$lat',
  'lon': '$lon',
};

void main() {
  test('pide solo el rectángulo de Cartagena como filtro estricto', () async {
    final falso = _Nominatim([]);
    final geo = NominatimGeocoding(Dio()..interceptors.add(falso));
    await geo.buscar('Unicentro', cerca: const LatLng(10.40, -75.50));
    final p = falso.parametros!;
    expect(p['bounded'], 1, reason: 'sin bounded el viewbox solo ordena');
    expect(p['viewbox'], '-75.575,10.56,-75.395,10.265');
    expect(p['countrycodes'], 'co');
  });

  test(
    'descarta lo que queda fuera de la zona aunque esté en el rectángulo',
    () async {
      final geo = NominatimGeocoding(
        Dio()
          ..interceptors.add(
            _Nominatim([
              _lugar('Parque de Turbaco', 10.3325, -75.4142),
              _lugar('C.C. Caribe Plaza', 10.4136, -75.5307),
              _lugar('C.C. Caribe Plaza', 10.4136, -75.5307),
              _lugar('Playa Blanca', 10.2300, -75.6000),
              _lugar('Bocagrande', 10.3997, -75.5580),
            ]),
          ),
      );
      final r = await geo.buscar('plaza');
      expect(r.map((l) => l.nombre), ['C.C. Caribe Plaza', 'Bocagrande']);
    },
  );

  test('como mucho 6 resultados', () {
    final muchos = [
      for (var i = 0; i < 10; i++)
        Lugar(
          nombre: 'Lugar $i',
          detalle: '',
          punto: LatLng(10.40 + i / 1000, -75.53),
        ),
    ];
    expect(NominatimGeocoding.filtrarEnZona(muchos), hasLength(6));
  });

  group('Photon (sugerencias al escribir)', () {
    test('pide el rectángulo de Cartagena y prioriza cerca', () async {
      final falso = _Photon([]);
      final geo = PhotonGeocoding(Dio()..interceptors.add(falso));
      await geo.consultar('Unicentro', cerca: const LatLng(10.40, -75.50));
      final p = falso.parametros!;
      expect(p['bbox'], '-75.575,10.265,-75.395,10.56');
      expect(p['lat'], 10.40);
      expect(p['lon'], -75.50);
      expect(p.containsKey('lang'), isFalse);
    });

    test('arma nombre y detalle y descarta lo de fuera de la zona', () async {
      final geo = PhotonGeocoding(
        Dio()
          ..interceptors.add(
            _Photon([
              _rasgo(
                {
                  'name': 'C.C. Caribe Plaza',
                  'street': 'Calle 29D',
                  'district': 'Pie de la Popa',
                  'city': 'Cartagena',
                },
                10.4136,
                -75.5307,
              ),
              _rasgo(
                {'street': 'Carrera 3', 'housenumber': '6-120'},
                10.3997,
                -75.5580,
              ),
              _rasgo({'name': 'Parque de Turbaco'}, 10.3325, -75.4142),
              _rasgo({'city': 'Cartagena'}, 10.40, -75.55),
            ]),
          ),
      );
      final r = await geo.consultar('plaza');
      expect(r.map((l) => l.nombre), [
        'C.C. Caribe Plaza',
        'Carrera 3 6-120',
      ]);
      expect(r.first.detalle, 'Calle 29D, Pie de la Popa, Cartagena');
      expect(r.first.punto, const LatLng(10.4136, -75.5307));
    });

    test('al escribir, si Photon falla no llama a Nominatim', () async {
      final nominatim = _Nominatim([_lugar('Bocagrande', 10.3997, -75.5580)]);
      final geo = GeocodingNexa(
        photon: PhotonGeocoding(
          Dio()..interceptors.add(_Photon([], falla: true)),
        ),
        nominatim: NominatimGeocoding(Dio()..interceptors.add(nominatim)),
      );
      expect(await geo.buscar('Boca', alEscribir: true), isEmpty);
      expect(nominatim.parametros, isNull);
      final r = await geo.buscar('Bocagrande');
      expect(r.map((l) => l.nombre), ['Bocagrande']);
      expect(nominatim.parametros, isNotNull);
    });
  });
}
