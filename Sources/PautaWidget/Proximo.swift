import WidgetKit
import SwiftUI
import PautaCore

/// El widget de `Próximamente`: los días que vienen, con las vueltas de las
/// repetitivas que aún no existen en gris.
///
/// Como el de Hoy, lee la carpeta del grupo y dibuja. Las filas de verdad se
/// tachan con su círculo; las previstas llevan el círculo de puntos de la app y
/// no se pulsan, porque todavía no hay nada que tachar.
struct ProximoWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "proximamente", provider: ProveedorProximo()) { momento in
            ProximoView(vistazo: momento.vistazo)
        }
        .configurationDisplayName("Próximamente")
        .description("Lo que viene en los próximos días, con tus rutinas.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

struct MomentoProximo: TimelineEntry {
    let date: Date
    let vistazo: VistazoProximo
}

struct ProveedorProximo: TimelineProvider {
    func placeholder(in context: Context) -> MomentoProximo {
        MomentoProximo(date: .now, vistazo: VistazoProximo(dia: .now, total: 0, filas: [], restantes: 0))
    }

    func getSnapshot(in context: Context, completion: @escaping (MomentoProximo) -> Void) {
        completion(MomentoProximo(date: .now, vistazo: leer(context)))
    }

    /// Una entrada y la siguiente a medianoche, como el de Hoy: a las doce lo
    /// de mañana pasa a ser de hoy y sale de aquí.
    func getTimeline(in context: Context, completion: @escaping (Timeline<MomentoProximo>) -> Void) {
        let ahora = Date.now
        let manana = Calendar.current.nextDate(
            after: ahora, matching: DateComponents(hour: 0, minute: 0),
            matchingPolicy: .nextTime) ?? ahora.addingTimeInterval(3600)
        completion(Timeline(entries: [MomentoProximo(date: ahora, vistazo: leer(context))],
                            policy: .after(manana)))
    }

    private func leer(_ context: Context) -> VistazoProximo {
        VistazoProximo.leer(en: Store.defaultRoot, limite: Proveedor.caben(context.family))
    }
}

struct ProximoView: View {
    let vistazo: VistazoProximo
    @Environment(\.widgetFamily) private var familia

    private var pequeno: Bool { familia == .systemSmall }

    var body: some View {
        VStack(alignment: .leading, spacing: pequeno ? 7 : 8) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Image(systemName: Perspective.upcoming.symbol)
                    .font(.system(size: pequeno ? 12.5 : 13.5, weight: .semibold))
                    .foregroundStyle(Papel.accentInk)
                Text("Próximamente")
                    .font(.system(size: pequeno ? 15 : 16, weight: .semibold))
                    .foregroundStyle(Papel.ink)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if vistazo.total > 0 {
                    Text("\(vistazo.total)")
                        .font(.system(size: pequeno ? 12 : 13, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Papel.inkFaint)
                }
            }
            if vistazo.vacio {
                Spacer(minLength: 0)
                Text("Nada planificado más adelante.")
                    .font(.system(size: pequeno ? 12.5 : 13.5))
                    .foregroundStyle(Papel.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            } else {
                VStack(alignment: .leading, spacing: pequeno ? 5 : 6) {
                    ForEach(vistazo.filas) { fila in
                        if pequeno || fila.prevista {
                            FilaProxima(fila: fila, pequeno: pequeno)
                        } else {
                            Link(destination: Enlaces.url(.tarea(fila.tarea))) {
                                FilaProxima(fila: fila, pequeno: false)
                            }
                        }
                    }
                }
                Spacer(minLength: 0)
                if vistazo.restantes > 0 {
                    Text("+\(vistazo.restantes) más").rubrica(Papel.inkFaint)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .containerBackground(Papel.bg, for: .widget)
        .widgetURL(Enlaces.url(.proximamente))
    }
}

/// Una fila: el círculo, el título y, a la derecha, el día —y la hora, si cabe—.
private struct FilaProxima: View {
    let fila: VistazoProximo.Fila
    let pequeno: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            circulo
                .offset(y: pequeno ? 2 : 2.5)
            Text(fila.titulo.isEmpty ? String(localized: "Sin título") : fila.titulo)
                .font(.system(size: pequeno ? 12.5 : 13.5))
                .foregroundStyle(fila.prevista ? Papel.inkFaint : Papel.ink)
                .lineLimit(1)
            Spacer(minLength: 4)
            if !pequeno, let hora = fila.hora {
                Text(hora)
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Papel.inkSoft)
            }
            Text(fila.etiquetaDeDia())
                .font(.system(size: pequeno ? 10.5 : 11.5, weight: .medium).monospacedDigit())
                .foregroundStyle(Papel.inkFaint)
                .lineLimit(1)
        }
    }

    /// El mismo tamaño y la misma área de toque que en el widget de Hoy.
    @ViewBuilder private var circulo: some View {
        if fila.prevista {
            Circle()
                .strokeBorder(Papel.inkFaint.opacity(0.55),
                              style: StrokeStyle(lineWidth: 1.4, dash: [2.2, 2.4]))
                .frame(width: pequeno ? 16 : 17, height: pequeno ? 16 : 17)
                // El mismo hueco que el botón de las de verdad, para que los
                // títulos caigan en la misma columna.
                .frame(width: 30, height: 20, alignment: .leading)
                .padding(.trailing, -13)
        } else {
            Button(intent: CompletarTarea(fila.tarea)) {
                Circle()
                    .strokeBorder(Papel.inkFaint, lineWidth: 1.6)
                    .frame(width: pequeno ? 16 : 17, height: pequeno ? 16 : 17)
                    .frame(width: 30, height: 20, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.trailing, -13)
        }
    }
}
