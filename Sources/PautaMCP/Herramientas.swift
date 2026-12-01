import Foundation
import PautaCore

/// Lo que Claude puede hacer con Pauta: crear, ver, completar y mover tareas.
///
/// Todo pasa por `Store`, igual que en la interfaz: crear una tarea aquí es lo
/// mismo que escribirla en la lista, completar una repetitiva hace nacer la
/// siguiente, y mover una a la bandeja le quita el proyecto, porque eso es lo
/// que significa la bandeja. Ninguna regla se repite aquí.
///
/// El almacén no está enganchado a la sincronía —es otro proceso—, así que lo
/// que escribe queda en los apuntes (`Apuntes`), como lo del widget o lo de
/// Siri: la app lo recoge en cinco segundos como mucho y lo sube a CloudKit.
/// Y como la app vigila la carpeta, lo enseña en cuanto se escribe.
///
/// Las respuestas son JSON en texto. Para Claude es lo más claro: cada tarea
/// lleva su `id`, que es lo que piden completar y mover.
@MainActor
public final class HerramientasDePauta {
    let store: Store
    let margenInicial: Int
    let calendario: Calendar
    let ahora: () -> Date

    public init(store: Store, margenInicial: Int = 0,
                calendario: Calendar = .current, ahora: @escaping () -> Date = { .now }) {
        self.store = store
        self.margenInicial = margenInicial
        self.calendario = calendario
        self.ahora = ahora
    }

    public struct Fallo: Error, Equatable {
        public let mensaje: String
        init(_ mensaje: String) { self.mensaje = mensaje }
    }

    /// Ejecuta una herramienta. Devuelve el texto de la respuesta, o lanza un
    /// `Fallo` con lo que hay que decirle a Claude para que lo corrija.
    public func llamar(_ nombre: String, _ argumentos: [String: Any]) throws -> String {
        // Lo último de la carpeta antes de cada llamada: entre una y otra la
        // app, el teléfono o el widget pueden haber cambiado algo.
        store.reload()
        switch nombre {
        case "crear_tarea": return try crear(argumentos)
        case "ver_tareas": return try ver(argumentos)
        case "completar_tarea": return try completar(argumentos)
        case "mover_tarea": return try mover(argumentos)
        default: throw Fallo("No existe la herramienta «\(nombre)».")
        }
    }

    // MARK: - Crear

    private struct Nueva {
        var titulo: String
        var notas: String?
        var dia: Date?
        var algunDia = false
        var hora: Int?
        var proyecto: Project?
        var etiquetas: [String] = []
        var fechaLimite: Date?
        var repeticion: Recurrence?
        var pasos: [String] = []
    }

    private func crear(_ a: [String: Any]) throws -> String {
        guard let lista = a["tareas"] as? [Any], !lista.isEmpty else {
            throw Fallo("Falta «tareas»: una lista con al menos una tarea.")
        }
        // Todas se leen y se comprueban **antes** de crear ninguna: un error en
        // la tercera no debe dejar creadas las dos primeras, que al reintentar
        // saldrían repetidas.
        let nuevas = try lista.enumerated().map { indice, valor -> Nueva in
            guard let t = valor as? [String: Any] else {
                throw Fallo("La tarea \(indice + 1) no es un objeto.")
            }
            do { return try leerNueva(t) } catch let fallo as Fallo {
                throw lista.count == 1 ? fallo : Fallo("Tarea \(indice + 1): \(fallo.mensaje)")
            }
        }
        let creadas = nuevas.map(crearUna)
        return try json(["creadas": creadas.map(ficha)])
    }

