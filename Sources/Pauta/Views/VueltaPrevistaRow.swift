import SwiftUI
import PautaCore

/// Una vuelta de una repetitiva que todavía no existe, en `Próximamente`.
///
/// Se parece a una fila de tarea lo justo para leerse como «esto también te
/// toca ese día», y se distingue lo suficiente para no confundirla con algo que
/// ya se puede tachar: el círculo es de puntos y no se pulsa, el texto va en
/// gris y no se arrastra ni se despliega. Un clic abre la tarea viva de la
/// serie, que es donde se cambia la rutina.
struct VueltaPrevistaRow: View {
    let vuelta: VueltaPrevista
    @Environment(Navigation.self) private var nav
    @State private var encima = false

    private var tarea: Item { vuelta.tarea }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 13) {
            Circle()
                .strokeBorder(Paper.inkFaint.opacity(0.45),
                              style: StrokeStyle(lineWidth: 1.4, dash: [2.2, 2.4]))
                .frame(width: 16, height: 16)
                .offset(y: 2)
            Text(tarea.title.isEmpty ? String(localized: "Sin título") : tarea.title)
                .font(.system(size: 13.5))
                .foregroundStyle(Paper.inkFaint)
            Spacer(minLength: 12)
            if let hora = tarea.timeLabel {
                Text(hora)
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(Paper.inkFaint)
            }
            Image(systemName: "repeat")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Paper.inkFaint)
        }
        .padding(.vertical, 9)
        .background {
            if encima {
                RoundedRectangle(cornerRadius: 7)
                    .fill(Paper.inkFaint.opacity(0.08))
                    .padding(.horizontal, -10)
            }
        }
        .contentShape(Rectangle())
        .onHover { encima = $0 }
        .onTapGesture { nav.selectedItemID = tarea.id }
        .help(Text("Vuelta prevista: nace al completar la anterior"))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("\(tarea.title), vuelta prevista"))
    }
}
