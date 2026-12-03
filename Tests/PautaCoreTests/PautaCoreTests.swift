import Foundation
import Testing
import EventKit
@testable import PautaCore

/// El troceo de texto pegado en títulos de tarea.
@MainActor
struct TitleParsingTests {
    @Test func multilineWithBullets() {
        let text = """
        * Perspectiva `Cualquier momento`
        * Áreas que agrupen proyectos

        - Con guion
        • Con punto gordo
        3. Numerada
        4) Numerada con paréntesis
          indentada sin viñeta
        """
        #expect(Store.titles(from: text) == [
            "Perspectiva `Cualquier momento`",
            "Áreas que agrupen proyectos",
            "Con guion",
            "Con punto gordo",
            "Numerada",
            "Numerada con paréntesis",
            "indentada sin viñeta",
        ])
    }

    @Test func singleLine() {
        #expect(Store.titles(from: "  Comprar pan  ") == ["Comprar pan"])
    }

    @Test func blankTextYieldsNothing() {
        #expect(Store.titles(from: "\n  \n") == [])
    }

    @Test func addItemsCreatesOnePerLine() {
        let store = Store(inMemory: true)
        let created = store.addItems(from: "* uno\n* dos\n* tres", in: .today)
        #expect(created.map(\.title) == ["uno", "dos", "tres"])
        #expect(store.items(for: .today).count == 3)
    }
}

/// Los filtros de las perspectivas sobre un almacén en memoria.
@MainActor
struct PerspectiveTests {
    @Test func anytimeExcludesInboxAndFuture() {
        let store = Store(inMemory: true)
        let project = store.addProject(name: "P")
        store.addItem(title: "en bandeja", in: .inbox)
        store.addItem(title: "para hoy", in: .today)
        store.addItem(title: "de proyecto sin fecha", in: .project(project.id))
        store.addItem(title: "futura", in: .upcoming)
        store.addItem(title: "aparcada", in: .someday)

        let titles = store.items(for: .anytime).map(\.title)
        #expect(titles.contains("para hoy"))
        #expect(titles.contains("de proyecto sin fecha"))
        #expect(!titles.contains("en bandeja"))
        #expect(!titles.contains("futura"))
        #expect(!titles.contains("aparcada"))
    }
}

/// Mover una tarea de lista: «mover» es cambiar los campos que la hacen caer en
/// esa consulta, porque las listas no son carpetas.
@MainActor
struct MoveTests {
    private func store() -> Store { Store(inMemory: true) }

    @Test func toTodayGivesItTodaysDate() {
        let s = store()
        let item = s.addItem(title: "x", in: .someday)
        s.move(item, to: .today)
        #expect(s.count(for: .today) == 1)
        #expect(s.count(for: .someday) == 0)
    }

    @Test func toUpcomingUsesTomorrowWhenUndated() {
        let s = store()
        let item = s.addItem(title: "x", in: .inbox)
        s.move(item, to: .upcoming)
        #expect(s.count(for: .upcoming) == 1)
    }

    /// Si ya estaba planificada para más adelante, mover a Próximamente no debe
    /// adelantarla a mañana.
    @Test func toUpcomingKeepsAnExistingFutureDate() {
        let s = store()
        let item = s.addItem(title: "x", in: .inbox)
        let enUnaSemana = Calendar.current.date(byAdding: .day, value: 7, to: .now)!
        s.schedule(item, to: enUnaSemana)
        s.move(s.items[0], to: .upcoming)
        let esperado = Calendar.current.startOfDay(for: enUnaSemana)
        #expect(s.items[0].when == esperado)
    }

    @Test func toSomedayParksAndClearsDate() {
        let s = store()
        let item = s.addItem(title: "x", in: .today)
        s.move(item, to: .someday)
        #expect(s.items[0].isSomeday)
        #expect(s.items[0].when == nil)
        #expect(s.count(for: .today) == 0)
    }

    /// A la bandeja se va sin nada decidido: ni fecha, ni aparcado, ni proyecto.
    @Test func toInboxClearsEverything() {
        let s = store()
        let p = s.addProject(name: "proyecto")
        let item = s.addItem(title: "x", in: .project(p.id))
        s.schedule(item, to: .now)
        s.move(s.items[0], to: .inbox)
        #expect(s.count(for: .inbox) == 1)
        #expect(s.items[0].projectID == nil)
        #expect(s.items[0].when == nil)
    }

    @Test func toProjectAssignsItKeepingTheDate() {
        let s = store()
        let p = s.addProject(name: "proyecto")
        let item = s.addItem(title: "x", in: .today)
        s.move(item, to: .project(p.id))
        #expect(s.items[0].projectID == p.id)
        #expect(s.count(for: .today) == 1)
    }

    /// Mover una completada a una lista de pendientes la reabre: si no, se
    /// movería a un sitio donde no aparece y parecería que se ha perdido.
    @Test func movingACompletedTaskReopensIt() {
        let s = store()
        let item = s.addItem(title: "x", in: .inbox)
        s.toggleComplete(item)
        #expect(s.count(for: .completed) == 1)
        s.move(s.items[0], to: .today)
        #expect(s.count(for: .completed) == 0)
        #expect(s.count(for: .today) == 1)
    }

    @Test func toCompletedMarksItDone() {
        let s = store()
        let item = s.addItem(title: "x", in: .today)
        s.move(item, to: .completed)
        #expect(s.count(for: .completed) == 1)
    }
}

/// Fechas límite: cuándo tiene que estar, distinto de cuándo pienso ponerme.
@MainActor
struct DeadlineTests {
    private func fecha(_ dias: Int) -> Date {
        Calendar.current.date(byAdding: .day, value: dias, to: .now)!
    }

    /// Es independiente de la planificación: se puede tener entrega el viernes
    /// sin haber decidido cuándo ponerse.
    @Test func deadlineIsIndependentOfScheduling() {
        let s = Store(inMemory: true)
        let t = s.addItem(title: "Entregar informe", in: .inbox)
        s.setDeadline(t, to: fecha(5))
        #expect(s.items[0].when == nil)
        #expect(s.items[0].deadline != nil)
        // Sigue en la bandeja: tener entrega no es haberla planificado.
        #expect(s.count(for: .inbox) == 1)
    }

    /// Una entrega que vence arrastra la tarea a Hoy aunque no estuviera
    /// planificada: si no saliera el día que toca, no serviría de nada.
    @Test func aDueDeadlinePullsTheTaskIntoToday() {
        let s = Store(inMemory: true)
        let t = s.addItem(title: "Entregar hoy", in: .inbox)
        #expect(s.count(for: .today) == 0)
        s.setDeadline(t, to: .now)
        #expect(s.count(for: .today) == 1)
    }

    @Test func anOverdueDeadlineAlsoPullsItIn() {
        let s = Store(inMemory: true)
        let t = s.addItem(title: "Se pasó", in: .inbox)
        s.setDeadline(t, to: fecha(-3))
        #expect(s.count(for: .today) == 1)
        #expect(s.items[0].isOverdue)
        #expect(s.items[0].deadlineIsDue)
    }

    /// Una entrega futura no adelanta nada.
    @Test func aFutureDeadlineDoesNotPullItIn() {
        let s = Store(inMemory: true)
        let t = s.addItem(title: "Para la semana que viene", in: .inbox)
        s.setDeadline(t, to: fecha(7))
        #expect(s.count(for: .today) == 0)
        #expect(!s.items[0].isOverdue)
        #expect(!s.items[0].deadlineIsDue)
    }

    /// Lo aparcado se respeta: aparcarlo fue una decisión explícita.
    @Test func parkedTasksStayParkedEvenIfOverdue() {
        let s = Store(inMemory: true)
        let t = s.addItem(title: "Aparcada con entrega", in: .someday)
        s.setDeadline(t, to: fecha(-2))
        #expect(s.count(for: .today) == 0)
        #expect(s.count(for: .someday) == 1)
    }

    /// Completar apaga el aviso: ya no hay nada que entregar.
    @Test func completingClearsTheUrgency() {
        let s = Store(inMemory: true)
        let t = s.addItem(title: "Entregada", in: .inbox)
        s.setDeadline(t, to: fecha(-1))
        s.toggleComplete(s.items[0])
        #expect(!s.items[0].isOverdue)
        #expect(s.count(for: .today) == 0)
    }

    @Test func clearingTheDeadlineRemovesItFromToday() {
        let s = Store(inMemory: true)
        let t = s.addItem(title: "x", in: .inbox)
        s.setDeadline(t, to: .now)
        #expect(s.count(for: .today) == 1)
        s.setDeadline(s.items[0], to: nil)
        #expect(s.count(for: .today) == 0)
    }
}

/// Tareas repetitivas: al completar una nace la siguiente, y la completada se
/// queda en el historial.
@MainActor
struct RecurrenceTests {
    @Test func completingSpawnsTheNextOne() {
        let s = Store(inMemory: true)
        var tarea = s.addItem(title: "Sacar la basura", in: .today)
        tarea.recurrence = .diaria
        s.update(tarea)

        s.toggleComplete(s.items[0])
        #expect(s.count(for: .completed) == 1)
        #expect(s.count(for: .today) == 0)   // la siguiente es mañana
        #expect(s.count(for: .upcoming) == 1)
        #expect(s.items(for: .upcoming)[0].recurrence == .diaria)
    }

    /// La sucesora hereda notas y proyecto: es la misma rutina otra vez.
    @Test func theSuccessorInheritsNotesAndProject() {
        let s = Store(inMemory: true)
        let p = s.addProject(name: "Casa")
        var tarea = s.addItem(title: "Regar las plantas", in: .project(p.id))
        tarea.notes = "Las del balcón también"
        tarea.recurrence = .semanal
        tarea.when = Calendar.current.startOfDay(for: .now)
        s.update(tarea)

        s.toggleComplete(s.items[0])
        let siguiente = s.items.first { !$0.isCompleted }
        #expect(siguiente?.notes == "Las del balcón también")
        #expect(siguiente?.projectID == p.id)
    }

    /// Se cuenta desde la fecha que tenía, no desde hoy: completar tarde una
    /// tarea semanal no debe desplazar su día para siempre.
    @Test func theNextDateCountsFromTheScheduledDayNotToday() {
        let s = Store(inMemory: true)
        let hace3 = Calendar.current.date(byAdding: .day, value: -3, to: .now)!
        var tarea = s.addItem(title: "Semanal", in: .inbox)
        tarea.recurrence = .semanal
        s.update(tarea)
        s.schedule(s.items[0], to: hace3)

        s.toggleComplete(s.items[0])
        let siguiente = s.items.first { !$0.isCompleted }
        let esperado = Recurrence.semanal.next(after: Calendar.current.startOfDay(for: hace3))
        #expect(siguiente?.when == esperado)
    }

    /// Una semanal de hoy trasladada a mañana vuelve dentro de siete días
    /// contados desde hoy, no desde mañana: trasladar una vuelta no mueve la
    /// serie.
    @Test func postponingAnOccurrenceKeepsTheSeriesDay() {
        let s = Store(inMemory: true)
        let cal = Calendar.current
        let hoy = cal.startOfDay(for: .now)
        let manana = cal.date(byAdding: .day, value: 1, to: hoy)!
        let t = s.addItem(title: "Semanal de hoy", in: .today)
        s.setRecurrence(t, to: .semanal)

        s.schedule(s.items[0], to: manana)
        #expect(s.items[0].recurrenceAnchor == hoy)

        s.toggleComplete(s.items[0], momento: manana)
        let siguiente = s.items.first { !$0.isCompleted }
        #expect(siguiente?.when == Recurrence.semanal.next(after: hoy))
        #expect(siguiente?.recurrenceAnchor == nil)
    }

    /// Trasladarla dos veces no cambia el día que le tocaba, y devolverla a su
    /// día deja de necesitar el apunte.
    @Test func theAnchorIsTheFirstDayNotTheLastMove() {
        let s = Store(inMemory: true)
        let cal = Calendar.current
        let hoy = cal.startOfDay(for: .now)
        let t = s.addItem(title: "Semanal", in: .today)
        s.setRecurrence(t, to: .semanal)

        s.schedule(s.items[0], to: cal.date(byAdding: .day, value: 1, to: hoy)!)
        s.schedule(s.items[0], to: cal.date(byAdding: .day, value: 3, to: hoy)!)
        #expect(s.items[0].recurrenceAnchor == hoy)
        // Pasar por «Algún día» tampoco lo pierde.
        s.park(s.items[0])
        #expect(s.items[0].recurrenceAnchor == hoy)

        s.schedule(s.items[0], to: hoy)
        #expect(s.items[0].recurrenceAnchor == nil)
    }

    /// «Repetir desde aquí» sí mueve la serie: es el cambio para siempre.
    @Test func repeatingFromHereMovesTheSeries() {
        let s = Store(inMemory: true)
        let cal = Calendar.current
        let hoy = cal.startOfDay(for: .now)
        let manana = cal.date(byAdding: .day, value: 1, to: hoy)!
        let t = s.addItem(title: "Pasa a los jueves", in: .today)
        s.setRecurrence(t, to: .semanal)
        s.schedule(s.items[0], to: manana)

        s.repetirDesdeAqui(s.items[0])
        #expect(s.items[0].recurrenceAnchor == nil)
        s.toggleComplete(s.items[0], momento: manana)
        let siguiente = s.items.first { !$0.isCompleted }
        #expect(siguiente?.when == Recurrence.semanal.next(after: manana))
    }

    /// Una tarea que no se repite no apunta nada al trasladarla.
    @Test func nonRecurringTasksKeepNoAnchor() {
        let s = Store(inMemory: true)
        let t = s.addItem(title: "Normal", in: .today)
        s.schedule(t, to: Calendar.current.date(byAdding: .day, value: 2, to: .now)!)
        #expect(s.items[0].recurrenceAnchor == nil)
    }

    /// Una tarea escrita por una versión que no conoce el campo se lee igual,
    /// y el campo sobrevive a guardarla y leerla.
    @Test func theAnchorRoundTrips() throws {
        var t = Item(title: "x")
        t.recurrence = .semanal
        t.recurrenceAnchor = Calendar.current.startOfDay(for: .now)
        let datos = try JSONEncoder().encode(t)
        #expect(try JSONDecoder().decode(Item.self, from: datos).recurrenceAnchor == t.recurrenceAnchor)
        let viejo = Data(#"{"title":"y","recurrence":"semanal"}"#.utf8)
        #expect(try JSONDecoder().decode(Item.self, from: viejo).recurrenceAnchor == nil)
    }

    /// Marcar y desmarcar no debe dejar copias acumuladas.
    @Test func uncompletingRetiresTheSpawnedSuccessor() {
        let s = Store(inMemory: true)
        var tarea = s.addItem(title: "Repetitiva", in: .today)
        tarea.recurrence = .diaria
        s.update(tarea)

        s.toggleComplete(s.items[0])
        #expect(s.items.filter { !$0.isCompleted }.count == 1)
        s.toggleComplete(s.items.first { $0.isCompleted }!)
        #expect(s.items.filter { !$0.isCompleted }.count == 1)
        #expect(s.count(for: .completed) == 0)
    }

    /// Una tarea sin repetición no genera nada.
    @Test func nonRecurringTasksSpawnNothing() {
        let s = Store(inMemory: true)
        let tarea = s.addItem(title: "Normal", in: .today)
        s.toggleComplete(tarea)
        #expect(s.items.count == 1)
    }

    /// Con fecha de fin, la serie para: la última se completa y no nace otra.
    @Test func recurrenceStopsAtItsEndDate() {
        let s = Store(inMemory: true)
        let cal = Calendar.current
        var tarea = s.addItem(title: "Diaria hasta mañana", in: .today)
        tarea.recurrence = .diaria
        tarea.when = cal.startOfDay(for: .now)
        tarea.recurrenceEnd = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: .now))
        s.update(tarea)

        // Primera: la siguiente cae mañana, que aún entra.
        s.toggleComplete(s.items[0])
        #expect(s.items.filter { !$0.isCompleted }.count == 1)

        // Segunda: la siguiente caería pasado mañana, ya fuera de plazo.
        s.toggleComplete(s.items.first { !$0.isCompleted }!)
        #expect(s.items.filter { !$0.isCompleted }.isEmpty)
        #expect(s.count(for: .completed) == 2)
    }

    /// La sucesora hereda el fin: si no, la serie sería infinita a la segunda.
    @Test func theSuccessorInheritsTheEndDate() {
        let s = Store(inMemory: true)
        let fin = Calendar.current.date(byAdding: .day, value: 30, to: .now)!
        var tarea = s.addItem(title: "Semanal", in: .today)
        tarea.recurrence = .semanal
        tarea.recurrenceEnd = Calendar.current.startOfDay(for: fin)
        s.update(tarea)

        s.toggleComplete(s.items[0])
        let siguiente = s.items.first { !$0.isCompleted }
        #expect(siguiente?.recurrenceEnd == Calendar.current.startOfDay(for: fin))
    }

    /// Sin fecha de fin no acaba nunca, que es el caso normal.
    @Test func withoutAnEndDateItNeverStops() {
        let s = Store(inMemory: true)
        var tarea = s.addItem(title: "Para siempre", in: .today)
        tarea.recurrence = .diaria
        s.update(tarea)
        for _ in 1...5 {
            s.toggleComplete(s.items.first { !$0.isCompleted }!)
        }
        #expect(s.items.filter { !$0.isCompleted }.count == 1)
        #expect(s.count(for: .completed) == 5)
    }

    /// Quitar la repetición borra su fin: un «hasta» suelto no significa nada.
    @Test func removingRecurrenceClearsItsEnd() {
        let s = Store(inMemory: true)
        let t = s.addItem(title: "x", in: .today)
        s.setRecurrence(t, to: .semanal)
        s.setRecurrenceEnd(s.items[0], to: Date())
        #expect(s.items[0].recurrenceEnd != nil)
        s.setRecurrence(s.items[0], to: nil)
        #expect(s.items[0].recurrenceEnd == nil)
    }

    @Test func nextDatesAreCorrect() {
        let cal = Calendar.current
        let base = cal.startOfDay(for: Date(timeIntervalSince1970: 1_780_000_000))
        #expect(Recurrence.diaria.next(after: base) == cal.date(byAdding: .day, value: 1, to: base))
        #expect(Recurrence.semanal.next(after: base) == cal.date(byAdding: .weekOfYear, value: 1, to: base))
        #expect(Recurrence.mensual.next(after: base) == cal.date(byAdding: .month, value: 1, to: base))
        #expect(Recurrence.anual.next(after: base) == cal.date(byAdding: .year, value: 1, to: base))
    }
}

/// La purga de lápidas: dejan de proteger cuando todos los dispositivos ya han
/// visto el borrado, y a partir de ahí solo estorban.
@MainActor
struct TombstoneTests {
    private func tempRoot() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("PautaLapidas-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func archivos(_ root: URL) -> Int {
        ((try? FileManager.default.contentsOfDirectory(
            at: root.appendingPathComponent("items"), includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }.count
    }

    @Test func removesTombstonesPastRetention() throws {
        let root = tempRoot()
        let store = Store(root: root)
        store.addItem(title: "se queda", in: .inbox)
        let vieja = store.addItem(title: "borrada hace mucho", in: .inbox)
        store.delete(vieja)
        #expect(archivos(root) == 2)

        // 40 días después.
        let futuro = Date().addingTimeInterval(40 * 24 * 3600)
        #expect(store.purgeOldTombstones(now: futuro) == 1)
        #expect(archivos(root) == 1)
        #expect(Store(root: root).items.map(\.title) == ["se queda"])
    }

    /// Una lápida reciente no se toca: es justo cuando hace falta.
    @Test func keepsRecentTombstones() throws {
        let root = tempRoot()
        let store = Store(root: root)
        let borrada = store.addItem(title: "recién borrada", in: .inbox)
        store.delete(borrada)
        #expect(store.purgeOldTombstones() == 0)
        #expect(archivos(root) == 1)
    }

    /// Las tareas vivas nunca se tocan, por antiguas que sean.
    @Test func neverTouchesLiveItems() throws {
        let root = tempRoot()
        let store = Store(root: root)
        store.addItem(title: "viva y vieja", in: .inbox)
        store.toggleComplete(store.items[0])
        let futuro = Date().addingTimeInterval(365 * 24 * 3600)
        #expect(store.purgeOldTombstones(now: futuro) == 0)
        #expect(archivos(root) == 1)
        // Las completadas se conservan: son historial, no basura.
        #expect(Store(root: root).count(for: .completed) == 1)
    }
}

/// El orden manual: prioridad arrastrando.
@MainActor
struct OrderingTests {
    private func tempRoot() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("PautaOrden-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func newItemsGoToTheEnd() {
        let s = Store(inMemory: true)
        s.addItem(title: "a", in: .inbox)
        s.addItem(title: "b", in: .inbox)
        s.addItem(title: "c", in: .inbox)
        #expect(s.items(for: .inbox).map(\.title) == ["a", "b", "c"])
    }

    @Test func placingBeforeMovesIt() {
        let s = Store(inMemory: true)
        s.addItem(title: "a", in: .inbox)
        s.addItem(title: "b", in: .inbox)
        let c = s.addItem(title: "c", in: .inbox)
        s.place(c, before: s.items(for: .inbox)[0], in: .inbox)
        #expect(s.items(for: .inbox).map(\.title) == ["c", "a", "b"])
    }

    @Test func placingWithoutTargetSendsItToTheEnd() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "a", in: .inbox)
        s.addItem(title: "b", in: .inbox)
        s.place(a, before: nil, in: .inbox)
        #expect(s.items(for: .inbox).map(\.title) == ["b", "a"])
    }

    /// Reordenar debe escribir un solo archivo: con la carpeta sincronizada,
    /// reasignar posiciones a toda la lista sería tráfico por nada.
    @Test func reorderingWritesOnlyOneFile() throws {
        let root = tempRoot()
        let s = Store(root: root)
        s.addItem(title: "a", in: .inbox)
        let b = s.addItem(title: "b", in: .inbox)
        s.addItem(title: "c", in: .inbox)

        let fileA = root.appendingPathComponent("items/\(s.items(for: .inbox)[0].id.uuidString).json")
        let antes = try Data(contentsOf: fileA)
        s.place(b, before: nil, in: .inbox)
        #expect(try Data(contentsOf: fileA) == antes)
        #expect(s.items(for: .inbox).map(\.title) == ["a", "c", "b"])
    }

    /// Datos anteriores al campo valen todas 0; hay que poder reordenarlos.
    @Test func canReorderDataSavedBeforePositionsExisted() throws {
        let root = tempRoot()
        let itemsDir = root.appendingPathComponent("items", isDirectory: true)
        try FileManager.default.createDirectory(at: itemsDir, withIntermediateDirectories: true)
        for (i, titulo) in ["a", "b", "c"].enumerated() {
            let id = UUID()
            let fecha = "2026-08-2\(i)T10:00:00Z"
            let json = #"{"id":"\#(id.uuidString)","title":"\#(titulo)","createdAt":"\#(fecha)"}"#
            try json.write(to: itemsDir.appendingPathComponent("\(id.uuidString).json"),
                           atomically: true, encoding: .utf8)
        }
        let s = Store(root: root)
        #expect(s.items(for: .inbox).map(\.title) == ["a", "b", "c"])
        let c = s.items(for: .inbox)[2]
        s.place(c, before: s.items(for: .inbox)[0], in: .inbox)
        #expect(s.items(for: .inbox).map(\.title) == ["c", "a", "b"])
        // Y sobrevive a recargar.
        #expect(Store(root: root).items(for: .inbox).map(\.title) == ["c", "a", "b"])
    }
}

/// Arrastrar en «Próximamente», donde soltar dice también en qué día.
@MainActor
struct UpcomingDropTests {
    private func dia(_ n: Int) -> Date {
        let cal = Calendar.current
        return cal.startOfDay(for: cal.date(byAdding: .day, value: n, to: .now)!)
    }

    @Test func droppingOnAnotherDayChangesTheDate() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "a", in: .inbox)
        let b = s.addItem(title: "b", in: .inbox)
        s.schedule(a, to: dia(1))
        s.schedule(b, to: dia(3))

        s.place(a, before: s.items(for: .upcoming).first { $0.title == "b" }, in: .upcoming)
        #expect(s.items(for: .upcoming).first { $0.title == "a" }?.day == dia(3))
    }

    @Test func andItLandsExactlyWhereYouDroppedIt() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "a", in: .inbox)
        let b = s.addItem(title: "b", in: .inbox)
        let c = s.addItem(title: "c", in: .inbox)
        s.schedule(a, to: dia(1))
        s.schedule(b, to: dia(3))
        s.schedule(c, to: dia(3))

        s.place(a, before: s.items(for: .upcoming).first { $0.title == "c" }, in: .upcoming)
        #expect(s.items(for: .upcoming).map(\.title) == ["b", "a", "c"])
    }

    /// Las posiciones son globales y el orden de la lista lo manda la fecha, así
    /// que la fila de encima de la primera tarea de un día es de otro día. Si el
    /// punto medio se calculara con ella, soltar sobre la primera de un día
    /// podría dejar la tarea detrás.
    @Test func neighboursAreTakenFromTheTargetDayOnly() {
        let s = Store(inMemory: true)
        // x se crea primero, así que tiene la posición más baja pese a caer el
        // último día: es justo el caso que rompía la cuenta.
        let x = s.addItem(title: "x", in: .inbox)
        let y = s.addItem(title: "y", in: .inbox)
        let z = s.addItem(title: "z", in: .inbox)
        s.schedule(x, to: dia(3))
        s.schedule(y, to: dia(1))
        s.schedule(z, to: dia(5))
        #expect(s.items(for: .upcoming).map(\.title) == ["y", "x", "z"])

        s.place(z, before: s.items(for: .upcoming).first { $0.title == "x" }, in: .upcoming)
        #expect(s.items(for: .upcoming).map(\.title) == ["y", "z", "x"])
    }

    /// En las listas sin agrupar soltar sigue siendo solo prioridad: cambiarles
    /// la fecha las sacaría de la lista que estás mirando.
    @Test func droppingInsideTodayLeavesDatesAlone() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "a", in: .inbox)
        let b = s.addItem(title: "b", in: .inbox)
        s.schedule(a, to: dia(0))
        s.schedule(b, to: dia(-2))

        s.place(a, before: s.items(for: .today).first { $0.title == "b" }, in: .today)
        #expect(s.items(for: .today).map(\.title) == ["a", "b"])
        #expect(s.items(for: .today).first { $0.title == "a" }?.day == dia(0))
    }

    /// Soltar en el hueco del final no señala ningún día: es prioridad y nada más.
    @Test func droppingAtTheEndKeepsTheDay() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "a", in: .inbox)
        let b = s.addItem(title: "b", in: .inbox)
        s.schedule(a, to: dia(1))
        s.schedule(b, to: dia(3))

        s.place(a, before: nil, in: .upcoming)
        #expect(s.items(for: .upcoming).first { $0.title == "a" }?.day == dia(1))
    }

    /// Aparcada en «Algún día» y con fecha a la vez sería contradictorio.
    @Test func aParkedTaskDroppedOnADayComesBack() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "a", in: .inbox)
        let b = s.addItem(title: "b", in: .inbox)
        s.move(a, to: .someday)
        s.schedule(b, to: dia(3))

        s.place(a, before: s.items(for: .upcoming).first { $0.title == "b" }, in: .upcoming)
        let movida = s.items.first { $0.title == "a" }
        #expect(movida?.isSomeday == false)
        #expect(movida?.day == dia(3))
    }
}

/// La persistencia: un archivo por objeto, lápidas y migración.
@MainActor
struct PersistenceTests {
    /// Carpeta nueva y vacía por test, para que no se pisen entre ellos.
    private func tempRoot() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("PautaTests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func roundTrip() throws {
        let root = tempRoot()
        do {
            let store = Store(root: root)
            store.addItem(title: "Comprar pan", in: .inbox)
            store.addItem(title: "Llamar al banco", in: .today)
            let project = store.addProject(name: "Mudanza")
            store.setIcon(project, to: "📦")
        }
        let reloaded = Store(root: root)
        #expect(reloaded.items.map(\.title) == ["Comprar pan", "Llamar al banco"])
        #expect(reloaded.projects.map(\.name) == ["Mudanza"])
        #expect(reloaded.projects.first?.icon == "📦")
        #expect(reloaded.count(for: .today) == 1)
    }

    @Test func oneFilePerObject() throws {
        let root = tempRoot()
        let store = Store(root: root)
        store.addItem(title: "una", in: .inbox)
        store.addItem(title: "otra", in: .inbox)
        store.addProject(name: "proyecto")

        let items = try FileManager.default.contentsOfDirectory(
            at: root.appendingPathComponent("items"), includingPropertiesForKeys: nil)
        let projects = try FileManager.default.contentsOfDirectory(
            at: root.appendingPathComponent("projects"), includingPropertiesForKeys: nil)
        #expect(items.filter { $0.pathExtension == "json" }.count == 2)
        #expect(projects.filter { $0.pathExtension == "json" }.count == 1)
    }

    /// Borrar deja lápida: al recargar, la tarea no vuelve.
    @Test func deletionLeavesTombstoneAndDoesNotResurrect() throws {
        let root = tempRoot()
        let doomed: Item
        do {
            let store = Store(root: root)
            store.addItem(title: "se queda", in: .inbox)
            doomed = store.addItem(title: "se borra", in: .inbox)
            store.delete(doomed)
            #expect(store.items.map(\.title) == ["se queda"])
        }
        // El archivo sigue existiendo, con la lápida puesta.
        let file = root.appendingPathComponent("items/\(doomed.id.uuidString).json")
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(try String(contentsOf: file, encoding: .utf8).contains("deletedAt"))

        let reloaded = Store(root: root)
        #expect(reloaded.items.map(\.title) == ["se queda"])
    }

    /// El decodificador tolerante: un archivo sin los campos nuevos se lee.
    @Test func readsFilesMissingNewerFields() throws {
        let root = tempRoot()
        let itemsDir = root.appendingPathComponent("items", isDirectory: true)
        try FileManager.default.createDirectory(at: itemsDir, withIntermediateDirectories: true)
        let id = UUID()
        let minimal = #"{"id":"\#(id.uuidString)","title":"Del pasado"}"#
        try minimal.write(to: itemsDir.appendingPathComponent("\(id.uuidString).json"),
                          atomically: true, encoding: .utf8)

        let store = Store(root: root)
        #expect(store.items.map(\.title) == ["Del pasado"])
        #expect(store.items.first?.isSomeday == false)
        #expect(store.items.first?.deletedAt == nil)
    }

    /// Un archivo corrupto se salta y no arrastra al resto.
    @Test func corruptFileDoesNotLoseTheRest() throws {
        let root = tempRoot()
        do {
            let store = Store(root: root)
            store.addItem(title: "sana", in: .inbox)
        }
        let itemsDir = root.appendingPathComponent("items", isDirectory: true)
        try "{ esto no es json".write(to: itemsDir.appendingPathComponent("\(UUID().uuidString).json"),
                                     atomically: true, encoding: .utf8)

        let store = Store(root: root)
        #expect(store.items.map(\.title) == ["sana"])
    }

    /// Migración desde el JSON único, dejando el original como respaldo.
    @Test func migratesFromSingleBlob() throws {
        let root = tempRoot()
        let a = UUID(), b = UUID(), p = UUID()
        let blob = """
        {
          "items": [
            {"id":"\(a.uuidString)","title":"vieja uno"},
            {"id":"\(b.uuidString)","title":"vieja dos","isCompleted":true}
          ],
          "projects": [{"id":"\(p.uuidString)","name":"Proyecto viejo"}]
        }
        """
        let legacy = root.appendingPathComponent("data.json")
        try blob.write(to: legacy, atomically: true, encoding: .utf8)

        let store = Store(root: root)
        #expect(Set(store.items.map(\.title)) == ["vieja uno", "vieja dos"])
        #expect(store.projects.map(\.name) == ["Proyecto viejo"])
        #expect(store.count(for: .completed) == 1)
        // El blob original se conserva.
        #expect(FileManager.default.fileExists(atPath: legacy.path))
        // Y no se vuelve a migrar encima de lo que ya hay.
        let again = Store(root: root)
        #expect(again.items.count == 2)
    }

    /// Mutar una tarea no debe reescribir el archivo de las demás: con la
    /// carpeta sincronizada, tocar archivos intactos hace trabajar de más a
    /// iCloud y multiplica las ocasiones de conflicto.
    @Test func mutatingOneItemLeavesTheOthersUntouched() throws {
        let root = tempRoot()
        let store = Store(root: root)
        let a = store.addItem(title: "la que cambia", in: .inbox)
        let b = store.addItem(title: "la que no", in: .inbox)

        let fileB = root.appendingPathComponent("items/\(b.id.uuidString).json")
        let antes = try Data(contentsOf: fileB)

        store.toggleComplete(a)

        let despues = try Data(contentsOf: fileB)
        #expect(antes == despues)
        // Y la que sí cambió, cambió.
        let fileA = root.appendingPathComponent("items/\(a.id.uuidString).json")
        #expect(try String(contentsOf: fileA, encoding: .utf8).contains("completedAt"))
    }

    /// La migración debe conservar el orden que tenía el blob, aunque sus fechas
    /// empaten: si no, la lista del usuario aparece revuelta tras actualizar.
    @Test func migrationPreservesOrderDespiteTiedDates() throws {
        let root = tempRoot()
        let titulos = ["primera", "segunda", "tercera", "cuarta", "quinta"]
        let mismaFecha = "2026-08-23T14:20:28Z"
        let items = titulos.map {
            #"{"id":"\#(UUID().uuidString)","title":"\#($0)","createdAt":"\#(mismaFecha)"}"#
        }
        let blob = #"{"items":[\#(items.joined(separator: ","))],"projects":[]}"#
        try blob.write(to: root.appendingPathComponent("data.json"),
                       atomically: true, encoding: .utf8)

        let store = Store(root: root)
        #expect(store.items.map(\.title) == titulos)
        // Y sigue igual al recargar desde los archivos ya troceados.
        let reloaded = Store(root: root)
        #expect(reloaded.items.map(\.title) == titulos)
    }

    /// Recargar recoge lo que otro escribió en la misma carpeta: es el caso de
    /// dos dispositivos sincronizando.
    @Test func reloadPicksUpExternalChanges() throws {
        let root = tempRoot()
        let mio = Store(root: root)
        mio.addItem(title: "la mía", in: .inbox)

        // Otro «dispositivo» escribe en la misma carpeta.
        let otro = Store(root: root)
        otro.addItem(title: "la del otro", in: .inbox)

        #expect(mio.items.map(\.title) == ["la mía"])
        mio.reload()
        #expect(mio.items.map(\.title) == ["la mía", "la del otro"])
    }

    /// Un borrado hecho fuera se refleja al recargar, y no reaparece.
    @Test func reloadPicksUpExternalDeletion() throws {
        let root = tempRoot()
        let mio = Store(root: root)
        let doomed = mio.addItem(title: "se borra fuera", in: .inbox)
        mio.addItem(title: "se queda", in: .inbox)

        let otro = Store(root: root)
        otro.delete(otro.items.first { $0.id == doomed.id }!)

        mio.reload()
        #expect(mio.items.map(\.title) == ["se queda"])
    }

    /// Recargar sin cambios no debe alterar nada: las escrituras de la propia
    /// app disparan el vigilante, y una recarga que reasigna en vano refrescaría
    /// la interfaz e interrumpiría una edición en curso.
    @Test func reloadWithoutChangesIsIdempotent() throws {
        let root = tempRoot()
        let store = Store(root: root)
        store.addItem(title: "una", in: .inbox)
        store.addItem(title: "otra", in: .today)

        let antesItems = store.items
        let antesProyectos = store.projects
        store.reload()
        #expect(store.items == antesItems)
        #expect(store.projects == antesProyectos)
    }

    @Test func inMemoryWritesNothing() throws {
        let root = tempRoot()
        let store = Store(inMemory: true, root: root)
        store.addItem(title: "fantasma", in: .inbox)
        let contents = try FileManager.default.contentsOfDirectory(atPath: root.path)
        #expect(contents.isEmpty)
    }
}

/// La recarga incremental: releer solo lo que cambió.
///
/// Se comprueba por la puerta de atrás: se estropea el contenido de un archivo
/// **sin tocar su sello** —misma fecha de modificación y mismo tamaño—. Si la
/// tarea sigue entera, es que nadie volvió a abrirlo.
@MainActor
struct IncrementalLoadTests {
    private func tempRoot() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("PautaIncr-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func archivo(_ root: URL, _ id: UUID) -> URL {
        root.appendingPathComponent("items/\(id.uuidString).json")
    }

