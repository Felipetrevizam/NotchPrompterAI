// Runner mínimo dos testes do núcleo, para máquinas sem SwiftPM/XCTest funcionando.
import Foundation

var failures = 0
for testCase in CoreCases.all {
    do {
        try testCase.run()
        print("✓ \(testCase.name)")
    } catch {
        failures += 1
        print("✗ \(testCase.name): \(error)")
    }
}
print(failures == 0 ? "\nTodos os \(CoreCases.all.count) testes passaram." : "\n\(failures) teste(s) falharam.")
exit(failures == 0 ? 0 : 1)
