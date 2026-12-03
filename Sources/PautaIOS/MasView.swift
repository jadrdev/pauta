import SwiftUI
import PautaCore

/// Todo lo que no cabe en tres pestañas.
///
/// Las listas de fondo, los proyectos, las áreas y las etiquetas. Aquí sí se
/// entra y se vuelve: son cosas que se visitan, no sitios donde se está.
struct MasView: View {
    @Environment(Store.self) private var store
    /// Qué nombre se está pidiendo, si se está pidiendo alguno.
    @State private var rotulo: Rotulo?
    @State private var nombre = ""
    /// De qué se está eligiendo el emoji, si de algo.
    @State private var emojiDe: ConEmoji?
    @State private var pegando = false
    @State private var enAjustes = false

    private enum ConEmoji: Identifiable {
        case proyecto(Project)
        case area(Area)

        var id: String {
            switch self {
            case .proyecto(let p): "p:\(p.id)"
            case .area(let a): "a:\(a.id)"
            }
        }
        var actual: String {
            switch self {
            case .proyecto(let p): p.icon
            case .area(let a): a.icon
            }
        }
    }

    /// Los cuatro momentos en que esta pantalla pide un nombre. Uno solo diálogo
    /// para los cuatro: son la misma pregunta —«¿cómo se llama?»— y cuatro
    /// diálogos distintos serían cuatro sitios donde arreglar la misma errata.
    private enum Rotulo: Identifiable {
        case proyectoNuevo
        case areaNueva
        case renombrarProyecto(Project)
        case renombrarArea(Area)

        var id: String {
            switch self {
            case .proyectoNuevo: "proyecto"
            case .areaNueva: "area"
            case .renombrarProyecto(let p): "p:\(p.id)"
            case .renombrarArea(let a): "a:\(a.id)"
            }
        }
        var titulo: String {
            switch self {
            case .proyectoNuevo: String(localized: "Proyecto nuevo")
            case .areaNueva: String(localized: "Área nueva")
            case .renombrarProyecto: String(localized: "Renombrar proyecto")
            case .renombrarArea: String(localized: "Renombrar área")
            }
        }
        var boton: String {
            switch self {
            case .proyectoNuevo, .areaNueva: String(localized: "Crear")
            case .renombrarProyecto, .renombrarArea: String(localized: "Renombrar")
            }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section("LISTAS") {
                    fila(.anytime, Perspective.anytime.icono)
                    fila(.someday, Perspective.someday.icono)
                    fila(.completed, Perspective.completed.icono)
                }
                if !store.areas.isEmpty || !store.projects.isEmpty {
                    Section("PROYECTOS") {
                        // Sueltos primero y luego por área: el orden de la barra
                        // lateral del Mac, que es el que el usuario decidió.
                        ForEach(store.projects.filter { $0.areaID == nil }) { proyecto in
                            filaProyecto(proyecto)
                        }
                        ForEach(store.areas) { area in
                            NavigationLink {
                                ListaView(perspectiva: .area(area.id), empujada: true)
                            } label: {
                                Label {
                                    Text(area.name).foregroundStyle(Papel.ink)
                                } icon: {
                                    Text(area.icon.isEmpty ? "🗂" : area.icon).font(.system(size: 15))
                                }
                            }
                            // Eliminar un área tampoco se lleva sus proyectos:
                            // los suelta, y pasan a la lista de arriba.
                            .swipeActions(edge: .trailing) {
                                Button("Eliminar", role: .destructive) { store.delete(area) }
                                    .tint(Papel.warning)
                                Button("Renombrar") { pedirNombre(.renombrarArea(area)) }
                                    .tint(Papel.accentInk)
                                Button("Emoji") { emojiDe = .area(area) }
                                    .tint(Papel.inkSoft)
                            }
                            ForEach(store.projects(in: area.id)) { proyecto in
                                filaProyecto(proyecto, sangrado: true)
                            }
                        }
                    }
                }
                if !store.allTags.isEmpty {
                    Section("ETIQUETAS") {
                        ForEach(store.allTags, id: \.self) { tag in
                            NavigationLink {
                                ListaView(perspectiva: .tag(tag), empujada: true)
                            } label: {
                                Label {
                                    Text(tag)
                                } icon: {
                                    Image(icono: Perspective.tag(tag).icono).dosTintas(Papel.ink, Papel.accent)
                                }
                            }
                        }
                    }
                }
                // Solo cuando hay algo dentro: una papelera vacía permanente
                // es un recordatorio diario de una cosa que no ha pasado. Y
                // cuando aparece, aparecer **es** el aviso de que algo se borró.
                if store.papeleraLlena {
                    Section {
                        NavigationLink {
                            PapeleraView()
                        } label: {
                            Label {
                                Text("Papelera")
                            } icon: {
                                Image(icono: Perspective.papelera.icono).dosTintas(Papel.ink, Papel.accent)
                            }
                        }
                    }
                }
                // Al final, siempre: los ajustes son lo que menos se abre, y
                // ponerlos entre las listas los cruza con lo que sí se usa.
                // En una hoja y no empujando la pantalla: los ajustes no son
                // una lista más, son salir un momento a cambiar algo y volver
                // donde estabas. La hoja dice eso, y se cierra con «Listo».
                Section {
                    Button { enAjustes = true } label: {
                        // El texto en tinta, como las demás filas; el icono
                        // en dos tintas, como los suyos.
                        Label {
                            Text("Ajustes").foregroundStyle(Papel.ink)
                        } icon: {
                            Image(icono: "pauta.ajustes").dosTintas(Papel.ink, Papel.accent)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Papel.bg)
            .navigationTitle("Más")
            .sheet(isPresented: $pegando) { PegarCalendarioView(proyectoInicial: nil) }
            .sheet(isPresented: $enAjustes) {
                // Su propia navegación: dentro hay pantallas que se empujan,
                // como las copias de seguridad.
                NavigationStack {
                    AjustesView()
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Listo") { enAjustes = false }
                            }
                        }
                }
            }
            .sheet(item: $emojiDe) { cual in
                ElegirEmojiView(actual: cual.actual) { emoji in
                    switch cual {
                    case .proyecto(let p): store.setIcon(p, to: emoji)
                    case .area(let a): store.setIcon(a, to: emoji)
                    }
                }
            }
            // Hasta ahora los proyectos aquí eran de **solo lectura**: se veían
            // los del Mac y no se podía crear ninguno, que en un teléfono sin
            // sincronizar deja la sección vacía para siempre.
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { pegando = true } label: {
                            Label("Pegar un calendario", systemImage: "calendar.badge.plus")
                        }
                        Button { pedirNombre(.proyectoNuevo) } label: {
                            Label("Proyecto nuevo", systemImage: "folder.badge.plus")
                        }
                        Button { pedirNombre(.areaNueva) } label: {
                            Label("Área nueva", systemImage: "square.grid.2x2")
                        }
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .alert(rotulo?.titulo ?? "", isPresented: Binding(
                get: { rotulo != nil },
                set: { if !$0 { rotulo = nil } }
            ), presenting: rotulo) { cual in
                TextField("Nombre", text: $nombre)
                Button("Cancelar", role: .cancel) {}
                Button(cual.boton) { aplicar(cual) }
            }
        }
    }

