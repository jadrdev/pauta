import Foundation
import Testing
@testable import PautaCore
@testable import PautaMCP

// Pauta para Claude: las cuatro herramientas y el protocolo, contra un almacén
// de verdad en una carpeta temporal. «La app» es otro `Store` sobre la misma
// carpeta, como lo es la de verdad para el proceso de `pauta-mcp`.

@MainActor
private final class Banco {
    let raiz: URL
    let store: Store
    let herramientas: HerramientasDePauta
    let servidor: ServidorMCP

    init(conSincronia: Bool = true) {
        raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("pauta-mcp-\(UUID().uuidString)", isDirectory: true)
        if conSincronia {
            try? FileManager.default.createDirectory(
                at: MudanzaACloudKit.carpetaDelEstado(en: raiz), withIntermediateDirectories: true)
        }
        store = Store(root: raiz)
        herramientas = HerramientasDePauta(store: store)
        servidor = ServidorMCP(herramientas: herramientas, version: "prueba")
    }

    deinit { try? FileManager.default.removeItem(at: raiz) }

    /// Llama y devuelve el JSON ya leído.
    func llamar(_ nombre: String, _ argumentos: [String: Any]) throws -> [String: Any] {
        let texto = try herramientas.llamar(nombre, argumentos)
        return try #require(try JSONSerialization.jsonObject(with: Data(texto.utf8)) as? [String: Any])
    }

    func fallo(_ nombre: String, _ argumentos: [String: Any]) -> String? {
        do { _ = try herramientas.llamar(nombre, argumentos); return nil }
        catch let f as HerramientasDePauta.Fallo { return f.mensaje }
        catch { return "\(error)" }
    }

    /// Lo que vería la app: otro almacén sobre la misma carpeta.
    func app() -> Store { Store(root: raiz) }

    func tarea(_ id: String) -> Item? { app().items.first { $0.id.uuidString == id } }
}

private let cal = Calendar.current
private var hoy: Date { cal.startOfDay(for: .now) }
private func dia(_ dias: Int) -> Date { cal.date(byAdding: .day, value: dias, to: hoy)! }
private func texto(_ fecha: Date) -> String {
    let c = cal.dateComponents([.year, .month, .day], from: fecha)
    return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
}

@MainActor
struct CrearTareaTests {
    @Test func sinNadaVaALaBandejaYLaVeLaApp() throws {
        let b = Banco()
        let r = try b.llamar("crear_tarea", ["tareas": [["titulo": "Llamar al gestor"]]])
        let creada = try #require((r["creadas"] as? [[String: Any]])?.first)
        let id = try #require(creada["id"] as? String)
        let enLaApp = try #require(b.tarea(id))
        #expect(enLaApp.title == "Llamar al gestor")
        #expect(b.app().items(for: .inbox).map(\.id.uuidString) == [id])
    }

    @Test func conTodoLoQueAdmite() throws {
        let b = Banco()
        let proyecto = b.store.addProject(name: "Krondoc")
        let r = try b.llamar("crear_tarea", ["tareas": [[
            "titulo": "Subir la portada", "notas": "La del lunes", "dia": texto(dia(3)),
            "hora": "09:30", "proyecto": "krondoc", "etiquetas": ["web", "Web"],
            "fecha_limite": texto(dia(5)), "pasos": ["Exportar", " ", "Subir"],
        ]]])
        let id = try #require((r["creadas"] as? [[String: Any]])?.first?["id"] as? String)
        let t = try #require(b.tarea(id))
        #expect(t.notes == "La del lunes")
        #expect(t.when == dia(3))
        #expect(t.timeOfDay == 9 * 60 + 30)
        #expect(t.projectID == proyecto.id)
        // Sin repetir la misma etiqueta con otra mayúscula.
        #expect(t.tags == ["web"])
        #expect(t.deadline == dia(5))
        #expect(t.checklist.map(\.title) == ["Exportar", "Subir"])
    }

    @Test func variasDeGolpeEnOrden() throws {
        let b = Banco()
        _ = try b.llamar("crear_tarea", ["tareas": [["titulo": "Uno"], ["titulo": "Dos"], ["titulo": "Tres"]]])
        #expect(b.app().items(for: .inbox).map(\.title) == ["Uno", "Dos", "Tres"])
    }