    /// Una fecha redonda, puesta a mano. Conservar la real leyéndola y
    /// volviéndola a escribir no sirve: `Date` es un `Double` de segundos y no
    /// representa exactamente los nanosegundos del archivo, así que la fecha
    /// vuelve distinta unas veces sí y otras no, y el test sale intermitente.
    private static let fechaFija = Date(timeIntervalSince1970: 1_700_000_000)

    private func fija(_ file: URL) throws {
        try FileManager.default.setAttributes([.modificationDate: Self.fechaFija],
                                              ofItemAtPath: file.path)
    }

    /// Lo que no se ha tocado sale de la caché, y lo que se toca se abre.
    ///
    /// Antes esto se probaba escribiendo basura con la misma fecha y tamaño y
    /// comprobando que **no** se leía. Era justo el fallo: iCloud hace eso mismo
    /// con las versiones que llegan del teléfono, y la app se quedaba con lo
    /// viejo. Ahora se cuentan las lecturas.
    @Test func unchangedFilesAreNotReadAgain() throws {
        let root = tempRoot()
        let store = Store(root: root)
        let a = store.addItem(title: "intacta", in: .inbox)
        store.addItem(title: "otra", in: .inbox)
        // Dos caminos para llenar la caché: quien escribió el archivo y quien
        // solo lo leyó. Los dos tienen que quedar sellados igual.
        let otro = Store(root: root)

        let antes = (store.lecturas, otro.lecturas)
        store.reload()
        otro.reload()
        #expect(store.lecturas == antes.0, "releyó lo que había escrito él")
        #expect(otro.lecturas == antes.1, "releyó lo que no había cambiado")

        var tocada = otro.items.first { $0.id == a.id }!
        tocada.title = "tocada"
        otro.update(tocada)
        store.reload()
        #expect(store.lecturas == antes.0 + 1, "tenía que abrir solo la tocada")
        #expect(store.items.contains { $0.title == "tocada" })
    }

    /// El tamaño forma parte del sello porque dos escrituras seguidas pueden
    /// caer en la misma fecha de modificación.
    @Test func aChangeOfSizeIsEnoughToReread() throws {
        let root = tempRoot()
        let store = Store(root: root)
        let a = store.addItem(title: "vieja", in: .inbox)
        let file = archivo(root, a.id)
        let bytes = try Data(contentsOf: file).count

        try fija(file)
        store.reload()

        let json = #"{"id":"\#(a.id.uuidString)","title":"nueva","createdAt":"2026-01-01T00:00:00Z"}"#
        #expect(Data(json.utf8).count != bytes)
        try Data(json.utf8).write(to: file)
        try fija(file)

        store.reload()
        #expect(store.items(for: .inbox).map(\.title) == ["nueva"])
    }

    /// Un archivo que desaparece sale de la caché aunque nunca se relea.
    @Test func aDeletedFileLeavesTheCache() throws {
        let root = tempRoot()
        let store = Store(root: root)
        let a = store.addItem(title: "efímera", in: .inbox)
        store.addItem(title: "queda", in: .inbox)

        try FileManager.default.removeItem(at: archivo(root, a.id))
        store.reload()
        #expect(store.items(for: .inbox).map(\.title) == ["queda"])
    }
}

/// El orden de los proyectos en la barra lateral: a mano o alfabético.
@MainActor
struct ProjectOrderingTests {
    private func tempRoot() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("PautaProy-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func newProjectsGoToTheEnd() {
        let s = Store(inMemory: true)
        s.addProject(name: "uno")
        s.addProject(name: "dos")
        s.addProject(name: "tres")
        #expect(s.projects.map(\.name) == ["uno", "dos", "tres"])
    }

    @Test func placingBeforeMovesIt() {
        let s = Store(inMemory: true)
        s.addProject(name: "uno")
        s.addProject(name: "dos")
        let tres = s.addProject(name: "tres")
        s.place(tres, before: s.projects[0])
        #expect(s.projects.map(\.name) == ["tres", "uno", "dos"])
    }

    @Test func placingWithoutTargetSendsItToTheEnd() {
        let s = Store(inMemory: true)
        let uno = s.addProject(name: "uno")
        s.addProject(name: "dos")
        s.place(uno, before: nil)
        #expect(s.projects.map(\.name) == ["dos", "uno"])
    }

    /// Mover uno escribe un archivo, no la lista entera.
    @Test func reorderingWritesOnlyOneFile() throws {
        let root = tempRoot()
        let s = Store(root: root)
        s.addProject(name: "uno")
        let dos = s.addProject(name: "dos")
        s.addProject(name: "tres")

        let primero = root.appendingPathComponent("projects/\(s.projects[0].id.uuidString).json")
        let antes = try Data(contentsOf: primero)
        s.place(dos, before: nil)
        #expect(try Data(contentsOf: primero) == antes)
        #expect(s.projects.map(\.name) == ["uno", "tres", "dos"])
    }

    @Test func theOrderSurvivesAReload() throws {
        let root = tempRoot()
        let s = Store(root: root)
        s.addProject(name: "uno")
        s.addProject(name: "dos")
        let tres = s.addProject(name: "tres")
        s.place(tres, before: s.projects[0])
        #expect(Store(root: root).projects.map(\.name) == ["tres", "uno", "dos"])
    }

    /// El alfabético es el del idioma: la ñ va tras la n y los acentos cuentan
    /// como su letra. Comparando cadenas con `<` irían las dos al final.
    @Test func alphabeticalUsesTheLanguagesOrder() {
        let s = Store(inMemory: true)
        for nombre in ["Zeta", "ñu", "banco", "Ávila", "Casa"] { s.addProject(name: nombre) }
        s.sortAlphabetically()
        #expect(s.projects.map(\.name) == ["Ávila", "banco", "Casa", "ñu", "Zeta"])
    }

    /// Ordenar dos veces seguidas no debe reescribir nada la segunda: con la
    /// carpeta sincronizada, cada archivo tocado es tráfico y una ocasión de
    /// conflicto.
    @Test func sortingTwiceWritesNothingTheSecondTime() throws {
        let root = tempRoot()
        let s = Store(root: root)
        for nombre in ["Zeta", "banco", "Casa"] { s.addProject(name: nombre) }
        s.sortAlphabetically()

        let dir = root.appendingPathComponent("projects")
        let archivos = try FileManager.default.contentsOfDirectory(at: dir,
                                                                   includingPropertiesForKeys: nil)
        let antes = try archivos.map { try Data(contentsOf: $0) }
        s.sortAlphabetically()
        #expect(try archivos.map { try Data(contentsOf: $0) } == antes)
    }

    /// Los proyectos guardados antes de que existiera el campo valen todos 0, y
    /// entre dos ceros no hay punto medio: sin renumerarlos el primer arrastre
    /// no movería nada.
    @Test func canReorderProjectsSavedBeforePositionsExisted() throws {
        let root = tempRoot()
        let dir = root.appendingPathComponent("projects", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (i, nombre) in ["uno", "dos", "tres"].enumerated() {
            let id = UUID()
            let json = #"{"id":"\#(id.uuidString)","name":"\#(nombre)","createdAt":"2026-08-2\#(i)T10:00:00Z"}"#
            try json.write(to: dir.appendingPathComponent("\(id.uuidString).json"),
                           atomically: true, encoding: .utf8)
        }
        let s = Store(root: root)
        #expect(s.projects.map(\.name) == ["uno", "dos", "tres"])
        s.place(s.projects[2], before: s.projects[0])
        #expect(s.projects.map(\.name) == ["tres", "uno", "dos"])
        #expect(Store(root: root).projects.map(\.name) == ["tres", "uno", "dos"])
    }
}

/// Áreas: cajones de proyectos.
@MainActor
struct AreaTests {
    private func tempRoot() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("PautaArea-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func anAreaShowsWhatItsProjectsHavePending() {
        let s = Store(inMemory: true)
        let casa = s.addArea(name: "Casa")
        let mudanza = s.addProject(name: "Mudanza")
        let bici = s.addProject(name: "Bicicleta")
        let trabajo = s.addProject(name: "Trabajo")
        s.move(mudanza, toArea: casa.id)
        s.move(bici, toArea: casa.id)

        s.addItem(title: "cajas", in: .project(mudanza.id))
        s.addItem(title: "cadena", in: .project(bici.id))
        s.addItem(title: "informe", in: .project(trabajo.id))

        #expect(Set(s.items(for: .area(casa.id)).map(\.title)) == ["cajas", "cadena"])
        #expect(s.count(for: .area(casa.id)) == 2)
    }

    @Test func completedTasksDoNotCount() {
        let s = Store(inMemory: true)
        let casa = s.addArea(name: "Casa")
        let p = s.addProject(name: "Mudanza")
        s.move(p, toArea: casa.id)
        let cajas = s.addItem(title: "cajas", in: .project(p.id))
        s.toggleComplete(cajas)
        #expect(s.items(for: .area(casa.id)).isEmpty)
    }

    /// Sacar un proyecto de un área lo saca también de su lista.
    @Test func takingAProjectOutEmptiesTheArea() {
        let s = Store(inMemory: true)
        let casa = s.addArea(name: "Casa")
        let p = s.addProject(name: "Mudanza")
        s.move(p, toArea: casa.id)
        s.addItem(title: "cajas", in: .project(p.id))
        #expect(s.count(for: .area(casa.id)) == 1)

        s.move(p, toArea: nil)
        #expect(s.count(for: .area(casa.id)) == 0)
        #expect(s.projects(in: nil).map(\.name) == ["Mudanza"])
    }

    /// Borrar el área no se lleva por delante lo que había dentro: agrupa, no
    /// contiene. Perder proyectos enteros por borrar un cajón sería difícil de
    /// deshacer.
    @Test func deletingAnAreaKeepsItsProjects() {
        let s = Store(inMemory: true)
        let casa = s.addArea(name: "Casa")
        let p = s.addProject(name: "Mudanza")
        s.move(p, toArea: casa.id)
        let tarea = s.addItem(title: "cajas", in: .project(p.id))

        s.delete(casa)
        #expect(s.areas.isEmpty)
        #expect(s.projects.map(\.name) == ["Mudanza"])
        #expect(s.projects(in: nil).count == 1)
        #expect(s.items(for: .project(p.id)).map(\.id) == [tarea.id])
    }

    @Test func anAreaAcceptsNoTasksOfItsOwn() {
        let s = Store(inMemory: true)
        let casa = s.addArea(name: "Casa")
        s.addItem(title: "suelta", in: .area(casa.id))
        // Nace sin proyecto, así que cae en la bandeja y no en el área.
        #expect(s.items(for: .inbox).map(\.title) == ["suelta"])
        #expect(s.items(for: .area(casa.id)).isEmpty)
        #expect(Perspective.area(casa.id).acceptsNewItems == false)
    }

    @Test func areasReorderAndSurviveAReload() throws {
        let root = tempRoot()
        let s = Store(root: root)
        s.addArea(name: "Casa")
        s.addArea(name: "Trabajo")
        let estudios = s.addArea(name: "Estudios")
        s.place(estudios, before: s.areas[0])
        #expect(s.areas.map(\.name) == ["Estudios", "Casa", "Trabajo"])
        #expect(Store(root: root).areas.map(\.name) == ["Estudios", "Casa", "Trabajo"])
    }

    @Test func membershipSurvivesAReload() throws {
        let root = tempRoot()
        let s = Store(root: root)
        let casa = s.addArea(name: "Casa")
        let p = s.addProject(name: "Mudanza")
        s.move(p, toArea: casa.id)

        let otro = Store(root: root)
        #expect(otro.projects(in: casa.id).map(\.name) == ["Mudanza"])
        #expect(otro.projects(in: nil).isEmpty)
    }

    /// El alfabético ordena los proyectos dentro de su grupo, no en una sola
    /// lista: en la barra lateral se leen por grupos.
    @Test func alphabeticalSortsWithinEachGroup() {
        let s = Store(inMemory: true)
        let casa = s.addArea(name: "Casa")
        for nombre in ["zapatos", "armario"] {
            s.move(s.addProject(name: nombre), toArea: casa.id)
        }
        for nombre in ["zoo", "banco"] { s.addProject(name: nombre) }

        s.sortAlphabetically()
        #expect(s.projects(in: nil).map(\.name) == ["banco", "zoo"])
        #expect(s.projects(in: casa.id).map(\.name) == ["armario", "zapatos"])
    }

    /// Las posiciones tienen que seguir siendo únicas entre todos los proyectos:
    /// si se repitieran entre grupos, el arranque lo tomaría por un empate y
    /// los renumeraría, deshaciendo el orden.
    @Test func positionsStayUniqueAcrossGroups() {
        let s = Store(inMemory: true)
        let casa = s.addArea(name: "Casa")
        for nombre in ["zapatos", "armario"] {
            s.move(s.addProject(name: nombre), toArea: casa.id)
        }
        for nombre in ["zoo", "banco"] { s.addProject(name: nombre) }
        s.sortAlphabetically()
        #expect(Set(s.projects.map(\.position)).count == s.projects.count)
    }

    @Test func sortingTwiceWritesNothingTheSecondTime() throws {
        let root = tempRoot()
        let s = Store(root: root)
        let casa = s.addArea(name: "Casa")
        s.move(s.addProject(name: "zapatos"), toArea: casa.id)
        s.addProject(name: "banco")
        s.addArea(name: "Trabajo")
        s.sortAlphabetically()

        let dirs = ["projects", "areas"].map { root.appendingPathComponent($0) }
        let archivos = try dirs.flatMap {
            try FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)
        }
        let antes = try archivos.map { try Data(contentsOf: $0) }
        s.sortAlphabetically()
        #expect(try archivos.map { try Data(contentsOf: $0) } == antes)
    }

    /// Los datos escritos antes de que existieran las áreas no traen ni el campo
    /// ni la carpeta, y tienen que seguir abriéndose.
    @Test func dataWrittenBeforeAreasExistedStillOpens() throws {
        let root = tempRoot()
        let dir = root.appendingPathComponent("projects", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let id = UUID()
        let json = #"{"id":"\#(id.uuidString)","name":"viejo","createdAt":"2026-08-20T10:00:00Z"}"#
        try json.write(to: dir.appendingPathComponent("\(id.uuidString).json"),
                       atomically: true, encoding: .utf8)

        let s = Store(root: root)
        #expect(s.areas.isEmpty)
        #expect(s.projects(in: nil).map(\.name) == ["viejo"])
    }
}

/// Listas de comprobación: pasos dentro de una tarea.
@MainActor
struct ChecklistTests {
    private func tempRoot() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("PautaLista-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func recargar(_ s: Store, _ id: UUID) -> Item? { s.items.first { $0.id == id } }

    @Test func stepsKeepTheirOrder() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "mudanza", in: .inbox)
        for paso in ["cajas", "furgoneta", "llaves"] { s.addStep(to: a, title: paso) }
        #expect(recargar(s, a.id)?.checklist.map(\.title) == ["cajas", "furgoneta", "llaves"])
    }

    @Test func blankStepsAreNotCreated() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "mudanza", in: .inbox)
        s.addStep(to: a, title: "   ")
        s.addStep(to: a, title: "")
        #expect(recargar(s, a.id)?.checklist.isEmpty == true)
    }

    @Test func togglingCountsProgress() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "mudanza", in: .inbox)
        for paso in ["cajas", "furgoneta"] { s.addStep(to: a, title: paso) }
        let primero = recargar(s, a.id)!.checklist[0]
        s.toggleStep(a, primero.id)
        #expect(recargar(s, a.id)?.checklistDone == 1)
        s.toggleStep(a, primero.id)
        #expect(recargar(s, a.id)?.checklistDone == 0)
    }

    /// Un paso sin texto no dice nada: vaciarlo es borrarlo.
    @Test func emptyingAStepDeletesIt() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "mudanza", in: .inbox)
        s.addStep(to: a, title: "cajas")
        s.addStep(to: a, title: "llaves")
        let primero = recargar(s, a.id)!.checklist[0]
        s.renameStep(a, primero.id, to: "  ")
        #expect(recargar(s, a.id)?.checklist.map(\.title) == ["llaves"])
    }

    /// Completar la tarea entera no toca sus pasos: si la reabres, la lista
    /// sigue por donde iba.
    @Test func completingTheTaskLeavesTheStepsAlone() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "mudanza", in: .inbox)
        s.addStep(to: a, title: "cajas")
        s.toggleComplete(a)
        #expect(recargar(s, a.id)?.checklist.count == 1)
        #expect(recargar(s, a.id)?.checklistDone == 0)
    }

    @Test func stepsSurviveAReload() throws {
        let root = tempRoot()
        let s = Store(root: root)
        let a = s.addItem(title: "mudanza", in: .inbox)
        s.addStep(to: a, title: "cajas")
        let paso = s.items.first { $0.id == a.id }!.checklist[0]
        s.toggleStep(a, paso.id)

        let leido = Store(root: root).items.first { $0.id == a.id }
        #expect(leido?.checklist.map(\.title) == ["cajas"])
        #expect(leido?.checklistDone == 1)
    }

    /// La otra lectura de un texto pegado: una tarea y el resto como pasos.
    @Test func pastedTextCanBecomeOneTaskWithSteps() {
        let s = Store(inMemory: true)
        s.addItemWithChecklist(from: "Mudanza\n- cajas\n- furgoneta", in: .inbox)
        #expect(s.items.count == 1)
        #expect(s.items[0].title == "Mudanza")
        #expect(s.items[0].checklist.map(\.title) == ["cajas", "furgoneta"])
    }

    @Test func orTheSameTextCanBecomeManyTasks() {
        let s = Store(inMemory: true)
        s.addItems(from: "Mudanza\n- cajas\n- furgoneta", in: .inbox)
        #expect(s.items.map(\.title) == ["Mudanza", "cajas", "furgoneta"])
        #expect(s.items.allSatisfy { $0.checklist.isEmpty })
    }
}

/// Etiquetas: transversales a listas y proyectos.
@MainActor
struct TagTests {
    private func recargar(_ s: Store, _ id: UUID) -> Item? { s.items.first { $0.id == id } }

    @Test func aTagIsAListOfItsOwn() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "llamar", in: .inbox)
        let b = s.addItem(title: "comprar", in: .today)
        s.addTag(a, "recados")
        s.addTag(b, "recados")
        s.addItem(title: "otra", in: .inbox)

        #expect(Set(s.items(for: .tag("recados")).map(\.title)) == ["llamar", "comprar"])
        #expect(s.allTags == ["recados"])
    }

    /// «Casa» y «casa» son la misma etiqueta, y ponerla dos veces no la duplica.
    @Test func tagsIgnoreCaseAndDoNotRepeat() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "regar", in: .inbox)
        s.addTag(a, "Casa")
        s.addTag(a, "casa")
        s.addTag(a, "  CASA  ")
        #expect(recargar(s, a.id)?.tags == ["Casa"])
        #expect(s.items(for: .tag("casa")).count == 1)
    }

    @Test func whitespaceIsCollapsed() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "x", in: .inbox)
        s.addTag(a, "  por   hacer \n")
        #expect(recargar(s, a.id)?.tags == ["por hacer"])
    }

    @Test func aTaskCreatedInsideATagIsBornWithIt() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "nueva", in: .tag("recados"))
        #expect(recargar(s, a.id)?.tags == ["recados"])
        #expect(s.items(for: .tag("recados")).count == 1)
    }

    /// Soltar una tarea sobre una etiqueta se la pone y no le quita las otras:
    /// las etiquetas no son excluyentes, a diferencia de las listas.
    @Test func droppingOnATagAddsItWithoutRemovingTheRest() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "x", in: .inbox)
        s.addTag(a, "casa")
        s.move(a, to: .tag("urgente"))
        #expect(recargar(s, a.id)?.tags == ["casa", "urgente"])
    }

    @Test func removingATagLeavesTheTask() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "x", in: .inbox)
        s.addTag(a, "casa")
        s.removeTag(a, "CASA")
        #expect(recargar(s, a.id)?.tags.isEmpty == true)
        #expect(s.items.count == 1)
    }

    @Test func renamingReachesEveryTaskThatCarriesIt() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "uno", in: .inbox)
        let b = s.addItem(title: "dos", in: .inbox)
        s.addTag(a, "recados")
        s.addTag(b, "recados")
        s.renameTag("recados", to: "encargos")
        #expect(s.allTags == ["encargos"])
        #expect(s.items(for: .tag("encargos")).count == 2)
    }

    /// Renombrar a una que la tarea ya llevaba las funde en una, no la deja dos
    /// veces puesta.
    @Test func renamingIntoAnExistingTagMergesThem() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "uno", in: .inbox)
        s.addTag(a, "recados")
        s.addTag(a, "casa")
        s.renameTag("recados", to: "casa")
        #expect(recargar(s, a.id)?.tags == ["casa"])
    }

    @Test func deletingATagOnlyRemovesTheLabel() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "uno", in: .inbox)
        s.addTag(a, "recados")
        s.deleteTag("recados")
        #expect(s.allTags.isEmpty)
        #expect(s.items.map(\.title) == ["uno"])
    }

    /// Las etiquetas salen de las tareas vivas: al completar la última que la
    /// llevaba, la etiqueta deja de estorbar en la barra lateral.
    @Test func aTagDisappearsWhenNothingPendingCarriesIt() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "uno", in: .inbox)
        s.addTag(a, "recados")
        #expect(s.allTags == ["recados"])
        s.toggleComplete(a)
        #expect(s.allTags.isEmpty)
    }
}

/// La hora del día: lo único de Pauta que mira el reloj y no el calendario.
@MainActor
struct TimeOfDayTests {
    private func recargar(_ s: Store, _ id: UUID) -> Item? { s.items.first { $0.id == id } }

    @Test func anHourWithoutADayIsScheduledForToday() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "pastilla", in: .inbox)
        s.setTime(a, to: 9 * 60)
        #expect(recargar(s, a.id)?.day == Calendar.current.startOfDay(for: .now))
        #expect(s.items(for: .today).map(\.title) == ["pastilla"])
    }

    /// Quitar el día se lleva la hora: «a las nueve» sin día no dice cuándo.
    @Test func removingTheDayRemovesTheHour() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "pastilla", in: .today)
        s.setTime(a, to: 9 * 60)
        s.schedule(a, to: nil)
        #expect(recargar(s, a.id)?.timeOfDay == nil)
    }

    @Test func parkingAlsoRemovesIt() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "pastilla", in: .today)
        s.setTime(a, to: 9 * 60)
        s.park(a)
        #expect(recargar(s, a.id)?.timeOfDay == nil)
    }

    @Test func theExactMomentIsTheDayPlusTheHour() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "pastilla", in: .today)
        s.setTime(a, to: 9 * 60 + 30)
        let momento = recargar(s, a.id)?.scheduledAt
        let partes = Calendar.current.dateComponents([.hour, .minute], from: momento!)
        #expect(partes.hour == 9)
        #expect(partes.minute == 30)
    }

    @Test func hoursOutsideTheDayAreClamped() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "x", in: .today)
        s.setTime(a, to: 5000)
        #expect(recargar(s, a.id)?.timeOfDay == 24 * 60 - 1)
        s.setTime(a, to: -30)
        #expect(recargar(s, a.id)?.timeOfDay == 0)
    }

    /// En Hoy, lo que tiene hora va primero y por hora; lo demás conserva el
    /// orden manual debajo. Una hora no es una preferencia que se pueda
    /// reordenar: son las nueve o no lo son.
    @Test func timedTasksLeadTheDayInOrderOfTheClock() {
        let s = Store(inMemory: true)
        let suelta1 = s.addItem(title: "suelta 1", in: .today)
        let tarde = s.addItem(title: "tarde", in: .today)
        s.addItem(title: "suelta 2", in: .today)
        let pronto = s.addItem(title: "pronto", in: .today)
        s.setTime(tarde, to: 18 * 60)
        s.setTime(pronto, to: 9 * 60)

        #expect(s.items(for: .today).map(\.title)
                == ["pronto", "tarde", "suelta 1", "suelta 2"])
        // Y el orden manual de las que no tienen hora se sigue respetando.
        s.place(suelta1, before: nil, in: .today)
        #expect(s.items(for: .today).map(\.title)
                == ["pronto", "tarde", "suelta 2", "suelta 1"])
    }

    /// Sin horas de por medio nada cambia: el orden manual sigue mandando.
    @Test func withoutHoursNothingChanges() {
        let s = Store(inMemory: true)
        s.addItem(title: "a", in: .today)
        let b = s.addItem(title: "b", in: .today)
        s.addItem(title: "c", in: .today)
        s.place(b, before: s.items(for: .today)[0], in: .today)
        #expect(s.items(for: .today).map(\.title) == ["b", "a", "c"])
    }

    /// Lo que hace útil una repetitiva: «todos los días a las nueve». Sin
    /// heredarla, la segunda vuelta ya no tendría hora.
    @Test func theNextOccurrenceKeepsTheHour() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "pastilla", in: .today)
        s.setTime(a, to: 9 * 60)
        s.setRecurrence(a, to: .diaria)
        s.toggleComplete(a)

        let siguiente = s.items.first { !$0.isCompleted && $0.title == "pastilla" }
        #expect(siguiente?.timeOfDay == 9 * 60)
        #expect(siguiente?.day == Calendar.current.startOfDay(
            for: Calendar.current.date(byAdding: .day, value: 1, to: .now)!))
    }

    /// Las etiquetas y los pasos también vuelven, y los pasos sin marcar: la
    /// lista es la de esta vuelta, no la de la anterior ya hecha.
    @Test func theNextOccurrenceKeepsTagsAndResetsTheChecklist() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "revisar", in: .today)
        s.addTag(a, "trabajo")
        s.addStep(to: a, title: "uno")
        s.addStep(to: a, title: "dos")
        let paso = s.items.first { $0.id == a.id }!.checklist[0]
        s.toggleStep(a, paso.id)
        s.setRecurrence(a, to: .semanal)
        s.toggleComplete(a)

        let siguiente = s.items.first { !$0.isCompleted && $0.title == "revisar" }
        #expect(siguiente?.tags == ["trabajo"])
        #expect(siguiente?.checklist.map(\.title) == ["uno", "dos"])
        #expect(siguiente?.checklistDone == 0)
    }

    @Test func theHourSurvivesAReload() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("PautaHora-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let s = Store(root: root)
        let a = s.addItem(title: "pastilla", in: .today)
        s.setTime(a, to: 9 * 60 + 30)
        #expect(Store(root: root).items.first { $0.id == a.id }?.timeOfDay == 9 * 60 + 30)
    }
}

/// Qué tareas merecen aviso. El envío en sí lo hace el sistema; lo que se puede
/// fijar aquí es la selección.
@MainActor
struct AvisoTests {
    private let ahora = Date(timeIntervalSince1970: 1_700_000_000)

    /// Se usa casi siempre por su efecto —dejar una tarea con hora en el
    /// almacén— y de vez en cuando por lo que devuelve.
    @discardableResult
    private func conHora(_ s: Store, _ titulo: String, _ dias: Int, _ minutos: Int) -> Item {
        let a = s.addItem(title: titulo, in: .inbox)
        s.schedule(a, to: Calendar.current.date(byAdding: .day, value: dias, to: .now))
        s.setTime(a, to: minutos)
        return a
    }

    @Test func onlyTimedFutureAndOpenTasksAreScheduled() {
        let s = Store(inMemory: true)
        conHora(s, "mañana", 1, 9 * 60)
        conHora(s, "ayer", -1, 9 * 60)
        let hecha = conHora(s, "hecha", 1, 10 * 60)
        s.toggleComplete(hecha)
        s.addItem(title: "sin hora", in: .today)

        let elegidas = s.items.filter { $0.deletedAt == nil && !$0.isCompleted }
            .filter { ($0.scheduledAt ?? .distantPast) > .now }
            .map(\.title)
        #expect(elegidas == ["mañana"])
    }

    /// Una tarea completada con repetición deja una sucesora, y es la sucesora
    /// la que tiene que avisar: la hecha ya no.
    @Test func theSuccessorIsTheOneThatWarns() {
        let s = Store(inMemory: true)
        let a = conHora(s, "pastilla", 0, 23 * 60 + 59)
        s.setRecurrence(a, to: .diaria)
        s.toggleComplete(a)

        let pendientes = s.items.filter { !$0.isCompleted && $0.scheduledAt != nil }
        #expect(pendientes.count == 1)
        #expect(pendientes[0].timeOfDay == 23 * 60 + 59)
        #expect(pendientes[0].id != a.id)
    }

    /// Fuera de un `.app` no hay centro de notificaciones, y pedirlo revienta el
    /// proceso. Este test corre justo ahí, así que fija que la guarda existe.
    @Test func withoutABundleItDoesNothingAndDoesNotCrash() async {
        let s = Store(inMemory: true)
        conHora(s, "pastilla", 1, 9 * 60)
        await Avisos.reschedule(s.items)
        #expect(await Avisos.pending().isEmpty)
    }

    /// El sistema descarta lo que pase de 64 avisos por app, así que el tope se
    /// aplica aquí y sobre los más cercanos.
    @Test func theCapKeepsTheNearestOnes() {
        let s = Store(inMemory: true)
        for i in 1...80 { conHora(s, "t\(i)", i, 9 * 60) }
        let ordenadas = s.items
            .compactMap { item -> (String, Date)? in
                guard let cuando = item.scheduledAt, cuando > .now else { return nil }
                return (item.title, cuando)
            }
            .sorted { $0.1 < $1.1 }
            .prefix(Avisos.tope)
        #expect(ordenadas.count == 60)
        #expect(ordenadas.first?.0 == "t1")
        #expect(ordenadas.last?.0 == "t60")
    }
}

/// Qué pasa con lo que no se hizo el día que tocaba.
@MainActor
struct RetrasoTests {
    private func hace(_ dias: Int) -> Date {
        Calendar.current.date(byAdding: .day, value: -dias, to: .now)!
    }
    private func dentroDe(_ dias: Int) -> Date {
        Calendar.current.startOfDay(
            for: Calendar.current.date(byAdding: .day, value: dias, to: .now)!)
    }
    private func abierta(_ s: Store, _ titulo: String) -> Item? {
        s.items.first { !$0.isCompleted && $0.title == titulo }
    }

    /// No se pierde ni se queda atrás: sigue en Hoy, día tras día.
    @Test func anUnfinishedTaskCarriesOverToToday() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "pendiente", in: .inbox)
        s.schedule(a, to: hace(3))
        #expect(s.items(for: .today).map(\.title) == ["pendiente"])
        #expect(s.items(for: .upcoming).isEmpty)
        #expect(abierta(s, "pendiente")?.daysLate == 3)
    }

    @Test func onTimeMeansNoDelay() {
        let s = Store(inMemory: true)
        s.addItem(title: "hoy", in: .today)
        let b = s.addItem(title: "mañana", in: .inbox)
        s.schedule(b, to: dentroDe(1))
        #expect(abierta(s, "hoy")?.daysLate == 0)
        #expect(abierta(s, "mañana")?.daysLate == 0)
    }

    /// Completar tarde una diaria no debe parir una sucesora ya vencida: si la
    /// cuenta saliera del día que tenía y nada más, habría que completarla
    /// tantas veces como días de retraso llevara para ponerse al día.
    @Test func aLateDailyDoesNotPileUp() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "pastilla", in: .inbox)
        s.schedule(a, to: hace(3))
        s.setRecurrence(a, to: .diaria)
        s.toggleComplete(a)

        let siguiente = abierta(s, "pastilla")
        #expect(siguiente?.day == dentroDe(1))
        #expect(s.items(for: .today).isEmpty)
    }

    /// Pero el ritmo se respeta: una semanal completada tarde vuelve a caer en
    /// su día de la semana, no siete días después de hoy.
    @Test func aLateWeeklyKeepsItsWeekday() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "basura", in: .inbox)
        s.schedule(a, to: hace(8))
        s.setRecurrence(a, to: .semanal)
        s.toggleComplete(a)

        let siguiente = abierta(s, "basura")
        let cal = Calendar.current
        #expect(siguiente?.day == dentroDe(6))
        #expect(cal.component(.weekday, from: siguiente!.day!)
                == cal.component(.weekday, from: cal.startOfDay(for: hace(8))))
    }

    /// Y si al ponerse al día la serie ya habría terminado, no nace ninguna.
    @Test func catchingUpStillRespectsTheEnd() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "pastilla", in: .inbox)
        s.schedule(a, to: hace(5))
        s.setRecurrence(a, to: .diaria)
        s.setRecurrenceEnd(a, to: hace(2))
        s.toggleComplete(a)
        #expect(abierta(s, "pastilla") == nil)
    }

    /// Lo atrasado no vuelve a avisar: su hora ya pasó, y repetir el aviso cada
    /// vez que se recarga sería peor que no avisar.
    @Test func anOverdueTaskDoesNotWarnAgain() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "pastilla", in: .inbox)
        s.schedule(a, to: hace(1))
        s.setTime(a, to: 9 * 60)
        #expect(abierta(s, "pastilla").flatMap(\.scheduledAt).map { $0 < .now } == true)
    }
}

/// Cuándo vuelve a sonar un aviso. Con reloj y zona fijos, para que el test no
/// dependa de la hora a la que se ejecute.
@MainActor
struct InsistenciaTests {
    private var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }
    private func fecha(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Date {
        cal.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }
    private func tarea(dia: Date, hora: Int?) -> Item {
        var i = Item(title: "pastilla")
        i.when = dia
        i.timeOfDay = hora
        return i
    }

    /// Lo atrasado vuelve a sonar hoy mismo si su hora aún no ha llegado.
    @Test func anOverdueTaskWarnsAgainTodayIfTheHourIsStillToCome() {
        let t = tarea(dia: fecha(2026, 8, 29), hora: 9 * 60)
        let ahora = fecha(2026, 9, 1, 7, 0)
        #expect(t.nextAlarm(after: ahora, calendar: cal) == fecha(2026, 9, 1, 9, 0))
        #expect(t.alarmInsists(now: ahora, calendar: cal))
    }

    /// Y mañana si ya pasó, en vez de callarse para siempre.
    @Test func andTomorrowIfTheHourAlreadyPassed() {
        let t = tarea(dia: fecha(2026, 8, 29), hora: 9 * 60)
        let ahora = fecha(2026, 9, 1, 12, 0)
        #expect(t.nextAlarm(after: ahora, calendar: cal) == fecha(2026, 9, 2, 9, 0))
    }

    /// Lo de hoy también insiste: si se pasa la hora, sigue pendiente.
    @Test func todaysTaskInsistsToo() {
        let t = tarea(dia: fecha(2026, 9, 1), hora: 18 * 60)
        let ahora = fecha(2026, 9, 1, 12, 0)
        #expect(t.nextAlarm(after: ahora, calendar: cal) == fecha(2026, 9, 1, 18, 0))
        #expect(t.alarmInsists(now: ahora, calendar: cal))
    }

    /// Lo de más adelante avisa su día y no todos los días desde hoy.
    @Test func aFutureTaskDoesNotInsist() {
        let t = tarea(dia: fecha(2026, 9, 8), hora: 9 * 60)
        let ahora = fecha(2026, 9, 1, 12, 0)
        #expect(t.nextAlarm(after: ahora, calendar: cal) == fecha(2026, 9, 8, 9, 0))
        #expect(t.alarmInsists(now: ahora, calendar: cal) == false)
    }

    /// Completarla es lo único que lo calla.
    @Test func completingIsWhatSilencesIt() {
        var t = tarea(dia: fecha(2026, 8, 29), hora: 9 * 60)
        t.isCompleted = true
        let ahora = fecha(2026, 9, 1, 12, 0)
        #expect(t.nextAlarm(after: ahora, calendar: cal) == nil)
        #expect(t.alarmInsists(now: ahora, calendar: cal) == false)
    }

    @Test func withoutAnHourThereIsNothingToSound() {
        let t = tarea(dia: fecha(2026, 8, 29), hora: nil)
        let ahora = fecha(2026, 9, 1, 12, 0)
        #expect(t.nextAlarm(after: ahora, calendar: cal) == nil)
        #expect(t.alarmInsists(now: ahora, calendar: cal) == false)
    }

    /// Una borrada no suena aunque siga en el archivo hasta que caduque su
    /// lápida.
    @Test func aBuriedTaskIsSilent() {
        var t = tarea(dia: fecha(2026, 8, 29), hora: 9 * 60)
        t.deletedAt = fecha(2026, 8, 30)
        #expect(t.nextAlarm(after: fecha(2026, 9, 1, 7, 0), calendar: cal) == nil)
    }
}

