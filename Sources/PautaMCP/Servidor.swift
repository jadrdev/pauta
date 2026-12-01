import Foundation
import PautaCore

/// Un servidor MCP (Model Context Protocol) mínimo: JSON-RPC 2.0, un mensaje
/// por línea, por la entrada y la salida estándar.
///
/// Sin dependencias a propósito. El protocolo, para un servidor que solo ofrece
/// herramientas, son cuatro métodos —`initialize`, `ping`, `tools/list` y
/// `tools/call`— y una notificación que se ignora. Un paquete de terceros
/// metería en la app firmada y notarizada código que nadie de aquí ha leído,
/// para ahorrarse estas líneas.
@MainActor
public final class ServidorMCP {
    let herramientas: HerramientasDePauta
    let version: String

    /// Las versiones del protocolo que entiende, la más nueva primero. Si el
    /// cliente pide una de estas, se le contesta con la misma; si no, con la
    /// más nueva, y él decide si le vale.
    static let versiones = ["2025-06-18", "2025-03-26", "2024-11-05"]

    public init(herramientas: HerramientasDePauta, version: String) {
        self.herramientas = herramientas
        self.version = version
    }

    /// Atiende una línea. Devuelve la línea de respuesta, o `nil` si no hay
    /// que contestar —una notificación, o una línea en blanco—.
    public func atender(_ linea: String) -> String? {
        guard !linea.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        guard let mensaje = (try? JSONSerialization.jsonObject(with: Data(linea.utf8))) as? [String: Any]
        else { return respuesta(id: NSNull(), error: (-32700, "JSON no válido")) }
        let id = mensaje["id"]
        let metodo = mensaje["method"] as? String
        // Sin id es una notificación (`notifications/initialized`, las de
        // cancelar): no se contesta nunca, ni siquiera con un error.
        guard let id, !(id is NSNull) else { return nil }
        guard let metodo else { return respuesta(id: id, error: (-32600, "Falta «method»")) }
        let parametros = mensaje["params"] as? [String: Any] ?? [:]

        switch metodo {
        case "initialize":
            let pedida = parametros["protocolVersion"] as? String
            return respuesta(id: id, resultado: [
                "protocolVersion": pedida.flatMap { Self.versiones.contains($0) ? $0 : nil }
                    ?? Self.versiones[0],
                "capabilities": ["tools": [String: Any]()],
                "serverInfo": ["name": "pauta", "title": "Pauta", "version": version],
                "instructions": Self.instrucciones,
            ])
        case "ping":
            return respuesta(id: id, resultado: [:])
        case "tools/list":
            return respuesta(id: id, resultado: ["tools": Self.definiciones])
        case "tools/call":
            guard let nombre = parametros["name"] as? String else {
                return respuesta(id: id, error: (-32602, "Falta «name»"))
            }
            guard Self.definiciones.contains(where: { $0["name"] as? String == nombre }) else {
                return respuesta(id: id, error: (-32602, "No existe la herramienta «\(nombre)»"))
            }
            let argumentos = parametros["arguments"] as? [String: Any] ?? [:]
            // Un fallo de la herramienta no es un fallo del protocolo: va en el
            // resultado, con `isError`, para que Claude lo lea y lo corrija.
            do {
                let texto = try herramientas.llamar(nombre, argumentos)
                return respuesta(id: id, resultado: ["content": [["type": "text", "text": texto]],
                                                     "isError": false])
            } catch let fallo as HerramientasDePauta.Fallo {
                return respuesta(id: id, resultado: ["content": [["type": "text", "text": fallo.mensaje]],
                                                     "isError": true])
            } catch {
                return respuesta(id: id, resultado: [
                    "content": [["type": "text", "text": error.localizedDescription]], "isError": true])
            }
        default:
            return respuesta(id: id, error: (-32601, "Método desconocido: \(metodo)"))
        }
    }

    private func respuesta(id: Any, resultado: [String: Any]) -> String {
        linea(["jsonrpc": "2.0", "id": id, "result": resultado])
    }

    private func respuesta(id: Any, error: (codigo: Int, mensaje: String)) -> String {
        linea(["jsonrpc": "2.0", "id": id, "error": ["code": error.codigo, "message": error.mensaje]])
    }

    /// Una sola línea: el transporte separa los mensajes por saltos de línea,
    /// y `JSONSerialization` sin `prettyPrinted` no mete ninguno.
    private func linea(_ objeto: [String: Any]) -> String {
        guard let datos = try? JSONSerialization.data(withJSONObject: objeto,
                                                      options: [.withoutEscapingSlashes]) else {
            return #"{"jsonrpc":"2.0","id":null,"error":{"code":-32603,"message":"No se pudo escribir la respuesta"}}"#
        }
        return String(decoding: datos, as: UTF8.self)
    }

    // MARK: - Lo que se le cuenta a Claude

    static let instrucciones = """
        Pauta es el gestor de tareas de quien te habla. Sus listas:
        - bandeja: lo apuntado sin decidir (sin día, sin proyecto).
        - hoy: lo que toca hoy, incluido lo atrasado.
        - proximas: lo que tiene día a partir de mañana.
        - cualquier_momento: lo que se puede hacer ya, sin día.
        - algun_dia: lo aparcado.
        Las fechas van como AAAA-MM-DD (o «hoy», «mañana»); calcula tú «el jueves» \
        y similares. ver_tareas devuelve el día de hoy.
        Antes de completar o mover, mira con ver_tareas para tener el id; si hay \
        dudas sobre cuál es, pregunta. Antes de crear algo que podría existir ya, \
        busca. Usa los nombres de proyecto tal como salen en ver_tareas con \
        lista «proyectos»: no se crean proyectos nuevos desde aquí.
        Lo que hagas aparece en el Mac al momento y en el iPhone en unos segundos.
        """

