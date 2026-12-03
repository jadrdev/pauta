import SwiftUI
import PautaCore

/// Panel que flota sobre la página: Liquid Glass en macOS 26+, papel con
/// filete en versiones anteriores.
struct FloatingPanel: ViewModifier {
    var radius: CGFloat = 13

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular, in: .rect(cornerRadius: radius))
        } else {
            content
                .background(Paper.bgSide, in: RoundedRectangle(cornerRadius: radius))
                .overlay(
                    RoundedRectangle(cornerRadius: radius)
                        .strokeBorder(Paper.hairline, lineWidth: 1)
                )
        }
    }
}

extension View {
    func floatingPanel(radius: CGFloat = 13) -> some View {
        modifier(FloatingPanel(radius: radius))
    }
}

/// Casilla circular de trazo fino. Al completarse se rellena de terracota.
struct Checkbox: View {
    let isCompleted: Bool
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(isCompleted ? Paper.accent : .clear)
                Circle()
                    .strokeBorder(isCompleted ? Paper.accent
                                  : (hovering ? Paper.accent.opacity(0.7) : Paper.inkFaint.opacity(0.65)),
                                  lineWidth: 1.6)
                if isCompleted {
                    Image(systemName: "checkmark")
                        .font(.system(size: 9, weight: .black))
                        .foregroundStyle(Paper.onAccent)
                }
            }
            .frame(width: 16, height: 16)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

struct ItemRowView: View {
    @Environment(Store.self) private var store
    @Environment(Navigation.self) private var nav
    let item: Item
    /// Va colgando de la cabecera de su proyecto, en Hoy.
    ///
    /// Dentro del grupo la pastilla del proyecto sobra: lo dice el título que
    /// tiene encima. Es la misma regla que ya siguen las etiquetas y la lista de
    /// un proyecto — no se repite en cada fila lo que la lista ya dice arriba.
    var enGrupo = false
    /// El evento del calendario que es esta misma tarea, en Hoy. La fila la
    /// enseña una vez, con el horario del evento: dos filas para la misma
    /// cosa se leían como dos compromisos.
    var evento: Evento?
    /// La misma tarea dibujada como ficha, en el panel de la derecha que sale
    /// con la ventana ancha: siempre abierta, sin arrastrar ni menú.
    var enPanel = false

    /// Si la lista tiene la ficha al lado. Entonces la fila elegida se marca
    /// y no se despliega: abrirla en los dos sitios sería editarla dos veces.
    @Environment(\.fichaAlLado) private var fichaAlLado

    @State private var title = ""
    @State private var notes = ""
    @State private var hovering = false
    @State private var isDropTarget = false
    @State private var eligiendoFecha = false
    @State private var eligiendoLimite = false
    @State private var eligiendoFin = false
    @State private var pasoNuevo = ""
    @State private var poniendoEtiqueta = false
    @State private var eligiendoHora = false
    /// Los mismos selectores, pedidos desde el clic derecho: cuelgan de la
    /// fila y no del menú de la ficha, que con la fila cerrada no existe.
    @State private var fechaDesdeMenu = false
    @State private var horaDesdeMenu = false
    @State private var isAdjuntando = false
    /// Eliminar una repetitiva: ¿toda la serie o solo esta vez?
    @State private var preguntandoSerie = false
    @FocusState private var titleFocused: Bool

    private var isSelected: Bool { nav.selectedItemID == item.id }
    /// Si el editor se enseña aquí: siempre en la ficha, y en la fila solo
    /// cuando no hay ficha al lado.
    private var abiertaAqui: Bool { enPanel || (isSelected && !fichaAlLado) }

    var body: some View {
        if enPanel { ficha } else { fila }
    }

    /// La ficha del panel: el mismo contenido que la fila abierta, sin lo que
    /// en una ficha no significa nada —arrastrarla, soltar otra tarea delante—.
    /// Soltar ficheros sí: es adjuntárselos.
    private var ficha: some View {
        contenido
            .padding(.horizontal, 22)
            .padding(.vertical, 18)
            .dropDestination(for: URL.self) { urls, _ in adjuntar(urls) }
            .onAppear { hydrate() }
            .onChange(of: title) { commitText() }
            .onChange(of: notes) { commitText() }
    }

