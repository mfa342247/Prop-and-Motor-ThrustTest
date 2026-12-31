import Testing
@testable import ThrustBenchCore

@Test func modelsExist() {
    let unit = ThrustUnit.newtons
    #expect(unit.symbol == "N")
}