/// Cómo se lee un día entero: tareas y eventos en el mismo hilo.
@MainActor
struct AgendaTests {
    private func evento(_ titulo: String, _ h: Int, _ m: Int = 0,
                        dura: Int = 60, todoElDia: Bool = false) -> Evento {
        let inicio = Calendar.current.date(
            byAdding: .minute, value: h * 60 + m,
            to: Calendar.current.startOfDay(for: .now))!
        return Evento(id: titulo, title: titulo, start: inicio,
                      end: inicio.addingTimeInterval(TimeInterval(dura * 60)),
                      isAllDay: todoElDia, calendarName: "Trabajo", color: nil)
    }

    private func titulos(_ filas: [FilaDelDia]) -> [String] {
        filas.map {
            switch $0 {
            case .tarea(let i): i.title
            case .evento(let e): e.title
            case .juntos(let e, _): e.title
            }
        }
    }

    /// El día se lee en el orden en que va a ocurrir, sin importar si cada cosa
    /// es una tarea o un evento.
    @Test func eventsAndTimedTasksShareOneTimeline() {
        let s = Store(inMemory: true)
        let pronto = s.addItem(title: "pastilla", in: .today)
        let tarde = s.addItem(title: "gimnasio", in: .today)
        s.setTime(pronto, to: 8 * 60)
        s.setTime(tarde, to: 19 * 60)

        let filas = Agenda.filas(tareas: s.items(for: .today),
                                 eventos: [evento("reunión", 10), evento("comida", 14)])
        #expect(titulos(filas) == ["pastilla", "reunión", "comida", "gimnasio"])
    }

    /// Lo de todo el día enmarca la jornada, así que va arriba.
    @Test func allDayEventsFrameTheDay() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "pastilla", in: .today)
        s.setTime(a, to: 8 * 60)
        let filas = Agenda.filas(tareas: s.items(for: .today),
                                 eventos: [evento("reunión", 10),
                                           evento("festivo", 0, todoElDia: true)])
        #expect(titulos(filas) == ["festivo", "pastilla", "reunión"])
    }

    /// Y lo que no tiene hora queda debajo, en su orden manual: los eventos no
    /// se cuelan en la prioridad, que no son tuyos y no se reordenan.
    @Test func untimedTasksKeepTheirManualOrderBelow() {
        let s = Store(inMemory: true)
        s.addItem(title: "a", in: .today)
        let b = s.addItem(title: "b", in: .today)
        s.addItem(title: "c", in: .today)
        s.place(b, before: s.items(for: .today)[0], in: .today)

        let filas = Agenda.filas(tareas: s.items(for: .today), eventos: [evento("reunión", 10)])
        #expect(titulos(filas) == ["reunión", "b", "a", "c"])
    }

    @Test func withoutEventsNothingChanges() {
        let s = Store(inMemory: true)
        s.addItem(title: "a", in: .today)
        s.addItem(title: "b", in: .today)
        let filas = Agenda.filas(tareas: s.items(for: .today), eventos: [])
        #expect(titulos(filas) == ["a", "b"])
    }

    /// A la misma hora, la tarea y el evento no se pisan: se conserva el orden
    /// en que venían, que para las tareas es su prioridad.
    @Test func aTieKeepsTheIncomingOrder() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "tarea", in: .today)
        s.setTime(a, to: 10 * 60)
        let filas = Agenda.filas(tareas: s.items(for: .today), eventos: [evento("reunión", 10)])
        #expect(titulos(filas) == ["reunión", "tarea"])
    }

    /// Un evento ya terminado sigue en el día, pero se sabe que pasó.
    @Test func aFinishedEventIsMarkedAsPast() {
        let e = evento("desayuno", 8)
        #expect(e.hasPassed(e.end.addingTimeInterval(60)))
        #expect(e.hasPassed(e.start) == false)
    }

    /// Lo de todo el día no «pasa» a ninguna hora: dura hasta que acaba el día.
    @Test func anAllDayEventNeverReadsAsPast() {
        let e = evento("festivo", 0, todoElDia: true)
        #expect(e.hasPassed(e.end.addingTimeInterval(3600)) == false)
    }

    @Test func eventsSortAllDayFirstThenByStart() {
        let ordenados = [evento("tarde", 16), evento("festivo", 0, todoElDia: true),
                         evento("mañana", 9)].sorted(by: Agenda.antes)
        #expect(ordenados.map(\.title) == ["festivo", "mañana", "tarde"])
    }
}

/// El margen: avisar a la hora exacta llega tarde para lo que hay que dejar
/// hecho antes de ponerse.
struct MargenTests {
    private var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }
    private func fecha(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Date {
        cal.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }
    private func tarea(dia: Date, hora: Int?, margen: Int? = nil) -> Item {
        var i = Item(title: "reunión")
        i.when = dia
        i.timeOfDay = hora
        i.warnBefore = margen
        return i
    }

    @Test func theAlarmRingsTheMarginBeforeTheHour() {
        let t = tarea(dia: fecha(2026, 9, 8), hora: 9 * 60, margen: 10)
        let ahora = fecha(2026, 9, 1, 12, 0)
        #expect(t.nextAlarm(after: ahora, calendar: cal) == fecha(2026, 9, 8, 8, 50))
    }

    @Test func withoutAMarginItRingsOnTheHour() {
        let t = tarea(dia: fecha(2026, 9, 8), hora: 9 * 60)
        let ahora = fecha(2026, 9, 1, 12, 0)
        #expect(t.nextAlarm(after: ahora, calendar: cal) == fecha(2026, 9, 8, 9, 0))
    }

    /// El momento de la tarea no se mueve: lo que se adelanta es el aviso. Si
    /// se movieran los dos, el margen no serviría de nada.
    @Test func theMomentItselfDoesNotMove() {
        let t = tarea(dia: fecha(2026, 9, 8), hora: 9 * 60, margen: 10)
        let ahora = fecha(2026, 9, 1, 12, 0)
        #expect(t.nextOccurrence(after: ahora, calendar: cal) == fecha(2026, 9, 8, 9, 0))
    }

    /// Un margen que se sale del día avisa la noche anterior, que es cuando de
    /// verdad hay que enterarse.
    @Test func aMarginThatCrossesMidnightWarnsTheNightBefore() {
        let t = tarea(dia: fecha(2026, 9, 8), hora: 5, margen: 10)
        let ahora = fecha(2026, 9, 1, 12, 0)
        #expect(t.nextAlarm(after: ahora, calendar: cal) == fecha(2026, 9, 7, 23, 55))
    }

    /// Lo atrasado con margen insiste a la hora adelantada, no a la de la tarea.
    @Test func anOverdueTaskInsistsAtTheEarlierHour() {
        let t = tarea(dia: fecha(2026, 8, 29), hora: 9 * 60, margen: 15)
        let ahora = fecha(2026, 9, 1, 7, 0)
        #expect(t.nextAlarm(after: ahora, calendar: cal) == fecha(2026, 9, 1, 8, 45))
        #expect(t.alarmInsists(now: ahora, calendar: cal))
    }

    /// Y si la hora adelantada ya pasó, vuelve mañana a esa misma hora.
    @Test func andTomorrowIfTheEarlierHourAlreadyPassed() {
        let t = tarea(dia: fecha(2026, 9, 1), hora: 9 * 60, margen: 15)
        let ahora = fecha(2026, 9, 1, 8, 50)
        #expect(t.nextAlarm(after: ahora, calendar: cal) == fecha(2026, 9, 2, 8, 45))
    }

    @Test func aMarginWithoutAnHourSoundsNothing() {
        let t = tarea(dia: fecha(2026, 9, 8), hora: nil, margen: 10)
        #expect(t.nextAlarm(after: fecha(2026, 9, 1), calendar: cal) == nil)
    }

    @MainActor
    @Test func theStoreClampsTheMarginAndTreatsZeroAsNoMargin() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "reunión", in: .today)
        s.setTime(a, to: 9 * 60)
        s.setWarnBefore(a, to: 10)
        #expect(s.items.first { $0.id == a.id }?.warnBefore == 10)
        s.setWarnBefore(a, to: 0)
        #expect(s.items.first { $0.id == a.id }?.warnBefore == nil)
        s.setWarnBefore(a, to: 99_999)
        #expect(s.items.first { $0.id == a.id }?.warnBefore == 24 * 60)
    }

    /// Quitar la hora se lleva el margen: un margen sin hora no cuenta desde
    /// ninguna parte.
    @MainActor
    @Test func removingTheHourRemovesTheMargin() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "reunión", in: .today)
        s.setTime(a, to: 9 * 60)
        s.setWarnBefore(a, to: 10)
        s.setTime(a, to: nil)
        #expect(s.items.first { $0.id == a.id }?.warnBefore == nil)
    }
}

/// Aplazar: el aviso llega en mal momento y el gesto de descartarlo se lo lleva
/// para siempre. Aplazar es lo que le da una segunda oportunidad.
struct AplazarTests {
    private var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }
    private func fecha(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Date {
        cal.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    @Test func aSnoozeWinsOverTheHour() {
        var t = Item(title: "pastilla")
        t.when = fecha(2026, 9, 1)
        t.timeOfDay = 9 * 60
        t.snoozedUntil = fecha(2026, 9, 1, 8, 10)
        let ahora = fecha(2026, 9, 1, 8, 0)
        #expect(t.nextAlarm(after: ahora, calendar: cal) == fecha(2026, 9, 1, 8, 10))
        #expect(t.isSnoozed(now: ahora))
    }

    /// Cumplido el aplazamiento, la tarea vuelve a su horario normal en vez de
    /// quedarse callada.
    @Test func onceThePostponementIsOverTheNormalHourComesBack() {
        var t = Item(title: "pastilla")
        t.when = fecha(2026, 9, 1)
        t.timeOfDay = 18 * 60
        t.snoozedUntil = fecha(2026, 9, 1, 8, 10)
        let ahora = fecha(2026, 9, 1, 9, 0)
        #expect(t.isSnoozed(now: ahora) == false)
        #expect(t.nextAlarm(after: ahora, calendar: cal) == fecha(2026, 9, 1, 18, 0))
    }

    /// Un aplazamiento suena una vez y no cada día: es «ahora no», no un
    /// horario nuevo.
    @Test func aSnoozeDoesNotInsist() {
        var t = Item(title: "pastilla")
        t.when = fecha(2026, 8, 29)
        t.timeOfDay = 9 * 60
        t.snoozedUntil = fecha(2026, 9, 1, 8, 10)
        let ahora = fecha(2026, 9, 1, 8, 0)
        #expect(t.alarmInsists(now: ahora, calendar: cal) == false)
    }

    /// Sin hora no hay aviso, pero sí aplazamiento: «recuérdamelo en diez
    /// minutos» es lo más útil que se le puede pedir a una app de tareas.
    @Test func snoozingWorksEvenWithoutAnHour() {
        var t = Item(title: "llamar al banco")
        t.snoozedUntil = fecha(2026, 9, 1, 8, 10)
        #expect(t.nextAlarm(after: fecha(2026, 9, 1, 8, 0), calendar: cal)
                == fecha(2026, 9, 1, 8, 10))
    }

    @Test func completingSilencesASnooze() {
        var t = Item(title: "pastilla")
        t.snoozedUntil = fecha(2026, 9, 1, 8, 10)
        t.isCompleted = true
        #expect(t.nextAlarm(after: fecha(2026, 9, 1, 8, 0), calendar: cal) == nil)
    }

    @MainActor
    @Test func theStorePostponesFromNow() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "pastilla", in: .today)
        s.setTime(a, to: 9 * 60)
        let ahora = Date()
        s.snooze(a, minutes: 10, now: ahora)
        let despues = s.items.first { $0.id == a.id }?.snoozedUntil
        #expect(despues != nil)
        #expect(abs(despues!.timeIntervalSince(ahora.addingTimeInterval(600))) < 0.01)
    }

    /// Cambiar el plan borra el aplazamiento: si se mueve el día o la hora, ese
    /// «ahora no» ya no habla de nada.
    @MainActor
    @Test func replanningClearsThePostponement() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "pastilla", in: .today)
        s.setTime(a, to: 9 * 60)

        s.snooze(a, minutes: 10)
        s.setTime(a, to: 10 * 60)
        #expect(s.items.first { $0.id == a.id }?.snoozedUntil == nil)

        s.snooze(a, minutes: 10)
        s.schedule(a, to: Calendar.current.date(byAdding: .day, value: 1, to: .now))
        #expect(s.items.first { $0.id == a.id }?.snoozedUntil == nil)

        s.snooze(a, minutes: 10)
        s.park(a)
        #expect(s.items.first { $0.id == a.id }?.snoozedUntil == nil)
    }

    /// Completar también lo limpia: si vuelve a abrirse no debe arrastrar un
    /// aplazamiento de otro día.
    @MainActor
    @Test func completingClearsItToo() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "pastilla", in: .today)
        s.setTime(a, to: 9 * 60)
        s.snooze(a, minutes: 10)
        s.toggleComplete(a)
        #expect(s.items.first { $0.id == a.id }?.snoozedUntil == nil)
    }
}

/// La cuenta atrás de lo siguiente: la ceguera temporal no se arregla con un
/// aviso puntual, sino teniendo a la vista cuánto falta.
struct CuentaTests {
    private var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }
    private func fecha(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Date {
        cal.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }
    private func tarea(_ titulo: String, dia: Date, hora: Int?) -> Item {
        var i = Item(title: titulo)
        i.when = dia
        i.timeOfDay = hora
        return i
    }

    @Test func theNextThingIsTheClosestHourStillToCome() {
        let hoy = fecha(2026, 9, 1)
        let items = [tarea("tarde", dia: hoy, hora: 18 * 60),
                     tarea("pronto", dia: hoy, hora: 13 * 60),
                     tarea("pasada", dia: hoy, hora: 9 * 60)]
        let ahora = fecha(2026, 9, 1, 12, 0)
        #expect(Cuenta.proxima(items, now: ahora, calendar: cal)?.item.title == "pronto")
    }

    /// El margen del aviso no mueve la cuenta: lo que falta es para la tarea.
    @Test func theCountdownIgnoresTheWarningMargin() {
        var t = tarea("reunión", dia: fecha(2026, 9, 1), hora: 13 * 60)
        t.warnBefore = 30
        let ahora = fecha(2026, 9, 1, 12, 0)
        #expect(Cuenta.proxima([t], now: ahora, calendar: cal)?.cuando
                == fecha(2026, 9, 1, 13, 0))
    }

    @Test func completedDeletedAndHourlessDoNotCount() {
        let hoy = fecha(2026, 9, 1)
        var hecha = tarea("hecha", dia: hoy, hora: 13 * 60)
        hecha.isCompleted = true
        var borrada = tarea("borrada", dia: hoy, hora: 14 * 60)
        borrada.deletedAt = fecha(2026, 8, 31)
        let suelta = tarea("sin hora", dia: hoy, hora: nil)
        let ahora = fecha(2026, 9, 1, 12, 0)
        #expect(Cuenta.proxima([hecha, borrada, suelta], now: ahora, calendar: cal) == nil)
    }

    /// Una atrasada cuya hora aún no ha llegado hoy sí cuenta: sigue pendiente y
    /// va a sonar.
    @Test func anOverdueTaskCountsIfItsHourIsStillToComeToday() {
        let t = tarea("pastilla", dia: fecha(2026, 8, 29), hora: 13 * 60)
        let ahora = fecha(2026, 9, 1, 12, 0)
        #expect(Cuenta.proxima([t], now: ahora, calendar: cal)?.cuando
                == fecha(2026, 9, 1, 13, 0))
    }

    /// Lo aparcado en «Algún día» no cuenta aunque le quedara una hora puesta.
    @Test func parkedTasksDoNotCount() {
        var t = tarea("algún día", dia: fecha(2026, 9, 1), hora: 13 * 60)
        t.isSomeday = true
        #expect(Cuenta.proxima([t], now: fecha(2026, 9, 1, 12, 0), calendar: cal) == nil)
    }

    @Test func theLabelCountsMinutesUnderAnHour() {
        #expect(Cuenta.restante(fecha(2026, 9, 1, 12, 20), now: fecha(2026, 9, 1, 12, 0))
                == "En 20 min")
    }

    /// Redondea hacia arriba: faltando treinta segundos, decir «en 0 min» sería
    /// más raro que decir «en 1 min».
    @Test func itRoundsUpSoNothingReadsAsZero() {
        let medioMinuto = fecha(2026, 9, 1, 12, 0).addingTimeInterval(30)
        #expect(Cuenta.restante(medioMinuto, now: fecha(2026, 9, 1, 12, 0)) == "En 1 min")
    }

    @Test func andHoursWithMinutesAboveTheHour() {
        #expect(Cuenta.restante(fecha(2026, 9, 1, 13, 5), now: fecha(2026, 9, 1, 12, 0))
                == "En 1 h 5 min")
        #expect(Cuenta.restante(fecha(2026, 9, 1, 14, 0), now: fecha(2026, 9, 1, 12, 0))
                == "En 2 h")
    }

    @Test func whenItIsTimeItSaysNow() {
        #expect(Cuenta.restante(fecha(2026, 9, 1, 12, 0), now: fecha(2026, 9, 1, 12, 0))
                == "Ahora")
    }

    /// La ventana existe para que la barra de menús no lleve un rótulo puesto
    /// todo el día: avisa cuando falta poco y por lo demás se calla.
    @Test func theWindowIsAnHour() {
        #expect(Cuenta.ventana == 60 * 60)
        let t = tarea("cena", dia: fecha(2026, 9, 1), hora: 21 * 60)
        let ahora = fecha(2026, 9, 1, 12, 0)
        let proxima = Cuenta.proxima([t], now: ahora, calendar: cal)
        #expect(proxima != nil)
        #expect(Cuenta.inminente([t], now: ahora, calendar: cal) == nil)
        #expect(Cuenta.inminente([t], now: fecha(2026, 9, 1, 20, 30), calendar: cal)?
                    .item.title == "cena")
    }
}

/// Lo que dura cada cosa, escrito en palabras.
struct DuracionTests {
    @Test func minutesUnderAnHour() {
        #expect(Duracion.etiqueta(45) == "45 min")
        #expect(Duracion.etiqueta(5) == "5 min")
    }

    @Test func roundHoursDropTheMinutes() {
        #expect(Duracion.etiqueta(120) == "2 h")
        #expect(Duracion.etiqueta(60) == "1 h")
    }

    @Test func andBothWhenThereAreBoth() {
        #expect(Duracion.etiqueta(65) == "1 h 5 min")
        #expect(Duracion.etiqueta(200) == "3 h 20 min")
    }

    @Test func nothingIsNothing() {
        #expect(Duracion.etiqueta(0) == "0 min")
    }

    /// La suma es de lo abierto: lo hecho ya no ocupa el día.
    @MainActor
    @Test func theTotalOnlyCountsWhatIsStillOpen() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "a", in: .today)
        let b = s.addItem(title: "b", in: .today)
        let c = s.addItem(title: "c", in: .today)
        s.setEstimate(a, to: 30)
        s.setEstimate(b, to: 90)
        s.setEstimate(c, to: 15)
        s.toggleComplete(c)
        #expect(Duracion.total(s.items) == 120)
        #expect(Duracion.etiqueta(Duracion.total(s.items)) == "2 h")
    }

    /// Y hay que poder decir cuántas no cuentan, o la suma daría a entender que
    /// el día está medido cuando no lo está.
    @MainActor
    @Test func itAlsoSaysHowManyAreNotEstimated() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "a", in: .today)
        s.addItem(title: "b", in: .today)
        s.addItem(title: "c", in: .today)
        s.setEstimate(a, to: 30)
        #expect(Duracion.sinEstimar(s.items) == 2)
    }

    @MainActor
    @Test func theStoreClampsTheEstimateAndTreatsZeroAsNone() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "a", in: .today)
        s.setEstimate(a, to: 30)
        #expect(s.items.first { $0.id == a.id }?.estimate == 30)
        s.setEstimate(a, to: 0)
        #expect(s.items.first { $0.id == a.id }?.estimate == nil)
        s.setEstimate(a, to: 99_999)
        #expect(s.items.first { $0.id == a.id }?.estimate == 24 * 60)
    }

    /// Una repetitiva hereda la estimación: la vuelta que viene dura lo mismo.
    @MainActor
    @Test func aRecurringTaskInheritsTheEstimate() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "regar", in: .today)
        s.setEstimate(a, to: 20)
        s.setRecurrence(s.items.first { $0.id == a.id }!, to: .diaria)
        s.toggleComplete(s.items.first { $0.id == a.id }!)
        let sucesora = s.items.first { $0.spawnedFrom == a.id }
        #expect(sucesora?.estimate == 20)
    }
}

/// Lo que se queda quieto: una tarea sin fecha puede llevar meses ahí sin que
/// nada lo diga.
struct RancioTests {
    private var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }
    private func fecha(_ y: Int, _ m: Int, _ d: Int) -> Date {
        cal.date(from: DateComponents(year: y, month: m, day: d))!
    }
    private func tarea(creada: Date) -> Item {
        var i = Item(title: "aprender el bajo")
        i.createdAt = creada
        return i
    }

    @Test func threeWeeksIsTheLine() {
        let t = tarea(creada: fecha(2026, 9, 1))
        #expect(t.estaRancia(now: fecha(2026, 9, 21), calendar: cal) == false)
        #expect(t.estaRancia(now: fecha(2026, 9, 22), calendar: cal))
    }

    /// Lo que tiene fecha no está rancio: si se pasó, ya lo dice el retraso, y
    /// dos marcas para lo mismo no dicen el doble.
    @Test func whatHasADateIsNeverStale() {
        var t = tarea(creada: fecha(2026, 9, 1))
        t.when = fecha(2026, 9, 2)
        #expect(t.estaRancia(now: fecha(2026, 11, 1), calendar: cal) == false)
    }

    @Test func neitherIsWhatIsDoneOrBuried() {
        var hecha = tarea(creada: fecha(2026, 9, 1))
        hecha.isCompleted = true
        var borrada = tarea(creada: fecha(2026, 9, 1))
        borrada.deletedAt = fecha(2026, 9, 5)
        #expect(hecha.estaRancia(now: fecha(2026, 11, 1), calendar: cal) == false)
        #expect(borrada.estaRancia(now: fecha(2026, 11, 1), calendar: cal) == false)
    }

    /// Lo aparcado a propósito también cuenta: aparcarlo fue decir «no ahora»,
    /// no «no me lo recuerdes nunca».
    @Test func parkedCountsToo() {
        var t = tarea(creada: fecha(2026, 9, 1))
        t.isSomeday = true
        #expect(t.estaRancia(now: fecha(2026, 10, 1), calendar: cal))
    }

    @Test func itSaysWeeksAndThenMonths() {
        let t = tarea(creada: fecha(2026, 9, 1))
        #expect(t.staleLabel(now: fecha(2026, 9, 22), calendar: cal) == "3 sem")
        #expect(t.staleLabel(now: fecha(2026, 10, 20), calendar: cal) == "7 sem")
        #expect(t.staleLabel(now: fecha(2026, 10, 2), calendar: cal) == "4 sem")
        // Nueve semanas: a partir de ahí la cuenta exacta ya no aporta.
        #expect(t.staleLabel(now: fecha(2026, 11, 3), calendar: cal) == "2 meses")
        #expect(t.staleLabel(now: fecha(2026, 11, 10), calendar: cal) == "2 meses")
    }

    @Test func andNothingWhenItIsNotStale() {
        let t = tarea(creada: fecha(2026, 9, 1))
        #expect(t.staleLabel(now: fecha(2026, 9, 10), calendar: cal) == nil)
    }
}

/// El repaso: nada te dice por la mañana qué quedó sin hacer si no abres la app
/// y te acuerdas de abrirla.
struct RepasoTests {
    private var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }
    private func fecha(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ m2: Int = 0) -> Date {
        cal.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: m2))!
    }
    private func tarea(_ t: String, dia: Date?, creada: Date? = nil) -> Item {
        var i = Item(title: t)
        i.when = dia
        if let creada { i.createdAt = creada }
        return i
    }

    @Test func itCountsWhatIsLateWhatIsForTodayAndWhatIsStuck() {
        let items = [tarea("a", dia: fecha(2026, 8, 30)),
                     tarea("b", dia: fecha(2026, 8, 31)),
                     tarea("c", dia: fecha(2026, 9, 1)),
                     tarea("d", dia: nil, creada: fecha(2026, 7, 1)),
                     tarea("e", dia: fecha(2026, 9, 5))]
        let r = Repaso.resumen(items, para: fecha(2026, 9, 1), calendar: cal)
        #expect(r.atrasadas == 2)
        #expect(r.deHoy == 1)
        #expect(r.rancias == 1)
        #expect(r.vacio == false)
    }

    /// Se cuenta **para el día del repaso** y no para hoy: el aviso se programa
    /// la noche antes, y si contara desde el momento de programarlo diría que
    /// algo es «de hoy» cuando por la mañana ya será de ayer.
    @Test func itCountsForTheDayOfTheReviewAndNotForToday() {
        let items = [tarea("a", dia: fecha(2026, 9, 1))]
        let manana = Repaso.resumen(items, para: fecha(2026, 9, 2), calendar: cal)
        #expect(manana.atrasadas == 1)
        #expect(manana.deHoy == 0)
    }

    @Test func nothingPendingMeansNoReview() {
        let items = [tarea("a", dia: fecha(2026, 9, 5))]
        let r = Repaso.resumen(items, para: fecha(2026, 9, 1), calendar: cal)
        #expect(r.vacio)
    }

    @Test func completedAndBuriedDoNotCount() {
        var hecha = tarea("a", dia: fecha(2026, 8, 30))
        hecha.isCompleted = true
        var borrada = tarea("b", dia: fecha(2026, 8, 30))
        borrada.deletedAt = fecha(2026, 8, 31)
        let r = Repaso.resumen([hecha, borrada], para: fecha(2026, 9, 1), calendar: cal)
        #expect(r.vacio)
    }

    @Test func theBodySaysItInWords() {
        let items = [tarea("a", dia: fecha(2026, 8, 30)),
                     tarea("b", dia: fecha(2026, 8, 31)),
                     tarea("c", dia: fecha(2026, 9, 1)),
                     tarea("d", dia: nil, creada: fecha(2026, 7, 1))]
        let r = Repaso.resumen(items, para: fecha(2026, 9, 1), calendar: cal)
        #expect(r.cuerpo == "2 sin hacer de días pasados · 1 para hoy · «d» lleva 8 semanas sin fecha")
    }

    /// Contarla sin decir cuál era un acertijo: «1 parada desde hace
    /// semanas» y había que buscarla. Con una o dos se nombran; con más, se
    /// cuentan, porque una lista de títulos no cabe en un aviso.
    @Test func itNamesTheStuckOnesWhenThereAreFew() {
        let dia = fecha(2026, 9, 24)
        let licencia = tarea("Comprar licencia de Developer iOS", dia: nil,
                             creada: fecha(2026, 8, 27))
        #expect(Repaso.resumen([licencia], para: dia, calendar: cal).cuerpo
                == "«Comprar licencia de Developer iOS» lleva 4 semanas sin fecha")

        let vieja = tarea("Renovar el DNI", dia: nil, creada: fecha(2026, 6, 1))
        #expect(Repaso.resumen([licencia, vieja], para: dia, calendar: cal).cuerpo
                == "«Renovar el DNI» y «Comprar licencia de Developer iOS» llevan semanas sin fecha")

        let otra = tarea("Llamar al seguro", dia: nil, creada: fecha(2026, 8, 1))
        #expect(Repaso.resumen([licencia, vieja, otra], para: dia, calendar: cal).cuerpo
                == "3 sin fecha desde hace semanas")
    }

    @Test func aLongTitleIsCutAndOldOnesAreCountedInMonths() {
        let larga = tarea(String(repeating: "a", count: 60), dia: nil,
                          creada: fecha(2026, 6, 1))
        let cuerpo = Repaso.resumen([larga], para: fecha(2026, 9, 24), calendar: cal).cuerpo
        #expect(cuerpo == "«\(String(repeating: "a", count: 39))…» lleva 3 meses sin fecha")
    }

    @Test func andInSingularWhenThereIsOne() {
        let items = [tarea("a", dia: fecha(2026, 8, 30))]
        let r = Repaso.resumen(items, para: fecha(2026, 9, 1), calendar: cal)
        #expect(r.cuerpo == "1 sin hacer de días pasados")
    }

    /// Y cuándo toca el siguiente: hoy si su hora no ha llegado, y mañana si ya
    /// pasó.
    @Test func theNextReviewIsTodayOrTomorrow() {
        #expect(Repaso.proximo(hora: 8 * 60 + 30, after: fecha(2026, 9, 1, 7, 0), calendar: cal)
                == fecha(2026, 9, 1, 8, 30))
        #expect(Repaso.proximo(hora: 8 * 60 + 30, after: fecha(2026, 9, 1, 9, 0), calendar: cal)
                == fecha(2026, 9, 2, 8, 30))
        #expect(Repaso.proximo(hora: nil, after: fecha(2026, 9, 1), calendar: cal) == nil)
    }
}

/// Las preferencias. Pocas y de este Mac: la hora a la que te levantas aquí, el
/// sitio que te sobra en esta pantalla.
@MainActor
struct AjustesTests {
    private func limpios(_ nombre: String) -> (Ajustes, UserDefaults) {
        let d = UserDefaults(suiteName: nombre)!
        d.removePersistentDomain(forName: nombre)
        return (Ajustes(defaults: d), d)
    }

    @Test func theDefaultsAreTheOnesTheAppShipsWith() {
        let (a, _) = limpios("pauta.tests.ajustes.fabrica")
        #expect(a.repasoHora == Ajustes.repasoPorDefecto)
        #expect(a.margenPorDefecto == 0)
        #expect(a.minutosAplazados == 10)
        #expect(a.barraConCuenta)
    }

    /// Se guardan al cambiarlos, sin botón de guardar.
    @Test func changesSurviveARelaunch() {
        let (a, d) = limpios("pauta.tests.ajustes.persistencia")
        a.repasoHora = 7 * 60
        a.margenPorDefecto = 15
        a.minutosAplazados = 30
        a.barraConCuenta = false

        let otra = Ajustes(defaults: d)
        #expect(otra.repasoHora == 7 * 60)
        #expect(otra.margenPorDefecto == 15)
        #expect(otra.minutosAplazados == 30)
        #expect(otra.barraConCuenta == false)
        d.removePersistentDomain(forName: "pauta.tests.ajustes.persistencia")
    }

    /// Apagar el repaso tiene que sobrevivir al arranque. Si «apagado» se
    /// guardara como ausencia de dato, la siguiente lectura no lo distinguiría
    /// de «no se ha tocado nunca» y lo daría por encendido.
    @Test func turningTheReviewOffIsRemembered() {
        let (a, d) = limpios("pauta.tests.ajustes.apagado")
        a.repasoHora = nil
        #expect(Ajustes(defaults: d).repasoHora == nil)
        d.removePersistentDomain(forName: "pauta.tests.ajustes.apagado")
    }

    @Test func valuesOutOfRangeAreClamped() {
        let (a, d) = limpios("pauta.tests.ajustes.limites")
        a.repasoHora = 99_999
        a.minutosAplazados = 0
        #expect(Ajustes(defaults: d).repasoHora == 24 * 60 - 1)
        #expect(Ajustes(defaults: d).minutosAplazados == 1)
        d.removePersistentDomain(forName: "pauta.tests.ajustes.limites")
    }

    @Test func restoringPutsEverythingBack() {
        let (a, _) = limpios("pauta.tests.ajustes.restaurar")
        a.repasoHora = nil
        a.margenPorDefecto = 60
        #expect(!a.estaDeFabrica)
        a.restaurar()
        #expect(a.repasoHora == Ajustes.repasoPorDefecto)
        #expect(a.margenPorDefecto == 0)
        #expect(a.estaDeFabrica)
    }

    @Test func freshSettingsAreFactorySettings() {
        let (a, _) = limpios("pauta.tests.ajustes.defabrica")
        #expect(a.estaDeFabrica)
        a.minutosAplazados = 15
        #expect(!a.estaDeFabrica)
    }

    /// El margen de los ajustes es un valor de partida y no una regla viva: se
    /// aplica al poner una hora nueva y respeta el que la tarea ya tuviera.
    @Test func theDefaultMarginOnlyAppliesWhenTheTaskHasNone() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "reunión", in: .today)
        s.setTime(a, to: 9 * 60, margenInicial: 15)
        #expect(s.items.first { $0.id == a.id }?.warnBefore == 15)

        // Ya tiene el suyo: cambiar la hora no lo pisa.
        s.setWarnBefore(s.items.first { $0.id == a.id }!, to: 5)
        s.setTime(s.items.first { $0.id == a.id }!, to: 10 * 60, margenInicial: 15)
        #expect(s.items.first { $0.id == a.id }?.warnBefore == 5)
    }

    @Test func withoutADefaultAnHourComesWithNoMargin() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "reunión", in: .today)
        s.setTime(a, to: 9 * 60)
        #expect(s.items.first { $0.id == a.id }?.warnBefore == nil)
    }
}

/// El atajo del alta rápida: es suyo y no mío, así que hay que poder cambiarlo
/// y que sobreviva al arranque.
@MainActor
struct AtajoTests {
    @Test func theDefaultIsControlSpace() {
        #expect(Atajo.porDefecto.tecla == 49)
        #expect(Atajo.porDefecto.modificadores == Atajo.control)
        #expect(Atajo.porDefecto.simbolos == "⌃")
    }

    /// Sin ⌃, ⌥ ni ⌘ el atajo se comería una tecla en todas las apps.
    @Test func itNeedsARealModifier() {
        #expect(Atajo(tecla: 0, modificadores: 0).esUsable == false)
        #expect(Atajo(tecla: 0, modificadores: Atajo.shift).esUsable == false)
        #expect(Atajo(tecla: 0, modificadores: Atajo.control).esUsable)
        #expect(Atajo(tecla: 0, modificadores: Atajo.command).esUsable)
        #expect(Atajo(tecla: 0, modificadores: Atajo.option).esUsable)
        #expect(Atajo(tecla: 0, modificadores: Atajo.shift | Atajo.command).esUsable)
    }

    /// En el orden en que los escribe macOS, no en el que se pulsan.
    @Test func theSymbolsComeInTheSystemOrder() {
        let todo = Atajo(tecla: 0, modificadores: Atajo.command | Atajo.shift
                                                | Atajo.option | Atajo.control)
        #expect(todo.simbolos == "⌃⌥⇧⌘")
    }

    @Test func itIsRememberedBetweenLaunches() {
        let nombre = "pauta.tests.ajustes.atajo"
        let d = UserDefaults(suiteName: nombre)!
        d.removePersistentDomain(forName: nombre)
        let a = Ajustes(defaults: d)
        #expect(a.atajo == Atajo.porDefecto)
        a.atajo = Atajo(tecla: 40, modificadores: Atajo.command | Atajo.option)
        let otra = Ajustes(defaults: d)
        #expect(otra.atajo == Atajo(tecla: 40, modificadores: Atajo.command | Atajo.option))
        otra.restaurar()
        #expect(Ajustes(defaults: d).atajo == Atajo.porDefecto)
        d.removePersistentDomain(forName: nombre)
    }
}

/// La bienvenida: qué permisos se ofrecen y cuáles no.
struct PuestaAPuntoTests {
    @Test func onlyTheOnesNotAnsweredYet() {
        let estados: [Permiso: EstadoDePermiso] = [
            .avisos: .sinPreguntar,
            .calendario: .concedido,
        ]
        #expect(PuestaAPunto.pendientes(estados) == [.avisos])
    }

    /// Todo contestado, tarjeta fuera. Una bienvenida que no se va deja de ser
    /// bienvenida y pasa a ser una regañina.
    @Test func nothingPendingMeansNoCard() {
        let estados: [Permiso: EstadoDePermiso] = [
            .avisos: .denegado,
            .calendario: .concedido,
        ]
        #expect(PuestaAPunto.pendientes(estados).isEmpty)
    }

    /// En el mismo orden en que se declaran, no en el del diccionario: la
    /// tarjeta no puede reordenarse sola entre arranques.
    @Test func theOrderIsStable() {
        let todos = Permiso.allCases.reduce(into: [Permiso: EstadoDePermiso]()) {
            $0[$1] = .sinPreguntar
        }
        #expect(PuestaAPunto.pendientes(todos) == [.avisos, .calendario])
    }