    /// Un error en una no deja creadas las de antes: al reintentar saldrían
    /// repetidas.
    @Test func siUnaFallaNoSeCreaNinguna() {
        let b = Banco()
        let fallo = b.fallo("crear_tarea", ["tareas": [["titulo": "Buena"], ["titulo": "Mala", "dia": "el jueves"]]])
        #expect(fallo?.contains("Tarea 2") == true)
        #expect(b.app().items.isEmpty)
    }

    /// Un nombre mal escrito no crea un proyecto: dice cuáles hay.
    @Test func proyectoQueNoExiste() {
        let b = Banco()
        b.store.addProject(name: "Casa")
        b.store.addProject(name: "Krondoc")
        let fallo = b.fallo("crear_tarea", ["tareas": [["titulo": "X", "proyecto": "Trabajo"]]])
        #expect(fallo?.contains("Casa, Krondoc") == true)
        #expect(b.app().projects.count == 2)
        #expect(b.app().items.isEmpty)
    }

    @Test func repetitivaSinDiaEmpiezaHoy() throws {
        let b = Banco()
        let r = try b.llamar("crear_tarea", ["tareas": [["titulo": "Regar", "repeticion": "semanal"]]])
        let id = try #require((r["creadas"] as? [[String: Any]])?.first?["id"] as? String)
        let t = try #require(b.tarea(id))
        #expect(t.recurrence == .semanal)
        #expect(t.when == hoy)
    }

    @Test func fechasYHorasQueNoValen() {
        let b = Banco()
        #expect(b.fallo("crear_tarea", ["tareas": [["titulo": "X", "dia": "2026-02-30"]]]) != nil)
        #expect(b.fallo("crear_tarea", ["tareas": [["titulo": "X", "hora": "25:00"]]]) != nil)
        #expect(b.fallo("crear_tarea", ["tareas": [["titulo": "  "]]]) != nil)
        #expect(b.fallo("crear_tarea", ["tareas": [["titulo": "X", "algun_dia": true, "dia": "hoy"]]]) != nil)
        #expect(b.fallo("crear_tarea", ["tareas": []]) != nil)
        #expect(b.app().items.isEmpty)
    }

    @Test func mananaConTilde() throws {
        let b = Banco()
        let r = try b.llamar("crear_tarea", ["tareas": [["titulo": "X", "dia": "Mañana"]]])
        #expect((r["creadas"] as? [[String: Any]])?.first?["dia"] as? String == texto(dia(1)))
    }

    /// Lo que se crea queda apuntado para que la app lo suba a CloudKit.
    @Test func quedaEnLosApuntes() throws {
        let b = Banco()
        let r = try b.llamar("crear_tarea", ["tareas": [["titulo": "Sube"]]])
        let id = try #require((r["creadas"] as? [[String: Any]])?.first?["id"] as? String)
        let apuntes = Apuntes.recoger(en: b.raiz)
        #expect(apuntes.guardar.contains(Ficha.Clave(.tarea, UUID(uuidString: id)!)))
    }
}

@MainActor
struct VerTareasTests {
    @Test func hoyConLoAtrasadoYElDia() throws {
        let b = Banco()
        let atrasada = b.store.addItem(title: "Atrasada", in: .inbox)
        b.store.schedule(atrasada, to: dia(-2))
        b.store.addItem(title: "De hoy", in: .today)
        b.store.addItem(title: "En la bandeja", in: .inbox)
        let r = try b.llamar("ver_tareas", [:])
        let tareas = try #require(r["tareas"] as? [[String: Any]])
        #expect(Set(tareas.compactMap { $0["titulo"] as? String }) == ["Atrasada", "De hoy"])
        #expect(tareas.first { $0["titulo"] as? String == "Atrasada" }?["atrasada"] as? Bool == true)
        #expect((r["hoy"] as? String)?.hasPrefix(texto(hoy)) == true)
    }

    /// Entre una llamada y otra, la app puede haber cambiado algo.
    @Test func veLoQueHizoLaAppEntreMedias() throws {
        let b = Banco()
        _ = try b.llamar("ver_tareas", ["lista": "bandeja"])
        b.app().addItem(title: "Desde la app", in: .inbox)
        let r = try b.llamar("ver_tareas", ["lista": "bandeja"])
        #expect((r["tareas"] as? [[String: Any]])?.first?["titulo"] as? String == "Desde la app")
    }

