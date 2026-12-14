import XCTest
@testable import VMCore

final class CommandsTests: XCTestCase {
    func testLauncherSurfacesImmediateFailure() async throws {
        do {
            try await SystemCommands().launch(Command(executable: "/usr/bin/false"))
            XCTFail("An immediately failing process should not be reported as launched")
        } catch let error as ManagerError {
            XCTAssertTrue(error.localizedDescription.contains("退出码 1"))
        }
    }
}
