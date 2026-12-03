import SwiftUI
import PautaCore

struct ItemListView: View {
    @Environment(Store.self) private var store
    @Environment(Navigation.self) private var nav
    @Environment(Agenda.self) private var agenda
    private var pliegue: Pliegue { Pliegue.shared }

    @State private var draftTitle = ""
    @State private var pegado: String?
    @State private var isEndDropTarget = false
    @State private var vaciando = false
    @FocusState private var draftFocused: Bool

    private var items: [Item] { store.items(for: nav.perspective) }

    var body: some View {
        // Con sitio para la columna de lectura y una ficha, la tarea elegida
        // se edita a la derecha, como en el iPad; con menos, se despliega en
        // su fila como siempre.
        GeometryReader { medida in
            let alLado = medida.size.width >= Self.anchoParaFicha
            HStack(spacing: 0) {
                lista
                    .environment(\.fichaAlLado, alLado)
                if alLado {
                    Rectangle().fill(Paper.hairline).frame(width: 1)
                    fichaDeLaTarea
                        .frame(width: min(max(medida.size.width * 0.3, 360), 460))
                }
            }
        }
        .background(Paper.bg)
        .sheet(isPresented: $vaciando) { VaciarBandejaView() }
        .sheet(isPresented: Binding(get: { nav.pegandoCalendario },
                                    set: { nav.pegandoCalendario = $0 })) {
            PegarCalendarioView(proyectoInicial: {
                if case .project(let id) = nav.perspective { id } else { nil }
            }())
        }
    }

    /// La columna de 700 con sus márgenes y una ficha de 360 al lado.
    private static let anchoParaFicha: CGFloat = 1100

