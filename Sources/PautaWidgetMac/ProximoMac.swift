import WidgetKit
import SwiftUI
import PautaCore

/// El widget de `Próximamente` en el Mac.
///
/// Como el de Hoy, no lee tus datos —va en sandbox—: lee la instantánea que la
/// app deja en `proximamente.json`, y la descarta si no es de hoy. Desde aquí no
/// se tacha nada; un toque abre `Próximamente`.
struct ProximoWidgetMac: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "proximamente", provider: ProveedorProximoMac()) { momento in
            ProximoViewMac(vistazo: momento.vistazo)
        }
        .configurationDisplayName("Próximamente")
        .description("Lo que viene en los próximos días, con tus rutinas.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

struct MomentoProximoMac: TimelineEntry {
    let date: Date
    /// Solo si sirve para **hoy**.
    let vistazo: VistazoProximo?
}

struct ProveedorProximoMac: TimelineProvider {
    func placeholder(in context: Context) -> MomentoProximoMac {
        MomentoProximoMac(date: .now, vistazo: VistazoProximo(dia: .now, total: 0, filas: [], restantes: 0))
    }

    func getSnapshot(in context: Context, completion: @escaping (MomentoProximoMac) -> Void) {
        completion(leer(context))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<MomentoProximoMac>) -> Void) {
        let ahora = Date.now
        let manana = Calendar.current.nextDate(
            after: ahora, matching: DateComponents(hour: 0, minute: 0),
            matchingPolicy: .nextTime) ?? ahora.addingTimeInterval(3600)
        completion(Timeline(entries: [leer(context)], policy: .after(manana)))
    }

    private func leer(_ context: Context) -> MomentoProximoMac {
        let guardado = VistazoProximo.deHoy(VistazoProximo.instantanea())
        return MomentoProximoMac(date: .now,
                                 vistazo: guardado?.recortado(a: ProveedorMac.caben(context.family)))
    }
}

struct ProximoViewMac: View {
    let vistazo: VistazoProximo?
    @Environment(\.widgetFamily) private var familia

    private var pequeno: Bool { familia == .systemSmall }

    var body: some View {
        Group {
            if let vistazo {
                tarjeta(vistazo)
            } else {
                // Sin instantánea, o de otro día: no se inventa nada.
                VStack(alignment: .leading, spacing: 5) {
                    Text("Próximamente")
                        .font(.system(size: pequeno ? 15 : 16, weight: .semibold))
                        .foregroundStyle(Paper.ink)
                    Text("Abre Pauta para ver lo que viene")
                        .font(.system(size: pequeno ? 12 : 13))
                        .foregroundStyle(Paper.inkSoft)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .containerBackground(Paper.bg, for: .widget)
        .widgetURL(Enlaces.url(.proximamente))
    }

    private func tarjeta(_ v: VistazoProximo) -> some View {
        VStack(alignment: .leading, spacing: pequeno ? 7 : 8) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Image(systemName: Perspective.upcoming.symbol)
                    .font(.system(size: pequeno ? 12.5 : 13.5, weight: .semibold))
                    .foregroundStyle(Paper.accentInk)
                Text("Próximamente")
                    .font(.system(size: pequeno ? 15 : 16, weight: .semibold))
                    .foregroundStyle(Paper.ink)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if v.total > 0 {
                    Text("\(v.total)")
                        .font(.system(size: pequeno ? 12 : 13, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Paper.inkFaint)
                }
            }
            if v.vacio {
                Spacer(minLength: 0)
                Text("Nada planificado más adelante.")
                    .font(.system(size: pequeno ? 12.5 : 13.5))
                    .foregroundStyle(Paper.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            } else {
                VStack(alignment: .leading, spacing: pequeno ? 5 : 6) {
                    ForEach(v.filas) { FilaProximaMac(fila: $0, pequeno: pequeno) }
                }
                Spacer(minLength: 0)
                if v.restantes > 0 {
                    Text("+\(v.restantes) más").rubricStyle()
                }
            }
        }
    }
}

private struct FilaProximaMac: View {
    let fila: VistazoProximo.Fila
    let pequeno: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Group {
                if fila.prevista {
                    Circle().strokeBorder(Paper.inkFaint.opacity(0.55),
                                          style: StrokeStyle(lineWidth: 1.4, dash: [2.2, 2.4]))
                } else {
                    Circle().strokeBorder(Paper.inkFaint, lineWidth: 1.6)
                }
            }
            .frame(width: pequeno ? 16 : 17, height: pequeno ? 16 : 17)
            .offset(y: pequeno ? 2 : 2.5)
            Text(fila.titulo.isEmpty ? String(localized: "Sin título") : fila.titulo)
                .font(.system(size: pequeno ? 12.5 : 13.5))
                .foregroundStyle(fila.prevista ? Paper.inkFaint : Paper.ink)
                .lineLimit(1)
            Spacer(minLength: 4)
            if !pequeno, let hora = fila.hora {
                Text(hora)
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Paper.inkSoft)
            }
            Text(fila.etiquetaDeDia())
                .font(.system(size: pequeno ? 10.5 : 11.5, weight: .medium).monospacedDigit())
                .foregroundStyle(Paper.inkFaint)
                .lineLimit(1)
        }
    }
}
