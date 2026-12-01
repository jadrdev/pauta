import SwiftUI
import PautaCore

extension View {
    /// «¿Solo esta vez o toda la serie?» al eliminar una repetitiva.
    ///
    /// Borrar una rutina entera por quitar un día era la única forma, y casi
    /// nunca lo que se quería. La misma pregunta desde la lista y desde la
    /// ficha; `hecho` es lo que hay que hacer después —cerrar la ficha—.
    func preguntaDeLaSerie(_ tarea: Binding<Item?>, store: Store,
                           hecho: @escaping () -> Void = {}) -> some View {
        confirmationDialog(
            "«\(tarea.wrappedValue?.title ?? "")» se repite",
            isPresented: Binding(get: { tarea.wrappedValue != nil },
                                 set: { if !$0 { tarea.wrappedValue = nil } }),
            titleVisibility: .visible,
            presenting: tarea.wrappedValue
        ) { item in
            Button("Solo esta vez") {
                store.quitarSoloEsta(item)
                hecho()
            }
            Button("Toda la serie", role: .destructive) {
                store.delete(item)
                hecho()
            }
        } message: { item in
            Text(store.queHaceSoloEsta(item))
        }
    }
}