    /// La tarea elegida o, si no hay ninguna, qué hacer para que la haya.
    @ViewBuilder private var fichaDeLaTarea: some View {
        // Contra el almacén y no la selección sin más: si la tarea se borra
        // —aquí o desde otro aparato—, la ficha no puede seguir enseñándola.
        if let id = nav.selectedItemID,
           let tarea = store.items.first(where: { $0.id == id && $0.deletedAt == nil }) {
            ScrollView {
                ItemRowView(item: tarea, enPanel: true)
                    // Una ficha por tarea: sin esto, al elegir otra se
                    // quedarían el título y las notas de la anterior.
                    .id(tarea.id)
            }
            .background(Paper.bgSide.ignoresSafeArea())
        } else {
            VStack(spacing: 10) {
                Image(systemName: "hand.point.left")
                    .font(.system(size: 24, weight: .light))
                Text("Haz clic en una tarea para verla aquí.")
                    .font(.system(size: 13))
            }
            .foregroundStyle(Paper.inkFaint)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Paper.bgSide.ignoresSafeArea())
        }
    }

    /// En `Próximamente` puede no haber tareas y sí vueltas previstas de las
    /// repetitivas de hoy: entonces no está vacía.
    private var hayVueltasPrevistas: Bool {
        guard case .upcoming = nav.perspective else { return false }
        return !store.vueltasPrevistas().isEmpty
    }

    private var lista: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header

                Rectangle().fill(Paper.hairline).frame(height: 1)
                    .padding(.top, 16)
                    .padding(.bottom, 10)

                if AvisoEstado.shared.mudos { avisosMudos }
                invitacionAlCalendario

                if items.isEmpty && eventosDeHoy.isEmpty && !nav.isAddingItem && !hayVueltasPrevistas {
                    emptyState.padding(.top, 26).padding(.bottom, 10)
                }

                LazyVStack(alignment: .leading, spacing: 0) {
                    if case .upcoming = nav.perspective {
                        // Detrás de las tareas de cada día, las vueltas de las
                        // repetitivas que aún no existen: sin ellas, la semana
                        // parecía más vacía de lo que va a estar.
                        ForEach(store.proximamentePorDia()) { dia in
                            DayHeader(label: dayLabel(dia.dia), items: dia.tareas)
                            ForEach(dia.tareas) { ItemRowView(item: $0) }
                            ForEach(dia.previstas) { VueltaPrevistaRow(vuelta: $0) }
                        }
                    } else if case .today = nav.perspective {
                        // Hoy es el día entero, no solo la lista de tareas: lo
                        // que hay que hacer y lo que ya está comprometido, en el
                        // orden en que va a ocurrir.
                        //
                        // El tramo con hora va tal cual: ahí manda el reloj, y
                        // agrupar por proyecto se llevaría por delante lo único
                        // que ese tramo dice, que es qué va antes. Lo que se
                        // agrupa es el montón de abajo, que no tiene más orden
                        // que el que le diste tú.
                        let dia = Agenda.dia(tareas: items, eventos: agenda.eventos)
                        ForEach(dia.conHora) { fila in
                            switch fila {
                            case .tarea(let item): ItemRowView(item: item)
                            case .evento(let evento): EventoRow(evento: evento)
                            case .juntos(let evento, let item):
                                ItemRowView(item: item, evento: evento)
                            }
                        }
                        // La noche va aparte y al final (`Hoy.partirNoche`).
                        let partes = Hoy.partirNoche(dia.sinHora)
                        ForEach(Hoy.bloques(sinHora: partes.dia,
                                            hechasHoy: Hoy.hechasDeDia(store.hechasHoy))) { bloque in
                            switch bloque {
                            case .suelta(let item):
                                ItemRowView(item: item)
                            case .proyecto(let grupo):
                                GrupoRow(grupo: grupo,
                                         cerrado: pliegue.estaCerrado(grupo.proyecto)) {
                                    withAnimation(.easeOut(duration: 0.18)) {
                                        pliegue.alternar(grupo.proyecto)
                                    }
                                }
                                if !pliegue.estaCerrado(grupo.proyecto) {
                                    ForEach(grupo.tareas) { tarea in
                                        ItemRowView(item: tarea, enGrupo: true)
                                            .padding(.leading, 18)
                                    }
                                }
                            }
                        }
                        if !partes.noche.isEmpty {
                            CabeceraDeLaNoche()
                            ForEach(partes.noche) { ItemRowView(item: $0) }
                        }
                    } else {
                        ForEach(items) { item in
                            ItemRowView(item: item)
                        }
                    }
                }

                if let pegado {
                    eleccionDePegado(pegado)
                } else if nav.isAddingItem {
                    draftRow
                } else if nav.perspective.acceptsNewItems {
                    addButton
                }
            }
            .padding(.horizontal, 46)
            .padding(.top, 46)
            .padding(.bottom, 60)
            // Una columna de lectura y no la ventana entera: a todo lo ancho, la
            // hora y el proyecto de cada fila quedan a un palmo de su título.
            // Centrada, para que a pantalla completa el sitio sobrante se
            // reparta a los dos lados en vez de ser un hueco a la derecha.
            .frame(maxWidth: 700, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .background(Paper.bg)
        .onTapGesture {
            nav.selectedItemID = nil
            commitDraft()
        }
    }

    // MARK: - Cabecera

    @ViewBuilder private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            if case .project(let id) = nav.perspective, let project = store.project(id) {
                IconoEditable(icon: project.icon) { store.setIcon(project, to: $0) }
                TituloEditable(id: project.id, nombre: project.name) {
                    store.rename(project, to: $0)
                }
            } else if case .area(let id) = nav.perspective, let area = store.area(id) {
                IconoEditable(icon: area.icon) { store.setIcon(area, to: $0) }
                TituloEditable(id: area.id, nombre: area.name) { store.rename(area, to: $0) }
            } else {
                Text(store.title(for: nav.perspective))
                    .font(.display(30))
                    .tracking(-0.6)
                    .foregroundStyle(Paper.ink)
            }
            Spacer(minLength: 0)
            // Solo en la bandeja y solo si hay algo: es la única lista que se
            // supone que se vacía.
            if case .inbox = nav.perspective, !items.isEmpty {
                Button { vaciando = true } label: {
                    // Clave propia: en español es el mismo «Vaciar» que el de la
                    // papelera, pero en inglés la papelera se «empty» y la
                    // bandeja se «clear».
                    Text(String(localized: "VACIAR (bandeja)", defaultValue: "VACIAR",
                                comment: "Botón que empieza Vaciar la bandeja: decidir una por una qué hacer con cada tarea"))
                        .rubricStyle(Paper.accentInk)
                }
                .buttonStyle(.plain)
                .help("Decidir una por una qué hacer con lo que hay en la bandeja")
                .padding(.trailing, 12)
            }
            // A la vista y no solo en un menú: escondido en el clic derecho no
            // lo encontraba nadie. Una vez, cuando se pide; después se sigue
            // arrastrando.
            if case .project(let id) = nav.perspective, items.count > 1,
               let project = store.project(id) {
                Button { withAnimation { store.ordenarPorFecha(project) } } label: {
                    Text("ORDENAR POR FECHA").rubricStyle(Paper.accentInk)
                }
                .buttonStyle(.plain)
                .help("Por día y hora; lo que no tiene fecha, detrás. Luego se sigue arrastrando")
                .padding(.trailing, 12)
            }
            if !items.isEmpty || !eventosDeHoy.isEmpty {
                Text(countLabel)
                    .rubricStyle()
                    .help(ayudaDeLaCuenta)
            }
        }
    }

    /// Hay tareas con hora y el sistema no va a avisar de ninguna.
    ///
    /// Se dice una vez arriba y no en cada tarea: es una condición de la app
    /// entera, no de una tarea, y repetirla por fila sería ruido.
    @ViewBuilder private var avisosMudos: some View {
        HStack(spacing: 8) {
            Image(systemName: "bell.slash")
                .font(.system(size: 10.5, weight: .semibold))
            Text("LOS AVISOS ESTÁN DESACTIVADOS PARA PAUTA")
                .font(.rubric).tracking(1.3)
            Spacer(minLength: 8)
            Button {
                if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                    NSWorkspace.shared.open(url)
                }
            } label: {
                Text("ACTIVAR").font(.rubric).tracking(1.3)
            }
            .buttonStyle(.plain)
        }
        .foregroundStyle(Paper.warning)
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background(Paper.warning.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8)
            .strokeBorder(Paper.warning.opacity(0.35), lineWidth: 1))
        .padding(.bottom, 12)
    }

    /// Los eventos solo salen en Hoy; en las demás listas no hay día que llenar.
    private var eventosDeHoy: [Evento] {
        if case .today = nav.perspective { return agenda.eventos }
        return []
    }

    private var countLabel: String {
        let eventos = eventosDeHoy.count
        // Los eventos no se suman a las tareas abiertas: no son cosas que hacer
        // ni se completan, así que se cuentan aparte o no se cuentan.
        let cola = eventos == 0 ? ""
            : (eventos == 1 ? String(localized: "1 EVENTO") : String(localized: "\(eventos) EVENTOS")) + " · "
        return cola + tareasLabel + estimado
    }

    /// Lo que suman las estimaciones de la lista.
    ///
    /// Va en la cabecera y no en un pie: la pregunta «¿cabe esto en el día?» se
    /// hace **antes** de leer la lista, no después de haberla leído.
    private var estimado: String {
        let minutos = Duracion.total(items)
        guard minutos > 0 else { return "" }
        return " · \(Duracion.etiqueta(minutos).uppercased())"
    }

    /// La suma sola podría dar a entender que el día está medido cuando de diez
    /// tareas solo se midieron tres. Al pasar el cursor se dice cuántas faltan.
    private var ayudaDeLaCuenta: String {
        let minutos = Duracion.total(items)
        guard minutos > 0 else { return "" }
        let sin = Duracion.sinEstimar(items)
        let suma = Duracion.etiqueta(minutos)
        guard sin > 0 else { return String(localized: "\(suma) en lo estimado") }
        return sin == 1 ? String(localized: "\(suma) en lo estimado, 1 tarea sin estimar")
                        : String(localized: "\(suma) en lo estimado, \(sin) tareas sin estimar")
    }

    private var tareasLabel: String {
        let n = items.count
        // El título de esa lista ya dice «Completadas»: repetirlo en el rótulo
        // sobraría, así que ahí solo se cuenta.
        if case .completed = nav.perspective {
            return n == 1 ? String(localized: "1 TAREA") : String(localized: "\(n) TAREAS")
        }
        return n == 1 ? String(localized: "1 ABIERTA") : String(localized: "\(n) ABIERTAS")
    }

    @ViewBuilder private var emptyState: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(emptyTitle)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Paper.inkSoft)
            if let emptyHint {
                Text(emptyHint)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Paper.inkFaint)
            }
            // La bienvenida solo en Hoy: es la lista que se abre al arrancar, y
            // ofrecer los permisos desde una etiqueta o un proyecto sería
            // pedirlos donde no se acaba de ver para qué sirven.
            if case .today = nav.perspective {
                PuestaAPuntoView { permiso in
                    Task {
                        switch permiso {
                        case .avisos: await Avisos.reschedule(store.items)
                        case .calendario: await agenda.load(force: true)
                        }
                    }
                }
                .padding(.top, 18)
            }
        }
    }

    /// Qué se puede hacer desde aquí. En un área ⌘N no añade nada —lo que
    /// agrupa son proyectos—, así que ofrecerlo sería mandar a un sitio donde
    /// no pasa lo que se promete.
    private var emptyHint: String? {
        if case .area = nav.perspective {
            return String(localized: "Arrastra proyectos a esta área en la barra lateral.")
        }
        guard nav.perspective.acceptsNewItems else { return nil }
        return String(localized: "Pulsa ⌘N para añadir una tarea.")
    }

    /// «Mañana», «Sábado» dentro de la semana, y fecha con mes más allá.
    private func dayLabel(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInTomorrow(day) { return String(localized: "Mañana") }
        let days = calendar.dateComponents([.day],
                                           from: calendar.startOfDay(for: .now),
                                           to: day).day ?? 0
        if days <= 6 { return day.formatted(.dateTime.weekday(.wide)) }
        return day.formatted(.dateTime.weekday(.abbreviated).day().month(.wide))
    }

    private var emptyTitle: String {
        switch nav.perspective {
        case .inbox: String(localized: "La bandeja está vacía.")
        case .today: String(localized: "Nada para hoy.")
        case .upcoming: String(localized: "Nada planificado más adelante.")
        case .anytime: String(localized: "Nada que hacer ahora mismo.")
        case .someday: String(localized: "Nada aparcado para algún día.")
        case .completed: String(localized: "Todavía no has completado nada.")
        case .project: String(localized: "Este proyecto no tiene tareas.")
        case .area: String(localized: "Los proyectos de esta área no tienen nada pendiente.")
        case .tag: String(localized: "Nada lleva esta etiqueta.")
        case .papelera: String(localized: "La papelera está vacía.")
        }
    }

    // MARK: - Añadir tarea

    /// Invitación a enseñar el calendario, solo mientras no se haya decidido.
    /// Si se dijo que no, no se vuelve a preguntar desde aquí: hay un comando en
    /// el menú para cuando se cambie de idea.
    @ViewBuilder private var invitacionAlCalendario: some View {
        // Con la lista vacía manda la tarjeta de bienvenida, que ya ofrece el
        // calendario con su motivo: dos sitios pidiendo lo mismo a la vez se
        // leen como un error.
        if case .today = nav.perspective, agenda.eventos.isEmpty,
           !items.isEmpty, agenda.permiso == .notDetermined {
            Button {
                Task {
                    await agenda.requestAccess()
                    await agenda.load(force: true)
                }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "calendar")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text("MOSTRAR LOS EVENTOS DEL CALENDARIO")
                        .font(.rubric).tracking(1.3)
                }
                .foregroundStyle(Paper.inkFaint)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.bottom, 10)
        }
    }

    @ViewBuilder private var addButton: some View {
        addButtonLabel
            // Soltar aquí manda la tarea al final de la lista.
            .dropDestination(for: String.self) { payload, _ in
                let arrastradas = payload
                    .compactMap(UUID.init(uuidString:))
                    .compactMap { id in store.items.first { $0.id == id } }
                for dragged in arrastradas {
                    store.place(dragged, before: nil, in: nav.perspective)
                }
                return !arrastradas.isEmpty
            } isTargeted: { isEndDropTarget = $0 }
            .overlay(alignment: .top) {
                if isEndDropTarget {
                    Rectangle().fill(Paper.accent).frame(height: 2)
                }
            }
    }

    @ViewBuilder private var addButtonLabel: some View {
        Button { nav.startNewItem() } label: {
            HStack(spacing: 10) {
                Text(verbatim: "\u{FF0B}").font(.system(size: 12))
                Text("Añadir").font(.system(size: 13.5, weight: .medium))
            }
            .foregroundStyle(Paper.inkFaint)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, 4)
    }

    @ViewBuilder private var draftRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 13) {
            Circle()
                .strokeBorder(Paper.accent.opacity(0.8), style: StrokeStyle(lineWidth: 1.6, dash: [2.5, 2.5]))
                .frame(width: 16, height: 16)
                .offset(y: 2)
            TextField("Nueva tarea", text: $draftTitle)
                .textFieldStyle(.plain)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(Paper.ink)
                .focused($draftFocused)
                .onSubmit { commitDraft(keepOpen: true) }
                .onExitCommand { draftTitle = ""; nav.isAddingItem = false }
        }
        .padding(.vertical, 9)
        .onAppear { draftFocused = true }
    }

    private func commitDraft(keepOpen: Bool = false) {
        // Con varias líneas hay dos lecturas razonables —varias tareas, o una
        // con pasos— y ninguna es obviamente la buena, así que se pregunta en
        // vez de decidir por el usuario.
        if Store.titles(from: draftTitle).count > 1 {
            pegado = draftTitle
            draftTitle = ""
            return
        }
        let created = store.addItems(from: draftTitle, in: nav.perspective)
        draftTitle = ""
        if keepOpen && !created.isEmpty {
            draftFocused = true
        } else {
            nav.isAddingItem = false
        }
    }

    @ViewBuilder private func eleccionDePegado(_ texto: String) -> some View {
        let titulos = Store.titles(from: texto)
        VStack(alignment: .leading, spacing: 9) {
            Text("HAS PEGADO \(titulos.count) LÍNEAS").rubricStyle()
            Text(titulos.first ?? "")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(Paper.ink)
                .lineLimit(1)
            HStack(spacing: 8) {
                botonDeEleccion("\(titulos.count) tareas", destacado: true) {
                    store.addItems(from: texto, in: nav.perspective)
                    cerrarEleccion()
                }
                botonDeEleccion("Una tarea con \(titulos.count - 1) pasos") {
                    store.addItemWithChecklist(from: texto, in: nav.perspective)
                    cerrarEleccion()
                }
                Button("Cancelar") { cerrarEleccion() }
                    .buttonStyle(.plain)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Paper.inkFaint)
            }
        }
        .padding(.vertical, 10)
    }

    private func botonDeEleccion(_ titulo: LocalizedStringKey,
                                 destacado: Bool = false,
                                 accion: @escaping () -> Void) -> some View {
        Button(action: accion) {
            Text(titulo)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(destacado ? Paper.onAccent : Paper.ink)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(destacado ? AnyShapeStyle(Paper.accent)
                                      : AnyShapeStyle(Paper.ink.opacity(0.07)),
                            in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(destacado ? .clear : Paper.hairline))
        }
        .buttonStyle(.plain)
    }

    private func cerrarEleccion() {
        pegado = nil
        nav.isAddingItem = false
    }
}