    private func pedirNombre(_ cual: Rotulo) {
        switch cual {
        case .proyectoNuevo, .areaNueva: nombre = ""
        case .renombrarProyecto(let p): nombre = p.name
        case .renombrarArea(let a): nombre = a.name
        }
        rotulo = cual
    }

    private func aplicar(_ cual: Rotulo) {
        let limpio = nombre.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !limpio.isEmpty else { return }
        switch cual {
        case .proyectoNuevo: _ = store.addProject(name: limpio)
        case .areaNueva: _ = store.addArea(name: limpio)
        case .renombrarProyecto(let p): store.rename(p, to: limpio)
        case .renombrarArea(let a): store.rename(a, to: limpio)
        }
    }

    private func fila(_ perspectiva: Perspective, _ icono: String) -> some View {
        NavigationLink {
            ListaView(perspectiva: perspectiva, empujada: true)
        } label: {
            HStack {
                Label {
                    Text(store.title(for: perspectiva))
                } icon: {
                    Image(icono: icono).dosTintas(Papel.ink, Papel.accent)
                }
                Spacer()
                let n = store.count(for: perspectiva)
                if n > 0 {
                    Text("\(n)")
                        .font(.system(size: 14, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Papel.inkFaint)
                }
            }
        }
    }

    /// Deslizar da renombrar y eliminar.
    ///
    /// Eliminar un proyecto **no se lleva sus tareas**: las suelta, y las que no
    /// tengan fecha caen a la bandeja. Por eso el botón no pide confirmación:
    /// no hay nada que perder, y un diálogo por cada borrado sin consecuencias
    /// es un diálogo que se aprende a pulsar sin leer.
    private func filaProyecto(_ proyecto: Project, sangrado: Bool = false) -> some View {
        NavigationLink {
            ListaView(perspectiva: .project(proyecto.id), empujada: true)
        } label: {
            HStack {
                if sangrado { Spacer().frame(width: 14) }
                Label {
                    Text(proyecto.name).foregroundStyle(Papel.ink)
                } icon: {
                    Text(proyecto.icon.isEmpty ? "📁" : proyecto.icon).font(.system(size: 15))
                }
                Spacer()
                let n = store.count(for: .project(proyecto.id))
                if n > 0 {
                    Text("\(n)")
                        .font(.system(size: 14, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Papel.inkFaint)
                }
            }
        }
        .swipeActions(edge: .trailing) {
            // El papel destructivo no basta en un deslizamiento: el tinte de
            // la app lo pinta de verde, igual que «Renombrar». El rojo se pone
            // a mano, y es el de la paleta —el mismo del retraso—.
            Button("Eliminar", role: .destructive) { store.delete(proyecto) }
                .tint(Papel.warning)
            Button("Renombrar") { pedirNombre(.renombrarProyecto(proyecto)) }
                .tint(Papel.accentInk)
            Button("Emoji") { emojiDe = .proyecto(proyecto) }
                .tint(Papel.inkSoft)
        }
    }
}