    @Test func buscarSinTildesNiMayusculas() throws {
        let b = Banco()
        b.store.addItem(title: "Revisar la medicación", in: .inbox)
        let hecha = b.store.addItem(title: "Medicacion de mayo", in: .inbox)
        b.store.toggleComplete(hecha)
        b.store.addItem(title: "Otra cosa", in: .inbox)
        let r = try b.llamar("ver_tareas", ["lista": "buscar", "texto": "MEDICACIÓN"])
        let titulos = (r["tareas"] as? [[String: Any]])?.compactMap { $0["titulo"] as? String }
        // Lo pendiente primero.
        #expect(titulos == ["Revisar la medicación", "Medicacion de mayo"])
    }

    @Test func proyectosYEtiquetas() throws {
        let b = Banco()
        let p = b.store.addProject(name: "Casa")
        let t = b.store.addItem(title: "Pintar", in: .project(p.id))
        b.store.addTag(t, "finde")
        let r = try b.llamar("ver_tareas", ["lista": "proyectos"])
        let proyectos = try #require(r["proyectos"] as? [[String: Any]])
        #expect(proyectos.first?["nombre"] as? String == "Casa")
        #expect(proyectos.first?["pendientes"] as? Int == 1)
        #expect(r["etiquetas"] as? [String] == ["finde"])
        let delProyecto = try b.llamar("ver_tareas", ["lista": "proyecto", "proyecto": "casa"])
        #expect((delProyecto["tareas"] as? [[String: Any]])?.first?["proyecto"] as? String == "Casa")
    }

    @Test func limite() throws {
        let b = Banco()
        for i in 1...5 { b.store.addItem(title: "T\(i)", in: .inbox) }
        let r = try b.llamar("ver_tareas", ["lista": "bandeja", "limite": 2])
        #expect((r["tareas"] as? [Any])?.count == 2)
        #expect(r["total"] as? Int == 5)
        #expect(r["mostradas"] as? Int == 2)
    }
}

@MainActor
struct CompletarYMoverTests {
    @Test func completarRepetitivaDevuelveLaSiguiente() throws {
        let b = Banco()
        let t = b.store.addItem(title: "Revisión diaria", in: .today)
        b.store.setRecurrence(t, to: .diaria)
        let r = try b.llamar("completar_tarea", ["id": t.id.uuidString])
        #expect((r["completada"] as? [String: Any])?["completada"] as? Bool == true)
        let siguiente = try #require(r["siguiente"] as? [String: Any])
        #expect(siguiente["dia"] as? String == texto(dia(1)))
        #expect(b.tarea(t.id.uuidString)?.isCompleted == true)
    }

    @Test func completarLaYaCompletadaOLaQueNoExiste() {
        let b = Banco()
        let t = b.store.addItem(title: "X", in: .inbox)
        // La completa la app, y Claude aún tenía la lista de antes.
        let app = b.app()
        app.toggleComplete(app.items.first { $0.id == t.id }!)
        #expect(b.fallo("completar_tarea", ["id": t.id.uuidString])?.contains("ya estaba") == true)
        #expect(b.fallo("completar_tarea", ["id": UUID().uuidString])?.contains("No hay ninguna") == true)
        #expect(b.fallo("completar_tarea", ["id": "no-es-un-id"]) != nil)
    }

    /// Mover una vuelta no mueve la serie: la siguiente vuelve a su día.
    @Test func moverUnaRepetitivaNoMueveLaSerie() throws {
        let b = Banco()
        let t = b.store.addItem(title: "Semanal", in: .today)
        b.store.setRecurrence(t, to: .semanal)
        _ = try b.llamar("mover_tarea", ["id": t.id.uuidString, "destino": "manana"])
        #expect(b.tarea(t.id.uuidString)?.when == dia(1))
        let r = try b.llamar("completar_tarea", ["id": t.id.uuidString])
        #expect((r["siguiente"] as? [String: Any])?["dia"] as? String == texto(dia(7)))
    }

    @Test func aUnDiaConHoraYProyecto() throws {
        let b = Banco()
        let p = b.store.addProject(name: "Casa")
        let t = b.store.addItem(title: "X", in: .inbox)
        _ = try b.llamar("mover_tarea", ["id": t.id.uuidString, "dia": texto(dia(4)),
                                         "hora": "18:00", "proyecto": "Casa"])
        let movida = try #require(b.tarea(t.id.uuidString))
        #expect(movida.when == dia(4))
        #expect(movida.timeOfDay == 18 * 60)
        #expect(movida.projectID == p.id)
        // Y quitar la hora y el proyecto con cadenas vacías.
        _ = try b.llamar("mover_tarea", ["id": t.id.uuidString, "hora": "", "proyecto": ""])
        let otra = try #require(b.tarea(t.id.uuidString))
        #expect(otra.timeOfDay == nil)
        #expect(otra.projectID == nil)
        #expect(otra.when == dia(4))
    }