/// Cabecera de un día en «Próximamente». Además de rotular, recibe: soltar
/// encima manda la tarea a ese día, la primera. Sin ella, cambiar de día
/// arrastrando obligaría a acertar sobre una fila concreta, y al primer día de
/// la lista no se llegaría nunca por arriba.
/// «Esta noche», al final de Hoy: lo de después, sin hora fija.
private struct CabeceraDeLaNoche: View {
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "moon.stars")
                .font(.system(size: 10.5, weight: .medium))
            Text("ESTA NOCHE").rubricStyle()
        }
        .foregroundStyle(Paper.inkSoft)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 22)
        .padding(.bottom, 6)
    }
}

private struct DayHeader: View {
    @Environment(Store.self) private var store
    let label: String
    let items: [Item]
    @State private var isTargeted = false

    var body: some View {
        Text(label.uppercased())
            .rubricStyle()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 18)
            .padding(.bottom, 6)
            .contentShape(Rectangle())
            .dropDestination(for: String.self) { payload, _ in
                guard let primera = items.first else { return false }
                let arrastradas = payload
                    .compactMap(UUID.init(uuidString:))
                    .compactMap { id in store.items.first { $0.id == id } }
                    .filter { $0.id != primera.id }
                for dragged in arrastradas {
                    store.place(dragged, before: primera, in: .upcoming)
                }
                return !arrastradas.isEmpty
            } isTargeted: { isTargeted = $0 }
            // La línea va abajo: lo que se suelta cae entre el rótulo y la
            // primera tarea del día, no encima del rótulo.
            .overlay(alignment: .bottom) {
                if isTargeted {
                    Rectangle().fill(Paper.accent).frame(height: 2)
                }
            }
    }
}