    /// Un permiso sin estado conocido no se ofrece: es lo que pasa si algún día
    /// se añade uno y se olvida de consultarlo, y ofrecer un botón que no sabe
    /// qué pedir sería peor que no ofrecerlo.
    @Test func anUnknownStateIsNotOffered() {
        #expect(PuestaAPunto.pendientes([:]).isEmpty)
    }

    @Test func everyPermissionSaysWhatIsLostWithoutIt() {
        for permiso in Permiso.allCases {
            #expect(!permiso.titulo.isEmpty)
            #expect(permiso.motivo.count > 20)
            #expect(!permiso.icono.isEmpty)
        }
    }
}

/// El vaciado de la bandeja: una tarea delante, una decisión, la siguiente.
@MainActor
struct DespachoTests {
    private func conUna() -> (Store, Item) {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "llamar al banco", in: .inbox)
        #expect(s.items(for: .inbox).count == 1)
        return (s, a)
    }
    private func recargar(_ s: Store, _ id: UUID) -> Item? { s.items.first { $0.id == id } }

    /// Todas las decisiones sacan la tarea de la bandeja. Una que la dejara
    /// donde estaba no sería una decisión.
    @Test func everyDecisionEmptiesItFromTheInbox() {
        for decision in Despacho.sueltas {
            let (s, a) = conUna()
            s.despachar(a, decision)
            #expect(s.items(for: .inbox).isEmpty, "\(decision) dejó la tarea en la bandeja")
        }
    }

    @Test func todayAndTomorrowSetTheDay() {
        let cal = Calendar.current
        let (s, a) = conUna()
        s.despachar(a, .hoy)
        #expect(recargar(s, a.id)?.day == cal.startOfDay(for: .now))

        let (s2, b) = conUna()
        s2.despachar(b, .manana)
        #expect(recargar(s2, b.id)?.day
                == cal.startOfDay(for: cal.date(byAdding: .day, value: 1, to: .now)!))

        let (s3, c) = conUna()
        s3.despachar(c, .proximaSemana)
        #expect(recargar(s3, c.id)?.day
                == cal.startOfDay(for: cal.date(byAdding: .day, value: 7, to: .now)!))
    }

    @Test func somedayParksItWithoutADate() {
        let (s, a) = conUna()
        s.despachar(a, .algunDia)
        let puesta = recargar(s, a.id)
        #expect(puesta?.isSomeday == true)
        #expect(puesta?.when == nil)
        #expect(s.items(for: .someday).count == 1)
    }

    /// Eliminar la saca de la memoria y deja la lápida **en disco**: la tarea
    /// desaparece de las listas, y el archivo marcado se queda para que un
    /// dispositivo que no vio el borrado no la resucite al sincronizar. Con un
    /// almacén en memoria no hay disco, así que aquí se comprueba lo primero.
    @Test func deletingTakesItOutOfEveryList() {
        let (s, a) = conUna()
        s.despachar(a, .eliminar)
        #expect(recargar(s, a.id) == nil)
        #expect(s.items(for: .inbox).isEmpty)
    }

    @Test func aProjectTakesItToo() {
        let s = Store(inMemory: true)
        let p = s.addProject(name: "Mudanza")
        let a = s.addItem(title: "pedir cajas", in: .inbox)
        s.despachar(a, .proyecto(p.id))
        #expect(recargar(s, a.id)?.projectID == p.id)
        #expect(s.items(for: .inbox).isEmpty)
        #expect(s.items(for: .project(p.id)).count == 1)
    }

    /// Solo eliminar es de las que no se vuelve, y la interfaz tiene que poder
    /// distinguirla sin repetir la lista aquí.
    @Test func onlyDeletingIsDestructive() {
        #expect(Despacho.eliminar.esDestructiva)
        for d in Despacho.sueltas where d != .eliminar {
            #expect(d.esDestructiva == false)
        }
    }

    @Test func everyDecisionSaysItsNameAndIcon() {
        for d in Despacho.sueltas + [.proyecto(UUID())] {
            #expect(!d.titulo.isEmpty)
            #expect(!d.icono.isEmpty)
        }
    }
}

/// El vistazo: lo que cabe en un widget. Un widget no se abre, se mira de
/// reojo, así que lo que enseña se decide aquí y se comprueba con fechas fijas
/// —no con las de hoy—, que es lo que un widget no puede hacer.
struct VistazoTests {
    private var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }
    private func fecha(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0) -> Date {
        cal.date(from: DateComponents(year: y, month: m, day: d, hour: h))!
    }
    private func tarea(_ t: String, dia: Date? = nil, hora: Int? = nil,
                       limite: Date? = nil, proyecto: UUID? = nil) -> Item {
        var i = Item(title: t)
        i.when = dia
        i.timeOfDay = hora
        i.deadline = limite
        i.projectID = proyecto
        return i
    }
    private var hoy: Date { fecha(2026, 9, 9, 10) }

    @Test func itCountsWhatIsForTodayAndWhatDragsFromBefore() {
        let items = [tarea("a", dia: fecha(2026, 9, 7)),
                     tarea("b", dia: fecha(2026, 9, 8)),
                     tarea("c", dia: fecha(2026, 9, 9)),
                     tarea("d", dia: fecha(2026, 9, 10)),
                     tarea("e")]
        let v = Vistazo.de(items, limite: 5, now: hoy, calendar: cal)
        #expect(v.hoy == 3)
        #expect(v.atrasadas == 2)
        #expect(v.vacio == false)
    }

    /// El mismo orden que la lista de Hoy en la app: primero lo que tiene hora,
    /// por hora, y detrás lo que no la tiene. Un widget que ordenara distinto
    /// enseñaría otra cosa que la app y no se podría creer.
    @Test func itKeepsTheOrderOfTheAppsList() {
        let items = [tarea("sin hora", dia: hoy),
                     tarea("tarde", dia: hoy, hora: 18 * 60),
                     tarea("temprano", dia: hoy, hora: 9 * 60)]
        let v = Vistazo.de(items, limite: 5, now: hoy, calendar: cal)
        #expect(v.filas.map(\.titulo) == ["temprano", "tarde", "sin hora"])
        #expect(v.filas.first?.minuto == 9 * 60)
    }

    @Test func itTrimsToTheLimitAndSaysHowManyAreLeft() {
        let items = (1...7).map { tarea("t\($0)", dia: hoy, hora: $0 * 60) }
        let v = Vistazo.de(items, limite: 3, now: hoy, calendar: cal)
        #expect(v.filas.count == 3)
        #expect(v.restantes == 4)
        #expect(v.hoy == 7)

        let corto = Vistazo.de(Array(items.prefix(2)), limite: 3, now: hoy, calendar: cal)
        #expect(corto.restantes == 0)
    }

    /// Lo hecho, lo aparcado y lo borrado no salen. El borrado importa más de
    /// lo que parece: la lápida se queda en la carpeta treinta días, y el
    /// widget lee la carpeta.
    @Test func doneParkedAndBuriedDoNotShowUp() {
        var hecha = tarea("hecha", dia: hoy); hecha.isCompleted = true
        var aparcada = tarea("aparcada", dia: hoy); aparcada.isSomeday = true
        var borrada = tarea("borrada", dia: hoy); borrada.deletedAt = fecha(2026, 9, 8)
        let v = Vistazo.de([hecha, aparcada, borrada], limite: 5, now: hoy, calendar: cal)
        #expect(v.vacio)
        #expect(v.filas.isEmpty)
    }

    /// Una fecha límite que vence la arrastra a Hoy aunque no estuviera
    /// planificada, igual que en la app.
    @Test func aDueDeadlineDragsItIn() {
        let v = Vistazo.de([tarea("factura", limite: fecha(2026, 9, 9))],
                           limite: 5, now: hoy, calendar: cal)
        #expect(v.hoy == 1)
        #expect(v.filas.first?.titulo == "factura")
    }

    @Test func eachRowNamesItsProject() {
        let p = Project(name: "Mudanza")
        let v = Vistazo.de([tarea("pedir cajas", dia: hoy, proyecto: p.id),
                            tarea("suelta", dia: hoy)],
                           proyectos: [p], limite: 5, now: hoy, calendar: cal)
        #expect(v.filas.first(where: { $0.titulo == "pedir cajas" })?.proyecto == "Mudanza")
        #expect(v.filas.first(where: { $0.titulo == "suelta" })?.proyecto == nil)
    }

    /// La bandeja también: es la cuenta que dice que hay cosas sin decidir, y
    /// en un widget cabe en una línea.
    @Test func itCountsTheInbox() {
        let items = [tarea("sin decidir"), tarea("otra"), tarea("de hoy", dia: hoy)]
        let v = Vistazo.de(items, limite: 5, now: hoy, calendar: cal)
        #expect(v.bandeja == 2)
    }

    @Test func theHeadlineSaysItInWords() {
        let tres = Vistazo.de([tarea("a", dia: fecha(2026, 9, 8)),
                               tarea("b", dia: fecha(2026, 9, 8)),
                               tarea("c", dia: hoy)],
                              limite: 5, now: hoy, calendar: cal)
        #expect(tres.titular == "3 para hoy")
        #expect(tres.apunte == "2 atrasadas")

        let una = Vistazo.de([tarea("a", dia: fecha(2026, 9, 8))],
                             limite: 5, now: hoy, calendar: cal)
        #expect(una.titular == "1 para hoy")
        #expect(una.apunte == "1 atrasada")

        let vacio = Vistazo.de([], limite: 5, now: hoy, calendar: cal)
        #expect(vacio.titular == "Nada para hoy")
        #expect(vacio.apunte == nil)
    }

    /// Y lo que de verdad hace el widget: leer la carpeta que escribió la app.
    /// Es el único sitio donde se comprueba que lo que escribe el almacén lo
    /// entiende quien lo lee desde fuera, que es otro proceso y otra caja.
    @MainActor
    @Test func itReadsTheFolderTheAppWrote() throws {
        let carpeta = FileManager.default.temporaryDirectory
            .appendingPathComponent("pauta-vistazo-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }

        let store = Store(root: carpeta)
        let p = store.addProject(name: "Casa")
        let a = store.addItem(title: "regar las plantas", in: .today)
        store.update({ var c = a; c.projectID = p.id; return c }())
        store.addItem(title: "sin decidir", in: .inbox)

        let v = Vistazo.leer(en: carpeta, limite: 5)
        #expect(v.hoy == 1)
        #expect(v.bandeja == 1)
        #expect(v.filas.first?.titulo == "regar las plantas")
        #expect(v.filas.first?.proyecto == "Casa")
    }

    /// Una carpeta que no existe no es un error: es un teléfono donde la app
    /// todavía no se ha abierto. El widget tiene que dibujar algo.
    @Test func anEmptyFolderIsNotAnError() {
        let v = Vistazo.leer(en: URL(fileURLWithPath: "/no/existe/pauta"), limite: 5)
        #expect(v.vacio)
        #expect(v.titular == "Nada para hoy")
    }
}

/// Los enlaces internos: lo que el widget pide y la app abre. Se prueban por
/// las dos puntas —se construye y se vuelve a leer— porque quien escribe la
/// dirección y quien la interpreta son dos procesos distintos, y una errata en
/// uno de los dos es un toque que no hace nada.
struct DestinoTests {
    @Test func everyDestinationSurvivesTheRoundTrip() {
        let todos: [Enlaces.Destino] = [.hoy, .bandeja, .apuntar, .tarea(UUID())]
        for destino in todos {
            #expect(Enlaces.destino(Enlaces.url(destino)) == destino,
                    "\(destino) no sobrevivió al viaje")
        }
    }

    @Test func theUrlsAreTheOnesTheWidgetWrites() {
        #expect(Enlaces.url(.hoy).absoluteString == "pauta://hoy")
        #expect(Enlaces.url(.bandeja).absoluteString == "pauta://bandeja")
        #expect(Enlaces.url(.apuntar).absoluteString == "pauta://apuntar")
        let id = UUID()
        #expect(Enlaces.url(.tarea(id)).absoluteString == "pauta://tarea/\(id.uuidString)")
    }

    /// Lo que no se reconoce no se inventa: abrir la app en otra pantalla
    /// porque llegó una dirección rara es peor que no abrir nada.
    @Test func anythingElseIsNotADestination() {
        for texto in ["pauta://loquesea", "https://jadrdev.dev", "pauta://tarea/no-es-un-uuid",
                      "pauta://tarea"] {
            #expect(Enlaces.destino(URL(string: texto)!) == nil, "\(texto)")
        }
    }
}

/// Qué entra en `Cualquier momento`.
///
/// La lista dice «lo que se puede hacer ya», y una tarea a las nueve no se
/// puede hacer ya: se hace a las nueve. Con una diaria a una hora, la vieja
/// regla la colaba ahí todos los días.
@MainActor
struct CualquierMomentoTests {
    private func recargar(_ s: Store, _ id: UUID) -> Item? { s.items.first { $0.id == id } }

    @Test func anHourTakesItOutOfAnytime() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "pastilla", in: .today)
        s.setTime(a, to: 9 * 60)
        #expect(s.items(for: .today).map(\.title) == ["pastilla"])
        #expect(s.items(for: .anytime).isEmpty)
    }

    /// Sin hora sigue en las dos: eso no cambia. Es una tarea que de verdad se
    /// puede hacer en cualquier momento de hoy.
    @Test func withoutAnHourItIsInBothLists() {
        let s = Store(inMemory: true)
        s.addItem(title: "comprar pan", in: .today)
        #expect(s.items(for: .today).map(\.title) == ["comprar pan"])
        #expect(s.items(for: .anytime).map(\.title) == ["comprar pan"])
    }

    /// Y lo que da sentido a la lista sigue intacto: la tarea de proyecto sin
    /// fecha, que es «lo quiero hacer, falta cuándo».
    @Test func aProjectTaskWithoutADateIsStillAnytime() {
        let s = Store(inMemory: true)
        let p = s.addProject(name: "Mudanza")
        s.addItem(title: "pedir cajas", in: .project(p.id))
        #expect(s.items(for: .anytime).map(\.title) == ["pedir cajas"])
    }

    /// Quitar la hora la devuelve.
    @Test func removingTheHourBringsItBack() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "pastilla", in: .today)
        s.setTime(a, to: 9 * 60)
        #expect(s.items(for: .anytime).isEmpty)
        s.setTime(recargar(s, a.id)!, to: nil)
        #expect(s.items(for: .anytime).map(\.title) == ["pastilla"])
    }

    /// Lo que **no** puede pasar es que una tarea se quede sin ninguna lista.
    /// Una hora sin día no llega por la interfaz —quitar el día se lleva la
    /// hora—, pero un archivo escrito a mano sí puede traerla, y una tarea
    /// invisible es peor que una mal colocada.
    @Test func anHourWithoutADayDoesNotHideIt() {
        let s = Store(inMemory: true)
        let p = s.addProject(name: "Mudanza")
        var suelta = Item(title: "rara")
        suelta.projectID = p.id
        suelta.timeOfDay = 9 * 60
        #expect(suelta.when == nil)
        #expect(suelta.isAnytime)
    }

    /// Y mover una tarea con hora a `Cualquier momento` **le quita la hora**.
    ///
    /// La regla ya existía en dos sitios —quitar el día se lleva la hora, tanto
    /// al dejarla sin fecha como al aparcarla— y faltaba en el arrastre. Con la
    /// hora puesta y sin día, la tarea no aparecía en la lista donde acababas de
    /// soltarla, y se quedaba con una hora que no dice cuándo.
    @Test func movingItToAnytimeTakesTheHourAway() {
        let s = Store(inMemory: true)
        let p = s.addProject(name: "Mudanza")
        let a = s.addItem(title: "pedir cajas", in: .project(p.id))
        s.setTime(a, to: 9 * 60)
        s.move(recargar(s, a.id)!, to: .anytime)
        let puesta = recargar(s, a.id)
        #expect(puesta?.timeOfDay == nil)
        #expect(puesta?.warnBefore == nil)
        #expect(s.items(for: .anytime).map(\.title) == ["pedir cajas"])
    }

    @Test func andSoDoesMovingItToTheInboxOrToSomeday() {
        for destino in [Perspective.inbox, .someday] {
            let s = Store(inMemory: true)
            let a = s.addItem(title: "pastilla", in: .today)
            s.setTime(a, to: 9 * 60)
            s.move(recargar(s, a.id)!, to: destino)
            #expect(recargar(s, a.id)?.timeOfDay == nil, "\(destino) dejó la hora puesta")
        }
    }

    /// El caso que lo destapó: una diaria a una hora. Hoy sale en Hoy y en
    /// ningún otro sitio; al completarla, la sucesora solo en Próximamente.
    @Test func aDailyOneWithAnHourNeverLandsInAnytime() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "pastilla", in: .today)
        s.setTime(a, to: 9 * 60)
        s.setRecurrence(recargar(s, a.id)!, to: .diaria)
        #expect(s.items(for: .anytime).isEmpty)

        s.toggleComplete(recargar(s, a.id)!)
        #expect(s.items(for: .upcoming).map(\.title) == ["pastilla"])
        #expect(s.items(for: .anytime).isEmpty)
        #expect(s.items(for: .today).isEmpty)
    }
}

/// La instantánea del widget del Mac.
///
/// En el teléfono el widget lee el almacén de verdad, porque los datos viven en
/// la carpeta del grupo. En el Mac no puede: los datos están en iCloud Drive y
/// una extensión de widget va en sandbox, que no entra ahí por ruta. Así que la
/// app le deja escrito lo que hay que enseñar, y esto es ese archivo.
struct InstantaneaTests {
    private var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }
    private func fecha(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0) -> Date {
        cal.date(from: DateComponents(year: y, month: m, day: d, hour: h))!
    }
    private func tarea(_ t: String, dia: Date?, hora: Int? = nil) -> Item {
        var i = Item(title: t)
        i.when = dia
        i.timeOfDay = hora
        return i
    }
    private func archivoTemporal() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("pauta-instantanea-\(UUID().uuidString).json")
    }

    @Test func itSurvivesTheRoundTrip() {
        let hoy = fecha(2026, 9, 9, 10)
        let v = Vistazo.de([tarea("regar", dia: fecha(2026, 9, 8)),
                            tarea("pastilla", dia: hoy, hora: 9 * 60),
                            tarea("sin decidir", dia: nil)],
                           limite: 4, now: hoy, calendar: cal)
        let archivo = archivoTemporal()
        defer { try? FileManager.default.removeItem(at: archivo) }

        Vistazo.publicar(v, en: archivo)
        #expect(Vistazo.instantanea(en: archivo) == v)
    }

    /// Y sabe **qué día** describe. Es lo que salva al widget de mentir: si la
    /// app lleva un día cerrada, la instantánea habla de ayer, y enseñar la
    /// lista de ayer como si fuera la de hoy es peor que no enseñar nada.
    @Test func itKnowsWhichDayItDescribes() {
        let hoy = fecha(2026, 9, 9, 17)
        let v = Vistazo.de([], limite: 4, now: hoy, calendar: cal)
        #expect(v.dia == cal.startOfDay(for: hoy))

        let archivo = archivoTemporal()
        defer { try? FileManager.default.removeItem(at: archivo) }
        Vistazo.publicar(v, en: archivo)
        #expect(Vistazo.instantanea(en: archivo)?.dia == cal.startOfDay(for: hoy))
    }

    /// Sin archivo no hay error: es un Mac donde la app todavía no se ha
    /// abierto nunca.
    @Test func aMissingFileIsNothing() {
        #expect(Vistazo.instantanea(en: archivoTemporal()) == nil)
    }

    /// Y un archivo a medio escribir tampoco revienta el widget.
    @Test func aBrokenFileIsNothingEither() {
        let archivo = archivoTemporal()
        defer { try? FileManager.default.removeItem(at: archivo) }
        try? Data("{ no soy json".utf8).write(to: archivo)
        #expect(Vistazo.instantanea(en: archivo) == nil)
    }

    /// Se escribe entero o no se escribe: el widget puede estar leyendo justo
    /// cuando la app guarda, y un archivo a medias es una lista a medias.
    @Test func itIsWrittenWholeOrNotAtAll() throws {
        let archivo = archivoTemporal()
        defer { try? FileManager.default.removeItem(at: archivo) }
        let hoy = fecha(2026, 9, 9)
        Vistazo.publicar(Vistazo.de([tarea("a", dia: hoy)], limite: 4, now: hoy, calendar: cal),
                         en: archivo)
        Vistazo.publicar(Vistazo.de([tarea("b", dia: hoy), tarea("c", dia: hoy)],
                                    limite: 4, now: hoy, calendar: cal),
                         en: archivo)
        let leido = try #require(Vistazo.instantanea(en: archivo))
        #expect(leido.hoy == 2)
        #expect(leido.filas.count == 2)
    }
}

/// Recortar un vistazo ya hecho.
///
/// La app del Mac escribe **un** archivo y no sabe de qué tamaño es el widget
/// que lo va a leer, así que publica de sobra y quien dibuja recorta. Lo que no
/// puede pasar es que al recortar se pierda la cuenta de lo que sobra.
struct RecorteTests {
    private var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    private func vistazo(_ cuantas: Int, limite: Int) -> Vistazo {
        let hoy = cal.date(from: DateComponents(year: 2026, month: 9, day: 9, hour: 10))!
        let items = (1...cuantas).map { n -> Item in
            var i = Item(title: "t\(n)")
            i.when = hoy
            i.timeOfDay = n * 10
            return i
        }
        return Vistazo.de(items, limite: limite, now: hoy, calendar: cal)
    }

    @Test func itTrimsAndKeepsTheCountOfWhatIsLeft() {
        let publicado = vistazo(12, limite: 9)
        #expect(publicado.filas.count == 9)
        #expect(publicado.restantes == 3)

        let corto = publicado.recortado(a: 4)
        #expect(corto.filas.count == 4)
        // Doce del día menos cuatro enseñadas: ocho, y no las tres de antes.
        #expect(corto.restantes == 8)
        #expect(corto.hoy == 12)
        #expect(corto.dia == publicado.dia)
    }

    @Test func trimmingToMoreThanThereIsChangesNothing() {
        let publicado = vistazo(3, limite: 9)
        #expect(publicado.recortado(a: 9) == publicado)
        #expect(publicado.recortado(a: 3) == publicado)
        #expect(publicado.recortado(a: 3).restantes == 0)
    }
}

/// Completar desde el widget.
///
/// El widget es **otro proceso**: cuando marca una tarea, abre su propio almacén
/// sobre la misma carpeta, la completa y se va. Lo que se prueba aquí es
/// exactamente eso —dos almacenes distintos sobre una carpeta, uno escribe y el
/// otro lo lee— porque es donde puede romperse: si el segundo no ve el cambio,
/// el widget tacharía una tarea que la app sigue creyendo abierta.
@MainActor
struct CompletarDesdeFueraTests {
    private func carpetaTemporal() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("pauta-widget-\(UUID().uuidString)", isDirectory: true)
    }

    @Test func whatOneStoreCompletesTheOtherSees() throws {
        let carpeta = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }

        // La app: crea la tarea.
        let app = Store(root: carpeta)
        let tarea = app.addItem(title: "sacar la basura", in: .today)
        #expect(app.items(for: .today).count == 1)

        // El widget: otro almacén, la misma carpeta.
        let widget = Store(root: carpeta)
        let vista = try #require(widget.items.first { $0.id == tarea.id })
        #expect(vista.isCompleted == false)
        widget.toggleComplete(vista)

        // Y la app, al releer, la ve hecha.
        app.reload()
        #expect(app.items(for: .today).isEmpty)
        #expect(app.items.first { $0.id == tarea.id }?.isCompleted == true)
    }

    /// Y lo que hace que esto no se pueda reimplementar en el widget: completar
    /// una repetitiva **pare la siguiente**. Si el widget tocara el campo a mano
    /// en vez de usar el almacén, la serie se cortaría desde la pantalla de
    /// inicio y nadie se enteraría hasta echar de menos la tarea de mañana.
    @Test func completingARepeatingOneFromOutsideStillSpawnsTheNextOne() throws {
        let carpeta = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }

        let app = Store(root: carpeta)
        let pastilla = app.addItem(title: "pastilla", in: .today)
        app.setTime(pastilla, to: 9 * 60)
        app.setRecurrence(app.items.first { $0.id == pastilla.id }!, to: .diaria)

        let widget = Store(root: carpeta)
        widget.toggleComplete(try #require(widget.items.first { $0.id == pastilla.id }))

        app.reload()
        let sucesora = try #require(app.items.first { $0.spawnedFrom == pastilla.id })
        #expect(sucesora.isCompleted == false)
        #expect(sucesora.recurrence == .diaria)
        #expect(sucesora.timeOfDay == 9 * 60)
    }

    /// Descompletar también: el círculo del widget es un interruptor, no un
    /// botón de un solo sentido, y el arrepentimiento inmediato es el caso más
    /// común de todos.
    @Test func andItCanBeUndoneFromOutsideToo() throws {
        let carpeta = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }

        let app = Store(root: carpeta)
        let tarea = app.addItem(title: "regar", in: .today)
        app.toggleComplete(tarea)
        #expect(app.items(for: .today).isEmpty)

        let widget = Store(root: carpeta)
        widget.toggleComplete(try #require(widget.items.first { $0.id == tarea.id }))

        app.reload()
        #expect(app.items(for: .today).map(\.title) == ["regar"])
    }
}

/// El puente entre dos carpetas de datos.
///
/// El teléfono no puede leer la carpeta del Mac por ruta, pero sí una que le
/// des tú con el selector de archivos del sistema. Y entonces no conviene
/// apuntar el almacén ahí: la carpeta puede no estar —el iPhone sin red, el
/// permiso caducado— y la app tiene que seguir funcionando. Así que cada lado
/// guarda lo suyo y esto los cruza.
///
/// La regla es la que ya usa la sincronización del Mac: **gana la versión
/// modificada más recientemente**. Y se aplica archivo a archivo, que es lo que
/// hace que dos aparatos tocando tareas distintas no se pisen nunca.
struct PuenteTests {
    private func carpeta() -> URL {
        let u = FileManager.default.temporaryDirectory
            .appendingPathComponent("pauta-puente-\(UUID().uuidString)", isDirectory: true)
        for sub in ["items", "projects", "areas"] {
            try? FileManager.default.createDirectory(
                at: u.appendingPathComponent(sub), withIntermediateDirectories: true)
        }
        return u
    }

    /// Escribe una tarea a mano, con la fecha que haga falta para la prueba.
    private func poner(_ carpeta: URL, id: UUID = UUID(), titulo: String,
                       actualizada: String, borrada: String? = nil) {
        var campos = """
            {"id": "\(id.uuidString)", "title": "\(titulo)", "notes": "",
             "isCompleted": false, "isSomeday": false, "position": 0,
             "checklist": [], "tags": [],
             "createdAt": "2026-09-01T10:00:00.000Z",
             "updatedAt": "\(actualizada)"
            """
        if let borrada { campos += ", \"deletedAt\": \"\(borrada)\"" }
        campos += "}"
        try? Data(campos.utf8).write(
            to: carpeta.appendingPathComponent("items/\(id.uuidString).json"))
    }

    private func titulos(_ carpeta: URL) -> [String] {
        let dir = carpeta.appendingPathComponent("items")
        let archivos = (try? FileManager.default.contentsOfDirectory(at: dir,
                        includingPropertiesForKeys: nil)) ?? []
        let d = ISODate.decodificador()
        return archivos.filter { $0.pathExtension == "json" }
            .compactMap { try? Data(contentsOf: $0) }
            .compactMap { try? d.decode(Item.self, from: $0) }
            .filter { $0.deletedAt == nil }
            .map(\.title).sorted()
    }

    @Test func itBringsAndTakesWhatIsOnlyOnOneSide() {
        let telefono = carpeta(), mac = carpeta()
        defer { try? FileManager.default.removeItem(at: telefono)
                try? FileManager.default.removeItem(at: mac) }
        poner(telefono, titulo: "comprar pilas", actualizada: "2026-09-10T09:00:00.000Z")
        poner(mac, titulo: "renovar el seguro", actualizada: "2026-09-10T09:00:00.000Z")

        let balance = Puente.cruzar(telefono, mac)
        #expect(titulos(telefono) == ["comprar pilas", "renovar el seguro"])
        #expect(titulos(mac) == ["comprar pilas", "renovar el seguro"])
        #expect(balance.traidas == 1)
        #expect(balance.llevadas == 1)
    }

    /// Con el mismo archivo en los dos lados, gana el más reciente. Es la regla
    /// del almacén, aplicada aquí para que no haya dos verdades.
    @Test func theNewerVersionWins() {
        let telefono = carpeta(), mac = carpeta()
        defer { try? FileManager.default.removeItem(at: telefono)
                try? FileManager.default.removeItem(at: mac) }
        let id = UUID()
        poner(telefono, id: id, titulo: "lo viejo", actualizada: "2026-09-10T09:00:00.000Z")
        poner(mac, id: id, titulo: "lo nuevo", actualizada: "2026-09-10T11:00:00.000Z")

        Puente.cruzar(telefono, mac)
        #expect(titulos(telefono) == ["lo nuevo"])
        #expect(titulos(mac) == ["lo nuevo"])
    }

    /// Y una lápida viaja como cualquier otra versión: borrar en el Mac tiene
    /// que borrar en el teléfono, o la tarea resucitaría en el siguiente cruce.
    @Test func aTombstoneTravels() {
        let telefono = carpeta(), mac = carpeta()
        defer { try? FileManager.default.removeItem(at: telefono)
                try? FileManager.default.removeItem(at: mac) }
        let id = UUID()
        poner(telefono, id: id, titulo: "devolver el paquete",
              actualizada: "2026-09-10T09:00:00.000Z")
        poner(mac, id: id, titulo: "devolver el paquete",
              actualizada: "2026-09-10T10:00:00.000Z", borrada: "2026-09-10T10:00:00.000Z")

        Puente.cruzar(telefono, mac)
        #expect(titulos(telefono).isEmpty)
    }

    /// Cruzar dos veces no hace nada la segunda: si no fuera así, cada cruce
    /// tocaría archivos intactos y le daría trabajo a iCloud por nada.
    @Test func crossingTwiceChangesNothing() {
        let telefono = carpeta(), mac = carpeta()
        defer { try? FileManager.default.removeItem(at: telefono)
                try? FileManager.default.removeItem(at: mac) }
        poner(telefono, titulo: "una", actualizada: "2026-09-10T09:00:00.000Z")
        poner(mac, titulo: "otra", actualizada: "2026-09-10T09:00:00.000Z")

        Puente.cruzar(telefono, mac)
        let segundo = Puente.cruzar(telefono, mac)
        #expect(segundo == Puente.Balance())
    }

    /// Lo que no es un JSON de datos se deja en paz: `.DS_Store`, y sobre todo
    /// los marcadores `.icloud` de lo que iCloud tiene desalojado —copiar uno
    /// sería copiar un archivo vacío encima de una tarea de verdad—.
    @Test func itLeavesAloneWhatIsNotData() {
        let telefono = carpeta(), mac = carpeta()
        defer { try? FileManager.default.removeItem(at: telefono)
                try? FileManager.default.removeItem(at: mac) }
        try? Data("basura".utf8).write(to: mac.appendingPathComponent("items/.DS_Store"))
        try? Data().write(to: mac.appendingPathComponent("items/.algo.json.icloud"))
        poner(mac, titulo: "de verdad", actualizada: "2026-09-10T09:00:00.000Z")

        let balance = Puente.cruzar(telefono, mac)
        #expect(titulos(telefono) == ["de verdad"])
        #expect(balance.traidas == 1)
        #expect(balance.pendientesDeBajar == 1)
    }

    /// Una carpeta a medio hacer no es un error: es un Mac donde la app aún no
    /// ha creado sus subcarpetas.
    @Test func aHalfEmptyFolderIsNotAnError() {
        let telefono = carpeta()
        let vacia = FileManager.default.temporaryDirectory
            .appendingPathComponent("pauta-vacia-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: telefono)
                try? FileManager.default.removeItem(at: vacia) }
        poner(telefono, titulo: "sola", actualizada: "2026-09-10T09:00:00.000Z")

        let balance = Puente.cruzar(telefono, vacia)
        #expect(balance.llevadas == 1)
        #expect(titulos(vacia) == ["sola"])
    }
}

/// El vistazo por el aire, camino del reloj.
///
/// Viaja empaquetado en el contexto de aplicación del reloj, así que tiene que
/// sobrevivir al viaje entero — y lo que no se entienda tiene que decir que no
/// se entiende, en vez de dibujar medio vistazo en una muñeca.
struct VistazoPorElAireTests {
    private var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    @Test func itSurvivesTheTrip() throws {
        let hoy = cal.date(from: DateComponents(year: 2026, month: 9, day: 10, hour: 9))!
        var pastilla = Item(title: "pastilla")
        pastilla.when = hoy
        pastilla.timeOfDay = 9 * 60
        var arrastrada = Item(title: "llamar al taller")
        arrastrada.when = cal.date(byAdding: .day, value: -2, to: hoy)

        let ida = Vistazo.de([pastilla, arrastrada, Item(title: "sin decidir")],
                             limite: 4, now: hoy, calendar: cal)
        let datos = try #require(ida.datos())
        #expect(Vistazo.desde(datos) == ida)
    }

    /// Basura no es un vistazo. Es lo que llegaría de una versión del teléfono
    /// que ya no habla el mismo idioma.
    @Test func rubbishIsNothing() {
        #expect(Vistazo.desde(Data("no soy un vistazo".utf8)) == nil)
        #expect(Vistazo.desde(Data()) == nil)
    }

    /// Y la llave es una sola, para las dos puntas.
    @Test func thereIsOneKey() {
        #expect(Vistazo.clave == "vistazo")
    }
}

/// La sucesora de una repetitiva, cuando hay dos aparatos.
///
/// Con el puente en marcha, la misma tarea vive en el Mac y en el teléfono. Si
/// se completa en los dos —o en uno y luego cruza— cada lado paría **su propia**
/// sucesora, con identidad distinta, y el cruce las traía las dos: dos
/// «Revisión diaria» para mañana. Pasó de verdad.
///
/// La identidad de una repetición no puede ser aleatoria: la vuelta del día 11
/// de una tarea **es la misma vuelta** la calcule quien la calcule.
@MainActor
struct SucesoraSinDuplicarTests {
    private func carpeta() -> URL {
        let u = FileManager.default.temporaryDirectory
            .appendingPathComponent("pauta-sucesora-\(UUID().uuidString)", isDirectory: true)
        return u
    }

    @Test func twoDevicesCompletingTheSameOneSpawnTheSameSuccessor() throws {
        let unaCarpeta = carpeta(), otraCarpeta = carpeta()
        defer { try? FileManager.default.removeItem(at: unaCarpeta)
                try? FileManager.default.removeItem(at: otraCarpeta) }

        // El Mac: una diaria con hora.
        let mac = Store(root: unaCarpeta)
        let diaria = mac.addItem(title: "Revisión diaria", in: .today)
        mac.setTime(diaria, to: 20 * 60)
        mac.setRecurrence(mac.items.first { $0.id == diaria.id }!, to: .diaria)

        // El puente la lleva al teléfono.
        Puente.cruzar(unaCarpeta, otraCarpeta)
        let telefono = Store(root: otraCarpeta)
        #expect(telefono.items.contains { $0.id == diaria.id })

        // Y cada lado la completa por su cuenta, que es lo que pasa cuando la
        // marcas en el Mac y el teléfono todavía no se había enterado.
        mac.toggleComplete(mac.items.first { $0.id == diaria.id }!)
        telefono.toggleComplete(telefono.items.first { $0.id == diaria.id }!)

        // Las dos sucesoras tienen que ser **la misma**.
        let unaSucesora = try #require(mac.items.first { $0.spawnedFrom == diaria.id })
        let otraSucesora = try #require(telefono.items.first { $0.spawnedFrom == diaria.id })
        #expect(unaSucesora.id == otraSucesora.id,
                "cada aparato parió una sucesora distinta: al cruzar habrá dos")

