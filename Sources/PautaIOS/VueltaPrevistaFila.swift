import SwiftUI
import PautaCore

/// Una vuelta de una repetitiva que todavía no existe, en `Próximamente`.
///
/// Como en el Mac: se parece a una tarea lo justo para leerse como «esto
/// también te toca ese día», con el círculo de puntos y el texto en gris para
/// que no se confunda con algo que ya se puede tachar. No se tacha ni se
/// desliza; tocarla abre la tarea viva de la serie, que es donde se cambia la
/// rutina.
struct VueltaPrevistaFila: View {
    let vuelta: VueltaPrevista
    let alPulsar: () -> Void

    private var tarea: Item { vuelta.tarea }

    var body: some View {
        HStack(alignment: .top, spacing: 13) {
            Circle()
                .strokeBorder(Papel.inkFaint.opacity(0.5),
                              style: StrokeStyle(lineWidth: 1.5, dash: [2.6, 2.8]))
                .frame(width: 21, height: 21)
                // El mismo hueco que la casilla de una tarea —44 puntos con
                // márgenes negativos—, para que los títulos caigan en la
                // misma columna.
                .frame(width: 44, height: 44)
                .padding(.vertical, -11)
                .padding(.leading, -11)
            Text(tarea.title.isEmpty ? String(localized: "Sin título") : tarea.title)
                .font(.system(size: 16.5))
                .foregroundStyle(Papel.inkFaint)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 3) {
                if let hora = tarea.timeLabel {
                    Text(hora)
                        .font(.system(size: 14, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Papel.inkFaint)
                }
                HStack(spacing: 3) {
                    Image(systemName: "repeat").font(.system(size: 9.5))
                    Text(vuelta.dia.formatted(.dateTime.day().month(.abbreviated)))
                        .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                }
                .foregroundStyle(Papel.inkFaint)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: alPulsar)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("\(tarea.title), vuelta prevista"))
        .accessibilityAddTraits(.isButton)
    }
}