/// Emoji del proyecto o del área en la cabecera; al pulsarlo se abre un panel
/// para elegirlo.
///
/// Paleta curada y no el teclado entero del sistema: entre unas decenas se
/// escoge de un vistazo, entre miles no. Eran veinte y se quedaban cortos, así
/// que son cuarenta **por temas, una fila cada uno**, que es lo que hace que
/// cuarenta se sigan leyendo de un vistazo. Y para lo que no esté, «Otro».
private struct IconoEditable: View {
    let icon: String
    let alElegir: (String) -> Void
    @State private var showingPicker = false
    @State private var otro = ""

    var body: some View {
        Button { showingPicker.toggle() } label: {
            if icon.isEmpty {
                Image(systemName: "circle.dotted")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(Paper.inkFaint)
            } else {
                Text(icon).font(.system(size: 23))
            }
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showingPicker, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(30)), count: 8),
                          spacing: 6) {
                    ForEach(Iconos.paleta, id: \.self) { emoji in
                        Button {
                            alElegir(emoji)
                            showingPicker = false
                        } label: {
                            Text(emoji)
                                .font(.system(size: 17))
                                .frame(width: 30, height: 30)
                                .background(icon == emoji ? Paper.accent.opacity(0.16) : .clear,
                                            in: RoundedRectangle(cornerRadius: 6))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                HStack(spacing: 8) {
                    // Cualquier otro: se escribe o se pega, o se abre el
                    // teclado de emojis del sistema con ⌃⌘Espacio.
                    TextField("Otro (⌃⌘Espacio)", text: $otro)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12))
                        .frame(width: 150)
                        .onChange(of: otro) {
                            guard let elegido = Iconos.emoji(en: otro) else { return }
                            alElegir(elegido)
                            otro = ""
                            showingPicker = false
                        }
                    Spacer(minLength: 0)
                    if !icon.isEmpty {
                        Button("Quitar emoji") {
                            alElegir("")
                            showingPicker = false
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundStyle(Paper.inkSoft)
                    }
                }
            }
            .padding(12)
        }
    }
}