        // Y al cruzar queda una sola.
        Puente.cruzar(unaCarpeta, otraCarpeta)
        mac.reload()
        let manana = mac.items.filter { $0.spawnedFrom == diaria.id && $0.deletedAt == nil }
        #expect(manana.count == 1, "quedaron \(manana.count) sucesoras")
    }

    /// Y completar dos veces la misma vuelta tampoco duplica: si la sucesora ya
    /// existe, no se crea otra.
    @Test func spawningTwiceLeavesOne() throws {
        let carpeta = carpeta()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let store = Store(root: carpeta)
        let diaria = store.addItem(title: "pastilla", in: .today)
        store.setRecurrence(store.items.first { $0.id == diaria.id }!, to: .diaria)

        store.toggleComplete(store.items.first { $0.id == diaria.id }!)
        // Se descompleta y se vuelve a completar: la vuelta de mañana es la
        // misma, así que la sucesora tiene que seguir siendo una.
        store.toggleComplete(store.items.first { $0.id == diaria.id }!)
        store.toggleComplete(store.items.first { $0.id == diaria.id }!)

        let sucesoras = store.items.filter { $0.spawnedFrom == diaria.id && $0.deletedAt == nil }
        #expect(sucesoras.count == 1, "quedaron \(sucesoras.count)")
    }
}

/// Lo borrado no vuelve.
///
/// Una vuelta de una repetitiva que borras a mano tiene que quedarse borrada.
/// Si la madre se completa otra vez —desde el otro aparato, o descompletando y
/// volviendo a completar— la vuelta **no se recrea**: la borraste tú.
///
/// Esto pasó de verdad: «esa tarea la borré ayer y volvió a aparecer».
@MainActor
struct LoBorradoNoVuelveTests {
    private func carpeta() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("pauta-resucita-\(UUID().uuidString)", isDirectory: true)
    }

    @Test func aDeletedOccurrenceStaysDeleted() throws {
        let dir = carpeta()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = Store(root: dir)
        let madre = store.addItem(title: "Revisión diaria", in: .today)
        store.setRecurrence(store.items.first { $0.id == madre.id }!, to: .diaria)

        store.toggleComplete(store.items.first { $0.id == madre.id }!)
        let vuelta = try #require(store.items.first { $0.spawnedFrom == madre.id })
        store.delete(vuelta)
        #expect(store.items.contains { $0.id == vuelta.id } == false)

        // La madre se descompleta y se vuelve a completar.
        store.toggleComplete(store.items.first { $0.id == madre.id }!)
        store.toggleComplete(store.items.first { $0.id == madre.id }!)

        let vueltas = store.items.filter { $0.spawnedFrom == madre.id }
        #expect(vueltas.isEmpty, "resucitó: \(vueltas.map(\.title))")
    }

    /// Y tampoco vuelve desde el otro aparato. La lápida viaja por el puente, y
    /// el que recibe tiene que respetarla aunque complete la madre después.
    @Test func andItDoesNotComeBackFromTheOtherDevice() throws {
        let aqui = carpeta(), alla = carpeta()
        defer { try? FileManager.default.removeItem(at: aqui)
                try? FileManager.default.removeItem(at: alla) }

        let mac = Store(root: aqui)
        let madre = mac.addItem(title: "Revisión diaria", in: .today)
        mac.setRecurrence(mac.items.first { $0.id == madre.id }!, to: .diaria)
        mac.toggleComplete(mac.items.first { $0.id == madre.id }!)
        let vuelta = try #require(mac.items.first { $0.spawnedFrom == madre.id })
        // Se borra aquí: eso deja lápida.
        mac.delete(vuelta)

        // El teléfono recibe la madre completada y la lápida de la vuelta.
        Puente.cruzar(aqui, alla)
        let telefono = Store(root: alla)
        #expect(telefono.items.contains { $0.id == vuelta.id } == false)

        // Y si el teléfono completa la madre por su cuenta, no la revive.
        if let suya = telefono.items.first(where: { $0.id == madre.id }) {
            telefono.toggleComplete(suya)   // descompletar
            telefono.toggleComplete(telefono.items.first { $0.id == madre.id }!)
        }
        let revividas = telefono.items.filter { $0.id == vuelta.id }
        #expect(revividas.isEmpty, "el teléfono resucitó la tarea borrada en el Mac")
    }
}

/// Borrar una repetitiva se lleva sus repeticiones por hacer, y **no** las
/// tachadas: tachar es acabar, no borrar.
@MainActor
struct BorrarUnaSerieTests {
    /// Una diaria tachada dos veces: dos hechas y una pendiente.
    private func serie() -> (Store, primera: UUID, segunda: UUID, pendiente: UUID) {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "Regar", in: .today)
        s.setRecurrence(s.items.first { $0.id == a.id }!, to: .diaria)
        s.toggleComplete(s.items.first { $0.id == a.id }!)
        let b = s.items.first { $0.spawnedFrom == a.id }!
        s.toggleComplete(b)
        let c = s.items.first { $0.spawnedFrom == b.id }!
        return (s, a.id, b.id, c.id)
    }

    /// El caso que se quejaba: borras la de hoy, ya tachada, y la de mañana
    /// tiene que irse con ella.
    @Test func deletingADoneOneTakesThePendingOnes() {
        let (s, primera, segunda, pendiente) = serie()
        s.delete(s.items.first { $0.id == segunda }!)
        #expect(!s.items.contains { $0.id == segunda })
        #expect(!s.items.contains { $0.id == pendiente })
        // La otra tachada sigue: es historial.
        #expect(s.items.contains { $0.id == primera && $0.isCompleted })
    }

    /// Borrar la pendiente no se lleva el historial.
    @Test func deletingThePendingOneKeepsTheDoneOnes() {
        let (s, primera, segunda, pendiente) = serie()
        s.delete(s.items.first { $0.id == pendiente }!)
        #expect(s.items.filter { [primera, segunda].contains($0.id) }.count == 2)
        #expect(!s.items.contains { !$0.isCompleted })
    }

    /// ⌘Z devuelve lo que se fue junto, junto.
    @Test func undoBringsThemAllBack() {
        let (s, _, segunda, pendiente) = serie()
        s.delete(s.items.first { $0.id == segunda }!)
        #expect(s.deshacerUltimoBorrado() == "Regar")
        #expect(s.items.contains { $0.id == segunda })
        #expect(s.items.contains { $0.id == pendiente })
        #expect(!s.hayAlgoQueDeshacer)
    }

    /// La papelera enseña una fila, y devolverla las devuelve todas, aunque
    /// en la cadena haya tachadas vivas en medio.
    @Test func theTrashShowsOneRowAndRestoresTheSeries() {
        let (s, _, segunda, pendiente) = serie()
        s.delete(s.items.first { $0.id == segunda }!)
        let filas = s.borradasEnPapelera
        #expect(filas.count == 1)
        #expect(filas.first?.vueltas == 2)
        // La fila es la pendiente, la que estaba viva.
        #expect(filas.first?.tarea.id == pendiente)
        s.restaurar(segunda)
        #expect(s.borradas.isEmpty)
        #expect(s.items.contains { $0.id == pendiente })
    }

    /// Una tarea que no se repite se borra sola, como siempre.
    @Test func aPlainTaskGoesAlone() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "Una", in: .today)
        _ = s.addItem(title: "Otra", in: .today)
        s.delete(a)
        #expect(s.items.map(\.title) == ["Otra"])
        #expect(s.borradasEnPapelera.first?.vueltas == 1)
    }

    /// Destachar retira la sucesora, pero eso no es un borrado tuyo: ⌘Z no
    /// tiene nada que devolver.
    @Test func uncompletingIsNotSomethingToUndo() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "Regar", in: .today)
        s.setRecurrence(s.items.first { $0.id == a.id }!, to: .diaria)
        s.toggleComplete(s.items.first { $0.id == a.id }!)
        s.toggleComplete(s.items.first { $0.id == a.id }!)
        #expect(!s.hayAlgoQueDeshacer)
    }
}

/// Comparar versiones, que es la única parte de un actualizador que piensa.
///
/// Y la que se rompe sola si se compara como texto: «0.10.0» es **posterior** a
/// «0.9.0», y ordenando cadenas sale al revés. Con el número de versión que
/// tenemos hoy —0.3.0— eso tardaría meses en morder, que es justo cuando nadie
/// se acuerda de por qué la app dejó de avisar.
struct VersionTests {
    @Test func itReadsWhatGitHubWrites() throws {
        // Las etiquetas del repositorio llevan «v» delante; el plist de la app,
        // no. Las dos formas tienen que leerse igual.
        #expect(Version("v0.3.0") == Version("0.3.0"))
        #expect(Version("0.3.0") == Version(mayor: 0, menor: 3, parche: 0))
        #expect(Version("0.3") == Version(mayor: 0, menor: 3, parche: 0))
    }

    @Test func nonsenseIsNotAVersion() {
        #expect(Version("") == nil)
        #expect(Version("hola") == nil)
        #expect(Version("v") == nil)
    }

    @Test func theOrderIsByNumberAndNotByText() throws {
        let nueve = try #require(Version("0.9.0"))
        let diez = try #require(Version("0.10.0"))
        #expect(nueve < diez, "0.10.0 tiene que ser posterior a 0.9.0")
        #expect(try #require(Version("1.0.0")) > diez)
        #expect(try #require(Version("0.3.1")) > #require(Version("0.3.0")))
        #expect(try #require(Version("0.3.0")) == #require(Version("0.3.0")))
    }

    /// Lo que decide si se avisa. Una versión igual o anterior no es novedad, y
    /// avisar de una que ya tienes es la forma más rápida de que dejes de leer
    /// los avisos.
    @Test func onlySomethingNewerIsNews() throws {
        let mia = try #require(Version("0.3.0"))
        #expect(Version.hayNovedad(tengo: mia, hay: try #require(Version("0.3.1"))))
        #expect(Version.hayNovedad(tengo: mia, hay: try #require(Version("1.0.0"))))
        #expect(Version.hayNovedad(tengo: mia, hay: mia) == false)
        #expect(Version.hayNovedad(tengo: mia, hay: try #require(Version("0.2.9"))) == false)
    }

    /// Y se lee lo que contesta GitHub de verdad, no un JSON inventado: esta es
    /// la forma exacta de su respuesta, recortada.
    @Test func itUnderstandsWhatGitHubAnswers() throws {
        let json = Data("""
        {
          "tag_name": "v0.3.0",
          "name": "Pauta 0.3.0",
          "html_url": "https://github.com/jadrdev/pauta/releases/tag/v0.3.0",
          "published_at": "2026-09-10T11:41:38Z",
          "draft": false,
          "prerelease": false
        }
        """.utf8)
        let ultima = try #require(Lanzamiento.desde(json))
        #expect(ultima.version == Version("0.3.0"))
        #expect(ultima.nombre == "Pauta 0.3.0")
        #expect(ultima.url.absoluteString.hasSuffix("v0.3.0"))
    }

    /// Un borrador o una previa no son una versión para nadie.
    @Test func draftsAndPreviewsDoNotCount() {
        for campo in ["\"draft\": true, \"prerelease\": false",
                      "\"draft\": false, \"prerelease\": true"] {
            let json = Data("""
            { "tag_name": "v9.9.9", "name": "x",
              "html_url": "https://github.com/jadrdev/pauta/releases/tag/v9.9.9",
              \(campo) }
            """.utf8)
            #expect(Lanzamiento.desde(json) == nil)
        }
    }
}

/// Cuándo se mira si hay versión nueva.
@MainActor
struct MiradaDeVersionesTests {
    private func limpios(_ nombre: String) -> Ajustes {
        let d = UserDefaults(suiteName: nombre)!
        d.removePersistentDomain(forName: nombre)
        return Ajustes(defaults: d)
    }

    @Test func theFirstTimeItLooks() {
        let a = limpios("pauta.tests.versiones.primera")
        #expect(a.avisarDeVersiones)
        #expect(a.tocaMirarVersiones())
    }

    /// Una vez al día. Preguntar en cada arranque es gastar la red de otro por
    /// costumbre, y esto se publica cada varios días.
    @Test func onceADayIsEnough() {
        let a = limpios("pauta.tests.versiones.dia")
        let ahora = Date(timeIntervalSince1970: 1_800_000_000)
        a.ultimaMiradaDeVersiones = ahora
        #expect(a.tocaMirarVersiones(ahora: ahora.addingTimeInterval(3600)) == false)
        #expect(a.tocaMirarVersiones(ahora: ahora.addingTimeInterval(23 * 3600)) == false)
        #expect(a.tocaMirarVersiones(ahora: ahora.addingTimeInterval(25 * 3600)))
    }

    /// Y apagado es apagado: ni la primera vez.
    @Test func offMeansOff() {
        let a = limpios("pauta.tests.versiones.apagado")
        a.avisarDeVersiones = false
        #expect(a.tocaMirarVersiones() == false)
    }
}

/// Un servidor de mentira para poder probar la consulta entera sin salir a
/// internet: los tests no pueden depender de que GitHub esté en pie.
private final class ServidorFalso: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var estado = 200
    nonisolated(unsafe) static var cuerpo = Data()
    nonisolated(unsafe) static var cabecera: String?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        Self.cabecera = request.value(forHTTPHeaderField: "Accept")
        let r = HTTPURLResponse(url: request.url!, statusCode: Self.estado,
                                httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.cuerpo)
        client?.urlProtocolDidFinishLoading(self)
    }

    static func sesion() -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [ServidorFalso.self]
        return URLSession(configuration: c)
    }
}

/// La consulta, de principio a fin.
///
/// En serie: el servidor de mentira es uno solo y compartido, y en paralelo
/// cada prueba le cambiaría la respuesta a la de al lado.
@Suite(.serialized)
struct ConsultaDeVersionesTests {
    private let respuesta = Data("""
    { "tag_name": "v0.4.0", "name": "Pauta 0.4.0",
      "html_url": "https://github.com/jadrdev/pauta/releases/tag/v0.4.0",
      "draft": false, "prerelease": false }
    """.utf8)

    @Test func itAsksAndReadsTheAnswer() async throws {
        ServidorFalso.estado = 200
        ServidorFalso.cuerpo = respuesta
        let ultima = try #require(await Novedades.ultima(sesion: ServidorFalso.sesion()))
        #expect(ultima.version == Version("0.4.0"))
        // Y se pide el formato de la API, no el HTML de la página.
        #expect(ServidorFalso.cabecera == "application/vnd.github+json")
    }

    /// Que GitHub conteste un error no es un problema del usuario: se calla y
    /// se prueba mañana.
    @Test func aBadAnswerIsSilence() async {
        ServidorFalso.estado = 500
        ServidorFalso.cuerpo = respuesta
        #expect(await Novedades.ultima(sesion: ServidorFalso.sesion()) == nil)
    }

    /// Y contestar algo que no se entiende tampoco rompe nada.
    @Test func nonsenseIsSilenceToo() async {
        ServidorFalso.estado = 200
        ServidorFalso.cuerpo = Data("no soy json".utf8)
        #expect(await Novedades.ultima(sesion: ServidorFalso.sesion()) == nil)
    }
}

/// Lo que se enseña en la esfera del reloj.
///
/// Son decisiones puras y se prueban aquí: en una complicación no hay pantalla
/// que mirar, y menos todavía en un reloj que aún no se puede instalar.
struct EsferaTests {
    private let ayer = Date(timeIntervalSince1970: 1_800_000_000)
    private var hoy: Date { ayer.addingTimeInterval(86_400) }

    private func vistazo(dia: Date, hoyCuenta: Int, atrasadas: Int = 0) -> Vistazo {
        Vistazo(dia: dia, hoy: hoyCuenta, atrasadas: atrasadas, bandeja: 0,
                filas: [], restantes: 0)
    }

    /// Lo guardado solo vale si habla de hoy. Una esfera que enseñe la cuenta
    /// de ayer como si fuera la de hoy hace más daño que una que diga que no
    /// sabe: se mira de reojo y no se comprueba.
    @Test func yesterdaysGlanceIsNotTodays() {
        #expect(Vistazo.deHoy(vistazo(dia: hoy, hoyCuenta: 3), ahora: hoy) != nil)
        #expect(Vistazo.deHoy(vistazo(dia: ayer, hoyCuenta: 3), ahora: hoy) == nil)
        #expect(Vistazo.deHoy(nil, ahora: hoy) == nil)
    }

    /// El renglón de una línea: lo que cabe al lado de la hora.
    @Test func oneLineSaysBothNumbers() {
        #expect(vistazo(dia: hoy, hoyCuenta: 3).renglon == "3 para hoy")
        #expect(vistazo(dia: hoy, hoyCuenta: 3, atrasadas: 2).renglon == "3 para hoy · 2 atrasadas")
        #expect(vistazo(dia: hoy, hoyCuenta: 0).renglon == "Nada para hoy")
    }

    /// Y el cero se dice con su número. «Nada» en un círculo de doce puntos no
    /// cabe, y dejarlo en blanco parece que la complicación se rompió.
    @Test func zeroIsStillANumber() {
        #expect(vistazo(dia: hoy, hoyCuenta: 0).cifra == "0")
        #expect(vistazo(dia: hoy, hoyCuenta: 12).cifra == "12")
    }
}

/// Lo que el reloj le pide al teléfono.
@MainActor
struct OrdenDesdeElRelojTests {
    private func store() -> Store {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pauta-orden-\(UUID().uuidString)")
        return Store(root: dir)
    }

    /// El sobre en el que viaja: va y vuelve entero, diga lo que diga.
    @Test(arguments: [Orden.completar(UUID()), .refrescar, .apuntar("Comprar pan")])
    func theOrderSurvivesTheTrip(_ ida: Orden) throws {
        let vuelta = try #require(Orden.desde(ida.carga()))
        #expect(vuelta == ida)
    }

    /// Lo dictado viaja **tal cual**, con sus tildes y sus espacios: quien
    /// decide qué es un título es el almacén al recibirlo, no el reloj al
    /// mandarlo.
    @Test func whatYouDictateTravelsUntouched() throws {
        let dicho = "  Llamar a la  asegurAdora ñ  "
        let vuelta = try #require(Orden.desde(Orden.apuntar(dicho).carga()))
        #expect(vuelta == .apuntar(dicho))
    }

    /// Apuntar por voz mete en la bandeja, y usa lo mismo que el campo de
    /// escribir: un dictado es una línea, pero un atajo puede traer un texto
    /// entero y ahí son varias tareas, no una con tres renglones dentro.
    @Test func dictatingAddsToTheInbox() throws {
        let s = store()
        let nuevas = s.addItems(from: "Comprar pan\nLlamar a Ana", in: .inbox)
        #expect(nuevas.count == 2)
        let primera = try #require(s.items.first { $0.title == "Comprar pan" })
        #expect(primera.projectID == nil)
        #expect(primera.when == nil)
        #expect(primera.isSomeday == false)
    }

    /// Lo que el reloj enseña es de hoy o no se enseña.
    ///
    /// La complicación ya descartaba lo viejo; la app del reloj no, y enseñaba
    /// las tareas del día que fuera como si fueran las de hoy. El contexto de
    /// WatchConnectivity lo guarda el sistema y sobrevive a apagar el reloj, así
    /// que «lo último que llegó» puede ser de hace días.
    @Test func theWatchDoesNotShowOtherDaysTasks() {
        let ayer = Date(timeIntervalSince1970: 1_800_000_000)
        let hoy = ayer.addingTimeInterval(86_400)
        let viejo = Vistazo(dia: ayer, hoy: 3, atrasadas: 0, bandeja: 0,
                            filas: [], restantes: 0)
        #expect(Vistazo.deHoy(viejo, ahora: hoy) == nil)
        #expect(Vistazo.deHoy(viejo, ahora: ayer) != nil)
    }

    /// Y lo que no se entiende no se obedece. Una orden a medias es peor que
    /// ninguna: tacharía la tarea equivocada.
    @Test func nonsenseIsNotAnOrder() {
        #expect(Orden.desde([:]) == nil)
        #expect(Orden.desde([Orden.clave: Data("x".utf8)]) == nil)
    }

    /// Y una orden de una versión que no se conoce tampoco se obedece a medias.
    /// El reloj y el teléfono se instalan juntos, pero no siempre: quien se
    /// quede atrás tiene que callarse, no adivinar.
    @Test func anOrderFromTheFutureIsIgnored() {
        let futura = Data(#"{"regalar":{"_0":"algo"}}"#.utf8)
        #expect(Orden.desde([Orden.clave: futura]) == nil)
    }

    /// **No alterna, marca.** Es la diferencia entre una orden y un
    /// interruptor: la entrega puede repetirse —se reintenta cuando el reloj
    /// vuelve a estar cerca— y un alternar repetido descompletaría la tarea que
    /// acabas de tachar.
    @Test func completingTwiceCompletesOnce() throws {
        let s = store()
        let item = s.addItem(title: "Regar", in: .inbox)
        #expect(s.completar(item.id))
        #expect(s.completar(item.id) == false)
        let ahora = try #require(s.items.first { $0.id == item.id })
        #expect(ahora.isCompleted)
    }

    /// Una tarea que ya no está no se tacha, y no es un error: puede haberse
    /// borrado en el teléfono mientras la orden viajaba.
    @Test func anOrderForSomethingGoneDoesNothing() {
        let s = store()
        let item = s.addItem(title: "Regar", in: .inbox)
        s.delete(item)
        #expect(s.completar(item.id) == false)
        #expect(s.completar(UUID()) == false)
    }
}

/// Hoy con varias tareas del mismo proyecto: se agrupan bajo él, con un
/// contador que mide **lo de hoy** y no el proyecto entero.
@MainActor
@Suite struct AgrupadoDeHoyTests {

    /// Crea una tarea de hoy dentro de un proyecto.
    private func tarea(_ titulo: String, de proyecto: Project?, en s: Store) -> Item {
        var item = s.addItem(title: titulo, in: .today)
        item.projectID = proyecto?.id
        s.update(item)
        return s.items.first { $0.id == item.id }!
    }

    private func bloques(_ s: Store) -> [BloqueDeHoy] {
        Hoy.bloques(sinHora: s.items(for: .today), hechasHoy: s.hechasHoy)
    }

    private func titulos(_ bloques: [BloqueDeHoy]) -> [String] {
        bloques.map {
            switch $0 {
            case .suelta(let item): item.title
            case .proyecto(let grupo): "[\(grupo.tareas.map(\.title).joined(separator: " "))]"
            }
        }
    }

    /// Una sola tarea de un proyecto no monta una caja con cabecera: serían tres
    /// líneas para decir lo que decía una.
    @Test func oneTaskIsNotWorthAGroup() {
        let s = Store(inMemory: true)
        let p = s.addProject(name: "Mudanza")
        _ = tarea("comprar tinta", de: nil, en: s)
        _ = tarea("llamar a la gestoría", de: p, en: s)
        #expect(titulos(bloques(s)) == ["comprar tinta", "llamar a la gestoría"])
    }

    /// Desde dos, sí.
    @Test func twoTasksOfTheSameProjectGroup() {
        let s = Store(inMemory: true)
        let p = s.addProject(name: "Mudanza")
        _ = tarea("furgoneta", de: p, en: s)
        _ = tarea("comunidad", de: p, en: s)
        #expect(titulos(bloques(s)) == ["[furgoneta comunidad]"])
    }

    /// El grupo se coloca donde estaba su **primera** tarea en el orden manual:
    /// agrupar no puede reordenarte la mañana.
    @Test func theGroupSitsWhereItsFirstTaskWas() {
        let s = Store(inMemory: true)
        let p = s.addProject(name: "Mudanza")
        _ = tarea("gestoría", de: nil, en: s)
        _ = tarea("furgoneta", de: p, en: s)
        _ = tarea("tinta", de: nil, en: s)
        _ = tarea("comunidad", de: p, en: s)
        #expect(titulos(bloques(s)) == ["gestoría", "[furgoneta comunidad]", "tinta"])
    }

    /// Las que no tienen proyecto no se agrupan nunca entre sí.
    @Test func tasksWithoutAProjectStayLoose() {
        let s = Store(inMemory: true)
        _ = tarea("a", de: nil, en: s)
        _ = tarea("b", de: nil, en: s)
        #expect(titulos(bloques(s)) == ["a", "b"])
    }

    /// **El denominador no encoge.** Al tachar, `isToday` deja de ser cierto y la
    /// tarea se cae de la lista; si el grupo contara solo lo que queda, el queso
    /// marcaría 0 de 2, luego 0 de 1, y nunca llegaría a estar entero.
    @Test func whatYouFinishedTodayStillCounts() throws {
        let s = Store(inMemory: true)
        let p = s.addProject(name: "Mudanza")
        let a = tarea("furgoneta", de: p, en: s)
        _ = tarea("comunidad", de: p, en: s)
        s.toggleComplete(a)

        let salida = bloques(s)
        #expect(salida.count == 1)
        guard case .proyecto(let grupo) = try #require(salida.first) else {
            Issue.record("esperaba un grupo"); return
        }
        #expect(grupo.total == 2)
        #expect(grupo.hechas == 1)
        #expect(grupo.fraccion == 0.5)
    }

    /// Lo hecho baja al fondo del grupo: lo que queda por hacer va primero.
    @Test func finishedTasksSinkInsideTheGroup() throws {
        let s = Store(inMemory: true)
        let p = s.addProject(name: "Mudanza")
        let a = tarea("furgoneta", de: p, en: s)
        _ = tarea("comunidad", de: p, en: s)
        _ = tarea("gas", de: p, en: s)
        s.toggleComplete(a)
        #expect(titulos(bloques(s)) == ["[comunidad gas furgoneta]"])
    }

    /// **Terminado lo de hoy de ese proyecto, el bloque se va.**
    ///
    /// En Pauta completar saca de Hoy, sin excepciones. El bloque se salta esa
    /// regla mientras queda algo pendiente, y por un motivo: si el denominador
    /// encogiera con cada tacha, el filete iría de 0 de 3 a 0 de 2 sin avanzar
    /// nunca. Sin pendientes ese motivo desaparece y lo que queda es una caja de
    /// tareas tachadas ocupando el final del día — que además la cabecera ya no
    /// cuenta. Que Hoy se acorte es el premio; el filete entero era uno peor.
    @Test func aBlockWithNothingLeftLeavesTheDay() {
        let s = Store(inMemory: true)
        let p = s.addProject(name: "Mudanza")
        let a = tarea("furgoneta", de: p, en: s)
        let b = tarea("comunidad", de: p, en: s)
        _ = tarea("tinta", de: nil, en: s)
        s.toggleComplete(a)
        #expect(titulos(bloques(s)) == ["[comunidad furgoneta]", "tinta"])

        s.toggleComplete(s.items.first { $0.title == "comunidad" }!)
        #expect(titulos(bloques(s)) == ["tinta"])
    }

    /// Pero solo cuando no queda **ninguna**: lo tachado hoy sigue contando
    /// mientras haya algo pendiente, que es lo que hace que el filete avance.
    @Test func doneOnesStillCountWhileSomethingIsLeft() throws {
        let s = Store(inMemory: true)
        let p = s.addProject(name: "Mudanza")
        let a = tarea("furgoneta", de: p, en: s)
        _ = tarea("comunidad", de: p, en: s)
        _ = tarea("gas", de: p, en: s)
        s.toggleComplete(a)

        guard case .proyecto(let grupo) = try #require(bloques(s).first) else {
            Issue.record("esperaba un grupo"); return
        }
        #expect(grupo.total == 3)
        #expect(grupo.hechas == 1)
        #expect(grupo.quedan == 2)
    }

    /// El queso mide **lo de hoy**, no el proyecto entero: un proyecto de diez
    /// tareas del que hoy tocan dos marca sobre dos. Un contador sobre cuarenta
    /// no se movería en toda la mañana, y entonces no informa de nada.
    @Test func theDialMeasuresTodayNotTheWholeProject() throws {
        let s = Store(inMemory: true)
        let p = s.addProject(name: "Mudanza")
        for i in 1...8 { _ = s.addItem(title: "futura \(i)", in: .project(p.id)) }
        _ = tarea("furgoneta", de: p, en: s)
        _ = tarea("comunidad", de: p, en: s)

        let salida = bloques(s)
        guard case .proyecto(let grupo) = try #require(salida.first) else {
            Issue.record("esperaba un grupo"); return
        }
        #expect(grupo.total == 2)
    }

    /// La raya dice cuánto se ha despejado; el texto de al lado, lo que queda
    /// de verdad. Sin estimaciones sigue habiendo cuenta: la hora es un extra.
    @Test func withoutEstimatesThereIsStillACount() throws {
        let s = Store(inMemory: true)
        let p = s.addProject(name: "Mudanza")
        _ = tarea("furgoneta", de: p, en: s)
        _ = tarea("comunidad", de: p, en: s)

        let salida = bloques(s)
        guard case .proyecto(let grupo) = try #require(salida.first) else {
            Issue.record("esperaba un grupo"); return
        }
        #expect(grupo.quedan == 2)
        #expect(grupo.minutosRestantes == nil)
        #expect(grupo.sinEstimar == 2)
    }

    /// Con estimaciones, lo que queda se dice en minutos — y **solo** lo que
    /// queda: lo ya hecho no ocupa el día que te sobra.
    @Test func whatIsLeftIsMeasuredInMinutes() throws {
        let s = Store(inMemory: true)
        let p = s.addProject(name: "Mudanza")
        let a = tarea("furgoneta", de: p, en: s)
        let b = tarea("banco", de: p, en: s)
        let c = tarea("llaves", de: p, en: s)
        s.setEstimate(a, to: 60)
        s.setEstimate(b, to: 25)
        s.setEstimate(c, to: 20)
        s.toggleComplete(s.items.first { $0.id == a.id }!)

        let salida = bloques(s)
        guard case .proyecto(let grupo) = try #require(salida.first) else {
            Issue.record("esperaba un grupo"); return
        }
        #expect(grupo.quedan == 2)
        #expect(grupo.minutosRestantes == 45)
        #expect(grupo.sinEstimar == 0)
        #expect(grupo.fraccion == 1.0 / 3.0)
    }

    /// Medir a medias no se disimula: si de las que quedan hay alguna sin
    /// estimar, los minutos son un suelo y hay que poder decirlo.
    @Test func halfMeasuredGroupsSayHowManyAreUnmeasured() throws {
        let s = Store(inMemory: true)
        let p = s.addProject(name: "Mudanza")
        let a = tarea("banco", de: p, en: s)
        _ = tarea("llaves", de: p, en: s)
        s.setEstimate(a, to: 25)

        let salida = bloques(s)
        guard case .proyecto(let grupo) = try #require(salida.first) else {
            Issue.record("esperaba un grupo"); return
        }
        #expect(grupo.minutosRestantes == 25)
        #expect(grupo.sinEstimar == 1)
    }

    /// Lo que tiene hora vive en la línea del reloj, arriba, y no baja al grupo:
    /// el bloque es el tramo sin hora, agrupado, y nada más.
    @Test func timedTasksNeverFallIntoAGroup() {
        let s = Store(inMemory: true)
        let p = s.addProject(name: "Mudanza")
        let a = tarea("presupuesto", de: p, en: s)
        _ = tarea("furgoneta", de: p, en: s)
        _ = tarea("comunidad", de: p, en: s)
        s.setTime(a, to: 11 * 60)

        let (conHora, sinHora) = Agenda.dia(tareas: s.items(for: .today), eventos: [])
        #expect(conHora.count == 1)
        #expect(titulos(Hoy.bloques(sinHora: sinHora, hechasHoy: s.hechasHoy))
                == ["[furgoneta comunidad]"])
    }
}


/// Cerrar un grupo de Hoy como un acordeón, y hasta cuándo se recuerda.
@MainActor
@Suite(.serialized) struct PliegueTests {

    private func limpias() -> UserDefaults {
        let nombre = "dev.jadrdev.pauta.pruebas.pliegue"
        let d = UserDefaults(suiteName: nombre)!
        d.removePersistentDomain(forName: nombre)
        return d
    }

    @Test func closingAndOpeningAgain() {
        let d = limpias()
        let pliegue = Pliegue(defaults: d)
        let p = UUID()
        #expect(pliegue.estaCerrado(p) == false)
        pliegue.alternar(p)
        #expect(pliegue.estaCerrado(p))
        pliegue.alternar(p)
        #expect(pliegue.estaCerrado(p) == false)
    }

    /// Cerrar uno no cierra los demás.
    @Test func closingOneLeavesTheOthersOpen() {
        let d = limpias()
        let pliegue = Pliegue(defaults: d)
        let a = UUID(), b = UUID()
        pliegue.alternar(a)
        #expect(pliegue.estaCerrado(a))
        #expect(pliegue.estaCerrado(b) == false)
    }

    /// Cerrado sigue cerrado si cierras la app y la abres el mismo día: el
    /// pliegue es una decisión tuya, no un estado de la ventana.
    @Test func itSurvivesARelaunchTheSameDay() {
        let d = limpias()
        let p = UUID()
        Pliegue(defaults: d).alternar(p)
        #expect(Pliegue(defaults: d).estaCerrado(p))
    }

    /// **Pero solo hasta mañana.** Hoy se rehace cada día: lo que cerraste ayer
    /// hablaba de las tareas de ayer, y dejarlo cerrado escondería trabajo nuevo
    /// detrás de una decisión que ya no era sobre esto.
    @Test func tomorrowEverythingIsOpenAgain() {
        let d = limpias()
        let p = UUID()
        let ayer = Calendar.current.date(byAdding: .day, value: -1, to: .now)!
        let pliegue = Pliegue(defaults: d, ahora: ayer)
        pliegue.alternar(p, ahora: ayer)
        #expect(pliegue.estaCerrado(p, ahora: ayer))
        #expect(pliegue.estaCerrado(p) == false)
    }

    /// Y al pasar el día se olvida de verdad, no se queda esperando debajo:
    /// volver a abrir mañana y encontrárselo cerrado sería peor que no recordar.
    @Test func theOldFoldIsForgottenNotJustHidden() {
        let d = limpias()
        let p = UUID()
        let ayer = Calendar.current.date(byAdding: .day, value: -1, to: .now)!
        let pliegue = Pliegue(defaults: d, ahora: ayer)
        pliegue.alternar(p, ahora: ayer)
        _ = pliegue.estaCerrado(p)
        #expect(Pliegue(defaults: d).estaCerrado(p, ahora: ayer) == false)
    }
}


/// Arrastrar dentro y fuera de un bloque de proyecto en Hoy.
@MainActor
@Suite struct ArrastreEnLosBloquesTests {

    private func montaje() -> (Store, Project) {
        let s = Store(inMemory: true)
        let p = s.addProject(name: "Mudanza")
        return (s, p)
    }

    private func enProyecto(_ titulo: String, _ p: Project, _ s: Store) -> Item {
        let i = s.addItem(title: titulo, in: .project(p.id))
        s.schedule(i, to: .now)
        return s.items.first { $0.id == i.id }!
    }

    private func visto(_ s: Store) -> [String] {
        Hoy.bloques(sinHora: s.items(for: .today), hechasHoy: s.hechasHoy).map {
            switch $0 {
            case .suelta(let i): i.title
            case .proyecto(let g): "[" + g.tareas.map(\.title).joined(separator: " ") + "]"
            }
        }
    }

    private func tarea(_ titulo: String, _ s: Store) -> Item {
        s.items.first { $0.title == titulo }!
    }

    /// **El fallo que esto arregla.** La fila sobre la que sueltas dice dos
    /// cosas: la prioridad y, si está dentro de un bloque, el proyecto. Con solo
    /// la primera, sueltas «tinta» entre dos tareas de Mudanza y aparece debajo
    /// del bloque entero —porque el bloque se dibuja de una pieza—, que no es
    /// donde la soltaste. Es el mismo caso que «Próximamente» con el día.
    @Test func droppingIntoABlockLandsWhereYouDroppedIt() {
        let (s, p) = montaje()
        _ = s.addItem(title: "gestoría", in: .today)
        _ = enProyecto("furgoneta", p, s)
        _ = enProyecto("llaves", p, s)
        let tinta = s.addItem(title: "tinta", in: .today)

        s.soltar(tinta, sobre: tarea("llaves", s), enBloque: true)
        #expect(visto(s) == ["gestoría", "[furgoneta tinta llaves]"])
    }

    /// Y para poder caer ahí, la tarea entra en el proyecto: el bloque no es un
    /// hueco en la lista, es el proyecto.
    @Test func droppingIntoABlockJoinsTheProject() {
        let (s, p) = montaje()
        _ = enProyecto("furgoneta", p, s)
        _ = enProyecto("llaves", p, s)
        let tinta = s.addItem(title: "tinta", in: .today)
        #expect(tarea("tinta", s).projectID == nil)

        s.soltar(tinta, sobre: tarea("llaves", s), enBloque: true)
        #expect(tarea("tinta", s).projectID == p.id)
    }

