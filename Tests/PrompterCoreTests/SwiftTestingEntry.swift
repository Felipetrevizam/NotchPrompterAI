#if canImport(Testing)
import Testing

/// Executa os casos de CoreCases.swift no `swift test`.
@Test("Núcleo do teleprompter", arguments: CoreCases.all.map(\.name))
func coreCase(_ name: String) throws {
    let testCase = try #require(CoreCases.all.first { $0.name == name })
    try testCase.run()
}
#endif