    private var contenido: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 13) {
                Checkbox(isCompleted: item.isCompleted) {
                    store.toggleComplete(item)
                    if isSelected { nav.selectedItemID = nil }
                }
                .offset(y: 2)

                if abiertaAqui {
                    TextField("Título", text: $title)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(Paper.ink)
                        .focused($titleFocused)
                        .onSubmit { nav.selectedItemID = nil }
                } else {
                    Text(item.title.isEmpty ? String(localized: "Sin título") : item.title)
                        .font(.system(size: 13.5, weight: .medium))
                        .strikethrough(item.isCompleted, color: Paper.inkFaint)
                        .foregroundStyle(item.isCompleted ? Paper.inkFaint : Paper.ink)
                    Spacer(minLength: 12)
                    badges
                }
            }

            if abiertaAqui { editor }
        }
    }

    private var fila: some View {
        contenido
        .padding(.vertical, 9)
        .padding(.horizontal, abiertaAqui ? 14 : 0)
        .padding(.vertical, abiertaAqui ? 5 : 0)
        .modifier(SelectedPanel(isSelected: abiertaAqui))
        .padding(.horizontal, abiertaAqui ? -14 : 0)
        // Con la ficha al lado, la elegida se marca: hay que ver de cuál es
        // la ficha sin leerse el título dos veces.
        .background {
            if isSelected && !abiertaAqui {
                RoundedRectangle(cornerRadius: 7)
                    .fill(Paper.accent.opacity(0.13))
                    .padding(.horizontal, -10)
            }
        }
        .contentShape(Rectangle())
        // Se arrastra el identificador, no la tarea entera: quien recibe la
        // busca en el almacén, que es la única fuente de verdad.
        .draggable(cargaDeArrastre())
        // Soltar sobre una fila: una tarea se coloca justo antes de ella, y
        // ficheros del Finder se le adjuntan. Un solo destino que mira qué le
        // llega, porque dos en la misma fila no conviven: SwiftUI atiende uno.
        .dropDestination(for: Soltado.self) { payload, _ in
            let ficheros = payload.compactMap { if case .fichero(let url) = $0 { url } else { nil } }
            if !ficheros.isEmpty { return adjuntar(ficheros) }
            let arrastradas = payload
                .compactMap { if case .tarea(let id) = $0 { id } else { nil } }
                .compactMap(UUID.init(uuidString:))
                .compactMap { id in store.items.first { $0.id == id } }
                .filter { $0.id != item.id }
            for dragged in arrastradas {
                // En Hoy la fila de destino dice también el proyecto cuando está
                // dentro de un bloque, y el almacén es quien sabe qué hacer con
                // eso. Fuera de Hoy no hay bloques y el gesto es el de siempre.
                if case .today = nav.perspective {
                    store.soltar(dragged, sobre: item, enBloque: enGrupo)
                } else {
                    store.place(dragged, before: item, in: nav.perspective)
                }
            }
            return !arrastradas.isEmpty
        } isTargeted: { encima in
            // Qué se trae se mira en el portapapeles del arrastre: la línea de
            // inserción dice «va aquí delante», y para un fichero sería
            // mentira —no se coloca, se adjunta—.
            let sonFicheros = encima && NSPasteboard(name: .drag).types?.contains(.fileURL) == true
            isAdjuntando = sonFicheros
            isDropTarget = encima && !sonFicheros
        }
        // Línea de inserción: hace falta ver dónde va a caer, no solo que cae.
        .overlay(alignment: .top) {
            if isDropTarget {
                Rectangle().fill(Paper.accent).frame(height: 2)
            }
        }
        // Y para ficheros, la fila entera marcada con un clip: es a ella a
        // quien se adjuntan.
        .overlay {
            if isAdjuntando {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Paper.accent, lineWidth: 1.5)
                    .background(Paper.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(alignment: .trailing) {
                        Image(systemName: "paperclip")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Paper.accentInk)
                            .padding(.trailing, 10)
                    }
                    .padding(.horizontal, -6)
                    .allowsHitTesting(false)
            }
        }
        .onHover { hovering = $0 }
        .onTapGesture { select() }
        // El estado de edición se rellena desde el item en cuanto la fila se
        // abre, venga la selección de un clic o de cualquier otro sitio.
        .onAppear { if abiertaAqui { hydrate() } }
        .onChange(of: abiertaAqui) { _, abierta in if abierta { hydrate() } }
        .onChange(of: title) { guard abiertaAqui else { return }; commitText() }
        .onChange(of: notes) { guard abiertaAqui else { return }; commitText() }
        .contextMenu {
            // Primero lo que más se hace. Hasta ahora completar solo se podía
            // por el círculo, que mide dieciséis puntos: la acción más
            // frecuente de la app era también la que más puntería pedía.
            Button(item.isCompleted ? "Descompletar" : "Completar") {
                store.toggleComplete(item)
            }
            Divider()
            Button("Programar para hoy") { store.schedule(item, to: .now) }
            Button("Para mañana") {
                store.schedule(item, to: Calendar.current.date(byAdding: .day,
                                                               value: 1, to: .now))
            }
            // Cualquier otro día y la hora, sin tener que abrir la fila: el
            // menú solo llegaba a mañana, y para el jueves había que desplegar.
            Button("Otra fecha…") { fechaDesdeMenu = true }
            // La mitad de la noche de Hoy: solo para lo que no tiene hora, que
            // la hora ya dice cuándo.
            if !item.isCompleted, item.timeOfDay == nil {
                if item.esDeNoche() {
                    Button("Pasar al día") { store.ponerEstaNoche(item, false) }
                } else {
                    Button("Esta noche") { store.ponerEstaNoche(item, true) }
                }
            }
            Menu("Hora") {
                ForEach([8 * 60, 9 * 60, 12 * 60, 15 * 60, 18 * 60, 21 * 60], id: \.self) { m in
                    Button(Self.hora(m)) {
                        store.setTime(item, to: m,
                                      margenInicial: Ajustes.shared.margenPorDefecto)
                    }
                }
                Button("Otra hora…") { horaDesdeMenu = true }
                if item.timeOfDay != nil {
                    Divider()
                    Button("Sin hora") { store.setTime(item, to: nil) }
                }
            }
            // Aplazar también desde la lista: el aviso es la puerta principal,
            // pero «ahora no puedo» se piensa igual mirando la lista.
            Button("Aplazar \(Avisos.minutosAplazados) min") {
                store.snooze(item, minutes: Avisos.minutosAplazados)
            }
            Button("Aparcar en Algún día") { store.park(item) }
            Button("Quitar fecha") { store.schedule(item, to: nil) }
            Divider()
            // Mover de proyecto obligaba a desplegar la fila entera, y es lo
            // que se hace al vaciar la bandeja: una tarea tras otra.
            Menu("Mover a") {
                Button("Bandeja") { move(to: nil) }
                if !store.projects.isEmpty { Divider() }
                ForEach(store.projects) { project in
                    Button(project.name.isEmpty ? String(localized: "Sin título") : project.name) {
                        move(to: project.id)
                    }
                }
            }
            Divider()
            Button("Eliminar", role: .destructive) { eliminar() }
        }
        .confirmationDialog("«\(item.title)» se repite", isPresented: $preguntandoSerie,
                            titleVisibility: .visible) {
            Button("Solo esta vez") {
                soltarSeleccion()
                store.quitarSoloEsta(item)
            }
            Button("Toda la serie", role: .destructive) {
                soltarSeleccion()
                store.delete(item)
            }
        } message: {
            Text(store.queHaceSoloEsta(item))
        }
        .popover(isPresented: $fechaDesdeMenu, arrowEdge: .bottom) {
            SelectorDeFecha(inicial: item.when ?? Date()) { fecha in
                store.schedule(item, to: fecha)
                fechaDesdeMenu = false
            }
        }
        .popover(isPresented: $horaDesdeMenu, arrowEdge: .bottom) {
            SelectorDeHora(inicial: item.timeOfDay ?? 9 * 60) { minutos in
                store.setTime(item, to: minutos,
                              margenInicial: Ajustes.shared.margenPorDefecto)
                horaDesdeMenu = false
            }
        }
    }

    /// Las etiquetas que la tarea lleva y no se dan por sabidas en esta lista.
    private var etiquetasVisibles: [String] {
        if case .tag(let actual) = nav.perspective {
            return item.tags.filter { $0.caseInsensitiveCompare(actual) != .orderedSame }
        }
        return item.tags
    }

    @ViewBuilder private var etiquetas: some View {
        HStack(spacing: 6) {
            ForEach(item.tags, id: \.self) { tag in
                EtiquetaChip(nombre: tag) { store.removeTag(item, tag) }
            }
            Menu {
                // Las que ya existen primero: reutilizar una etiqueta vale más
                // que inventarse otra parecida.
                ForEach(store.allTags.filter { !item.hasTag($0) }, id: \.self) { tag in
                    Button(tag) { store.addTag(item, tag) }
                }
                if !store.allTags.filter({ !item.hasTag($0) }).isEmpty { Divider() }
                Button("Nueva etiqueta…") { poniendoEtiqueta = true }
            } label: {
                Text(item.tags.isEmpty ? "+ ETIQUETA" : "+").rubricStyle()
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .tint(Paper.inkSoft)
            .popover(isPresented: $poniendoEtiqueta, arrowEdge: .bottom) {
                CampoEmergente(titulo: "Nueva etiqueta", accion: "Poner") { nombre in
                    store.addTag(item, nombre)
                    poniendoEtiqueta = false
                }
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: - Adjuntos

    /// Los ficheros de la tarea y el botón para poner más. Soltarlos desde el
    /// Finder se atiende en la fila entera, abierta o no.
    @ViewBuilder private var adjuntos: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(item.adjuntosVigentes()) { adjunto in
                AdjuntoRow(adjunto: adjunto, url: store.url(de: adjunto)) {
                    store.quitarAdjunto(adjunto, de: item)
                }
            }
            HStack(spacing: 10) {
                Button { elegirFicheros() } label: {
                    Text("+ ADJUNTAR").rubricStyle()
                }
                .buttonStyle(.plain)
                // En una hecha, cuánto les queda: que se vayan sin avisar
                // sería perder algo sin haberlo decidido.
                if let aviso = item.adjuntosSeVan() {
                    Text(aviso.uppercased()).rubricStyle(Paper.warning)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.vertical, 2)
    }

    private func elegirFicheros() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = String(localized: "Adjuntar")
        panel.message = String(localized: "Se copian a la carpeta de Pauta y viajan con la tarea.")
        guard panel.runModal() == .OK else { return }
        adjuntar(panel.urls)
    }

    @discardableResult
    private func adjuntar(_ urls: [URL]) -> Bool {
        var alguno = false
        for url in urls where url.isFileURL {
            if (try? store.adjuntar(url, a: item)) != nil { alguno = true }
        }
        return alguno
    }

    /// Indicadores a la derecha: notas, proyecto y fecha, en texto tenue.
    @ViewBuilder private var badges: some View {
        HStack(spacing: 12) {
            // Lo que se planificó para un día que ya pasó sigue en Hoy, pero
            // tiene que decir desde cuándo: sin esto, algo de hace tres días se
            // lee igual que algo de esta mañana.
            if item.daysLate > 0, let when = item.when {
                HStack(spacing: 3) {
                    Image(systemName: "clock.arrow.circlepath").font(.system(size: 9))
                    Text(when.formatted(.dateTime.day().month(.abbreviated)))
                        .font(.system(size: 11, weight: .medium))
                }
                .foregroundStyle(Paper.inkSoft)
                .help("Planificada para el \(when.formatted(.dateTime.day().month(.wide)))")
            }
            if let evento, !item.isCompleted {
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(evento.color.map { Color(.sRGB, red: $0.red, green: $0.green,
                                                       blue: $0.blue) } ?? Paper.inkFaint)
                        .frame(width: 3, height: 11)
                    Text(evento.timeLabel)
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    if let margen = item.warnLabel {
                        Image(systemName: "bell.badge")
                            .font(.system(size: 9))
                            .help("Aviso \(margen)")
                    }
                }
                .foregroundStyle(Paper.inkSoft)
                .help("También en tu calendario: «\(evento.title)» · \(evento.calendarName)")
            } else if let hora = item.timeLabel, !item.isCompleted {
                HStack(spacing: 3) {
                    Text(hora)
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    // El margen tiene que verse: si no, el aviso llegaría antes
                    // de la hora escrita y parecería que la hora está mal.
                    if let margen = item.warnLabel {
                        Image(systemName: "bell.badge")
                            .font(.system(size: 9))
                            .help("Aviso \(margen)")
                    }
                }
                .foregroundStyle(Paper.inkSoft)
            } else if item.esDeNoche() {
                // En la columna de la hora, porque es su sitio en el reloj de
                // Hoy: no una hora, pero sí un «después».
                HStack(spacing: 3) {
                    Image(systemName: "moon").font(.system(size: 9.5, weight: .semibold))
                    Text("noche").font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(Paper.inkSoft)
                .help("Esta noche, a partir de las \(Self.hora(Ajustes.shared.horaDeLaNoche))")
            }
            // Un aplazamiento que no se ve es estado invisible: la tarea estaría
            // callada hasta las y cuarto sin que nada lo dijera.
            if let hasta = item.snoozeLabel(), !item.isCompleted {
                HStack(spacing: 3) {
                    Image(systemName: "moon.zzz.fill").font(.system(size: 9))
                    Text(hasta)
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                }
                .foregroundStyle(Paper.inkFaint)
                .help("Aplazada hasta las \(hasta)")
            }
            if let deadline = item.deadline, !item.isCompleted {
                HStack(spacing: 3) {
                    Image(systemName: item.isOverdue ? "exclamationmark.triangle.fill" : "flag.fill")
                        .font(.system(size: 8.5))
                    Text(deadline.formatted(.dateTime.day().month(.abbreviated)))
                        .font(.system(size: 11, weight: .medium))
                }
                .foregroundStyle(item.deadlineIsDue ? Paper.warning : Paper.inkFaint)
            }
            if let minutos = item.estimate, !item.isCompleted {
                HStack(spacing: 3) {
                    Image(systemName: "timer").font(.system(size: 9))
                    Text(Duracion.etiqueta(minutos))
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                }
                .foregroundStyle(Paper.inkFaint)
            }
            // Lo que no tiene fecha no se mueve solo: sin esta marca, una tarea
            // puede llevar cinco semanas ahí sin que nada lo diga.
            if let parada = item.staleLabel() {
                HStack(spacing: 3) {
                    Image(systemName: "hourglass.bottomhalf.filled").font(.system(size: 9))
                    Text(parada)
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                }
                .foregroundStyle(Paper.inkFaint)
                .help("Apuntada hace \(item.staleLabel(largo: true) ?? parada) y todavía sin fecha")
            }
            if item.recurrence != nil {
                Image(systemName: "repeat")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Paper.inkFaint)
            }
            if !item.notes.isEmpty {
                Image(systemName: "text.alignleft")
                    .font(.system(size: 9))
                    .foregroundStyle(Paper.inkFaint)
            }
            if !item.adjuntosVigentes().isEmpty {
                HStack(spacing: 2) {
                    Image(systemName: "paperclip").font(.system(size: 9, weight: .semibold))
                    Text("\(item.adjuntosVigentes().count)")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                }
                .foregroundStyle(Paper.inkFaint)
            }
            if !item.checklist.isEmpty {
                HStack(spacing: 3) {
                    Image(systemName: "checklist").font(.system(size: 9))
                    Text("\(item.checklistDone)/\(item.checklist.count)")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                }
                // En verde solo cuando está entera: si no, es una cuenta más.
                .foregroundStyle(item.checklistDone == item.checklist.count
                                 ? Paper.accentInk : Paper.inkFaint)
            }
            // Las etiquetas de la lista que estás mirando no se repiten en cada
            // fila: ahí ya se sabe que todas la llevan.
            if !etiquetasVisibles.isEmpty {
                HStack(spacing: 3) {
                    Image(systemName: "tag").font(.system(size: 9))
                    Text(etiquetasVisibles.joined(separator: ", "))
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                }
                .foregroundStyle(Paper.inkFaint)
            }
            // Distintivo de proyecto: con el emoji del proyecto, si lo tiene, y
            // sobre una pastilla tenue. Sin ella, en una ventana ancha el nombre
            // queda tan lejos del título que cuesta asociarlos — y con dos tareas
            // que se llaman igual es lo único que las distingue.
            if let projectID = item.projectID,
               let project = store.project(projectID),
               !enGrupo, !isProjectPerspective(projectID) {
                HStack(spacing: 4) {
                    if !project.icon.isEmpty {
                        Text(project.icon).font(.system(size: 10))
                    }
                    Text(project.name.isEmpty ? String(localized: "Sin título") : project.name)
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                }
                .foregroundStyle(Paper.inkSoft)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(
                    Capsule().fill(Paper.ink.opacity(0.07))
                )
                .overlay(Capsule().strokeBorder(Paper.hairline, lineWidth: 1))
            }
            // En Próximamente la lista ya va agrupada por día, así que repetir la
            // fecha en cada fila solo añade ruido.
            if let when = item.when, !item.isToday, !item.isCompleted, !isGroupedByDay {
                Text(when.formatted(.dateTime.day().month(.abbreviated)))
                    .font(.system(size: 11.5))
                    .foregroundStyle(Paper.inkFaint)
            }
        }
    }

    private var isGroupedByDay: Bool {
        if case .upcoming = nav.perspective { return true }
        return false
    }

    private func isProjectPerspective(_ id: UUID) -> Bool {
        if case .project(let current) = nav.perspective { return current == id }
        return false
    }

    // MARK: - Editor desplegado

    @ViewBuilder private var editor: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("Notas", text: $notes, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .foregroundStyle(Paper.inkSoft)
                .lineLimit(1...6)

            if !item.checklist.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(item.checklist) { paso in
                        PasoRow(paso: paso,
                                alMarcar: { store.toggleStep(item, paso.id) },
                                alCambiar: { store.renameStep(item, paso.id, to: $0) },
                                alBorrar: { store.deleteStep(item, paso.id) })
                    }
                }
            }

            // El campo de paso nuevo está siempre mientras la fila esté abierta:
            // es lo que hace descubrible que una tarea puede ser una lista.
            HStack(spacing: 9) {
                Image(systemName: "plus")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Paper.inkFaint)
                    .frame(width: 14)
                TextField("Añadir paso", text: $pasoNuevo)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Paper.ink)
                    .onSubmit {
                        store.addStep(to: item, title: pasoNuevo)
                        pasoNuevo = ""
                    }
            }

            etiquetas

            adjuntos

            controles
        }
        .padding(.leading, 29)
        .padding(.top, 11)
    }

    /// En la fila, todos en una tira; en la ficha de al lado no caben a lo
    /// ancho, y van uno debajo de otro con lo que son delante.
    @ViewBuilder private var controles: some View {
        if enPanel {
            VStack(alignment: .leading, spacing: 11) {
                filaDeControl("Cuándo") { menuCuando }
                filaDeControl("Límite") { menuLimite }
                filaDeControl("Duración") { menuDuracion }
                filaDeControl("Repetición") { menuRepeticion }
                filaDeControl("Proyecto") { menuProyecto }
                HStack {
                    Spacer()
                    botonEliminar
                }
                .padding(.top, 4)
            }
        } else {
            HStack(spacing: 18) {
                menuCuando
                menuLimite
                menuDuracion
                menuRepeticion
                menuProyecto
                Spacer()
                botonEliminar
            }
        }
    }

    private func filaDeControl(_ nombre: LocalizedStringResource, @ViewBuilder _ control: () -> some View) -> some View {
        HStack(spacing: 12) {
            Text(String(localized: nombre).uppercased()).rubricStyle(Paper.inkFaint)
                .frame(width: 92, alignment: .leading)
            control()
            Spacer(minLength: 0)
        }
    }

    private var menuCuando: some View {
        Menu {
            Button("Hoy") { store.schedule(item, to: .now) }
            Button("Mañana") {
                store.schedule(item, to: Calendar.current.date(byAdding: .day, value: 1, to: .now))
            }
            Button("Próxima semana") {
                store.schedule(item, to: Calendar.current.date(byAdding: .day, value: 7, to: .now))
            }
            Button("Otra fecha…") { eligiendoFecha = true }
            Divider()
            // La hora cuelga de la fecha y no es un control aparte:
            // una hora sin día no significa nada, y la fila de
            // controles ya iba llena.
            Menu("Hora") {
                ForEach([8 * 60, 9 * 60, 12 * 60, 15 * 60, 18 * 60, 21 * 60], id: \.self) { m in
                    Button(Self.hora(m)) {
                        store.setTime(item, to: m,
                                      margenInicial: Ajustes.shared.margenPorDefecto)
                    }
                }
                Button("Otra hora…") { eligiendoHora = true }
                if item.timeOfDay != nil {
                    Divider()
                    // El margen cuelga de la hora porque sin hora no
                    // cuenta desde ninguna parte.
                    Menu("Avisar antes") {
                        ForEach([5, 10, 15, 30, 60], id: \.self) { m in
                            Button(m % 60 == 0 ? "\(m / 60) h antes" : "\(m) min antes") {
                                store.setWarnBefore(item, to: m)
                            }
                        }
                        if item.warnBefore != nil {
                            Divider()
                            Button("A la hora") { store.setWarnBefore(item, to: nil) }
                        }
                    }
                    Button("Sin hora") { store.setTime(item, to: nil) }
                }
            }
            Divider()
            Button("Algún día") { store.park(item) }
            Button("Sin fecha") { store.schedule(item, to: nil) }
        } label: {
            Text(whenLabel.uppercased()).rubricStyle(Paper.accentInk)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        // Sin esto no había forma de programar nada más allá de la
        // semana que viene: los atajos cubren lo frecuente, no todo.
        .popover(isPresented: $eligiendoFecha, arrowEdge: .bottom) {
            SelectorDeFecha(inicial: item.when ?? Date()) { fecha in
                store.schedule(item, to: fecha)
                eligiendoFecha = false
            }
        }
        .popover(isPresented: $eligiendoHora, arrowEdge: .bottom) {
            SelectorDeHora(inicial: item.timeOfDay ?? 9 * 60) { minutos in
                store.setTime(item, to: minutos,
                              margenInicial: Ajustes.shared.margenPorDefecto)
                eligiendoHora = false
            }
        }
    }

    private var menuLimite: some View {
        Menu {
            Button("Sin fecha límite") { store.setDeadline(item, to: nil) }
            Divider()
            Button("Hoy") { store.setDeadline(item, to: .now) }
            Button("Mañana") {
                store.setDeadline(item, to: Calendar.current.date(byAdding: .day, value: 1, to: .now))
            }
            Button("En una semana") {
                store.setDeadline(item, to: Calendar.current.date(byAdding: .day, value: 7, to: .now))
            }
            Button("Otra fecha…") { eligiendoLimite = true }
        } label: {
            Text(limiteLabel.uppercased()).rubricStyle()
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        // En rojo solo cuando ya aprieta: si todas las fechas límite
        // gritaran, ninguna diría nada.
        .tint(item.deadlineIsDue ? Paper.warning : Paper.inkSoft)
        .popover(isPresented: $eligiendoLimite, arrowEdge: .bottom) {
            SelectorDeFecha(inicial: item.deadline ?? Date()) { fecha in
                store.setDeadline(item, to: fecha)
                eligiendoLimite = false
            }
        }
    }

    private var menuDuracion: some View {
        // La duración se dice con un icono cuando no está puesta y con la
        // cifra cuando sí. Un rótulo «SIN ESTIMAR» en cada fila pesaría
        // más que el dato que falta, y la tira ya iba llena.
        Menu {
            ForEach([5, 15, 30, 45, 60, 90, 120, 240], id: \.self) { m in
                Button(Duracion.etiqueta(m)) { store.setEstimate(item, to: m) }
            }
            if item.estimate != nil {
                Divider()
                Button("Sin estimar") { store.setEstimate(item, to: nil) }
            }
        } label: {
            if let minutos = item.estimate {
                Text(Duracion.etiqueta(minutos).uppercased()).rubricStyle()
            } else {
                Image(systemName: "timer").font(.system(size: 11, weight: .semibold))
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .tint(item.estimate == nil ? Paper.inkSoft : Paper.accentInk)
        .help(item.estimate == nil ? "Cuánto crees que va a costar" : "Duración estimada")
    }

    private var menuRepeticion: some View {
        Menu {
            Button("No se repite") { store.setRecurrence(item, to: nil) }
            Divider()
            ForEach(Recurrence.allCases, id: \.self) { cada in
                Button(cada.title) { store.setRecurrence(item, to: cada) }
            }
            if item.recurrence != nil {
                Divider()
                Button("No acaba nunca") { store.setRecurrenceEnd(item, to: nil) }
                Button("Acabar en una fecha…") { eligiendoFin = true }
            }
            // Solo si se trasladó: dice qué día le tocaba, que si no la
            // serie seguiría un día que no se ve, y deja moverla para siempre.
            if item.recurrence != nil, let ancla = item.recurrenceAnchor, let when = item.when {
                Divider()
                Text("Le tocaba el \(Self.diaDeLaSemana(ancla))")
                Button("Repetir desde el \(Self.diaDeLaSemana(when))") {
                    store.repetirDesdeAqui(item)
                }
            }
        } label: {
            Text(repeticionLabel.uppercased())
                .rubricStyle()
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        // Con `tint` y no con `foregroundStyle`: los Menu sin borde
        // colorean su etiqueta con el tint e ignoran el estilo de primer
        // plano. Sin repetición va apagado; con ella, en verde.
        .tint(item.recurrence == nil ? Paper.inkSoft : Paper.accentInk)
        .popover(isPresented: $eligiendoFin, arrowEdge: .bottom) {
            SelectorDeFecha(inicial: item.recurrenceEnd ?? item.when ?? Date(),
                            accion: "Acabar aquí") { fecha in
                store.setRecurrenceEnd(item, to: fecha)
                eligiendoFin = false
            }
        }
    }

    private var menuProyecto: some View {
        Menu {
            Button("Bandeja") { move(to: nil) }
            if !store.projects.isEmpty { Divider() }
            ForEach(store.projects) { project in
                Button(project.name.isEmpty ? String(localized: "Sin título") : project.name) { move(to: project.id) }
            }
        } label: {
            Text(projectLabel.uppercased()).rubricStyle()
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        // El proyecto es contexto, no acción: apagado.
        .tint(Paper.inkSoft)
    }

    /// Si se repite, pregunta: borrar una rutina entera por quitar un día era
    /// la única forma, y casi nunca lo que se quería. Si no queda vuelta
    /// siguiente, no hay nada que elegir.
    private func eliminar() {
        if store.preguntarAlEliminar(item) {
            preguntandoSerie = true
        } else {
            soltarSeleccion()
            store.delete(item)
        }
    }

    /// Si la que se va era la abierta, hay que soltar la selección: si no,
    /// queda apuntando a algo que ya no está en la lista.
    private func soltarSeleccion() {
        if isSelected { nav.selectedItemID = nil }
    }

    private var botonEliminar: some View {
        Button {
            eliminar()
        } label: {
            // Icono y no texto: con cinco controles en fila, «ELIMINAR»
            // partía la línea en dos. Y una papelera dice «destructivo»
            // mejor que una palabra del color del acento.
            Image(systemName: "trash")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Paper.inkSoft)
        }
        .buttonStyle(.plain)
        .help("Eliminar tarea")
    }

    /// En una tarea repetitiva la fecha **es** el inicio de la serie, así que se
    /// dice con esas palabras en vez de inventar un campo aparte que diría lo
    /// mismo y podría discrepar.
    private var whenLabel: String {
        if item.isSomeday { return String(localized: "Algún día") }
        guard let when = item.when else { return String(localized: "Sin fecha") }
        let cal = Calendar.current
        var dia: String
        if cal.isDateInToday(when) { dia = String(localized: "Hoy") }
        else if cal.isDateInTomorrow(when) { dia = String(localized: "Mañana") }
        else { dia = when.formatted(.dateTime.day().month(.abbreviated)) }
        if item.recurrence != nil { dia = String(localized: "Desde \(dia.lowercased())") }
        guard let hora = item.timeLabel else { return dia }
        return "\(dia) · \(hora)"
    }

    /// Los minutos desde medianoche, escritos como los escribe el idioma.
    static func hora(_ minutos: Int) -> String {
        let base = Calendar.current.startOfDay(for: .now)
        return Calendar.current.date(byAdding: .minute, value: minutos, to: base)?
            .formatted(.dateTime.hour().minute()) ?? ""
    }

    /// «mié 25 nov»: con el día de la semana, que es lo que una serie guarda.
    static func diaDeLaSemana(_ dia: Date) -> String {
        dia.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
    }

    /// «Cada semana», o «Cada semana → 30 nov» cuando tiene fin.
    private var repeticionLabel: String {
        guard let recurrence = item.recurrence else { return String(localized: "No repite") }
        guard let fin = item.recurrenceEnd else { return recurrence.title }
        return "\(recurrence.title) → \(fin.formatted(.dateTime.day().month(.abbreviated)))"
    }

    /// Corto a propósito: en el editor hay cuatro menús en fila y las etiquetas
    /// largas en mayúsculas lo convierten en un muro.
    private var limiteLabel: String {
        guard let deadline = item.deadline else { return String(localized: "Sin límite") }
        let cal = Calendar.current
        if cal.isDateInToday(deadline) { return String(localized: "Vence hoy") }
        if cal.isDateInTomorrow(deadline) { return String(localized: "Vence mañana") }
        return String(localized: "Vence \(deadline.formatted(.dateTime.day().month(.abbreviated)))")
    }

    private var projectLabel: String {
        guard let id = item.projectID, let project = store.project(id) else { return String(localized: "Bandeja") }
        return project.name.isEmpty ? String(localized: "Sin título") : project.name
    }

    // MARK: - Acciones

    private func select() {
        guard !isSelected else { return }
        hydrate()
        nav.selectedItemID = item.id
        nav.isAddingItem = false
    }

    /// Copia el contenido del item en los campos editables. Sin poner el foco
    /// a propósito: al enfocarse, el campo selecciona todo el texto y el primer
    /// carácter que escribieras borraría el título entero.
    private func hydrate() {
        title = item.title
        notes = item.notes
    }

    /// El autoclosure de `draggable` se evalúa al empezar a arrastrar, que es el
    /// único momento en que se puede anotar qué se está moviendo.
    private func cargaDeArrastre() -> String {
        nav.arrastrando = .tarea
        return item.id.uuidString
    }

    private func move(to projectID: UUID?) {
        var updated = item
        updated.projectID = projectID
        store.update(updated)
    }

    /// Guarda título y notas mientras se escribe: no hay botón de guardar.
    private func commitText() {
        var updated = item
        updated.title = title
        updated.notes = notes
        guard updated != item else { return }
        store.update(updated)
    }
}

private struct FichaAlLadoKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Si la lista tiene la ficha de la tarea al lado. Lo pone la lista, que es
    /// la que sabe cuánto mide; lo leen las filas.
    var fichaAlLado: Bool {
        get { self[FichaAlLadoKey.self] }
        set { self[FichaAlLadoKey.self] = newValue }
    }
}

/// Solo la fila abierta se levanta de la página.
private struct SelectedPanel: ViewModifier {
    let isSelected: Bool

    func body(content: Content) -> some View {
        if isSelected {
            content.floatingPanel()
        } else {
            content
        }
    }
}

/// Calendario para elegir una fecha cualquiera.
struct SelectorDeFecha: View {
    let inicial: Date
    let accion: LocalizedStringKey
    let alElegir: (Date) -> Void

    @State private var fecha: Date
    @State private var mes: Date

    private let cal = Calendar.autoupdatingCurrent
    /// Ancho de celda y alto de fila. De aquí sale el ancho del panel.
    private static let celda: CGFloat = 36
    private static let fila: CGFloat = 32

    init(inicial: Date, accion: LocalizedStringKey = "Programar", alElegir: @escaping (Date) -> Void) {
        self.inicial = inicial
        self.accion = accion
        self.alElegir = alElegir
        _fecha = State(initialValue: inicial)
        _mes = State(initialValue: Calendar.autoupdatingCurrent.inicioDeMes(inicial))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            cabecera
            VStack(spacing: 1) {
                HStack(spacing: 0) {
                    ForEach(Array(simbolos.enumerated()), id: \.offset) { _, dia in
                        Text(dia).rubricStyle().frame(width: Self.celda)
                    }
                }
                .padding(.bottom, 4)
                // Siempre seis filas: si el mes ocupara cinco, el panel
                // encogería al cambiar de mes y los botones bailarían.
                ForEach(0..<6, id: \.self) { fila in
                    HStack(spacing: 0) {
                        ForEach(0..<7, id: \.self) { columna in
                            celda(dias[fila * 7 + columna])
                        }
                    }
                }
            }
            boton
        }
        .padding(16)
        .frame(width: Self.celda * 7 + 32)
    }

    // MARK: - Partes

    private var cabecera: some View {
        HStack(spacing: 2) {
            Text(tituloDelMes)
                .font(.display(15))
                .foregroundStyle(Paper.ink)
            Spacer(minLength: 8)
            // Volver a hoy solo se ofrece cuando sirve de algo.
            if !cal.isDate(mes, equalTo: .now, toGranularity: .month) {
                Button { mes = cal.inicioDeMes(.now) } label: {
                    Text("HOY").rubricStyle(Paper.accentInk)
                }
                .buttonStyle(.plain)
                .padding(.trailing, 4)
            }
            flecha("chevron.left", -1)
            flecha("chevron.right", 1)
        }
    }

    private func flecha(_ icono: String, _ meses: Int) -> some View {
        Button {
            if let otro = cal.date(byAdding: .month, value: meses, to: mes) { mes = otro }
        } label: {
            Image(systemName: icono)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Paper.inkSoft)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func celda(_ dia: Date) -> some View {
        DiaCelda(dia: dia,
                 ancho: Self.celda,
                 alto: Self.fila,
                 delMes: cal.isDate(dia, equalTo: mes, toGranularity: .month),
                 elegido: cal.isDate(dia, inSameDayAs: fecha),
                 hoy: cal.isDateInToday(dia)) {
            fecha = dia
            // Pinchar un día de relleno lleva a su mes: si no, el día elegido
            // quedaría fuera de la rejilla y no se vería marcado.
            if !cal.isDate(dia, equalTo: mes, toGranularity: .month) {
                mes = cal.inicioDeMes(dia)
            }
        }
    }

    private var boton: some View {
        Button { alElegir(fecha) } label: {
            Text(accion)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Paper.onAccent)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(Paper.accent, in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .padding(.top, 2)
    }

    // MARK: - Cuentas

    /// Iniciales de los días, girados para empezar por el primer día de la
    /// semana del idioma: en español el lunes, en inglés el domingo.
    private var simbolos: [String] {
        let todos = cal.veryShortStandaloneWeekdaySymbols
        return (0..<7).map { todos[(cal.firstWeekday - 1 + $0) % 7].uppercased() }
    }

    /// Las 42 casillas de la rejilla, con los días de relleno de los meses
    /// vecinos a los lados.
    private var dias: [Date] {
        let primero = cal.inicioDeMes(mes)
        let hueco = (cal.component(.weekday, from: primero) - cal.firstWeekday + 7) % 7
        let arranque = cal.date(byAdding: .day, value: -hueco, to: primero) ?? primero
        return (0..<42).map {
            cal.date(byAdding: .day, value: $0, to: arranque) ?? arranque
        }
    }

    private var tituloDelMes: String {
        let nombre = mes.formatted(.dateTime.month(.wide))
        return nombre.prefix(1).uppercased() + nombre.dropFirst()
            + " " + mes.formatted(.dateTime.year())
    }
}

/// Un día de la rejilla. Vive aparte por el estado del cursor encima.
private struct DiaCelda: View {
    let dia: Date
    let ancho: CGFloat
    let alto: CGFloat
    let delMes: Bool
    let elegido: Bool
    let hoy: Bool
    let alPulsar: () -> Void

    @State private var encima = false

    var body: some View {
        Button(action: alPulsar) {
            Text("\(Calendar.autoupdatingCurrent.component(.day, from: dia))")
                .font(.system(size: 12.5, weight: elegido || hoy ? .semibold : .regular))
                .foregroundStyle(tinta)
                .frame(width: ancho - 6, height: alto - 4)
                .background { fondo }
                // El área sensible es la casilla entera, no solo el número: se
                // pincha sin apuntar.
                .frame(width: ancho, height: alto)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { encima = $0 }
    }

    @ViewBuilder private var fondo: some View {
        let forma = RoundedRectangle(cornerRadius: 7)
        if elegido {
            forma.fill(Paper.accent)
        } else if encima {
            forma.fill(Paper.hairline)
        } else if hoy {
            // Hoy va perfilado, no relleno: el relleno es de lo elegido, y dos
            // rellenos a la vez se confundirían.
            forma.strokeBorder(Paper.accent.opacity(0.55), lineWidth: 1.2)
        }
    }

    private var tinta: Color {
        if elegido { return Paper.onAccent }
        if hoy { return Paper.accentInk }
        return delMes ? Paper.ink : Paper.inkFaint.opacity(0.45)
    }
}

private extension Calendar {
    func inicioDeMes(_ fecha: Date) -> Date {
        date(from: dateComponents([.year, .month], from: fecha)) ?? startOfDay(for: fecha)
    }
}


/// Un paso de la lista de comprobación.
/// Lo que puede caer sobre una fila: una tarea arrastrada —su identificador—
/// o un fichero del Finder.
///
/// El fichero va primero: un arrastre desde el Finder trae también la ruta como
/// texto, y leída como tarea no sería ninguna y el fichero no se adjuntaría.
private enum Soltado: Transferable {
    case fichero(URL)
    case tarea(String)

    static var transferRepresentation: some TransferRepresentation {
        // Solo una URL de fichero es un fichero. Si el identificador de una
        // tarea llegara leído como URL, sigue siendo una tarea: tomarlo por
        // fichero rompería ordenar arrastrando.
        ProxyRepresentation(importing: { (url: URL) in
            url.isFileURL ? Soltado.fichero(url) : Soltado.tarea(url.absoluteString)
        })
        ProxyRepresentation(importing: { (id: String) in Soltado.tarea(id) })
    }
}

/// Un fichero adjunto: se abre con un clic, con la app que le toque.
private struct AdjuntoRow: View {
    let adjunto: Adjunto
    let url: URL
    let alQuitar: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable()
                .frame(width: 16, height: 16)
            Text(adjunto.nombre)
                .font(.system(size: 12.5))
                .foregroundStyle(Paper.ink)
                .lineLimit(1)
                .truncationMode(.middle)
            Text(adjunto.tamanoLegible)
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(Paper.inkFaint)
            Spacer(minLength: 8)
            if hovering {
                Button(action: alQuitar) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Paper.inkFaint)
                }
                .buttonStyle(.plain)
                .help("Quitar de la tarea")
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { NSWorkspace.shared.open(url) }
        .contextMenu {
            Button("Abrir") { NSWorkspace.shared.open(url) }
            Button("Mostrar en el Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
            Divider()
            Button("Quitar de la tarea", action: alQuitar)
        }
    }
}

private struct PasoRow: View {
    let paso: ChecklistStep
    let alMarcar: () -> Void
    let alCambiar: (String) -> Void
    let alBorrar: () -> Void

    @State private var texto = ""
    @State private var encima = false

    var body: some View {
        HStack(spacing: 9) {
            Button(action: alMarcar) {
                Image(systemName: paso.isCompleted ? "checkmark.square.fill" : "square")
                    .font(.system(size: 12))
                    .foregroundStyle(paso.isCompleted ? Paper.accentInk : Paper.inkFaint)
                    .frame(width: 14)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            TextField("", text: $texto)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .strikethrough(paso.isCompleted, color: Paper.inkFaint)
                .foregroundStyle(paso.isCompleted ? Paper.inkFaint : Paper.ink)
                .onSubmit { alCambiar(texto) }
            if encima {
                Button(action: alBorrar) {
                    Image(systemName: "xmark")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(Paper.inkFaint)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .onHover { encima = $0 }
        .onAppear { texto = paso.title }
        .onChange(of: paso.title) { texto = paso.title }
    }
}

/// Pastilla de etiqueta, con su aspa para quitarla al pasar por encima.
private struct EtiquetaChip: View {
    let nombre: String
    let alQuitar: () -> Void
    @State private var encima = false

    var body: some View {
        HStack(spacing: 4) {
            Text(nombre)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Paper.inkSoft)
            if encima {
                Button(action: alQuitar) {
                    Image(systemName: "xmark")
                        .font(.system(size: 7.5, weight: .bold))
                        .foregroundStyle(Paper.inkFaint)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(Capsule().fill(Paper.ink.opacity(0.07)))
        .overlay(Capsule().strokeBorder(Paper.hairline, lineWidth: 1))
        .onHover { encima = $0 }
    }
}

/// Un campo de texto suelto en un panel, para lo que no cabe en un menú.
struct CampoEmergente: View {
    let titulo: LocalizedStringResource
    let accion: LocalizedStringResource
    var inicial: String = ""
    let alConfirmar: (String) -> Void

    @State private var texto = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(String(localized: titulo).uppercased()).rubricStyle()
            TextField("", text: $texto)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .foregroundStyle(Paper.ink)
                .frame(width: 190)
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(Paper.ink.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Paper.hairline))
                .onSubmit { confirmar() }
            Button(action: confirmar) {
                Text(accion)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Paper.onAccent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .background(Paper.accent, in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .onAppear { texto = inicial }
    }

    private func confirmar() {
        let limpio = texto.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !limpio.isEmpty else { return }
        alConfirmar(limpio)
        texto = ""
    }
}

/// Elegir una hora del día.
///
/// Rejilla y no ruedas: con las 24 horas a la vista se acierta de un vistazo y
/// de un clic, mientras que una rueda obliga a buscar y a arrastrar.
struct SelectorDeHora: View {
    let inicial: Int
    let alElegir: (Int) -> Void

    @State private var hora: Int
    @State private var minuto: Int

    init(inicial: Int, alElegir: @escaping (Int) -> Void) {
        self.inicial = inicial
        self.alElegir = alElegir
        _hora = State(initialValue: inicial / 60)
        _minuto = State(initialValue: (inicial / 5) % 12 * 5)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("HORA").rubricStyle()
                Spacer(minLength: 8)
                Text(ItemRowView.hora(hora * 60 + minuto))
                    .font(.display(15))
                    .foregroundStyle(Paper.ink)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(34), spacing: 2), count: 6),
                      spacing: 2) {
                ForEach(0..<24, id: \.self) { h in
                    celda(String(format: "%02d", h), elegida: h == hora) { hora = h }
                }
            }
            Text("MINUTOS").rubricStyle()
            HStack(spacing: 2) {
                ForEach([0, 15, 30, 45], id: \.self) { m in
                    celda(String(format: ":%02d", m), elegida: m == minuto, ancho: 52) { minuto = m }
                }
            }
            Button { alElegir(hora * 60 + minuto) } label: {
                Text("Poner la hora")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Paper.onAccent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(Paper.accent, in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
            .padding(.top, 2)
        }
        .padding(16)
        .frame(width: 34 * 6 + 10 + 32)
    }

    private func celda(_ texto: String, elegida: Bool, ancho: CGFloat = 34,
                       accion: @escaping () -> Void) -> some View {
        Button(action: accion) {
            Text(texto)
                .font(.system(size: 12, weight: elegida ? .semibold : .regular).monospacedDigit())
                .foregroundStyle(elegida ? Paper.onAccent : Paper.ink)
                .frame(width: ancho - 4, height: 26)
                .background {
                    if elegida { RoundedRectangle(cornerRadius: 7).fill(Paper.accent) }
                }
                .frame(width: ancho, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