    static let definiciones: [[String: Any]] = [
        [
            "name": "crear_tarea",
            "title": "Crear tareas en Pauta",
            "description": """
                Crea una o varias tareas en Pauta. Sin día ni proyecto van a la bandeja. \
                Pon la fecha en «dia», no en el título: «Llamar al gestor» con dia \
                2026-12-04, no «Llamar al gestor el jueves».
                """,
            "inputSchema": [
                "type": "object",
                "properties": [
                    "tareas": [
                        "type": "array",
                        "minItems": 1,
                        "items": [
                            "type": "object",
                            "properties": [
                                "titulo": ["type": "string", "description": "Lo que hay que hacer, corto."],
                                "notas": ["type": "string", "description": "Detalles, enlaces, contexto."],
                                "dia": ["type": "string", "description": "AAAA-MM-DD, «hoy» o «mañana»."],
                                "hora": ["type": "string", "description": "HH:MM (24 h). Sin día, es hoy."],
                                "algun_dia": ["type": "boolean", "description": "Aparcarla en «Algún día»."],
                                "proyecto": ["type": "string", "description": "Nombre de un proyecto que ya existe."],
                                "etiquetas": ["type": "array", "items": ["type": "string"]],
                                "fecha_limite": ["type": "string", "description": "Cuándo tiene que estar, AAAA-MM-DD. Distinta de «dia», que es cuándo ponerse."],
                                "repeticion": ["type": "string", "enum": ["diaria", "semanal", "mensual", "anual"], "description": "Cuenta desde «dia», o desde hoy si no lo hay."],
                                "pasos": ["type": "array", "items": ["type": "string"], "description": "Lista de comprobación dentro de la tarea."],
                            ],
                            "required": ["titulo"],
                        ],
                    ],
                ],
                "required": ["tareas"],
            ],
            "annotations": ["title": "Crear tareas", "readOnlyHint": false, "destructiveHint": false,
                            "idempotentHint": false, "openWorldHint": false],
        ],
        [
            "name": "ver_tareas",
            "title": "Ver tareas de Pauta",
            "description": """
                Lista tareas de Pauta con su id. «proyectos» devuelve los proyectos y \
                etiquetas que existen. «buscar» busca en títulos y notas, también en \
                lo completado.
                """,
            "inputSchema": [
                "type": "object",
                "properties": [
                    "lista": ["type": "string",
                              "enum": ["hoy", "proximas", "bandeja", "cualquier_momento", "algun_dia",
                                       "completadas", "proyecto", "etiqueta", "buscar", "proyectos"],
                              "description": "Por defecto, hoy."],
                    "proyecto": ["type": "string", "description": "Con lista «proyecto»."],
                    "etiqueta": ["type": "string", "description": "Con lista «etiqueta»."],
                    "texto": ["type": "string", "description": "Con lista «buscar»."],
                    "limite": ["type": "integer", "minimum": 1, "description": "Cuántas como mucho (100; 20 en completadas)."],
                ],
            ],
            "annotations": ["title": "Ver tareas", "readOnlyHint": true, "openWorldHint": false],
        ],
        [
            "name": "completar_tarea",
            "title": "Completar una tarea de Pauta",
            "description": """
                Marca una tarea como hecha. Si se repite, nace la siguiente y se devuelve \
                en «siguiente».
                """,
            "inputSchema": [
                "type": "object",
                "properties": ["id": ["type": "string", "description": "El id que da ver_tareas."]],
                "required": ["id"],
            ],
            "annotations": ["title": "Completar tarea", "readOnlyHint": false, "destructiveHint": false,
                            "idempotentHint": true, "openWorldHint": false],
        ],
        [
            "name": "mover_tarea",
            "title": "Mover una tarea de Pauta",
            "description": """
                Cambia cuándo o dónde está una tarea. Usa «destino» para una lista o «dia» \
                para una fecha concreta, y además, si hace falta, «proyecto» y «hora». \
                Mover una vuelta de una tarea repetitiva no mueve la serie. «bandeja» le \
                quita también el proyecto.
                """,
            "inputSchema": [
                "type": "object",
                "properties": [
                    "id": ["type": "string", "description": "El id que da ver_tareas."],
                    "destino": ["type": "string",
                                "enum": ["hoy", "manana", "bandeja", "cualquier_momento", "algun_dia"]],
                    "dia": ["type": "string", "description": "AAAA-MM-DD. En lugar de «destino»."],
                    "proyecto": ["type": "string", "description": "Nombre de un proyecto que existe; cadena vacía para quitárselo."],
                    "hora": ["type": "string", "description": "HH:MM (24 h); cadena vacía para quitarla."],
                ],
                "required": ["id"],
            ],
            "annotations": ["title": "Mover tarea", "readOnlyHint": false, "destructiveHint": false,
                            "idempotentHint": true, "openWorldHint": false],
        ],
    ]
}