/// Título editable en la cabecera de un proyecto o de un área.
private struct TituloEditable: View {
    let id: UUID
    let nombre: String
    let alCambiar: (String) -> Void
    @State private var texto = ""

    var body: some View {
        TextField("Sin título", text: $texto)
            .textFieldStyle(.plain)
            .font(.display(30))
            .tracking(-0.6)
            .foregroundStyle(Paper.ink)
            .fixedSize(horizontal: false, vertical: true)
            .onAppear { texto = nombre }
            // Al cambiar de proyecto o de área hay que recargar el campo: si no,
            // el texto del anterior se escribiría encima del nuevo.
            .onChange(of: id) { texto = nombre }
            .onChange(of: texto) { alCambiar(texto) }
    }
}

/// Un evento del calendario dentro de Hoy.
///
/// Se lee, no se toca: sin casilla, sin arrastre y sin editor. La casilla es la
/// promesa de que algo se puede completar, y un evento no se completa — se pasa.
/// La franja de color es la del calendario del que viene, que es como se
/// distinguen de un vistazo el trabajo y lo demás.
private struct EventoRow: View {
    let evento: Evento

    private var color: Color {
        guard let c = evento.color else { return Paper.inkFaint }
        return Color(.sRGB, red: c.red, green: c.green, blue: c.blue)
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 13) {
            // Ocupa la columna de la casilla, para que los títulos se alineen.
            RoundedRectangle(cornerRadius: 1.5)
                .fill(color)
                .frame(width: 3, height: 15)
                .frame(width: 16)
                .offset(y: 2)
            Text(evento.title)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(Paper.inkSoft)
                .lineLimit(1)
            Spacer(minLength: 12)
            Text(evento.timeLabel)
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(Paper.inkFaint)
        }
        .padding(.vertical, 9)
        // Lo que ya pasó se apaga: sigue siendo parte del día, pero ya no pide
        // nada.
        .opacity(evento.hasPassed() ? 0.45 : 1)
        .help("\(evento.calendarName) · \(evento.timeLabel)")
    }
}