    /// Reordenar dentro del bloque es solo eso: no toca el proyecto y el bloque
    /// no se va a ninguna parte.
    @Test func reorderingInsideABlockChangesNothingElse() {
        let (s, p) = montaje()
        _ = s.addItem(title: "gestoría", in: .today)
        _ = enProyecto("furgoneta", p, s)
        _ = enProyecto("banco", p, s)
        _ = enProyecto("llaves", p, s)

        s.soltar(tarea("llaves", s), sobre: tarea("banco", s), enBloque: true)
        #expect(visto(s) == ["gestoría", "[furgoneta llaves banco]"])
        #expect(tarea("llaves", s).projectID == p.id)
    }

    /// **Fuera del bloque no se saca a nadie del proyecto.** Soltar sobre una
    /// fila suelta cambia la prioridad y nada más: quitarle el proyecto a una
    /// tarea por arrastrarla dos filas sería destruir la organización con el
    /// gesto que sirve para ordenar el día. Para eso está «Mover a».
    @Test func droppingOutsideABlockNeverStripsTheProject() {
        let (s, p) = montaje()
        _ = s.addItem(title: "gestoría", in: .today)
        _ = enProyecto("furgoneta", p, s)
        _ = enProyecto("llaves", p, s)

        s.soltar(tarea("llaves", s), sobre: tarea("gestoría", s), enBloque: false)
        #expect(tarea("llaves", s).projectID == p.id)
    }

    /// Y como sigue en el proyecto, vuelve a su bloque — arrastrando el bloque
    /// con ella, que ahora empieza más arriba. No es lo que quisieras hacer con
    /// ese gesto, pero es coherente: el bloque va donde su primera tarea.
    @Test func aTaskDraggedOutReturnsAndTakesItsBlockAlong() {
        let (s, p) = montaje()
        _ = s.addItem(title: "gestoría", in: .today)
        _ = enProyecto("furgoneta", p, s)
        _ = enProyecto("llaves", p, s)

        s.soltar(tarea("llaves", s), sobre: tarea("gestoría", s), enBloque: false)
        #expect(visto(s) == ["[llaves furgoneta]", "gestoría"])
    }

    /// Soltar sobre una fila del mismo proyecto que ya estaba suelta —porque era
    /// la única de ese proyecto hoy— también une: ahí ya hay bloque después.
    @Test func droppingOntoALoneProjectTaskIsStillJustAReorder() {
        let (s, p) = montaje()
        _ = s.addItem(title: "gestoría", in: .today)
        _ = enProyecto("furgoneta", p, s)

        let tinta = s.addItem(title: "tinta", in: .today)
        s.soltar(tinta, sobre: tarea("furgoneta", s), enBloque: false)
        #expect(tarea("tinta", s).projectID == nil)
        #expect(visto(s) == ["gestoría", "tinta", "furgoneta"])
    }
}

/// La papelera: borrar deja de ser la única acción sin vuelta atrás.
@MainActor
@Suite struct PapeleraTests {

    @Test func deletingPutsItInTheTrashInsteadOfNowhere() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "Llamar a la gestoría", in: .inbox)
        s.delete(a)
        #expect(s.items.contains { $0.id == a.id } == false)
        #expect(s.borradas.map(\.title) == ["Llamar a la gestoría"])
    }

    /// Lo último borrado va arriba: es lo que más probablemente quieres
    /// recuperar, porque el error que se recupera es el que acabas de cometer.
    @Test func theLatestDeletionIsOnTop() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "a", in: .inbox)
        let b = s.addItem(title: "b", in: .inbox)
        s.delete(a)
        s.delete(b)
        #expect(s.borradas.map(\.title) == ["b", "a"])
    }

    @Test func restoringBringsItBack() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "Llamar a la gestoría", in: .today)
        s.delete(a)
        #expect(s.restaurar(a.id))
        #expect(s.borradas.isEmpty)
        #expect(s.items(for: .today).map(\.title) == ["Llamar a la gestoría"])
    }

    /// Recuperar algo que ya no está no es un error: puede haberlo recuperado el
    /// otro dispositivo mientras mirabas la lista.
    @Test func restoringSomethingGoneIsNotAnError() {
        let s = Store(inMemory: true)
        #expect(s.restaurar(UUID()) == false)
    }

    /// **Una tarea con un proyecto que ya no existe no sale en ninguna lista.**
    /// Si su sitio desapareció mientras estaba en la papelera, vuelve a la
    /// bandeja, que es donde va lo que no tiene nada decidido — y no al limbo.
    @Test func aTaskWhoseProjectIsGoneComesBackToTheInbox() {
        let s = Store(inMemory: true)
        let p = s.addProject(name: "Mudanza")
        let a = s.addItem(title: "Pedir cajas", in: .project(p.id))
        s.delete(a)
        s.delete(p)          // el proyecto ya no está entre los vivos
        #expect(s.restaurar(a.id))
        let vuelta = s.items.first { $0.id == a.id }
        #expect(vuelta?.projectID == nil)
        #expect(s.items(for: .inbox).map(\.title) == ["Pedir cajas"])
    }

    /// Borrar un proyecto suelta sus tareas en la bandeja. Recuperarlo tiene que
    /// devolvérselas: recuperar un proyecto vacío y volver a archivar quince
    /// tareas a mano no es recuperar nada.
    @Test func restoringAProjectTakesItsTasksBack() {
        let s = Store(inMemory: true)
        let p = s.addProject(name: "Mudanza")
        _ = s.addItem(title: "Pedir cajas", in: .project(p.id))
        _ = s.addItem(title: "Llamar a la gestoría", in: .project(p.id))
        s.delete(p)
        #expect(s.items(for: .inbox).count == 2)

        #expect(s.restaurarProyecto(p.id))
        #expect(s.projects.map(\.name) == ["Mudanza"])
        #expect(s.items(for: .project(p.id)).count == 2)
        #expect(s.items(for: .inbox).isEmpty)
    }

    /// Pero no roba lo que hayas archivado tú mientras tanto. Si le diste otro
    /// sitio a una tarea, ese sitio gana: fue una decisión posterior y explícita.
    @Test func restoringAProjectDoesNotStealWhatYouRefiled() {
        let s = Store(inMemory: true)
        let viejo = s.addProject(name: "Mudanza")
        let nuevo = s.addProject(name: "Casa nueva")
        let cajas = s.addItem(title: "Pedir cajas", in: .project(viejo.id))
        _ = s.addItem(title: "Llamar a la gestoría", in: .project(viejo.id))
        s.delete(viejo)
        s.move(s.items.first { $0.id == cajas.id }!, to: .project(nuevo.id))

        #expect(s.restaurarProyecto(viejo.id))
        #expect(s.items(for: .project(nuevo.id)).map(\.title) == ["Pedir cajas"])
        #expect(s.items(for: .project(viejo.id)).map(\.title) == ["Llamar a la gestoría"])
    }

    /// Lo mismo un escalón más arriba: un área recupera sus proyectos.
    @Test func restoringAnAreaTakesItsProjectsBack() {
        let s = Store(inMemory: true)
        let casa = s.addArea(name: "Casa")
        let p = s.addProject(name: "Mudanza")
        s.move(p, toArea: casa.id)
        s.delete(casa)
        #expect(s.projects.first { $0.id == p.id }?.areaID == nil)

        #expect(s.restaurarArea(casa.id))
        #expect(s.areas.map(\.name) == ["Casa"])
        #expect(s.projects.first { $0.id == p.id }?.areaID == casa.id)
    }


    /// Vaciar la papelera es lo único que borra de verdad, y por eso se pide a
    /// mano: lo demás se va solo a los treinta días.
    @Test func emptyingIsTheOnlyRealDeletion() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "a", in: .inbox)
        s.delete(a)
        s.vaciarPapelera()
        #expect(s.borradas.isEmpty)
        #expect(s.restaurar(a.id) == false)
    }
}

/// `⌘Z`: devolver lo último borrado, sea lo que sea.
@MainActor
@Suite struct DeshacerTests {

    @Test func withNothingDeletedThereIsNothingToUndo() {
        #expect(Store(inMemory: true).deshacerUltimoBorrado() == nil)
    }

    @Test func itUndoesTheLastDeletionAndSaysWhat() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "Llamar a la gestoría", in: .inbox)
        s.delete(a)
        #expect(s.deshacerUltimoBorrado() == "Llamar a la gestoría")
        #expect(s.items.contains { $0.id == a.id })
        #expect(s.deshacerUltimoBorrado() == nil)
    }

    /// Lo último es lo último, aunque sea de otra clase: si acabas de cargarte un
    /// proyecto, `⌘Z` tiene que devolver el proyecto y no la tarea de hace un
    /// rato.
    @Test func theLastOneWinsWhateverItIs() {
        let s = Store(inMemory: true)
        let tarea = s.addItem(title: "Pedir cajas", in: .inbox)
        s.delete(tarea)
        let proyecto = s.addProject(name: "Mudanza")
        s.delete(proyecto)

        #expect(s.deshacerUltimoBorrado() == "Mudanza")
        #expect(s.projects.map(\.name) == ["Mudanza"])
        #expect(s.deshacerUltimoBorrado() == "Pedir cajas")
    }
}

/// Lo que dice cada fila de la papelera: cuánto le queda, no cuándo se borró.
@Suite struct PlazoDeLaPapeleraTests {

    private func hace(_ dias: Double) -> Date {
        Date.now.addingTimeInterval(-dias * 86_400)
    }

    /// Recién borrado: el plazo entero. Y no «hace 0 segundos», que es lo que
    /// salía antes y además se iba al futuro al redondear la fecha.
    @Test func freshlyDeletedHasTheWholeWindow() {
        #expect(Retention.leQuedan(desde: .now) == "quedan 30 días")
    }

    @Test func itCountsDown() {
        #expect(Retention.leQuedan(desde: hace(10)) == "quedan 20 días")
        #expect(Retention.leQuedan(desde: hace(29.5)) == "queda 1 día")
    }

    /// En el último día no se dice «quedan 0 días», que se lee como que ya no
    /// está: se dice que hoy es el día.
    @Test func theLastDaySaysSo() {
        #expect(Retention.leQuedan(desde: hace(30)) == "se va hoy")
        #expect(Retention.leQuedan(desde: hace(45)) == "se va hoy")
    }
}

/// El globo del icono: las atrasadas, o nada.
@Suite struct GloboTests {

    private func tarea(hace dias: Int) -> Item {
        var i = Item(title: "t")
        i.when = Calendar.current.date(byAdding: .day, value: -dias, to: .now)
        return i
    }

    /// **Sin atrasadas no hay globo, y no hay un globo con un cero.** Un
    /// indicador encendido todos los días deja de leerse —es la misma razón por
    /// la que la cuenta atrás de la barra de menús solo sale cuando falta menos
    /// de una hora—, y entonces tampoco avisa el día que sí importa.
    @Test func nothingLateMeansNoBadge() {
        #expect(Vistazo.de([tarea(hace: 0)], limite: 5).globo == nil)
        #expect(Vistazo.de([], limite: 5).globo == nil)
    }

    @Test func itIsTheNumberOfLateOnes() {
        #expect(Vistazo.de([tarea(hace: 3)], limite: 5).globo == "1")
        #expect(Vistazo.de([tarea(hace: 3), tarea(hace: 1), tarea(hace: 0)],
                           limite: 5).globo == "2")
    }

    /// Cuenta **todas** las atrasadas, no solo las que caben en el widget: el
    /// globo no tiene límite de sitio y recortarlo mentiría sobre la deuda.
    @Test func theBadgeIgnoresTheWidgetLimit() {
        let muchas = (1...9).map { tarea(hace: $0) }
        #expect(Vistazo.de(muchas, limite: 3).filas.count == 3)
        #expect(Vistazo.de(muchas, limite: 3).globo == "9")
    }

    /// Lo completado y lo aparcado no deben nada.
    @Test func doneAndParkedOweNothing() {
        var hecha = tarea(hace: 2); hecha.isCompleted = true
        var aparcada = tarea(hace: 2); aparcada.isSomeday = true
        #expect(Vistazo.de([hecha, aparcada], limite: 5).globo == nil)
    }
}

/// Vaciar la papelera **contra disco**, que es donde pasa de verdad.
///
/// La otra prueba de vaciar usa un almacén en memoria, donde borrar archivos no
/// hace nada: pasaba sin ejercitar una sola línea del camino real.
@MainActor
@Suite struct VaciarLaPapeleraEnDiscoTests {

    private func carpeta() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("pauta-papelera-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func emptyingExpiresTheTombstonesAndTheSweepTakesTheFiles() throws {
        let raiz = carpeta()
        defer { try? FileManager.default.removeItem(at: raiz) }

        let s = Store(root: raiz)
        let tarea = s.addItem(title: "Mirar lo del seguro", in: .inbox)
        let proyecto = s.addProject(name: "Cursillo")
        s.delete(tarea)
        s.delete(proyecto)
        #expect(s.papeleraLlena)

        s.vaciarPapelera()
        #expect(s.borradas.isEmpty)
        #expect(s.proyectosBorrados.isEmpty)

        let quedan = { (dir: String) in
            ((try? FileManager.default.contentsOfDirectory(
                atPath: raiz.appendingPathComponent(dir).path)) ?? [])
                .filter { $0.hasSuffix(".json") }
        }
        // El archivo sigue ahí **a propósito**: caducado, para que el otro
        // aparato reciba la caducidad en vez de devolvernos su copia.
        #expect(quedan("items").count == 1)

        // Reabrir no la barre todavía: el otro aparato puede no haber cruzado.
        let reabierto = Store(root: raiz)
        #expect(quedan("items").count == 1)
        #expect(reabierto.borradas.isEmpty)

        // Pasado el mes desde el vaciado, la limpieza de siempre se lo lleva.
        let dentroDeUnMes = Date.now.addingTimeInterval(Retention.tombstones + 60)
        reabierto.purgeOldTombstones(now: dentroDeUnMes)
        #expect(quedan("items").isEmpty, "la limpieza no barrió la tarea")
        #expect(quedan("projects").isEmpty, "la limpieza no barrió el proyecto")
    }

    /// Y no vuelve al releer: si la lápida sigue en la carpeta, la papelera se
    /// rellena sola en cuanto el vigilante avisa de un cambio.
    @Test func itDoesNotComeBackOnReload() {
        let raiz = carpeta()
        defer { try? FileManager.default.removeItem(at: raiz) }

        let s = Store(root: raiz)
        let tarea = s.addItem(title: "Mirar lo del seguro", in: .inbox)
        s.delete(tarea)
        s.vaciarPapelera()

        s.reload()
        #expect(s.borradas.isEmpty, "volvió al recargar el mismo almacén")
        #expect(Store(root: raiz).borradas.isEmpty, "volvió al abrir de nuevo")
    }
}

/// Vaciar la papelera y que el teléfono la resucite en el siguiente cruce.
@MainActor
@Suite struct LaPapeleraResucitaTests {

    private func carpeta() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("pauta-resu-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// **El fallo.** El puente no borra nunca: copia a cada lado lo que le
    /// falta. Así que vaciar la papelera en el Mac quita el archivo, y el
    /// siguiente cruce con el teléfono —que sigue teniendo su copia— lo trae de
    /// vuelta. La papelera se rellena sola y parece que el botón no funciona.
    @Test func emptyingIsUndoneByTheNextSync() {
        let mac = carpeta(), telefono = carpeta()
        defer {
            try? FileManager.default.removeItem(at: mac)
            try? FileManager.default.removeItem(at: telefono)
        }

        let s = Store(root: mac)
        let tarea = s.addItem(title: "Mirar lo del seguro", in: .inbox)
        s.delete(tarea)
        Puente.cruzar(mac, telefono)          // el teléfono se lleva la lápida

        s.vaciarPapelera()
        #expect(s.borradas.isEmpty)

        Puente.cruzar(mac, telefono)          // y en el siguiente cruce…
        s.reload()
        #expect(s.borradas.isEmpty, "la lápida volvió del teléfono")
    }

    /// Y el teléfono también se entera: vaciar no es una decisión local, es un
    /// dato que viaja. Si allí siguiera en la papelera, la volvería a mandar.
    @Test func theOtherSideEmptiesToo() {
        let mac = carpeta(), telefono = carpeta()
        defer {
            try? FileManager.default.removeItem(at: mac)
            try? FileManager.default.removeItem(at: telefono)
        }

        let s = Store(root: mac)
        let tarea = s.addItem(title: "Mirar lo del seguro", in: .inbox)
        s.delete(tarea)
        Puente.cruzar(mac, telefono)

        s.vaciarPapelera()
        Puente.cruzar(mac, telefono)
        #expect(Store(root: telefono).borradas.isEmpty, "el teléfono sigue con ella")
    }

    /// **El segundo fallo**, el del 23 de septiembre de 2026. Vaciar caduca la
    /// lápida, y la limpieza del siguiente arranque la barría en el acto
    /// porque solo miraba la fecha de borrado. Si el Mac se reabre antes de
    /// que el teléfono cruce —las dos apps abiertas a la vez basta—, al Mac le
    /// falta el archivo y el teléfono le devuelve su copia sin caducar.
    @Test func reopeningBeforeTheOtherSideSyncsDoesNotRefillTheTrash() {
        let mac = carpeta(), telefono = carpeta()
        defer {
            try? FileManager.default.removeItem(at: mac)
            try? FileManager.default.removeItem(at: telefono)
        }

        let s = Store(root: mac)
        let tarea = s.addItem(title: "Mirar lo del seguro", in: .inbox)
        let proyecto = s.addProject(name: "Cursillo")
        s.delete(tarea)
        s.delete(proyecto)
        Puente.cruzar(mac, telefono)

        s.vaciarPapelera()
        _ = Store(root: mac)                  // el Mac se reabre y limpia…
        Puente.cruzar(mac, telefono)          // …y luego cruza el teléfono

        let reabierto = Store(root: mac)
        #expect(reabierto.borradas.isEmpty, "la tarea volvió del teléfono")
        #expect(reabierto.proyectosBorrados.isEmpty, "el proyecto volvió del teléfono")
        #expect(Store(root: telefono).borradas.isEmpty)
    }

    /// Una lápida caducada no sale en la papelera aunque su archivo siga ahí:
    /// está esperando a que la barran, no esperando a que la recuperes.
    @Test func anExpiredTombstoneIsNotInTheTrash() {
        let raiz = carpeta()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let s = Store(root: raiz)
        let tarea = s.addItem(title: "Mirar lo del seguro", in: .inbox)
        s.delete(tarea)
        s.vaciarPapelera()

        // Sin reabrir el almacén, así que el archivo sigue en la carpeta.
        s.reload()
        #expect(s.borradas.isEmpty)
        #expect(s.restaurar(tarea.id) == false)
    }
}

/// Sacar el día y la hora de lo que escribes o dictas.
@Suite struct CuandoTests {

    private var cal: Calendar { .current }
    private func dia(_ d: Int) -> Date {
        cal.startOfDay(for: cal.date(byAdding: .day, value: d, to: .now)!)
    }

    /// Lo de siempre: la fecha va al final y se la lleva del título.
    @Test func aDateAtTheEndIsTakenOut() {
        let r = Cuando.leer("Llamar a la gestoría mañana a las 10")
        #expect(r.titulo == "Llamar a la gestoría")
        #expect(r.dia == dia(1))
        #expect(r.minuto == 10 * 60)
    }

    /// **No inventa.** Ni con un texto sin fecha ni con un número suelto, que es
    /// lo que convertiría esto en una molestia: una tarea con día puesto sin que
    /// lo hayas pedido es peor que una sin día.
    @Test func itNeverMakesOneUp() {
        for texto in ["Comprar pan", "Comprar 3 cajas de leche", "Cambiar la cadena"] {
            let r = Cuando.leer(texto)
            #expect(r.dia == nil, "se inventó un día con «\(texto)»")
            #expect(r.minuto == nil)
            #expect(r.titulo == texto)
        }
    }

    /// Día sin hora deja la hora en blanco. El detector del sistema rellena las
    /// doce del mediodía cuando no le dices ninguna, y tragárselo sería ponerle
    /// a la tarea una hora que tú no dijiste —con su aviso incluido—.
    @Test func aDayWithoutATimeHasNoTime() {
        let r = Cuando.leer("Cita con el dentista pasado mañana")
        #expect(r.dia == dia(2))
        #expect(r.minuto == nil)
    }

    /// Las preposiciones que quedan colgando al quitar la fecha se limpian:
    /// «Cita con el dentista el» no es un título.
    @Test func danglingWordsAreTrimmed() {
        #expect(Cuando.leer("Cita con el dentista el pasado mañana").titulo
                == "Cita con el dentista")
        #expect(Cuando.leer("Reunión pasado mañana a las 9:30").titulo == "Reunión")
    }

    /// **El caso difícil**, y el que motivó todo esto: el título metido *entre*
    /// la fecha y la hora. El detector saca dos trozos sueltos —«28 de
    /// septiembre», que se inventa las doce, y «18:00», que se inventa hoy— y
    /// ninguno de los dos acierta solo. Se combinan: el día del que trae día, la
    /// hora del que trae hora.
    @Test func theHardOneWithTheTitleInTheMiddle() throws {
        let r = Cuando.leer("28 de Septiembre de Sección de Inicio de Uned a las 18:00")
        let d = try #require(r.dia)
        #expect(cal.component(.day, from: d) == 28)
        #expect(cal.component(.month, from: d) == 9)
        #expect(r.minuto == 18 * 60)
        #expect(r.titulo == "Sección de Inicio de Uned")
    }

    /// Una hora a secas es hoy: una hora sin día no dice cuándo, y el modelo no
    /// admite lo segundo sin lo primero.
    @Test func aBareTimeMeansToday() {
        let r = Cuando.leer("Llamar al fontanero a las 17:30")
        #expect(r.dia == dia(0))
        #expect(r.minuto == 17 * 60 + 30)
        #expect(r.titulo == "Llamar al fontanero")
    }

    /// Si al quitar la fecha no queda título, no se toca nada: una tarea en
    /// blanco con fecha es peor que una tarea que se llama «mañana».
    @Test func aLineThatIsOnlyADateIsLeftAlone() {
        let r = Cuando.leer("mañana a las 10")
        #expect(r.titulo == "mañana a las 10")
        #expect(r.dia == nil)
        #expect(r.minuto == nil)
    }

    /// En catalán: el detector entiende «demà a les 10», y lo nuestro tiene que
    /// ver que «a les 10» es una hora. Si no, la tarea se queda sin aviso.
    @Test func inCatalan() {
        let r = Cuando.leer("Trucar a la gestoria demà a les 10")
        #expect(r.titulo == "Trucar a la gestoria")
        #expect(r.dia == dia(1))
        #expect(r.minuto == 10 * 60)

        let s = Cuando.leer("Sopar demà passat")
        #expect(s.titulo == "Sopar")
        #expect(s.dia == dia(2))
        #expect(s.minuto == nil)
    }

    /// En inglés, con la hora como la dice quien habla inglés, y el «on» que
    /// queda colgando fuera del título.
    @Test func inEnglish() {
        let r = Cuando.leer("Call the accountant tomorrow at 10")
        #expect(r.titulo == "Call the accountant")
        #expect(r.dia == dia(1))
        #expect(r.minuto == 10 * 60)

        let s = Cuando.leer("Meeting on Thursday at 6pm")
        #expect(s.titulo == "Meeting")
        #expect(s.minuto == 18 * 60)
    }

    /// Una palabra que podría colgar en inglés pero que acaba un título de
    /// verdad no se poda: «Check in» es una tarea.
    @Test func aRealEndingWordStays() {
        #expect(Cuando.leer("Check in tomorrow").titulo == "Check in")
    }
}

/// Y que la fecha leída llegue de verdad a la tarea.
@MainActor
@Suite struct ApuntarConFechaTests {

    private func manana() -> Date {
        Calendar.current.startOfDay(
            for: Calendar.current.date(byAdding: .day, value: 1, to: .now)!)
    }

    @Test func theDateEndsUpOnTheTask() throws {
        let s = Store(inMemory: true)
        _ = s.addItems(from: "Llamar a la gestoría mañana a las 10", in: .inbox)
        let t = try #require(s.items.first)
        #expect(t.title == "Llamar a la gestoría")
        #expect(t.when == manana())
        #expect(t.timeOfDay == 10 * 60)
    }

    /// Sin fecha en el texto, nada cambia: sigue cayendo donde la apuntaste.
    @Test func withoutADateNothingMoves() throws {
        let s = Store(inMemory: true)
        _ = s.addItems(from: "Comprar pan", in: .inbox)
        let t = try #require(s.items.first)
        #expect(t.title == "Comprar pan")
        #expect(t.when == nil)
        #expect(s.items(for: .inbox).count == 1)
    }

    /// Apuntada dentro de un proyecto, se queda en el proyecto **y** coge la
    /// fecha: son dos cosas distintas y no compiten.
    @Test func itKeepsTheProjectItWasAddedTo() throws {
        let s = Store(inMemory: true)
        let p = s.addProject(name: "Mudanza")
        _ = s.addItems(from: "Recoger las llaves pasado mañana", in: .project(p.id))
        let t = try #require(s.items.first)
        #expect(t.projectID == p.id)
        #expect(t.title == "Recoger las llaves")
        #expect(t.when != nil)
    }

    /// Varias líneas, varias tareas, cada una con su fecha.
    @Test func eachLineGetsItsOwn() {
        let s = Store(inMemory: true)
        _ = s.addItems(from: "Comprar pan\nLlamar al fontanero mañana a las 9",
                       in: .inbox)
        #expect(s.items.map(\.title).sorted() == ["Comprar pan", "Llamar al fontanero"])
        #expect(s.items.first { $0.title == "Comprar pan" }?.when == nil)
        #expect(s.items.first { $0.title == "Llamar al fontanero" }?.timeOfDay == 9 * 60)
    }
}

/// Un archivo que no se pudo leer una vez no puede quedarse oculto para
/// siempre.
///
/// La caché compara fecha y tamaño para no releer lo que no cambió. Pero un
/// archivo de iCloud que todavía no ha bajado ya tiene su fecha y su tamaño
/// definitivos: si se lee en ese momento falla, y al bajar no cambia nada que
/// la caché mire. Pasó el 23 de septiembre de 2026: la app del Mac arrancó
/// mientras el teléfono y iCloud movían archivos, y se quedó sin proyectos ni
/// tareas hasta reiniciarla, con los datos intactos en la carpeta.
@MainActor @Suite struct LoIlegibleSeReintentaTests {

    @Test func aFileThatFailedOnceIsReadAgainEvenWithTheSameStamp() throws {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("pauta-ilegible-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: raiz) }

        let origen = Store(root: raiz)
        let tarea = origen.addItem(title: "Llamar al fontanero", in: .inbox)
        let archivo = raiz.appendingPathComponent("items/\(tarea.id.uuidString).json")
        let bueno = try Data(contentsOf: archivo)
        let fecha = try #require(try archivo.resourceValues(
            forKeys: [.contentModificationDateKey]).contentModificationDate)

        // Mismo tamaño y misma fecha, contenido que no se entiende: lo que ve
        // quien lee un archivo a medio bajar.
        func escribir(_ datos: Data) throws {
            try datos.write(to: archivo)
            try FileManager.default.setAttributes([.modificationDate: fecha],
                                                  ofItemAtPath: archivo.path)
        }
        try escribir(Data(repeating: 0x20, count: bueno.count))

        let s = Store(root: raiz)
        #expect(s.items.isEmpty)

        try escribir(bueno)
        s.reload()
        #expect(s.items.map(\.id) == [tarea.id])
    }
}

/// Tachar en un aparato y que el otro lo destache al abrirse.
///
/// Al abrir, el almacén renumeraba **todas** las tareas si dos compartían
/// posición, y lo hacía desde lo que tenía en su carpeta, con fecha nueva. Dos
/// aparatos apuntando a la vez dan ese empate —cada uno pone la suya al final—,
/// y entonces el primero que se abría con una copia vieja ganaba en todas: lo
/// tachado en el otro volvía a estar pendiente. Pasó el 23 de septiembre de
/// 2026 con 99 tareas reescritas en el mismo instante.
@MainActor @Suite struct AbrirNoPisaLoTachadoTests {

    private func carpeta() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("pauta-pisa-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func openingWithAStaleCopyDoesNotUncompleteWhatTheOtherSideDid() {
        let mac = carpeta(), telefono = carpeta()
        defer {
            try? FileManager.default.removeItem(at: mac)
            try? FileManager.default.removeItem(at: telefono)
        }

        let enElMac = Store(root: mac)
        let tarea = enElMac.addItem(title: "Revisar fondos", in: .today)
        Puente.cruzar(mac, telefono)

        // Cada aparato apunta una a la vez: las dos caen en la misma posición.
        _ = enElMac.addItem(title: "Del Mac", in: .inbox)
        _ = Store(root: telefono).addItem(title: "Del teléfono", in: .inbox)
        Puente.cruzar(mac, telefono)

        // Se tacha en el Mac, y el teléfono se abre antes de cruzar.
        enElMac.reload()
        enElMac.toggleComplete(tarea)
        _ = Store(root: telefono)
        Puente.cruzar(mac, telefono)

        enElMac.reload()
        #expect(enElMac.items.first { $0.id == tarea.id }?.isCompleted == true,
                "el teléfono la destachó al abrirse")
    }

    /// Sin renumerar al abrir, arrastrar entre dos empatadas tiene que seguir
    /// moviendo la tarea: el punto medio entre dos iguales es el mismo número.
    @Test func draggingBetweenTiedTasksStillMoves() {
        let s = Store(inMemory: true)
        let a = s.addItem(title: "A", in: .inbox)
        let b = s.addItem(title: "B", in: .inbox)
        let c = s.addItem(title: "C", in: .inbox)
        var empatada = s.items.first { $0.id == b.id }!
        empatada.position = s.items.first { $0.id == a.id }!.position
        s.update(empatada)

        s.place(c, before: b, in: .inbox)
        let orden = s.items(for: .inbox).map(\.title)
        #expect(orden.firstIndex(of: "C")! < orden.firstIndex(of: "B")!)
        #expect(Set(s.items(for: .inbox).map(\.position)).count == 3)
    }
}

/// Un archivo que cambia de contenido sin cambiar de fecha ni de tamaño.
///
/// En el Mac, iCloud pone primero la fecha y el tamaño de la versión nueva —la
/// fecha del teléfono, no la de llegada— y trae el contenido después. Quien lee
/// en ese hueco se lleva lo viejo con la firma nueva, y al llegar lo nuevo la
/// firma ya no cambia. Pasó el 24 de septiembre de 2026: tres tareas movidas a
/// hoy en el iPhone seguían en el Mac como atrasadas de ayer hasta reiniciarlo.
@MainActor @Suite struct ContenidoNuevoMismaFirmaTests {

    @Test func newContentWithTheSameDateAndSizeIsReadAgain() throws {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("pauta-firma-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: raiz) }

        let origen = Store(root: raiz)
        let tarea = origen.addItem(title: "Video", in: .inbox)
        let archivo = raiz.appendingPathComponent("items/\(tarea.id.uuidString).json")
        // Una fecha redonda, puesta a mano las dos veces: así la firma es
        // idéntica y no difiere por la precisión con que se guarda.
        let fecha = Date(timeIntervalSince1970: 1_790_000_000)
        try FileManager.default.setAttributes([.modificationDate: fecha],
                                              ofItemAtPath: archivo.path)

        let s = Store(root: raiz)
        #expect(s.items.first?.title == "Video")

        // Mismo tamaño, misma fecha, otro contenido.
        let viejo = try String(contentsOf: archivo, encoding: .utf8)
        try viejo.replacingOccurrences(of: "\"Video\"", with: "\"Audio\"")
            .write(to: archivo, atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: fecha],
                                              ofItemAtPath: archivo.path)

        s.reload()
        #expect(s.items.first?.title == "Audio")
    }
}

/// Un archivo a medio bajar existe: no se le puede copiar encima lo del otro
/// lado.
///
/// Pasó el 25 de septiembre de 2026. La «Revisión diaria» del 24 se tachó y
/// nació la del 25; el teléfono cruzó antes de que iCloud le bajara la versión
/// tachada, la dio por ausente y le copió encima la suya, sin tachar. Quedaron
/// dos: la de ayer, atrasada, y la de hoy.
@MainActor @Suite struct LoAMedioBajarNoSePisaTests {

    private func carpeta() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("pauta-amedias-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func aFileStillDownloadingIsNotOverwrittenWithAnOlderCopy() throws {
        let mac = carpeta(), telefono = carpeta()
        defer {
            try? FileManager.default.removeItem(at: mac)
            try? FileManager.default.removeItem(at: telefono)
        }

        let enElMac = Store(root: mac)
        let tarea = enElMac.addItem(title: "Revisión diaria", in: .today)
        Puente.cruzar(telefono, mac)
        enElMac.toggleComplete(tarea)

        // Lo tachado está en el Mac, pero en el teléfono aún no ha bajado.
        let archivo = mac.appendingPathComponent("items/\(tarea.id.uuidString).json")
        let balance = Puente.cruzar(telefono, mac, enLocal: {
            !($0.lastPathComponent == archivo.lastPathComponent
              && $0.path.hasSuffix(mac.lastPathComponent + "/items/" + archivo.lastPathComponent))
        })

        #expect(balance.llevadas == 0, "le copió encima la copia vieja")
        #expect(balance.pendientesDeBajar == 1)
        #expect(Store(root: mac).items.first { $0.id == tarea.id }?.isCompleted == true)

        // Y cuando baja, llega al teléfono como siempre.
        Puente.cruzar(telefono, mac)
        #expect(Store(root: telefono).items.first { $0.id == tarea.id }?.isCompleted == true)
    }
}

/// La copia de seguridad del día y volver a ella.
@MainActor @Suite struct CopiasTests {

    private func carpeta() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("pauta-copias-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func dia(_ d: Int, _ h: Int = 9) -> Date {
        Calendar.current.date(from: DateComponents(year: 2026, month: 9, day: d, hour: h))!
    }

    /// gzip de verdad: lo abre el `gunzip` del sistema, sin Pauta.
    @Test func theBackupIsARealGzipThatTheSystemOpens() throws {
        let raiz = carpeta()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let s = Store(root: raiz)
        s.addItem(title: "Llamar a la gestoría", in: .inbox)
        let url = try #require(s.copiaDelDia(ahora: dia(28)))
        #expect(url.lastPathComponent == "Pauta-2026-09-28.json.gz")

        let proceso = Process()
        proceso.executableURL = URL(fileURLWithPath: "/usr/bin/gunzip")
        proceso.arguments = ["-c", url.path]
        let tubo = Pipe()
        proceso.standardOutput = tubo
        try proceso.run()
        let salida = tubo.fileHandleForReading.readDataToEndOfFile()
        proceso.waitUntilExit()
        #expect(proceso.terminationStatus == 0)
        #expect(String(decoding: salida, as: UTF8.self).contains("Llamar a la gestoría"))
        #expect(Copias.leer(url)?.items.map(\.title) == ["Llamar a la gestoría"])
    }

    /// Un archivo cortado no se restaura como si estuviera entero.
    @Test func aTruncatedBackupDoesNotOpen() throws {
        let datos = Data(String(repeating: "pauta ", count: 500).utf8)
        let gz = try #require(Copias.gzip(datos))
        #expect(Copias.gunzip(gz) == datos)
        #expect(Copias.gunzip(gz.dropLast(3)) == nil)
    }