    @Test func aLaBandejaYAlgunDia() throws {
        let b = Banco()
        let p = b.store.addProject(name: "Casa")
        let t = b.store.addItem(title: "X", in: .project(p.id))
        b.store.schedule(t, to: dia(2))
        _ = try b.llamar("mover_tarea", ["id": t.id.uuidString, "destino": "bandeja"])
        #expect(b.app().items(for: .inbox).map(\.id) == [t.id])
        _ = try b.llamar("mover_tarea", ["id": t.id.uuidString, "destino": "algun_dia"])
        #expect(b.app().items(for: .someday).map(\.id) == [t.id])
    }

    @Test func moverSinDecirAdondeOConTodoMal() {
        let b = Banco()
        let t = b.store.addItem(title: "X", in: .inbox)
        let id = t.id.uuidString
        #expect(b.fallo("mover_tarea", ["id": id]) != nil)
        #expect(b.fallo("mover_tarea", ["id": id, "destino": "hoy", "dia": "2026-12-04"]) != nil)
        #expect(b.fallo("mover_tarea", ["id": id, "destino": "ayer"]) != nil)
        #expect(b.fallo("mover_tarea", ["id": id, "destino": "algun_dia", "hora": "10:00"]) != nil)
        // Nada de lo anterior la tocó.
        #expect(b.tarea(id)?.when == nil)
    }
}

@MainActor
struct ProtocoloMCPTests {
    private func leer(_ linea: String?) throws -> [String: Any] {
        let l = try #require(linea)
        #expect(!l.contains("\n"))
        return try #require(try JSONSerialization.jsonObject(with: Data(l.utf8)) as? [String: Any])
    }

    @Test func inicioConLaVersionDelCliente() throws {
        let b = Banco()
        let r = try leer(b.servidor.atender(
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}"#))
        let resultado = try #require(r["result"] as? [String: Any])
        #expect(resultado["protocolVersion"] as? String == "2025-03-26")
        #expect((resultado["capabilities"] as? [String: Any])?["tools"] != nil)
        #expect(r["id"] as? Int == 1)
        // Una versión que no conoce: la más nueva que sí.
        let otra = try leer(b.servidor.atender(
            #"{"jsonrpc":"2.0","id":"a","method":"initialize","params":{"protocolVersion":"2099-01-01"}}"#))
        #expect((otra["result"] as? [String: Any])?["protocolVersion"] as? String == ServidorMCP.versiones[0])
        #expect(otra["id"] as? String == "a")
    }

    @Test func lasNotificacionesNoSeContestan() {
        let b = Banco()
        #expect(b.servidor.atender(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
        #expect(b.servidor.atender("") == nil)
    }

    @Test func cuatroHerramientas() throws {
        let b = Banco()
        let r = try leer(b.servidor.atender(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#))
        let nombres = ((r["result"] as? [String: Any])?["tools"] as? [[String: Any]])?.compactMap { $0["name"] as? String }
        #expect(nombres == ["crear_tarea", "ver_tareas", "completar_tarea", "mover_tarea"])
    }

    @Test func llamarYFallarDentroDelResultado() throws {
        let b = Banco()
        let bien = try leer(b.servidor.atender(
            #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"crear_tarea","arguments":{"tareas":[{"titulo":"Desde Claude"}]}}}"#))
        let resultado = try #require(bien["result"] as? [String: Any])
        #expect(resultado["isError"] as? Bool == false)
        #expect(((resultado["content"] as? [[String: Any]])?.first?["text"] as? String)?.contains("Desde Claude") == true)

        let mal = try leer(b.servidor.atender(
            #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"completar_tarea","arguments":{}}}"#))
        #expect((mal["result"] as? [String: Any])?["isError"] as? Bool == true)
    }

    @Test func erroresDelProtocolo() throws {
        let b = Banco()
        let desconocido = try leer(b.servidor.atender(#"{"jsonrpc":"2.0","id":5,"method":"resources/list"}"#))
        #expect((desconocido["error"] as? [String: Any])?["code"] as? Int == -32601)
        let roto = try leer(b.servidor.atender("{no es json"))
        #expect((roto["error"] as? [String: Any])?["code"] as? Int == -32700)
        let sinHerramienta = try leer(b.servidor.atender(
            #"{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"borrar_todo"}}"#))
        #expect((sinHerramienta["error"] as? [String: Any])?["code"] as? Int == -32602)
    }
}