    private func leerNueva(_ t: [String: Any]) throws -> Nueva {
        let titulo = (t["titulo"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !titulo.isEmpty else { throw Fallo("Falta el «titulo».") }
        var n = Nueva(titulo: titulo)
        if let notas = t["notas"] as? String, !notas.isEmpty { n.notas = notas }
        n.dia = try fecha(t["dia"], "dia")
        n.algunDia = t["algun_dia"] as? Bool ?? false
        n.hora = try hora(t["hora"])
        if let nombre = t["proyecto"] as? String, !nombre.isEmpty { n.proyecto = try proyecto(nombre) }
        n.etiquetas = (t["etiquetas"] as? [Any] ?? []).compactMap { $0 as? String }
        n.fechaLimite = try fecha(t["fecha_limite"], "fecha_limite")
        if let r = t["repeticion"] as? String, !r.isEmpty {
            guard let rec = Recurrence(rawValue: r) else {
                throw Fallo("«repeticion» tiene que ser diaria, semanal, mensual o anual.")
            }
            n.repeticion = rec
        }
        n.pasos = (t["pasos"] as? [Any] ?? []).compactMap { $0 as? String }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        if n.algunDia, n.dia != nil || n.hora != nil {
            throw Fallo("Una tarea de «algún día» no lleva día ni hora.")
        }
        if n.algunDia, n.repeticion != nil {
            throw Fallo("Una tarea de «algún día» no puede repetirse: la repetición cuenta desde su día.")
        }
        return n
    }

    private func crearUna(_ n: Nueva) -> Item {
        let item = store.addItem(title: n.titulo,
                                 in: n.proyecto.map { .project($0.id) } ?? .inbox)
        if let notas = n.notas, var actual = buscar(item.id) {
            actual.notes = notas
            store.update(actual)
        }
        if n.algunDia {
            store.move(item, to: .someday)
        } else if let dia = n.dia {
            store.schedule(item, to: dia)
        } else if n.repeticion != nil {
            // La serie cuenta desde el día de la tarea: sin día, desde hoy.
            store.schedule(item, to: hoy)
        }
        if let hora = n.hora { store.setTime(item, to: hora, margenInicial: margenInicial) }
        if let limite = n.fechaLimite { store.setDeadline(item, to: limite) }
        if let rec = n.repeticion { store.setRecurrence(item, to: rec) }
        for etiqueta in n.etiquetas { store.addTag(item, etiqueta) }
        for paso in n.pasos { store.addStep(to: item, title: paso) }
        return buscar(item.id) ?? item
    }

    // MARK: - Ver

    private func ver(_ a: [String: Any]) throws -> String {
        let lista = a["lista"] as? String ?? "hoy"
        let limite = max(1, a["limite"] as? Int ?? (lista == "completadas" ? 20 : 100))
        var cabecera: [String: Any] = ["hoy": dia(hoy) + " (" + diaDeLaSemana(hoy) + ")"]
        let tareas: [Item]
        switch lista {
        case "hoy": tareas = store.items(for: .today)
        case "proximas": tareas = store.items(for: .upcoming)
        case "bandeja": tareas = store.items(for: .inbox)
        case "cualquier_momento": tareas = store.items(for: .anytime)
        case "algun_dia": tareas = store.items(for: .someday)
        case "completadas": tareas = store.items(for: .completed)
        case "proyecto":
            guard let nombre = a["proyecto"] as? String, !nombre.isEmpty else {
                throw Fallo("Para la lista «proyecto» hace falta «proyecto» con su nombre.")
            }
            let p = try proyecto(nombre)
            cabecera["proyecto"] = p.name
            tareas = store.items(for: .project(p.id))
        case "etiqueta":
            guard let nombre = a["etiqueta"] as? String, !nombre.isEmpty else {
                throw Fallo("Para la lista «etiqueta» hace falta «etiqueta».")
            }
            tareas = store.items(for: .tag(nombre))
        case "buscar":
            guard let texto = a["texto"] as? String, !plano(texto).isEmpty else {
                throw Fallo("Para buscar hace falta «texto».")
            }
            let buscado = plano(texto)
            tareas = store.items
                .filter { plano($0.title).contains(buscado) || plano($0.notes).contains(buscado) }
                // Lo pendiente primero; lo hecho, de lo último a lo primero.
                .sorted {
                    if $0.isCompleted != $1.isCompleted { return !$0.isCompleted }
                    return ($0.completedAt ?? $0.createdAt) > ($1.completedAt ?? $1.createdAt)
                }
        case "proyectos":
            let vivos = store.projects.filter { $0.deletedAt == nil && !$0.isCompleted }
                .sorted { $0.position < $1.position }
            cabecera["proyectos"] = vivos.map { p -> [String: Any] in
                var f: [String: Any] = ["nombre": p.name,
                                        "pendientes": store.items(for: .project(p.id)).count]
                if let area = p.areaID.flatMap(store.area) { f["area"] = area.name }
                return f
            }
            cabecera["etiquetas"] = store.allTags
            return try json(cabecera)
        default:
            throw Fallo("Lista desconocida: «\(lista)».")
        }
        cabecera["lista"] = lista
        cabecera["total"] = tareas.count
        if tareas.count > limite { cabecera["mostradas"] = limite }
        cabecera["tareas"] = tareas.prefix(limite).map(ficha)
        return try json(cabecera)
    }

    // MARK: - Completar

    private func completar(_ a: [String: Any]) throws -> String {
        let item = try tarea(a)
        guard !item.isCompleted else {
            throw Fallo("«\(item.title)» ya estaba completada.")
        }
        store.completar(item.id)
        var respuesta: [String: Any] = ["completada": ficha(buscar(item.id) ?? item)]
        // Si se repite, ha nacido la siguiente: decirlo, para que no parezca que
        // la tarea sigue ahí sin completar.
        if let siguiente = store.items.first(where: { $0.spawnedFrom == item.id && !$0.isCompleted }) {
            respuesta["siguiente"] = ficha(siguiente)
        }
        return try json(respuesta)
    }

    // MARK: - Mover

    private func mover(_ a: [String: Any]) throws -> String {
        let item = try tarea(a)
        let destino = a["destino"] as? String
        let dia = try fecha(a["dia"], "dia")
        let nombreProyecto = a["proyecto"] as? String
        let textoHora = a["hora"] as? String
        guard destino != nil || dia != nil || nombreProyecto != nil || textoHora != nil else {
            throw Fallo("Di adónde: «destino», «dia», «proyecto» u «hora».")
        }
        if destino != nil, dia != nil {
            throw Fallo("O «destino» o «dia», no los dos.")
        }
        // Todo se comprueba antes de tocar nada.
        let proyectoNuevo: Project? = try nombreProyecto.flatMap { $0.isEmpty ? nil : try proyecto($0) }
        let horaNueva = textoHora.map { $0.isEmpty ? nil : $0 }
        let minutos = try horaNueva.flatMap { try hora($0) }
        if let destino, !["hoy", "manana", "bandeja", "cualquier_momento", "algun_dia"].contains(destino) {
            throw Fallo("«destino» tiene que ser hoy, manana, bandeja, cualquier_momento o algun_dia.")
        }
        if destino == "algun_dia" || destino == "bandeja" || destino == "cualquier_momento",
           minutos != nil {
            throw Fallo("Esa lista no tiene día, así que tampoco hora.")
        }

        switch destino {
        case "hoy": store.move(item, to: .today)
        case "manana": store.schedule(item, to: manana)
        // La bandeja es lo que no tiene nada decidido: le quita también el
        // proyecto. Si a la vez se pide uno, se pone después.
        case "bandeja": store.move(item, to: .inbox)
        case "cualquier_momento": store.move(item, to: .anytime)
        case "algun_dia": store.move(item, to: .someday)
        default: if let dia { store.schedule(item, to: dia) }
        }
        if let nombreProyecto {
            if let proyectoNuevo {
                store.move(item, to: .project(proyectoNuevo.id))
            } else if nombreProyecto.isEmpty, var actual = buscar(item.id) {
                actual.projectID = nil
                store.update(actual)
            }
        }
        if let horaNueva {
            if horaNueva == nil {
                store.setTime(item, to: nil)
            } else {
                store.setTime(item, to: minutos, margenInicial: margenInicial)
            }
        }
        return try json(["movida": ficha(buscar(item.id) ?? item)])
    }

    // MARK: - Lectura de argumentos

    private func tarea(_ a: [String: Any]) throws -> Item {
        guard let texto = a["id"] as? String, let id = UUID(uuidString: texto) else {
            throw Fallo("Falta el «id» de la tarea. Sale en ver_tareas.")
        }
        guard let item = buscar(id) else {
            throw Fallo("No hay ninguna tarea con id \(texto). Puede que se haya borrado: vuelve a mirar con ver_tareas.")
        }
        return item
    }

    private func buscar(_ id: UUID) -> Item? { store.items.first { $0.id == id } }

    /// Un proyecto por su nombre, sin mirar mayúsculas ni tildes. Primero el
    /// nombre exacto; si no, el único que lo contenga. No se crea ninguno: un
    /// nombre mal escrito haría un proyecto nuevo sin que nadie lo pidiera.
    private func proyecto(_ nombre: String) throws -> Project {
        let vivos = store.projects.filter { $0.deletedAt == nil && !$0.isCompleted }
        let buscado = plano(nombre)
        if let exacto = vivos.first(where: { plano($0.name) == buscado }) { return exacto }
        let parecidos = vivos.filter { plano($0.name).contains(buscado) }
        if parecidos.count == 1 { return parecidos[0] }
        let nombres = (parecidos.isEmpty ? vivos : parecidos).map(\.name).sorted()
        throw Fallo(parecidos.isEmpty
            ? "No hay ningún proyecto «\(nombre)». Los que hay: \(nombres.joined(separator: ", "))."
            : "«\(nombre)» puede ser varios: \(nombres.joined(separator: ", ")).")
    }

    /// `AAAA-MM-DD`, o «hoy» y «mañana». Lo demás —«el jueves»— lo calcula
    /// quien llama: adivinar aquí qué jueves es era la forma de equivocarse sin
    /// que se note.
    private func fecha(_ valor: Any?, _ campo: String) throws -> Date? {
        guard let texto = (valor as? String)?.trimmingCharacters(in: .whitespaces), !texto.isEmpty
        else { return nil }
        switch plano(texto) {
        case "hoy": return hoy
        case "manana": return manana
        default: break
        }
        let partes = texto.split(separator: "-").compactMap { Int($0) }
        guard partes.count == 3,
              let d = calendario.date(from: DateComponents(year: partes[0], month: partes[1], day: partes[2])),
              calendario.component(.day, from: d) == partes[2]
        else { throw Fallo("«\(campo)» tiene que ser AAAA-MM-DD, «hoy» o «mañana»; llegó «\(texto)».") }
        return calendario.startOfDay(for: d)
    }

    /// `HH:MM` en 24 horas, en minutos desde medianoche.
    private func hora(_ valor: Any?) throws -> Int? {
        guard let texto = (valor as? String)?.trimmingCharacters(in: .whitespaces), !texto.isEmpty
        else { return nil }
        let partes = texto.split(separator: ":").map { Int($0) }
        guard partes.count == 2, let h = partes[0], let m = partes[1],
              (0..<24).contains(h), (0..<60).contains(m)
        else { throw Fallo("«hora» tiene que ser HH:MM, de 00:00 a 23:59; llegó «\(texto)».") }
        return h * 60 + m
    }

    // MARK: - Respuesta

    private var hoy: Date { calendario.startOfDay(for: ahora()) }
    private var manana: Date { calendario.date(byAdding: .day, value: 1, to: hoy) ?? hoy }

    /// Una tarea como la ve Claude: lo que hay, y nada que esté vacío.
    func ficha(_ item: Item) -> [String: Any] {
        var f: [String: Any] = ["id": item.id.uuidString, "titulo": item.title]
        if let when = item.when { f["dia"] = dia(when) }
        if let minutos = item.timeOfDay { f["hora"] = String(format: "%02d:%02d", minutos / 60, minutos % 60) }
        if item.isSomeday { f["algun_dia"] = true }
        if let p = item.projectID.flatMap(store.project) { f["proyecto"] = p.name }
        if !item.tags.isEmpty { f["etiquetas"] = item.tags }
        if let limite = item.deadline { f["fecha_limite"] = dia(limite) }
        if let rec = item.recurrence { f["repeticion"] = rec.rawValue }
        if !item.notes.isEmpty {
            f["notas"] = item.notes.count > 300 ? String(item.notes.prefix(300)) + "…" : item.notes
        }
        if !item.checklist.isEmpty { f["pasos"] = "\(item.checklistDone)/\(item.checklist.count)" }
        if item.isCompleted {
            f["completada"] = true
            if let cuando = item.completedAt { f["completada_el"] = dia(cuando) }
        } else if let when = item.when, calendario.startOfDay(for: when) < hoy {
            f["atrasada"] = true
        }
        return f
    }

    private func dia(_ fecha: Date) -> String {
        let c = calendario.dateComponents([.year, .month, .day], from: fecha)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    private func diaDeLaSemana(_ fecha: Date) -> String {
        let f = DateFormatter()
        f.calendar = calendario
        f.timeZone = calendario.timeZone
        f.locale = Locale(identifier: "es_ES")
        f.dateFormat = "EEEE"
        return f.string(from: fecha)
    }

    private func plano(_ texto: String) -> String {
        texto.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func json(_ valor: Any) throws -> String {
        let datos = try JSONSerialization.data(withJSONObject: valor,
                                               options: [.sortedKeys, .withoutEscapingSlashes])
        return String(decoding: datos, as: UTF8.self)
    }
}