    @Test func oneADayAndOnlyTheFirstTime() {
        let raiz = carpeta()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let s = Store(root: raiz)
        #expect(s.copiaDelDia(ahora: dia(28)) == nil, "copió una carpeta vacía")
        s.addItem(title: "Una", in: .inbox)
        #expect(s.copiaDelDia(ahora: dia(28, 8)) != nil)
        s.addItem(title: "Otra", in: .inbox)
        #expect(s.copiaDelDia(ahora: dia(28, 20)) == nil, "la del día ya estaba hecha")
        #expect(Copias.leer(s.copiasGuardadas[0])?.items.count == 1)
        #expect(s.copiaDelDia(ahora: dia(29)) != nil)
        #expect(s.copiasGuardadas.map(\.lastPathComponent)
                == ["Pauta-2026-09-29.json.gz", "Pauta-2026-09-28.json.gz"])
    }

    /// Se van las de más de un mes, por fecha y no por cuántas hay.
    @Test func copiesOlderThanAMonthGo() {
        let raiz = carpeta()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let s = Store(root: raiz)
        s.addItem(title: "Una", in: .inbox)
        let cal = Calendar.current
        // Un día sí y otro no durante dos meses: por cuántas, se habrían
        // quedado treinta y abarcarían sesenta días.
        for n in stride(from: 0, to: 60, by: 2) {
            s.copiaDelDia(ahora: cal.date(byAdding: .day, value: n, to: dia(1))!)
        }
        let nombres = s.copiasGuardadas.map(\.lastPathComponent)
        #expect(nombres.first == "Pauta-2026-10-29.json.gz")
        #expect(nombres.last == "Pauta-2026-09-29.json.gz", "quedó una de hace más de un mes")
        #expect(nombres.count == 16)
    }

    /// Quien no abre la app en dos meses no se queda sin ninguna.
    @Test func theNewestStaysEvenIfOld() {
        let raiz = carpeta()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let s = Store(root: raiz)
        s.addItem(title: "Una", in: .inbox)
        s.copiaDelDia(ahora: dia(1))
        s.copiaDelDia(ahora: dia(2))
        Copias.podar(en: s.storageURL, ahora: dia(1).addingTimeInterval(90 * 86_400))
        #expect(s.copiasGuardadas.map(\.lastPathComponent) == ["Pauta-2026-09-02.json.gz"])
    }

    /// Restaurar deja todo como estaba: lo cambiado vuelve, lo borrado vuelve,
    /// y lo creado después va a la papelera en vez de desaparecer.
    @Test func restoringPutsEverythingBackAndSendsTheNewToTheTrash() throws {
        let raiz = carpeta()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let s = Store(root: raiz)
        let hecha = s.addItem(title: "Revisión diaria", in: .today)
        let borrada = s.addItem(title: "Llamar al seguro", in: .inbox)
        let proyecto = s.addProject(name: "Talega")
        let copia = s.instantanea()

        s.toggleComplete(hecha)
        s.delete(borrada)
        s.delete(proyecto)
        let nueva = s.addItem(title: "Apuntada después", in: .inbox)

        s.restaurar(copia)
        #expect(s.items.first { $0.id == hecha.id }?.isCompleted == false)
        #expect(s.items.contains { $0.id == borrada.id })
        #expect(s.projects.contains { $0.id == proyecto.id })
        #expect(!s.items.contains { $0.id == nueva.id })
        #expect(s.borradas.contains { $0.id == nueva.id }, "lo nuevo tenía que ir a la papelera")
    }

    /// Y se puede deshacer: antes de restaurar se guarda cómo estaba.
    @Test func restoringCanBeUndone() throws {
        let raiz = carpeta()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let s = Store(root: raiz)
        s.addItem(title: "De antes", in: .inbox)
        let copia = s.instantanea()
        let despues = s.addItem(title: "De después", in: .inbox)

        let respaldo = try #require(s.restaurar(copia))
        #expect(respaldo.lastPathComponent.contains("antes-de-restaurar"))
        #expect(!s.items.contains { $0.id == despues.id })

        s.restaurar(try #require(Copias.leer(respaldo)))
        #expect(s.items.contains { $0.id == despues.id })
    }

    /// Y viaja: el otro aparato acaba igual, porque lo restaurado lleva fecha
    /// nueva y gana en el cruce.
    @Test func theRestoreReachesTheOtherDevice() {
        let mac = carpeta(), telefono = carpeta()
        defer {
            try? FileManager.default.removeItem(at: mac)
            try? FileManager.default.removeItem(at: telefono)
        }
        let s = Store(root: mac)
        let tarea = s.addItem(title: "Revisión diaria", in: .today)
        let copia = s.instantanea()
        s.toggleComplete(tarea)
        let nueva = s.addItem(title: "Apuntada después", in: .inbox)
        Puente.cruzar(telefono, mac)

        s.restaurar(copia)
        Puente.cruzar(telefono, mac)
        let alla = Store(root: telefono)
        #expect(alla.items.first { $0.id == tarea.id }?.isCompleted == false)
        #expect(!alla.items.contains { $0.id == nueva.id })
    }

    /// Lo que ya estaba igual no se reescribe: restaurar la copia de hace un
    /// momento no debe mover ni un archivo.
    @Test func whatIsAlreadyTheSameIsNotRewritten() throws {
        let raiz = carpeta()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let s = Store(root: raiz)
        let tarea = s.addItem(title: "Quieta", in: .inbox)
        let archivo = raiz.appendingPathComponent("items/\(tarea.id.uuidString).json")
        let antes = try Data(contentsOf: archivo)
        s.restaurar(s.instantanea())
        #expect(try Data(contentsOf: archivo) == antes)
    }
}

/// La tarea y el evento que son lo mismo salen en una fila, en Hoy.
@MainActor @Suite struct MismaCosaTests {

    private func a(_ h: Int, _ m: Int = 0) -> Date {
        Calendar.current.date(bySettingHour: h, minute: m, second: 0, of: .now)!
    }
    private func evento(_ titulo: String, _ h: Int, _ m: Int = 0) -> Evento {
        Evento(id: UUID().uuidString, title: titulo, start: a(h, m), end: a(h + 1, m),
               isAllDay: false, calendarName: "Universidad", color: nil)
    }
    private func tarea(_ titulo: String, _ h: Int, _ m: Int = 0) -> Item {
        var i = Item(title: titulo)
        i.when = Calendar.current.startOfDay(for: .now)
        i.timeOfDay = h * 60 + m
        return i
    }

    /// El caso que lo trajo: el evento y la tarea, a las seis.
    @Test func theUnedSessionIsOneRow() {
        let e = evento("Sesión Inicio UNED", 18)
        let t = tarea("Sección de Inicio de Uned", 18)
        let dia = Agenda.dia(tareas: [t], eventos: [e])
        #expect(dia.conHora == [.juntos(e, t)])
    }

    @Test func theSameTimeWithDifferentTitlesStaysApart() {
        let e = evento("Reunión con Talega", 18)
        let t = tarea("Llamar al fontanero", 18)
        #expect(Agenda.dia(tareas: [t], eventos: [e]).conHora == [.evento(e), .tarea(t)])
    }

    @Test func theSameTitleAtAnotherTimeStaysApart() {
        let e = evento("Sesión Inicio UNED", 18)
        let t = tarea("Sesión Inicio UNED", 17, 30)
        #expect(Agenda.dia(tareas: [t], eventos: [e]).conHora == [.tarea(t), .evento(e)])
    }

    /// Una palabra en común no basta cuando los dos tienen más: «inicio» sale
    /// en muchas cosas.
    @Test func oneSharedWordIsNotEnoughWhenBothHaveMore() {
        #expect(!MismaCosa.titulos("Inicio del curso de inglés", "Inicio de la obra"))
        #expect(MismaCosa.titulos("Dentista", "Dentista"))
        #expect(MismaCosa.titulos("Dentista", "Cita con el dentista"))
        #expect(!MismaCosa.titulos("de la", "de la"), "sin palabras que digan algo")
        // En los otros dos idiomas, las palabras vacías tampoco cuentan.
        #expect(!MismaCosa.titulos("Call the doctor", "Email the doctor"))
        #expect(MismaCosa.titulos("Doctor's appointment", "Appointment with the doctor"))
        #expect(!MismaCosa.titulos("Trucar a l'advocat", "Escriure a l'advocat"))
    }

    /// Un evento se junta con una sola tarea; la segunda sale aparte.
    @Test func anEventTakesOnlyOneTask() {
        let e = evento("Sesión Inicio UNED", 18)
        let t1 = tarea("Sesión inicio UNED", 18)
        let t2 = tarea("Preparar sesión inicio UNED", 18)
        #expect(Agenda.dia(tareas: [t1, t2], eventos: [e]).conHora == [.juntos(e, t1), .tarea(t2)])
    }
}

/// Los emojis de proyectos y áreas.
@Suite struct IconosTests {
    @Test func fortyDifferentOnesInRowsOfEight() {
        #expect(Iconos.paleta.count == 40)
        #expect(Set(Iconos.paleta).count == 40)
        #expect(Iconos.temas.allSatisfy { $0.emojis.count == 8 })
    }

    /// Lo que se escribe o se pega en «Otro».
    @Test func itFindsTheLastEmojiAndIgnoresPlainText() {
        #expect(Iconos.emoji(en: "hola🎓") == "🎓")
        #expect(Iconos.emoji(en: "🎓🚀") == "🚀")
        #expect(Iconos.emoji(en: "✍️") == "✍️")
        #expect(Iconos.emoji(en: "👨‍👩‍👧") == "👨‍👩‍👧")
        #expect(Iconos.emoji(en: "🇪🇸") == "🇪🇸")
        #expect(Iconos.emoji(en: "hola") == nil)
        #expect(Iconos.emoji(en: "1") == nil)
        #expect(Iconos.emoji(en: "#") == nil)
    }
}

/// Ordenar un proyecto por fecha, cuando se pide.
@MainActor @Suite struct OrdenarPorFechaTests {

    private func dia(_ m: Int, _ d: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: 2026, month: m, day: d))!
    }

    @Test func datedFirstByDayAndTimeThenTheRestAsTheyWere() {
        let s = Store(inMemory: true)
        let p = s.addProject(name: "F. Sistemas Digitales")
        func tarea(_ t: String, _ cuando: Date?, hora: Int? = nil) {
            var i = s.addItem(title: t, in: .project(p.id))
            i.when = cuando
            i.timeOfDay = hora
            s.update(i)
        }
        tarea("Entrega PEC 1", dia(11, 28))
        tarea("Sin fecha A", nil)
        tarea("Sesión 13 oct", dia(10, 13))
        tarea("Curso 18:00", dia(10, 5), hora: 18 * 60)
        tarea("Sin fecha B", nil)
        tarea("Bienvenida", dia(10, 5))
        let otra = s.addItem(title: "De otra lista", in: .inbox)
        let suPosicion = s.items.first { $0.id == otra.id }!.position

        s.ordenarPorFecha(p)
        #expect(s.items(for: .project(p.id)).map(\.title)
                == ["Curso 18:00", "Bienvenida", "Sesión 13 oct", "Entrega PEC 1",
                    "Sin fecha A", "Sin fecha B"])
        #expect(s.items.first { $0.id == otra.id }!.position == suPosicion,
                "movió una tarea de otra lista")
    }

    /// Lo que ya está en orden no se reescribe.
    @Test func whatIsAlreadyInOrderIsNotRewritten() {
        let s = Store(inMemory: true)
        let p = s.addProject(name: "Ordenado")
        for d in [5, 13, 19] {
            var i = s.addItem(title: "Sesión \(d)", in: .project(p.id))
            i.when = dia(10, d)
            s.update(i)
        }
        let antes = s.items.map(\.updatedAt)
        s.ordenarPorFecha(p)
        #expect(s.items.map(\.updatedAt) == antes)
    }
}

/// Pegar un calendario: de un texto, una tarea por día.
@Suite struct CalendarioTests {

    private let hoy = Calendar.current.date(from: DateComponents(year: 2026, month: 10, day: 5))!
    private func dia(_ y: Int, _ m: Int, _ d: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: y, month: m, day: d))!
    }

    /// El PDF de la UNED, tal como sale al copiarlo.
    @Test func theUnedTutorialsPdf() {
        let texto = """
        UNED Tutorías 2026-27
        Fundamentos Sistemas Digitales (Viernes 17 a 18h)
        Boole: 9, 16 y 23 octubre
        Combinacionales: 30 octubre; 6, 13 y 20 noviembre
        Secuenciales: 27 noviembre; 4, 11 y 18 diciembre; 8 enero
        Memorias: 15 y 22 enero
        PEC (20%): noviembre y enero
        Fundamentos Físicos de la Informática (Viernes 18 a 19h)
        Campo eléctrico: 9, 16 y 23 octubre
        Campo Magnético: 30 octubre; 6, 13 y 20 noviembre
        Circuitos CC y CA: 27 noviembre; 4 y 11 diciembre
        Disp. electrónic. y fotónicos y
        familias lógicas: 18 diciembre; 8, 15 y 22 enero
        PEC (10%) noviembre y enero
        """
        let l = Calendario.leer(texto, hoy: hoy)
        #expect(l.propuestas.count == 28)
        #expect(l.secciones == ["Fundamentos Sistemas Digitales", "Fundamentos Físicos de la Informática"])
        #expect(l.propuestas.allSatisfy { $0.aviso == nil }, "todas son viernes")
        #expect(l.propuestas.allSatisfy { $0.duracion == 60 })

        let fsd = l.propuestas.filter { $0.seccion == "Fundamentos Sistemas Digitales" }
        #expect(fsd.count == 14)
        #expect(fsd.allSatisfy { $0.minuto == 17 * 60 })
        #expect(fsd.first?.titulo == "Boole")
        #expect(fsd.first?.dia == dia(2026, 10, 9))
        #expect(fsd.filter { $0.titulo == "Secuenciales" }.map(\.dia)
                == [dia(2026, 11, 27), dia(2026, 12, 4), dia(2026, 12, 11), dia(2026, 12, 18), dia(2027, 1, 8)])
        #expect(fsd.filter { $0.titulo == "Memorias" }.map(\.dia) == [dia(2027, 1, 15), dia(2027, 1, 22)])

        let ffi = l.propuestas.filter { $0.seccion == "Fundamentos Físicos de la Informática" }
        #expect(ffi.count == 14)
        #expect(ffi.allSatisfy { $0.minuto == 18 * 60 })
        #expect(ffi.first?.dia == dia(2026, 10, 9), "volvió a octubre de 2026, no de 2027")
        // El título partido en dos líneas se junta.
        #expect(ffi.filter { $0.titulo == "Disp. electrónic. y fotónicos y familias lógicas" }.count == 4)

        // Lo que no tiene día no se inventa: sale aparte.
        #expect(l.ignoradas == ["UNED Tutorías 2026-27", "PEC (20%): noviembre y enero",
                                "PEC (10%) noviembre y enero"])
    }

    /// El mensaje de las sesiones: primero el mes, y la inicial del día.
    @Test func theYouTubeSessionsMessage() {
        let texto = """
        Sessiones de Youtbe Octubre L5 (bienvenida), M13, L19, L26
        Noviembre M3, L9, L16, L23, L30
        Diciembre X9, X16
        Enero L11, L18
        """
        let l = Calendario.leer(texto, hoy: hoy)
        #expect(l.propuestas.count == 13)
        #expect(l.propuestas.first?.titulo == "Sessiones de Youtbe (bienvenida)")
        #expect(l.propuestas.dropFirst().allSatisfy { $0.titulo == "Sessiones de Youtbe" })
        #expect(l.propuestas.allSatisfy { $0.aviso == nil && $0.minuto == nil })
        #expect(l.propuestas.map(\.dia).last == dia(2027, 1, 18))
        #expect(l.ignoradas.isEmpty)
    }

    /// Si la inicial no cuadra con la fecha, se dice; no se corrige.
    @Test func aWrongWeekdayIsFlaggedNotFixed() {
        let l = Calendario.leer("Clase octubre L6, M13", hoy: hoy)
        #expect(l.propuestas.map(\.dia) == [dia(2026, 10, 6), dia(2026, 10, 13)])
        #expect(l.propuestas[0].aviso == "Dice lunes, pero ese día es martes")
        #expect(l.propuestas[1].aviso == nil)
    }

    @Test func aTimeOnTheLineAndADayThatDoesNotExist() {
        let l = Calendario.leer("Dentista: 14 octubre a las 10:30\nRevisión: 31 noviembre", hoy: hoy)
        #expect(l.propuestas.count == 1)
        #expect(l.propuestas[0].titulo == "Dentista")
        #expect(l.propuestas[0].minuto == 10 * 60 + 30)
        #expect(l.ignoradas.count == 1)
    }
}

@MainActor @Suite struct CrearDesdeCalendarioTests {
    @Test func theSectionGoesToItsProjectAndTheTasksKeepDayTimeAndLength() {
        let s = Store(inMemory: true)
        let fsd = s.addProject(name: "F. Sistemas Digitales")
        let ffi = s.addProject(name: "F. Físicos de la Informática")
        let hoy = Calendar.current.date(from: DateComponents(year: 2026, month: 10, day: 5))!
        let l = Calendario.leer("""
            Fundamentos Sistemas Digitales (Viernes 17 a 18h)
            Boole: 9 y 16 octubre
            Fundamentos Físicos de la Informática (Viernes 18 a 19h)
            Campo eléctrico: 9 octubre
            """, hoy: hoy)
        #expect(Calendario.proyecto(para: l.secciones[0], en: s.projects)?.id == fsd.id)
        #expect(Calendario.proyecto(para: l.secciones[1], en: s.projects)?.id == ffi.id)

        let creadas = s.crear(l.propuestas, prefijo: "Tutoría: ") {
            Calendario.proyecto(para: $0.seccion ?? "", en: s.projects)?.id
        }
        #expect(creadas.count == 3)
        #expect(s.items(for: .project(fsd.id)).map(\.title) == ["Tutoría: Boole", "Tutoría: Boole"])
        let campo = s.items(for: .project(ffi.id))[0]
        #expect(campo.title == "Tutoría: Campo eléctrico")
        #expect(campo.timeOfDay == 18 * 60 && campo.estimate == 60)
        #expect(Calendar.current.isDate(campo.when!, inSameDayAs:
            Calendar.current.date(from: DateComponents(year: 2026, month: 10, day: 9))!))
    }

    /// Con dos proyectos que se parecen al apartado, no se elige ninguno.
    @Test func twoLookalikeProjectsMeansAsking() {
        let s = Store(inMemory: true)
        s.addProject(name: "Sistemas Digitales I")
        s.addProject(name: "Sistemas Digitales II")
        #expect(Calendario.proyecto(para: "Fundamentos Sistemas Digitales", en: s.projects) == nil)
    }
}

@MainActor @Suite struct PegarDosVecesTests {
    /// Pegar otra vez el mismo calendario no duplica: lo que ya está se marca.
    @Test func whatIsAlreadyThereIsSpotted() {
        let s = Store(inMemory: true)
        let hoy = Calendar.current.date(from: DateComponents(year: 2026, month: 10, day: 5))!
        let l = Calendario.leer("Boole: 9 y 16 octubre\nMemorias: 15 enero", hoy: hoy)
        s.crear(Array(l.propuestas.prefix(1)), prefijo: "Tutoría: ") { _ in nil }
        let repetidas = Calendario.yaEstan(l.propuestas, en: s.items)
        #expect(repetidas == [l.propuestas[0].id])
    }
}

/// Un toque en un aviso que llega antes de que la app sepa qué hacer con él.
@MainActor @Suite(.serialized) struct AvisoPendienteTests {
    @Test func aTapThatArrivesTooEarlyWaitsInsteadOfGettingLost() async throws {
        AvisoAcciones.alAbrir = nil
        AvisoAcciones.alCompletar = nil
        let tarea = UUID()
        await AvisoAcciones.entregar(.abrir(tarea))
        await AvisoAcciones.entregar(.completar(tarea))

        var abiertas: [UUID] = []
        var completadas: [UUID] = []
        AvisoAcciones.alAbrir = { abiertas.append($0) }
        AvisoAcciones.alCompletar = { completadas.append($0) }
        for _ in 0..<20 where abiertas.isEmpty || completadas.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(abiertas == [tarea])
        #expect(completadas == [tarea])

        // Y con alguien ya escuchando, se atiende al momento y una sola vez.
        await AvisoAcciones.entregar(.abrir(tarea))
        #expect(abiertas == [tarea, tarea])
        AvisoAcciones.alAbrir = nil
        AvisoAcciones.alCompletar = nil
    }
}

/// El mismo evento que llega de varios calendarios sale una vez.
@MainActor @Suite struct EventosRepetidosTests {
    private func e(_ t: String, todoElDia: Bool = true, h: Int = 0, cal: String) -> Evento {
        let dia = Calendar.current.date(from: DateComponents(year: 2026, month: 10, day: 12))!
        let inicio = dia.addingTimeInterval(TimeInterval(h * 3600))
        return Evento(id: UUID().uuidString, title: t, start: inicio,
                      end: inicio.addingTimeInterval(todoElDia ? 86_400 : 3600),
                      isAllDay: todoElDia, calendarName: cal, color: nil)
    }

    /// El 12 de octubre: cuatro «Día de la Hispanidad» y una «Fiesta Nacional».
    @Test func theSameHolidayFromFourCalendarsIsOneRow() {
        let lista = [e("Día de la Hispanidad", cal: "iCloud"), e("Día de la Hispanidad", cal: "Google"),
                     e("día de la hispanidad", cal: "Trabajo"), e("Dia de la Hispanidad ", cal: "Otro"),
                     e("Fiesta Nacional de España", cal: "Festivos")]
        let unicos = Agenda.sinRepetir(lista)
        #expect(unicos.map(\.title) == ["Día de la Hispanidad", "Fiesta Nacional de España"])
        #expect(unicos.first?.calendarName == "iCloud", "se queda el primero")
    }

    /// Con hora, solo si coinciden inicio y fin: dos reuniones con el mismo
    /// nombre a horas distintas son dos.
    @Test func timedEventsMustMatchStartAndEnd() {
        let lista = [e("Reunión", todoElDia: false, h: 10, cal: "A"),
                     e("Reunión", todoElDia: false, h: 10, cal: "B"),
                     e("Reunión", todoElDia: false, h: 16, cal: "A")]
        #expect(Agenda.sinRepetir(lista).count == 2)
    }
}

/// Una repetitiva tachada dos veces en días distintos no pare dos vueltas.
@MainActor @Suite struct RepetitivaTachadaDosVecesTests {
    private func a(_ d: Int, _ h: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: 2026, month: 10, day: d, hour: h))!
    }

    /// El caso del 16 de octubre: tachada el 14 por la noche, destachada por
    /// el otro aparato y vuelta a tachar el 15 por la mañana.
    @Test func reCompletingOnAnotherDayDoesNotSpawnASecondOne() {
        let s = Store(inMemory: true)
        var madre = s.addItem(title: "Revisión diaria", in: .inbox)
        madre.when = Calendar.current.startOfDay(for: a(14, 0))
        madre.timeOfDay = 20 * 60
        madre.recurrence = .diaria
        s.update(madre)

        s.toggleComplete(s.items.first { $0.id == madre.id }!, momento: a(14, 20))
        #expect(s.items.filter { $0.spawnedFrom == madre.id }.count == 1)

        // El otro aparato la destacha sin pasar por aquí.
        var pisada = s.items.first { $0.id == madre.id }!
        pisada.isCompleted = false
        pisada.completedAt = nil
        s.update(pisada)

        s.toggleComplete(s.items.first { $0.id == madre.id }!, momento: a(15, 8))
        let vivas = s.items.filter { $0.title == "Revisión diaria" && !$0.isCompleted }
        #expect(vivas.count == 1, "quedaron \(vivas.count) vueltas pendientes")
    }

    /// Y destachar y volver a tachar sigue funcionando: la vuelta retirada al
    /// destachar vuelve a nacer.
    @Test func uncompleteThenCompleteStillSpawnsOne() {
        let s = Store(inMemory: true)
        var madre = s.addItem(title: "Regar", in: .inbox)
        madre.when = Calendar.current.startOfDay(for: .now)
        madre.recurrence = .diaria
        s.update(madre)
        s.toggleComplete(s.items.first { $0.id == madre.id }!)
        s.toggleComplete(s.items.first { $0.id == madre.id }!)
        s.toggleComplete(s.items.first { $0.id == madre.id }!)
        #expect(s.items.filter { $0.spawnedFrom == madre.id && !$0.isCompleted }.count == 1)
    }
}

/// Los ficheros adjuntos: se copian a la carpeta, viajan por el puente y se
/// van a los siete días de hecha la tarea.
@MainActor
struct AdjuntosTests {
    private func carpeta() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("pauta-adjuntos-\(UUID().uuidString)", isDirectory: true)
    }

    /// Un fichero cualquiera fuera de la carpeta de datos, como el que se
    /// arrastra desde el escritorio.
    private func fichero(_ nombre: String = "factura.pdf", en dir: URL) throws -> URL {
        let url = dir.appendingPathComponent("fuera", isDirectory: true).appendingPathComponent(nombre)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data("contenido".utf8).write(to: url)
        return url
    }

    private let semana: TimeInterval = 7 * 24 * 3600

    @Test func oldTasksWithoutTheFieldStillOpen() throws {
        let json = #"{"id":"8C1A5F4E-1D2B-4C3D-9E8F-0A1B2C3D4E5F","title":"Vieja"}"#
        let item = try ISODate.decodificador().decode(Item.self, from: Data(json.utf8))
        #expect(item.adjuntos.isEmpty)
    }

    @Test func attachingCopiesTheFileAndSurvivesARelaunch() throws {
        let dir = carpeta()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = Store(root: dir)
        let item = store.addItem(title: "Pagar la luz", in: .today)
        let original = try fichero(en: dir)

        let adjunto = try store.adjuntar(original, a: item)
        #expect(adjunto.nombre == "factura.pdf")
        #expect(adjunto.tamano == 9)
        #expect(FileManager.default.fileExists(atPath: store.url(de: adjunto).path))

        // Es una copia: borrar el original no la toca.
        try FileManager.default.removeItem(at: original)
        let otra = Store(root: dir)
        let releida = try #require(otra.items.first { $0.id == item.id })
        #expect(releida.adjuntos.map(\.id) == [adjunto.id])
        #expect(FileManager.default.fileExists(atPath: otra.url(de: adjunto).path))
    }

    @Test func aDoneTaskKeepsItsFilesForSevenDays() throws {
        let dir = carpeta()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = Store(root: dir)
        let item = store.addItem(title: "Pagar la luz", in: .today)
        let adjunto = try store.adjuntar(try fichero(en: dir), a: item)
        store.toggleComplete(store.items.first { $0.id == item.id }!)
        let hecha = try #require(store.items.first { $0.id == item.id })

        #expect(store.purgarAdjuntos(ahora: .now.addingTimeInterval(semana - 3600)) == 0)
        #expect(hecha.adjuntosVigentes(ahora: .now.addingTimeInterval(semana - 3600)).count == 1)

        #expect(store.purgarAdjuntos(ahora: .now.addingTimeInterval(semana + 60)) == 1)
        #expect(!FileManager.default.fileExists(atPath: store.url(de: adjunto).path))
        #expect(hecha.adjuntosVigentes(ahora: .now.addingTimeInterval(semana + 60)).isEmpty)
        // La tarea sigue en el historial: lo que se va son los ficheros.
        #expect(store.items.contains { $0.id == item.id })
    }

    /// Destacharla después del plazo no promete lo que ya no está.
    @Test func undoingAfterTheDeadlineDropsTheList() throws {
        let dir = carpeta()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = Store(root: dir)
        let item = store.addItem(title: "Pagar la luz", in: .today)
        try store.adjuntar(try fichero(en: dir), a: item)
        var hecha = try #require(store.items.first { $0.id == item.id })
        hecha.isCompleted = true
        hecha.completedAt = .now.addingTimeInterval(-semana - 60)
        store.update(hecha)

        store.toggleComplete(store.items.first { $0.id == item.id }!)
        let abierta = try #require(store.items.first { $0.id == item.id })
        #expect(!abierta.isCompleted)
        #expect(abierta.adjuntos.isEmpty)
    }

    @Test func undoingInTimeKeepsThem() throws {
        let dir = carpeta()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = Store(root: dir)
        let item = store.addItem(title: "Pagar la luz", in: .today)
        try store.adjuntar(try fichero(en: dir), a: item)
        store.toggleComplete(store.items.first { $0.id == item.id }!)
        store.toggleComplete(store.items.first { $0.id == item.id }!)
        #expect(store.items.first { $0.id == item.id }?.adjuntos.count == 1)
    }

    @Test func theNextOccurrenceStartsWithoutFiles() throws {
        let dir = carpeta()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = Store(root: dir)
        let item = store.addItem(title: "Pagar el alquiler", in: .today)
        store.setRecurrence(store.items.first { $0.id == item.id }!, to: .mensual)
        try store.adjuntar(try fichero(en: dir), a: store.items.first { $0.id == item.id }!)
        store.toggleComplete(store.items.first { $0.id == item.id }!)

        let siguiente = try #require(store.items.first { $0.spawnedFrom == item.id })
        #expect(siguiente.adjuntos.isEmpty)
        #expect(store.items.first { $0.id == item.id }?.adjuntos.count == 1)
    }

    /// Quitado de la tarea, el fichero espera: el otro aparato puede tener
    /// una versión de la tarea que todavía lo nombra.
    @Test func aRemovedFileWaitsBeforeGoing() throws {
        let dir = carpeta()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = Store(root: dir)
        let item = store.addItem(title: "Pagar la luz", in: .today)
        let adjunto = try store.adjuntar(try fichero(en: dir), a: item)
        store.quitarAdjunto(adjunto, de: store.items.first { $0.id == item.id }!)

        #expect(store.items.first { $0.id == item.id }?.adjuntos.isEmpty == true)
        #expect(store.purgarAdjuntos() == 0)
        #expect(FileManager.default.fileExists(atPath: store.url(de: adjunto).path))
        #expect(store.purgarAdjuntos(ahora: .now.addingTimeInterval(semana + 60)) == 1)
    }

    /// iCloud puede traer el fichero antes que la tarea que lo nombra.
    @Test func aFileThatArrivedBeforeItsTaskIsNotSwept() throws {
        let dir = carpeta()
        defer { try? FileManager.default.removeItem(at: dir) }
        let suelto = dir.appendingPathComponent("adjuntos/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: suelto, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: suelto.appendingPathComponent("foto.jpg"))

        let store = Store(root: dir)
        #expect(FileManager.default.fileExists(atPath: suelto.path))
        #expect(store.purgarAdjuntos() == 0)
    }

    /// En la papelera se puede recuperar, y con ella sus ficheros.
    @Test func aDeletedTaskKeepsThemWhileItCanComeBack() throws {
        let dir = carpeta()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = Store(root: dir)
        let item = store.addItem(title: "Pagar la luz", in: .today)
        try store.adjuntar(try fichero(en: dir), a: item)
        store.delete(store.items.first { $0.id == item.id }!)

        #expect(store.purgarAdjuntos(ahora: .now.addingTimeInterval(semana + 60)) == 0)
        #expect(store.purgarAdjuntos(ahora: .now.addingTimeInterval(Retention.tombstones + 60)) == 1)
    }

    @Test func theBridgeCarriesTheFilesBothWays() throws {
        let aqui = carpeta(), alla = carpeta()
        defer { try? FileManager.default.removeItem(at: aqui)
                try? FileManager.default.removeItem(at: alla) }
        let mac = Store(root: aqui)
        let item = mac.addItem(title: "Pagar la luz", in: .today)
        let adjunto = try mac.adjuntar(try fichero(en: aqui), a: item)

        let balance = Puente.cruzar(aqui, alla)
        let telefono = Store(root: alla)
        #expect(FileManager.default.fileExists(atPath: telefono.url(de: adjunto).path))
        #expect(balance.llevadas == 2)  // la tarea y su fichero

        // Y al revés: lo adjuntado en el teléfono llega al Mac.
        let otro = try telefono.adjuntar(try fichero("foto.jpg", en: alla),
                                         a: telefono.items.first { $0.id == item.id }!)
        Puente.cruzar(aqui, alla)
        #expect(FileManager.default.fileExists(atPath: mac.url(de: otro).path))

        // Cruzar otra vez no mueve nada.
        #expect(Puente.cruzar(aqui, alla) == Puente.Balance())
    }

    /// Lo caducado no cruza: si cruzara, el lado que ya lo limpió lo
    /// recuperaría en cada cruce y no se acabaría de borrar nunca.
    @Test func theBridgeDoesNotBringBackWhatExpired() throws {
        let aqui = carpeta(), alla = carpeta()
        defer { try? FileManager.default.removeItem(at: aqui)
                try? FileManager.default.removeItem(at: alla) }
        let mac = Store(root: aqui)
        let item = mac.addItem(title: "Pagar la luz", in: .today)
        let adjunto = try mac.adjuntar(try fichero(en: aqui), a: item)
        var hecha = try #require(mac.items.first { $0.id == item.id })
        hecha.isCompleted = true
        hecha.completedAt = .now.addingTimeInterval(-semana - 60)
        mac.update(hecha)

        Puente.cruzar(aqui, alla)
        let telefono = Store(root: alla)
        #expect(!FileManager.default.fileExists(atPath: telefono.url(de: adjunto).path))
    }

    @Test func unsafeNamesAreCleaned() {
        #expect(Adjunto.nombreSeguro("a/b:c.pdf") == "a-b-c.pdf")
        #expect(Adjunto.nombreSeguro("  ..  ") == "Adjunto")
        #expect(Adjunto.nombreSeguro("Informe final.docx") == "Informe final.docx")
    }
}

/// Apuntar una tarea que nombra un proyecto la mete en él.
@MainActor
struct ProyectoNombradoTests {
    private func proyecto(_ nombre: String, hecho: Bool = false) -> Project {
        var p = Project(name: nombre)
        p.isCompleted = hecho
        return p
    }

    @Test func theProjectNameInTheTitleFilesIt() throws {
        let store = Store(inMemory: true)
        let krondoc = store.addProject(name: "Krondoc")
        store.addProject(name: "Casa")
        let item = try #require(store.addItems(
            from: "Arreglar o mejorar el editar comercios de Krondoc", in: .inbox).first)
        #expect(item.projectID == krondoc.id)
        // El título se queda entero.
        #expect(item.title == "Arreglar o mejorar el editar comercios de Krondoc")
    }

    /// Apuntada en Hoy sigue siendo de hoy: el proyecto se suma, no la mueve.
    @Test func itKeepsTheDayItWasWrittenFor() throws {
        let store = Store(inMemory: true)
        let krondoc = store.addProject(name: "Krondoc")
        let item = try #require(store.addItems(from: "Revisar Krondoc mañana", in: .today).first)
        #expect(item.projectID == krondoc.id)
        let manana = Calendar.current.startOfDay(
            for: Calendar.current.date(byAdding: .day, value: 1, to: .now)!)
        #expect(item.when == manana)
    }

    @Test func insideAProjectThatProjectWins() throws {
        let store = Store(inMemory: true)
        store.addProject(name: "Krondoc")
        let casa = store.addProject(name: "Casa")
        let item = try #require(store.addItems(from: "Llamar a los de Krondoc",
                                               in: .project(casa.id)).first)
        #expect(item.projectID == casa.id)
    }

    @Test func onlyWholeWordsIgnoringAccents() {
        let p = [proyecto("Casa"), proyecto("Mudanza Málaga")]
        #expect(Store.proyectoNombrado(en: "limpiar la CASA", entre: p)?.name == "Casa")
        #expect(Store.proyectoNombrado(en: "Preparar el Casamiento", entre: p) == nil)
        #expect(Store.proyectoNombrado(en: "cajas para la Mudanza malaga", entre: p)?.name
                == "Mudanza Málaga")
    }

    /// Con la mayúscula del nombre: en minúscula es una palabra corriente, no
    /// el proyecto. Los dos casos que lo trajeron, con los proyectos de verdad.
    @Test func aCommonWordInLowercaseIsNotTheProject() {
        let p = [proyecto("Pauta"), proyecto("Redes"), proyecto("YouTube"), proyecto("iHerro")]
        #expect(Store.proyectoNombrado(en: "Mirar la pauta de la medicación", entre: p) == nil)
        #expect(Store.proyectoNombrado(en: "Revisar redes del router", entre: p) == nil)
        #expect(Store.proyectoNombrado(en: "Probar la beta de Pauta", entre: p)?.name == "Pauta")
        #expect(Store.proyectoNombrado(en: "Subir el vídeo a Youtube", entre: p)?.name == "YouTube")
        // Un nombre que empieza en minúscula se escribe en minúscula.
        #expect(Store.proyectoNombrado(en: "Revisar el carrito de iHerro", entre: p)?.name == "iHerro")
    }

    @Test func theLongestNameWinsAndATieChoosesNone() {
        let p = [proyecto("Krondoc"), proyecto("Krondoc Web"), proyecto("Casa"), proyecto("Coche")]
        #expect(Store.proyectoNombrado(en: "Subir la portada de Krondoc Web", entre: p)?.name
                == "Krondoc Web")
        // Dos nombres distintos del mismo largo: no se elige a suertes.
        #expect(Store.proyectoNombrado(en: "Llevar la Casa al Coche", entre: p) == nil)
    }

    @Test func finishedProjectsAndTinyNamesDoNotCount() {
        let p = [proyecto("Krondoc", hecho: true), proyecto("TV")]
        #expect(Store.proyectoNombrado(en: "Arreglar Krondoc", entre: p) == nil)
        #expect(Store.proyectoNombrado(en: "Comprar la TV", entre: p) == nil)
    }
}

