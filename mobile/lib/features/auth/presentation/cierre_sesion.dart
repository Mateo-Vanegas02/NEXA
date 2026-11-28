import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/l10n/gen/app_localizations.dart';
import '../../../core/providers.dart';
import '../../../core/widgets/nexa_popup.dart';
import '../../viajes/domain/servicio.dart';
import '../../viajes/presentation/controllers/viaje_conductor_controller.dart';
import '../domain/auth.dart';
import 'controllers/session_controller.dart';

/// Qué pasa al tocar «Cerrar sesión», según el viaje que dice el servidor.
///
/// Cerrar sesión nunca deja un viaje abierto sin dueño: antes, una solicitud
/// seguía buscando conductor y un conductor podía aceptarla sin pasajero.
/// Salir de la app (sin cerrar sesión) no cancela nada: el viaje se sigue en
/// segundo plano (`CoordinadorSegundoPlano`) y con los avisos push.
enum PasoCierreSesion {
  /// Nada abierto: se cierra sin preguntar.
  directo,

  /// Pasajero buscando conductor: cerrar sesión cancela la solicitud (sin
  /// cargo, lo decide el servidor).
  cancelarSolicitud,

  /// Pasajero con el conductor en camino: cancelar puede tener cargo.
  cancelarConductorEnCamino,

  /// Pasajero ya en la moto: el servidor no deja cancelar; se cierra sesión
  /// al terminar.
  bloqueadoViajeEnCurso,

  /// Conductor con un viaje aceptado o en curso: primero lo termina o lo
  /// cancela desde el viaje.
  bloqueadoConductorConViaje,

  /// Conductor en línea sin viaje: se desconecta antes de cerrar sesión, para
  /// que el servidor deje de despacharle solicitudes al instante.
  desconectarConductor,
}

abstract final class ReglasCierreSesion {
  static PasoCierreSesion pasajero(EstadoServicio? estado) => switch (estado) {
    EstadoServicio.solicitado => PasoCierreSesion.cancelarSolicitud,
    EstadoServicio.aceptado => PasoCierreSesion.cancelarConductorEnCamino,
    EstadoServicio.enCurso => PasoCierreSesion.bloqueadoViajeEnCurso,
    _ => PasoCierreSesion.directo,
  };

  static PasoCierreSesion conductor({
    required bool enLinea,
    required bool conViaje,
  }) {
    if (conViaje) return PasoCierreSesion.bloqueadoConductorConViaje;
    return enLinea
        ? PasoCierreSesion.desconectarConductor
        : PasoCierreSesion.directo;
  }
}

/// «Cerrar sesión» de la app. Pregunta al servidor qué viaje hay abierto y
/// actúa según [ReglasCierreSesion]. Si no puede revisarlo (sin señal), no
/// cierra: es preferible a dejar una solicitud huérfana.
Future<void> cerrarSesionConCuidado(BuildContext context, WidgetRef ref) async {
  final l = AppLocalizations.of(context);
  final sesion = ref.read(sesionProvider.notifier);
  final rol = ref.read(sesionProvider).sesion?.rol;
  final revision = await _revisar(ref, rol);
  if (!context.mounted) return;
  if (revision == null) {
    await _avisar(context, l.cierreSinRevisarTitulo, l.cierreSinRevisarTexto);
    return;
  }
  final (paso, servicioId) = revision;
  switch (paso) {
    case PasoCierreSesion.directo:
      await sesion.logout();
    case PasoCierreSesion.bloqueadoViajeEnCurso:
      await _avisar(
        context,
        l.cierreViajeEnCursoTitulo,
        l.cierreViajeEnCursoTexto,
      );
    case PasoCierreSesion.bloqueadoConductorConViaje:
      await _avisar(
        context,
        l.cierreConductorViajeTitulo,
        l.cierreConductorViajeTexto,
      );
    case PasoCierreSesion.desconectarConductor:
      try {
        await ref
            .read(conductorProvider.notifier)
            .alternarLinea()
            .timeout(const Duration(seconds: 8));
      } on Object {
        // Sin señal: el servidor lo da por desconectado a los 45 s.
      }
      await sesion.logout();
    case PasoCierreSesion.cancelarSolicitud ||
        PasoCierreSesion.cancelarConductorEnCamino:
      final buscando = paso == PasoCierreSesion.cancelarSolicitud;
      final confirmar = await mostrarNexaPopup<bool>(
        context,
        titulo: buscando
            ? l.cierreSolicitudTitulo
            : l.cierreConductorEnCaminoTitulo,
        mensaje: buscando
            ? l.cierreSolicitudTexto
            : l.cierreConductorEnCaminoTexto,
        tipo: NexaPopupTipo.peligro,
        acciones: [
          NexaPopupAccion(
            etiqueta: l.cierreCancelarYSalir,
            valor: true,
            peligro: true,
          ),
          NexaPopupAccion(etiqueta: l.cierreSeguirConectado, valor: false),
        ],
      );
      if (!(confirmar ?? false) || servicioId == null) return;
      try {
        await ref
            .read(pasajeroRepositoryProvider)
            .cancelar(servicioId)
            .timeout(const Duration(seconds: 10));
      } on Object {
        // Si no se canceló (sin señal, o el viaje cambió de estado), la
        // sesión sigue abierta: así no queda un viaje sin dueño.
        if (!context.mounted) return;
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l.cierreNoSeCancelo)));
        return;
      }
      await sesion.logout();
  }
}

/// Lo que dice el servidor en este momento (el sondeo de la pantalla puede
/// llevar unos segundos de atraso). Null si no se pudo consultar.
Future<(PasoCierreSesion, String?)?> _revisar(WidgetRef ref, Rol? rol) async {
  const espera = Duration(seconds: 8);
  try {
    switch (rol) {
      case Rol.pasajero:
        final repo = ref.read(pasajeroRepositoryProvider);
        final id = await repo.viajeAbiertoId().timeout(espera);
        if (id == null) return (PasoCierreSesion.directo, null);
        final viaje = await repo.detalle(id).timeout(espera);
        return (ReglasCierreSesion.pasajero(viaje.estado), id);
      case Rol.conductor:
        final estado = ref.read(conductorProvider).value;
        final activo = await ref
            .read(conductorRepositoryProvider)
            .viajeActivo()
            .timeout(espera);
        return (
          ReglasCierreSesion.conductor(
            enLinea: estado?.enLinea ?? false,
            conViaje: activo != null && activo.estado.activo,
          ),
          activo?.id,
        );
      case Rol.admin || null:
        return (PasoCierreSesion.directo, null);
    }
  } on Object {
    return null;
  }
}

Future<void> _avisar(BuildContext context, String titulo, String texto) =>
    mostrarNexaPopup<void>(
      context,
      titulo: titulo,
      mensaje: texto,
      tipo: NexaPopupTipo.alerta,
      acciones: [
        NexaPopupAccion(etiqueta: AppLocalizations.of(context).entendido),
      ],
    );
