import 'package:flutter_test/flutter_test.dart';
import 'package:nexa_mobile/features/auth/presentation/cierre_sesion.dart';
import 'package:nexa_mobile/features/viajes/domain/servicio.dart';

void main() {
  group('Cerrar sesión con un viaje abierto', () {
    test('pasajero: buscando, cerrar sesión cancela la solicitud', () {
      expect(
        ReglasCierreSesion.pasajero(EstadoServicio.solicitado),
        PasoCierreSesion.cancelarSolicitud,
      );
    });

    test('pasajero: con el conductor en camino avisa del posible cargo', () {
      expect(
        ReglasCierreSesion.pasajero(EstadoServicio.aceptado),
        PasoCierreSesion.cancelarConductorEnCamino,
      );
    });

    test('pasajero: en la moto no puede cerrar sesión hasta llegar', () {
      expect(
        ReglasCierreSesion.pasajero(EstadoServicio.enCurso),
        PasoCierreSesion.bloqueadoViajeEnCurso,
      );
    });

    test('pasajero: sin viaje, terminado o cancelado cierra directo', () {
      for (final e in [
        null,
        EstadoServicio.finalizado,
        EstadoServicio.cancelado,
      ]) {
        expect(ReglasCierreSesion.pasajero(e), PasoCierreSesion.directo);
      }
    });

    test('conductor: con viaje no cierra; en línea se desconecta antes', () {
      expect(
        ReglasCierreSesion.conductor(enLinea: true, conViaje: true),
        PasoCierreSesion.bloqueadoConductorConViaje,
      );
      expect(
        ReglasCierreSesion.conductor(enLinea: false, conViaje: true),
        PasoCierreSesion.bloqueadoConductorConViaje,
      );
      expect(
        ReglasCierreSesion.conductor(enLinea: true, conViaje: false),
        PasoCierreSesion.desconectarConductor,
      );
      expect(
        ReglasCierreSesion.conductor(enLinea: false, conViaje: false),
        PasoCierreSesion.directo,
      );
    });
  });
}