/// Una copia sin bajar se enseña con la fecha de su nombre, sin abrirla.
@Suite struct CopiaSinBajarTests {
    @Test func theDateComesFromTheName() {
        let cal = Calendar.current
        let dia = Copias.fecha(delNombre: "Pauta-2026-10-04.json.gz")
        #expect(dia.map { cal.dateComponents([.year, .month, .day], from: $0) }
                == DateComponents(year: 2026, month: 10, day: 4))
        let antes = Copias.fecha(delNombre: "Pauta-2026-10-04-antes-de-restaurar-083015.json.gz")
        #expect(antes.map { cal.dateComponents([.hour, .minute, .second], from: $0) }
                == DateComponents(hour: 8, minute: 30, second: 15))
        #expect(Copias.fecha(delNombre: "otra-cosa.json.gz") == nil)
    }
}

/// La copia de antes de la mudanza: o entera y comprobada, o nada.
@Suite struct ResguardoTests {
    private func tempDir(_ nombre: String) -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("PautaResguardo-\(nombre)-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Una carpeta de datos con un poco de todo: tareas, proyectos, un adjunto
    /// en su subcarpeta, una copia diaria y la basura que deja el Finder.
    private func carpetaDeDatos() throws -> URL {
        let raiz = tempDir("origen")
        let fm = FileManager.default
        for (ruta, texto) in [("items/a.json", "{\"t\":1}"), ("projects/p.json", "{\"p\":1}"),
                              ("adjuntos/X/factura.pdf", "%PDF-falso"),
                              ("copias/Pauta-2026-11-08.json.gz", "gz"), (".DS_Store", "basura")] {
            let url = raiz.appendingPathComponent(ruta)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try texto.write(to: url, atomically: true, encoding: .utf8)
        }
        return raiz
    }

    /// Pedir una descarga, como iCloud: lo pedido acaba estando.
    private final class Nube: @unchecked Sendable {
        private let cerrojo = NSLock()
        private var bajados: Set<String> = []
        let nuncaBaja: Set<String>
        init(nuncaBaja: Set<String> = []) { self.nuncaBaja = nuncaBaja }
        func pedir(_ url: URL) {
            cerrojo.withLock { _ = bajados.insert(url.lastPathComponent) }
        }
        func enLocal(_ url: URL) -> Bool {
            let nombre = url.lastPathComponent
            if nuncaBaja.contains(nombre) { return false }
            if nombre == "a.json" { return cerrojo.withLock { bajados.contains(nombre) } }
            return true
        }
    }

    @Test func copiesEverythingAndLeavesAReadme() async throws {
        let origen = try carpetaDeDatos()
        let destino = tempDir("destino").appendingPathComponent("Pauta antes de la mudanza")
        let r = try await Mudanza.resguardar(origen, en: destino, enLocal: { _ in true })
        #expect(r.carpeta == destino)
        #expect(r.archivos == 4)
        let fm = FileManager.default
        #expect(try String(contentsOf: destino.appendingPathComponent("adjuntos/X/factura.pdf"),
                           encoding: .utf8) == "%PDF-falso")
        #expect(fm.fileExists(atPath: destino.appendingPathComponent("LEEME.txt").path))
        // Lo oculto no se lleva, y no queda la carpeta provisional.
        #expect(!fm.fileExists(atPath: destino.appendingPathComponent(".DS_Store").path))
        let hermanos = try fm.contentsOfDirectory(atPath: destino.deletingLastPathComponent().path)
        #expect(hermanos == ["Pauta antes de la mudanza"])
    }

    @Test func waitsForWhatICloudHadNotDownloaded() async throws {
        let origen = try carpetaDeDatos()
        let destino = tempDir("destino").appendingPathComponent("copia")
        let nube = Nube()
        let r = try await Mudanza.resguardar(origen, en: destino, espera: .seconds(5),
                                             enLocal: nube.enLocal, pedirBajada: nube.pedir)
        #expect(r.archivos == 4)
        #expect(FileManager.default.fileExists(atPath: destino.appendingPathComponent("items/a.json").path))
    }

    /// Si algo no baja, no hay copia: ni a medias ni con el nombre bueno. Y dice
    /// qué faltó, para que se sepa qué esperar.
    @Test func givesUpSayingWhatDidNotDownload() async throws {
        let origen = try carpetaDeDatos()
        let padre = tempDir("destino")
        let destino = padre.appendingPathComponent("copia")
        let nube = Nube(nuncaBaja: ["p.json"])
        await #expect(throws: Mudanza.Fallo.sinBajar(["projects/p.json"])) {
            try await Mudanza.resguardar(origen, en: destino, espera: .milliseconds(700),
                                         enLocal: nube.enLocal, pedirBajada: nube.pedir)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: padre.path).isEmpty)
    }

    /// Una copia anterior no se pisa: la nueva va al lado, con número.
    @Test func neverOverwritesAnEarlierCopy() async throws {
        let origen = try carpetaDeDatos()
        let destino = tempDir("destino").appendingPathComponent("copia")
        try FileManager.default.createDirectory(at: destino, withIntermediateDirectories: true)
        try "la de ayer".write(to: destino.appendingPathComponent("ayer.txt"), atomically: true, encoding: .utf8)
        let r = try await Mudanza.resguardar(origen, en: destino, enLocal: { _ in true })
        #expect(r.carpeta.lastPathComponent == "copia 2")
        #expect(try String(contentsOf: destino.appendingPathComponent("ayer.txt"), encoding: .utf8) == "la de ayer")
    }
}

/// La mudanza de la carpeta de iCloud Drive al contenedor: un cruce que se
/// puede repetir, y una comprobación que decide si se cambia de carpeta.
@MainActor
@Suite struct MudanzaTests {
    private func tempDir(_ nombre: String) -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("PautaMudanza-\(nombre)-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Una carpeta vieja con un poco de todo: tareas, un proyecto, un área, un
    /// adjunto y una copia diaria.
    private func carpetaVieja() throws -> (URL, Store) {
        let vieja = tempDir("vieja")
        let store = Store(root: vieja)
        let tarea = store.addItem(title: "Llevar el coche a la revisión", in: .inbox)
        store.addItem(title: "Renovar el pasaporte", in: .inbox)
        store.addProject(name: "Casa")
        store.addArea(name: "Personal")
        let factura = tempDir("factura").appendingPathComponent("factura.pdf")
        try "%PDF".write(to: factura, atomically: true, encoding: .utf8)
        try store.adjuntar(factura, a: tarea)
        let copias = vieja.appendingPathComponent("copias", isDirectory: true)
        try FileManager.default.createDirectory(at: copias, withIntermediateDirectories: true)
        try "gz".write(to: copias.appendingPathComponent("Pauta-2026-11-08.json.gz"),
                       atomically: true, encoding: .utf8)
        return (vieja, store)
    }

    @Test func theFirstMoveCarriesEverything() throws {
        let (vieja, _) = try carpetaVieja()
        let contenedor = tempDir("contenedor")
        let r = Mudanza.mudar(desde: vieja, a: contenedor, enLocal: { _ in true })
        #expect(r.cuadra)
        #expect(r.copias == 1)
        let nuevo = Store(root: contenedor)
        #expect(Set(nuevo.items.map(\.title)) == ["Llevar el coche a la revisión", "Renovar el pasaporte"])
        #expect(nuevo.projects.map(\.name) == ["Casa"])
        #expect(nuevo.areas.map(\.name) == ["Personal"])
        let adjunto = try #require(nuevo.items.flatMap { $0.adjuntosVigentes() }.first)
        #expect(FileManager.default.fileExists(atPath: nuevo.url(de: adjunto).path))
    }

    /// Repetirla no mueve nada ni estropea nada: es lo que permite reintentar
    /// una mudanza cortada, o que dos Mac se muden a la vez.
    @Test func repeatingItChangesNothing() throws {
        let (vieja, _) = try carpetaVieja()
        let contenedor = tempDir("contenedor")
        Mudanza.mudar(desde: vieja, a: contenedor, enLocal: { _ in true })
        let otra = Mudanza.mudar(desde: vieja, a: contenedor, enLocal: { _ in true })
        #expect(otra.balance.llevadas == 0 && otra.balance.traidas == 0 && otra.copias == 0)
        #expect(otra.cuadra)
    }

    @Test func anInterruptedMoveIsCompletedNextTime() throws {
        let (vieja, _) = try carpetaVieja()
        let contenedor = tempDir("contenedor")
        // Cortada a medias: solo llegó una tarea.
        let items = vieja.appendingPathComponent("items")
        let una = try #require(try FileManager.default.contentsOfDirectory(atPath: items.path).first)
        try FileManager.default.createDirectory(at: contenedor.appendingPathComponent("items"),
                                                withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: items.appendingPathComponent(una),
                                         to: contenedor.appendingPathComponent("items/\(una)"))
        #expect(!Mudanza.discrepancias(entre: vieja, y: contenedor, enLocal: { _ in true }).isEmpty)
        #expect(Mudanza.mudar(desde: vieja, a: contenedor, enLocal: { _ in true }).cuadra)
        #expect(Store(root: contenedor).items.count == 2)
    }

    /// Lo que otro aparato ya llevó al contenedor y es más nuevo no se pisa: la
    /// mudanza es un cruce, y además lo trae a la carpeta vieja.
    @Test func aNewerVersionInTheContainerWins() throws {
        let (vieja, store) = try carpetaVieja()
        let contenedor = tempDir("contenedor")
        Mudanza.mudar(desde: vieja, a: contenedor, enLocal: { _ in true })
        let enElContenedor = Store(root: contenedor)
        let tarea = try #require(enElContenedor.items.first { $0.title == "Renovar el pasaporte" })
        var hecha = tarea
        hecha.title = "Renovar el pasaporte y el DNI"
        enElContenedor.update(hecha)

        let r = Mudanza.mudar(desde: vieja, a: contenedor, enLocal: { _ in true })
        #expect(r.cuadra)
        store.reload()
        #expect(store.items.contains { $0.title == "Renovar el pasaporte y el DNI" })
        #expect(Store(root: contenedor).items.contains { $0.title == "Renovar el pasaporte y el DNI" })
    }

    /// Un archivo que iCloud no ha bajado no se sabe qué tiene: no cuadra, y
    /// la mudanza espera a la vuelta siguiente en vez de cambiar de carpeta.
    @Test func somethingNotDownloadedDoesNotSquare() throws {
        let (vieja, _) = try carpetaVieja()
        let contenedor = tempDir("contenedor")
        let items = vieja.appendingPathComponent("items")
        let desalojada = try #require(try FileManager.default.contentsOfDirectory(atPath: items.path).first)
        let r = Mudanza.mudar(desde: vieja, a: contenedor,
                              enLocal: { $0.lastPathComponent != desalojada })
        #expect(!r.cuadra)
        #expect(r.discrepancias.contains("items/\(desalojada) (sin bajar)"))
    }

    /// Después de mudarse, lo que toque un aparato todavía en la versión
    /// anterior —en la carpeta vieja— llega al contenedor con el cruce de la
    /// transición.
    @Test func theTransitionCarriesLateEdits() throws {
        let (vieja, store) = try carpetaVieja()
        let contenedor = tempDir("contenedor")
        Mudanza.mudar(desde: vieja, a: contenedor, enLocal: { _ in true })
        store.addItem(title: "Apuntada en el iPhone viejo", in: .inbox)
        Puente.cruzar(contenedor, vieja, enLocal: { _ in true })
        #expect(Store(root: contenedor).items.contains { $0.title == "Apuntada en el iPhone viejo" })
    }

    @Test func theStoreMovesOnlyWhenTheMoveWasChecked() throws {
        let vieja = tempDir("vieja"), contenedor = tempDir("contenedor")
        let noExiste = contenedor.appendingPathComponent("no-existe")
        #expect(Mudanza.raiz(mudado: false, contenedor: contenedor, vieja: vieja) == vieja)
        #expect(Mudanza.raiz(mudado: true, contenedor: noExiste, vieja: vieja) == vieja)
        #expect(Mudanza.raiz(mudado: true, contenedor: contenedor, vieja: vieja) == contenedor)
    }
}

/// La copia que hace el teléfono antes de su primer cruce con el contenedor.
@MainActor
@Suite struct CopiaAntesDeLaMudanzaTests {
    @Test func itIsCompleteAndThePruningNeverTakesIt() throws {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("PautaCopiaMudanza-\(UUID().uuidString)", isDirectory: true)
        let store = Store(root: raiz)
        store.addItem(title: "Renovar el pasaporte", in: .inbox)
        store.addProject(name: "Casa")
        let hoy = Date(timeIntervalSince1970: 1_794_000_000)
        let url = try store.copiaAntesDeLaMudanza(ahora: hoy)
        let copia = try #require(Copias.leer(url))
        #expect(copia.items.map(\.title) == ["Renovar el pasaporte"])
        #expect(copia.projects.map(\.name) == ["Casa"])
        // Un año después, la poda se lleva las copias diarias viejas, no esta.
        Copias.podar(en: raiz, ahora: hoy.addingTimeInterval(365 * 86_400))
        #expect(FileManager.default.fileExists(atPath: url.path))
    }
}

/// Justo después de contestar al diálogo del calendario, el sistema sigue
/// diciendo «sin preguntar» en ese proceso. La respuesta del diálogo manda
/// mientras tanto, para que la bienvenida no se quede atascada.
@MainActor
@Suite(.serialized) struct PermisoDelCalendarioTests {
    @Test func theDialogAnswerWinsWhileTheSystemStillSaysNotDetermined() {
        // Solo se puede comprobar donde el sistema aún no tiene respuesta; en
        // una máquina que ya la tiene, manda la del sistema y no hay nada que ver.
        guard EKEventStore.authorizationStatus(for: .event) == .notDetermined else { return }
        defer { Agenda.respuestaDelDialogo = nil }
        Agenda.respuestaDelDialogo = nil
        #expect(Agenda.authorization == .notDetermined)
        Agenda.respuestaDelDialogo = true
        #expect(Agenda.authorization == .fullAccess)
        #expect(PuestaAPunto.pendientes([.calendario: .sinPreguntar]) == [.calendario])
        Agenda.respuestaDelDialogo = false
        #expect(Agenda.authorization == .denied)
    }
}

/// Un Mac nuevo, o uno que empezó sin iCloud, no tiene nada en la carpeta de
/// la que se muda: ahí no se deja copia de antes, que sería una carpeta vacía
/// en la carpeta de usuario.
@MainActor
@Suite struct CarpetaConDatosTests {
    @Test func onlyAFolderWithTasksProjectsOrAreasHasData() throws {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("PautaConDatos-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: raiz.appendingPathComponent("items"),
                                                withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: raiz.appendingPathComponent("copias"),
                                                withIntermediateDirectories: true)
        try "gz".write(to: raiz.appendingPathComponent("copias/Pauta-2026-11-10.json.gz"),
                       atomically: true, encoding: .utf8)
        #expect(!Mudanza.tieneDatos(raiz))
        Store(root: raiz).addProject(name: "Casa")
        #expect(Mudanza.tieneDatos(raiz))
    }
}

/// Exportar una copia e importarla en otro sitio deja lo mismo.
@MainActor
@Suite struct ExportarTests {
    private func tempRoot() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("PautaExportar-\(UUID().uuidString)", isDirectory: true)
    }

    @Test func whatIsExportedComesBackOnAnotherDevice() throws {
        let aqui = Store(root: tempRoot())
        let casa = aqui.addProject(name: "Casa")
        var tarea = aqui.addItem(title: "Llevar el coche a la revisión", in: .inbox)
        tarea.projectID = casa.id
        aqui.update(tarea)
        let (datos, nombre) = try aqui.exportar()
        #expect(nombre.hasPrefix("Pauta-") && nombre.hasSuffix(".json.gz"))

        // En otro aparato, vacío.
        let alla = Store(root: tempRoot())
        let copia = try #require(Copias.leer(datos: datos))
        alla.restaurar(copia)
        #expect(alla.items.map(\.title) == ["Llevar el coche a la revisión"])
        #expect(alla.items.first?.projectID == casa.id)
        #expect(alla.projects.map(\.name) == ["Casa"])
    }

    @Test func aDecompressedCopyStillImportsAndJunkDoesNot() throws {
        let aqui = Store(root: tempRoot())
        aqui.addItem(title: "Renovar el pasaporte", in: .inbox)
        let json = try ISODate.codificador().encode(aqui.instantanea())
        #expect(Copias.leer(datos: json)?.items.map(\.title) == ["Renovar el pasaporte"])
        #expect(Copias.leer(datos: Data("esto no es una copia".utf8)) == nil)
    }
}

/// Borrar una repetitiva pregunta si es toda la serie o solo esta vez.
///
/// «Solo esta vez» no puede borrar la tarea: la vuelta siguiente nace al
/// completar esta, y borrada no nacería ninguna. Salta a la vuelta siguiente.
@MainActor
struct SoloEstaVezTests {
    private let cal = Calendar.current
    private func dia(_ n: Int) -> Date {
        cal.date(byAdding: .day, value: n, to: cal.startOfDay(for: .now))!
    }

    private func almacen() -> (Store, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pauta-solo-esta-\(UUID().uuidString)", isDirectory: true)
        return (Store(root: dir), dir)
    }

    private func semanal(_ store: Store, en n: Int = 0) -> Item {
        let t = store.addItem(title: "Reunión", in: .today)
        store.schedule(t, to: dia(n))
        store.setRecurrence(store.items.first { $0.id == t.id }!, to: .semanal)
        return store.items.first { $0.id == t.id }!
    }

    @Test func saltaALaSiguienteYLaSerieSigue() throws {
        let (store, dir) = almacen(); defer { try? FileManager.default.removeItem(at: dir) }
        let t = semanal(store)
        #expect(store.quitarSoloEsta(t) == dia(7))
        let ahora = try #require(store.items.first { $0.id == t.id })
        #expect(ahora.when == dia(7))
        #expect(ahora.recurrence == .semanal)
        #expect(!ahora.isCompleted)
        // No es lo hecho, ni lo borrado.
        #expect(store.count(for: .completed) == 0)
        #expect(!store.papeleraLlena)
        // Y al completarla, la siguiente sigue la cuenta de siempre.
        store.toggleComplete(ahora)
        #expect(store.items.first { $0.spawnedFrom == t.id }?.when == dia(14))
    }

    /// Una vuelta futura salta a la de después, no a la de la semana que viene
    /// contando desde hoy.
    @Test func unaFuturaSaltaALaDeDespues() {
        let (store, dir) = almacen(); defer { try? FileManager.default.removeItem(at: dir) }
        let t = semanal(store, en: 3)
        #expect(store.quitarSoloEsta(t) == dia(10))
    }

    /// Trasladada, salta desde el día que le tocaba: la serie no cambia de día.
    @Test func trasladadaSaltaDesdeSuDia() throws {
        let (store, dir) = almacen(); defer { try? FileManager.default.removeItem(at: dir) }
        let t = semanal(store)
        store.schedule(t, to: dia(1))
        #expect(store.quitarSoloEsta(store.items.first { $0.id == t.id }!) == dia(7))
        #expect(store.items.first { $0.id == t.id }?.recurrenceAnchor == nil)
    }

    @Test func losPasosEmpiezanSinMarcar() throws {
        let (store, dir) = almacen(); defer { try? FileManager.default.removeItem(at: dir) }
        let t = semanal(store)
        let paso = try #require(store.addStep(to: t, title: "Orden del día"))
        store.toggleStep(t, paso.id)
        store.quitarSoloEsta(store.items.first { $0.id == t.id }!)
        #expect(store.items.first { $0.id == t.id }?.checklist.map(\.isCompleted) == [false])
    }

    /// Si era la última de la serie, saltarla es acabarla.
    @Test func siEraLaUltimaSeBorra() {
        let (store, dir) = almacen(); defer { try? FileManager.default.removeItem(at: dir) }
        let t = semanal(store)
        store.setRecurrenceEnd(t, to: dia(3))
        #expect(store.quitarSoloEsta(store.items.first { $0.id == t.id }!) == nil)
        #expect(!store.items.contains { $0.id == t.id })
        #expect(store.papeleraLlena)
    }

    /// Una ya tachada se quita del historial y la rutina sigue: antes, borrar
    /// una vuelta vieja se llevaba también la de por hacer.
    @Test func unaTachadaSeVaSolaYLaSerieSigue() throws {
        let (store, dir) = almacen(); defer { try? FileManager.default.removeItem(at: dir) }
        let t = semanal(store)
        store.toggleComplete(t)
        let siguiente = try #require(store.items.first { $0.spawnedFrom == t.id })
        store.quitarSoloEsta(store.items.first { $0.id == t.id }!)
        #expect(!store.items.contains { $0.id == t.id })
        #expect(store.items.contains { $0.id == siguiente.id && !$0.isCompleted })
    }

    @Test func deshacerLaDevuelveASuDia() throws {
        let (store, dir) = almacen(); defer { try? FileManager.default.removeItem(at: dir) }
        let t = semanal(store)
        store.schedule(t, to: dia(1))
        let paso = try #require(store.addStep(to: store.items.first { $0.id == t.id }!, title: "Paso"))
        store.toggleStep(t, paso.id)
        store.quitarSoloEsta(store.items.first { $0.id == t.id }!)
        #expect(store.deshacerUltimoBorrado() == "Reunión")
        let vuelta = try #require(store.items.first { $0.id == t.id })
        #expect(vuelta.when == dia(1))
        #expect(vuelta.recurrenceAnchor == dia(0))
        #expect(vuelta.checklist.map(\.isCompleted) == [true])
        #expect(!store.hayAlgoQueDeshacer)
    }

    /// Si después la moviste, `⌘Z` no la devuelve: desharía lo otro.
    @Test func deshacerNoPisaLoQueHicisteDespues() {
        let (store, dir) = almacen(); defer { try? FileManager.default.removeItem(at: dir) }
        let t = semanal(store)
        store.quitarSoloEsta(t)
        store.schedule(store.items.first { $0.id == t.id }!, to: dia(9))
        #expect(store.deshacerUltimoBorrado() == nil)
        #expect(store.items.first { $0.id == t.id }?.when == dia(9))
    }

    /// Y llega igual al otro aparato: es un cambio de la misma tarea.
    @Test func persisteEnLaCarpeta() {
        let (store, dir) = almacen(); defer { try? FileManager.default.removeItem(at: dir) }
        let t = semanal(store)
        store.quitarSoloEsta(t)
        #expect(Store(root: dir).items.first { $0.id == t.id }?.when == dia(7))
    }
}

/// `Próximamente` enseña las vueltas que aún no existen, como hace Things.
@MainActor
struct VueltasPrevistasTests {
    private let cal = Calendar.current
    private func dia(_ n: Int) -> Date {
        cal.date(byAdding: .day, value: n, to: cal.startOfDay(for: .now))!
    }
    private func repetitiva(_ store: Store, _ r: Recurrence, en n: Int = 0, titulo: String = "Rutina") -> Item {
        let t = store.addItem(title: titulo, in: .today)
        store.schedule(t, to: dia(n))
        store.setRecurrence(store.items.first { $0.id == t.id }!, to: r)
        return store.items.first { $0.id == t.id }!
    }

    @Test func unaDiariaLlenaLasDosSemanas() {
        let store = Store(inMemory: true)
        _ = repetitiva(store, .diaria)
        #expect(store.vueltasPrevistas().map(\.dia) == (1...14).map(dia))
    }

    @Test func unaSemanalCadaSieteDias() {
        let store = Store(inMemory: true)
        _ = repetitiva(store, .semanal, en: 2)
        #expect(store.vueltasPrevistas().map(\.dia) == [dia(9)])
    }

    /// La primera prevista es exactamente la que nace al completarla.
    @Test func laPrimeraEsLaQueNace() throws {
        let store = Store(inMemory: true)
        let t = repetitiva(store, .semanal)
        let prevista = try #require(store.vueltasPrevistas().first?.dia)
        store.toggleComplete(t)
        #expect(store.items.first { $0.spawnedFrom == t.id }?.when == prevista)
    }

    /// Trasladada, las siguientes siguen en el día de la serie.
    @Test func trasladadaSigueEnSuDia() {
        let store = Store(inMemory: true)
        let t = repetitiva(store, .semanal)
        store.schedule(t, to: dia(1))
        #expect(store.vueltasPrevistas().map(\.dia) == [dia(7), dia(14)])
    }

    /// Atrasada, no enseña las que ya pasaron: empieza mañana.
    @Test func atrasadaEmpiezaMañana() {
        let store = Store(inMemory: true)
        _ = repetitiva(store, .diaria, en: -3)
        #expect(store.vueltasPrevistas().first?.dia == dia(1))
    }

    @Test func respetaElFin() {
        let store = Store(inMemory: true)
        let t = repetitiva(store, .diaria)
        store.setRecurrenceEnd(t, to: dia(3))
        #expect(store.vueltasPrevistas().map(\.dia) == [dia(1), dia(2), dia(3)])
    }

    @Test func nadaDeLoQueNoSeRepiteNiDeLoHecho() {
        let store = Store(inMemory: true)
        store.schedule(store.addItem(title: "Suelta", in: .today), to: dia(2))
        let hecha = repetitiva(store, .diaria)
        store.toggleComplete(hecha)
        // Solo la sucesora viva, que es la que se cuenta.
        let previstas = store.vueltasPrevistas()
        #expect(Set(previstas.map(\.tarea.id)).count == 1)
        #expect(previstas.first?.tarea.spawnedFrom == hecha.id)
    }

    /// Si borraste la vuelta que iba a nacer, la serie se acaba: no hay más.
    @Test func laVueltaBorradaNoSeEnseña() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pauta-previstas-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = Store(root: dir)
        let t = repetitiva(store, .diaria)
        store.toggleComplete(t)
        let vuelta = try #require(store.items.first { $0.spawnedFrom == t.id })
        store.delete(vuelta)
        store.toggleComplete(store.items.first { $0.id == t.id }!)   // descompletar
        #expect(store.vueltasPrevistas().isEmpty)
    }

    /// Por días: un día puede tener solo previstas, y la cuenta de la lista no
    /// cambia, que las previstas no son tareas.
    @Test func porDias() {
        let store = Store(inMemory: true)
        _ = repetitiva(store, .semanal, en: 1, titulo: "Reunión")
        store.schedule(store.addItem(title: "Dentista", in: .today), to: dia(1))
        let dias = store.proximamentePorDia()
        #expect(dias.first?.dia == dia(1))
        #expect(dias.first?.tareas.count == 2)
        #expect(dias.first?.previstas.isEmpty == true)
        #expect(dias.last?.dia == dia(8))
        #expect(dias.last?.tareas.isEmpty == true)
        #expect(dias.last?.previstas.map(\.tarea.title) == ["Reunión"])
        #expect(store.count(for: .upcoming) == 2)
    }
}

/// «Esta noche» en Hoy, como en Things: lo de después, sin hora fija.
@MainActor
struct EstaNocheTests {
    private let cal = Calendar.current
    private func dia(_ n: Int) -> Date {
        cal.date(byAdding: .day, value: n, to: cal.startOfDay(for: .now))!
    }
    private func tarea(_ store: Store, en n: Int = 0, _ titulo: String = "Leer") -> Item {
        let t = store.addItem(title: titulo, in: .today)
        store.schedule(t, to: dia(n))
        return store.items.first { $0.id == t.id }!
    }
    private func actual(_ store: Store, _ t: Item) -> Item { store.items.first { $0.id == t.id }! }

    @Test func vaALaNocheYVuelveAlDia() {
        let store = Store(inMemory: true)
        let t = tarea(store)
        store.ponerEstaNoche(t, true)
        #expect(actual(store, t).esDeNoche())
        let dia = Agenda.dia(tareas: store.items(for: .today), eventos: [])
        #expect(dia.conHora.map(\.id) == ["t:\(t.id.uuidString)"])
        #expect(dia.sinHora.isEmpty)
        store.ponerEstaNoche(t, false)
        #expect(!actual(store, t).esDeNoche())
        // Sigue en Hoy: solo cambia de mitad.
        #expect(store.items(for: .today).map(\.id) == [t.id])
    }

    /// Una atrasada puesta en la noche pasa a hoy.
    @Test func unaAtrasadaVieneAHoy() {
        let store = Store(inMemory: true)
        let t = tarea(store, en: -2)
        store.ponerEstaNoche(t, true)
        #expect(actual(store, t).when == dia(0))
        #expect(actual(store, t).esDeNoche())
    }

    /// Solo vale para ese día: mañana es una atrasada más.
    @Test func mañanaYaNoEsDeNoche() {
        let store = Store(inMemory: true)
        let t = tarea(store)
        store.ponerEstaNoche(t, true)
        let mañana = dia(1).addingTimeInterval(9 * 3600)
        #expect(!actual(store, t).esDeNoche(mañana))
        #expect(Agenda.dia(tareas: [actual(store, t)], eventos: [], momento: mañana).conHora.isEmpty)
    }

    /// Llevarla a otro día o ponerle hora le quita la noche; traerla a hoy no.
    @Test func moverlaOPonerleHora() {
        let store = Store(inMemory: true)
        let a = tarea(store, "A"), b = tarea(store, "B"), c = tarea(store, "C")
        for t in [a, b, c] { store.ponerEstaNoche(t, true) }
        store.schedule(a, to: dia(1))
        store.setTime(b, to: 21 * 60)
        store.schedule(c, to: .now)
        #expect(actual(store, a).nocheDel == nil)
        #expect(actual(store, b).nocheDel == nil)
        #expect(actual(store, c).esDeNoche())
    }

    /// Va en el reloj a las ocho: detrás de lo de antes, delante de lo de las
    /// ocho en adelante.
    @Test func vaEnElRelojALasOcho() {
        let store = Store(inMemory: true)
        let antes = tarea(store, "Dentista"), aLasOcho = tarea(store, "Revisión"),
            despues = tarea(store, "Cine"), noche = tarea(store, "Leer"), sinHora = tarea(store, "Llamar")
        store.setTime(antes, to: 18 * 60 + 30)
        store.setTime(aLasOcho, to: 20 * 60)
        store.setTime(despues, to: 22 * 60)
        store.ponerEstaNoche(noche, true)
        let dia = Agenda.dia(tareas: store.items(for: .today), eventos: [])
        let titulos = dia.conHora.compactMap { fila -> String? in
            if case .tarea(let t) = fila { return t.title } else { return nil }
        }
        #expect(titulos == ["Dentista", "Leer", "Revisión", "Cine"])
        #expect(dia.sinHora.map(\.id) == [sinHora.id])
    }

    /// Lo que tiene hora no va a la noche: la hora manda.
    @Test func conHoraNo() {
        let store = Store(inMemory: true)
        let t = tarea(store)
        store.setTime(t, to: 20 * 60)
        store.ponerEstaNoche(actual(store, t), true)
        #expect(!actual(store, t).esDeNoche())
        #expect(actual(store, t).nocheDel == nil)
    }

    /// Viaja con la tarea: se guarda y se lee.
    @Test func seGuarda() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pauta-noche-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = Store(root: dir)
        let t = tarea(store)
        store.ponerEstaNoche(t, true)
        #expect(Store(root: dir).items.first { $0.id == t.id }?.esDeNoche() == true)
    }

    /// Lo tachado de la noche no cuenta en los proyectos del día.
    @Test func lasHechasDeLaNocheNoCuentanArriba() {
        let store = Store(inMemory: true)
        let t = tarea(store)
        store.ponerEstaNoche(t, true)
        store.toggleComplete(actual(store, t))
        #expect(Hoy.hechasDeDia(store.hechasHoy).isEmpty)
    }
}

/// La hora de la noche se elige en los ajustes.
@MainActor
struct HoraDeLaNocheTests {
    @Test func deFabricaLasOchoYSeGuarda() {
        let nombre = "pauta-pruebas-noche-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: nombre)!
        defer { d.removePersistentDomain(forName: nombre) }
        let ajustes = Ajustes(defaults: d)
        #expect(ajustes.horaDeLaNoche == 20 * 60)
        #expect(ajustes.estaDeFabrica)
        ajustes.horaDeLaNoche = 19 * 60
        #expect(!ajustes.estaDeFabrica)
        #expect(Ajustes(defaults: d).horaDeLaNoche == 19 * 60)
        ajustes.restaurar()
        #expect(Ajustes(defaults: d).horaDeLaNoche == 20 * 60)
    }

    /// Con la noche a las seis, va antes que lo de las seis y media.
    @Test func cambiaElSitioEnElReloj() {
        let store = Store(inMemory: true)
        let cena = store.addItem(title: "Cena", in: .today)
        store.setTime(cena, to: 18 * 60 + 30)
        let leer = store.addItem(title: "Leer", in: .today)
        store.ponerEstaNoche(leer, true)
        func orden(_ noche: Int) -> [String] {
            Agenda.dia(tareas: store.items(for: .today), eventos: [], noche: noche).conHora
                .compactMap { if case .tarea(let t) = $0 { t.title } else { nil } }
        }
        #expect(orden(20 * 60) == ["Cena", "Leer"])
        #expect(orden(18 * 60) == ["Leer", "Cena"])
    }
}

/// El widget de Próximamente: los días que vienen, con las vueltas previstas.
@MainActor
struct VistazoProximoTests {
    private let cal = Calendar.current
    private func dia(_ n: Int) -> Date {
        cal.date(byAdding: .day, value: n, to: cal.startOfDay(for: .now))!
    }

    @Test func porDiaYLoQueExisteAntes() {
        let store = Store(inMemory: true)
        let reunion = store.addItem(title: "Reunión", in: .today)
        store.setRecurrence(reunion, to: .semanal)          // prevista el día 7
        let cine = store.addItem(title: "Cine", in: .today)
        store.schedule(cine, to: dia(7))
        store.setTime(cine, to: 21 * 60)
        let dentista = store.addItem(title: "Dentista", in: .today)
        store.schedule(dentista, to: dia(2))
        store.addItem(title: "Hoy mismo", in: .today)       // no sale: es de hoy
        let v = VistazoProximo.de(store.items, limite: 9)
        #expect(v.filas.map(\.titulo) == ["Dentista", "Cine", "Reunión", "Reunión"])
        #expect(v.filas.map(\.prevista) == [false, false, true, true])
        #expect(v.total == 2)
    }

    @Test func recortaYCuentaLoQueSobra() {
        let store = Store(inMemory: true)
        let diaria = store.addItem(title: "Revisión", in: .today)
        store.setRecurrence(diaria, to: .diaria)
        let v = VistazoProximo.de(store.items, limite: 3)
        #expect(v.filas.count == 3)
        #expect(v.restantes == 11)
        #expect(v.recortado(a: 2).restantes == 12)
    }

    /// Leído de la carpeta, como lo lee el widget del teléfono: la vuelta que
    /// borraste a mano no sale.
    @Test func leeLaCarpetaYRespetaLoBorrado() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pauta-proximo-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = Store(root: dir)
        let t = store.addItem(title: "Rutina", in: .today)
        store.setRecurrence(t, to: .diaria)
        #expect(VistazoProximo.leer(en: dir, limite: 20).filas.count == 14)
        store.toggleComplete(store.items.first { $0.id == t.id }!)
        let vuelta = try #require(store.items.first { $0.spawnedFrom == t.id })
        store.delete(vuelta)
        store.toggleComplete(store.items.first { $0.id == t.id }!)   // descompletar
        #expect(VistazoProximo.leer(en: dir, limite: 20).filas.isEmpty)
    }

    @Test func soloValeElDiaQueSeHizo() throws {
        let v = VistazoProximo(dia: dia(0), total: 0, filas: [], restantes: 0)
        let archivo = FileManager.default.temporaryDirectory
            .appendingPathComponent("proximo-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: archivo) }
        VistazoProximo.publicar(v, en: archivo)
        let leido = try #require(VistazoProximo.instantanea(en: archivo))
        #expect(VistazoProximo.deHoy(leido) != nil)
        #expect(VistazoProximo.deHoy(leido, ahora: dia(1)) == nil)
    }

    @Test func etiquetaDeMañana() {
        let f = VistazoProximo.Fila(id: "x", tarea: UUID(), titulo: "X", dia: dia(1),
                                    minuto: nil, prevista: false)
        #expect(f.etiquetaDeDia() == String(localized: "mañana"))
        let g = VistazoProximo.Fila(id: "y", tarea: UUID(), titulo: "Y", dia: dia(3),
                                    minuto: nil, prevista: false)
        #expect(g.etiquetaDeDia() != String(localized: "mañana"))
    }
}
