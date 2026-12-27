import XCTest

final class Driver: XCTestCase {
    func testDrive() throws {
        continueAfterFailure = true
        let environment = ProcessInfo.processInfo.environment
        guard let directory = environment["DRIVER_DIR"], !directory.isEmpty else {
            XCTFail("DRIVER_DIR is not set")
            return
        }
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let app = XCUIApplication(bundleIdentifier: environment["DRIVER_APP"] ?? "dev.bybee.heeler")

        func path(_ name: String) -> String { directory + "/" + name }

        func write(_ name: String, _ text: String) {
            try? text.write(toFile: path(name), atomically: true, encoding: .utf8)
        }

        func append(_ name: String, _ text: String) {
            guard let handle = FileHandle(forWritingAtPath: path(name)) else { return write(name, text) }
            handle.seekToEndOfFile()
            handle.write(Data(text.utf8))
            handle.closeFile()
        }

        func coordinate(_ command: String, _ x: Double, _ y: Double) -> XCUICoordinate {
            switch command {
            case "atap":
                return app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y))
            case "wtap", "wdrag":
                let window = app.windows.firstMatch
                let size = window.frame.size
                return window.coordinate(withNormalizedOffset: CGVector(dx: x / size.width, dy: y / size.height))
            default:
                return springboard.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y))
            }
        }

        func touch(_ kind: String, _ x: Double, _ y: Double, lastingAtMost: Double? = nil, _ perform: () -> Void) {
            var start = Date().timeIntervalSince1970
            perform()
            let end = Date().timeIntervalSince1970
            if let lastingAtMost { start = max(start, end - lastingAtMost) }
            append("taps.log", kind + String(format: " %.1f %.1f %.3f %.3f\n", x, y, start, end))
        }

        func poll(_ seconds: Double, until done: () -> Bool) -> Bool {
            let deadline = Date().addingTimeInterval(seconds)
            while !done() {
                if Date() >= deadline { return false }
                usleep(50_000)
            }
            return true
        }

        func named(_ name: String) -> XCUIElement {
            app.descendants(matching: .any).matching(
                NSPredicate(format: "label == %@ OR identifier == %@", name, name)
            ).firstMatch
        }

        func run(_ line: String) -> String? {
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            guard let command = parts.first else { return nil }
            let argument = parts.count > 1 ? parts[1] : ""
            let tokens = argument.split(separator: " ").map(String.init)
            let numbers = tokens.compactMap { Double($0) }
            switch command {
            case "tap", "atap", "wtap":
                guard numbers.count >= 2 else { return "needs x y" }
                touch("tap", numbers[0], numbers[1]) { coordinate(command, numbers[0], numbers[1]).tap() }
            case "press":
                guard numbers.count >= 3 else { return "needs x y seconds" }
                touch("press", numbers[0], numbers[1]) {
                    coordinate(command, numbers[0], numbers[1]).press(forDuration: numbers[2])
                }
            case "drag", "wdrag":
                guard numbers.count >= 6 else { return "needs x1 y1 x2 y2 hold velocity" }
                coordinate(command, numbers[0], numbers[1]).press(
                    forDuration: numbers[4], thenDragTo: coordinate(command, numbers[2], numbers[3]),
                    withVelocity: XCUIGestureVelocity(CGFloat(numbers[5])),
                    thenHoldForDuration: numbers.count > 6 ? numbers[6] : 0)
            case "type":
                app.typeText(argument)
            case "typefile":
                guard let text = try? String(contentsOfFile: argument, encoding: .utf8) else {
                    return "cannot read the file"
                }
                app.typeText(text.trimmingCharacters(in: .whitespacesAndNewlines))
            case "tapb", "tapt":
                let element =
                    command == "tapb"
                    ? app.buttons[argument].firstMatch
                    : app.descendants(matching: .any).matching(
                        NSPredicate(format: "label == %@ OR identifier == %@", argument, argument)
                    ).firstMatch
                guard element.exists || element.waitForExistence(timeout: 5) else { return "no element" }
                let frame = element.frame
                touch("tap", Double(frame.midX), Double(frame.midY), lastingAtMost: 0.45) { element.tap() }
            case "waittap":
                guard tokens.count >= 3, let x = Double(tokens[tokens.count - 2]), let y = Double(tokens[tokens.count - 1])
                else { return "needs label x y" }
                let button = app.buttons[tokens.dropLast(2).joined(separator: " ")].firstMatch
                let deadline = Date().addingTimeInterval(15)
                while Date() < deadline {
                    if button.exists && button.isEnabled {
                        touch("tap", x, y) { coordinate("tap", x, y).tap() }
                        return nil
                    }
                    usleep(30_000)
                }
                return "never enabled"
            case "wait", "gone":
                guard tokens.count >= 2, let seconds = Double(tokens[0]) else { return "needs seconds label" }
                let element = named(tokens.dropFirst().joined(separator: " "))
                let expected = command == "wait"
                if !poll(seconds, until: { element.exists == expected }) {
                    return expected ? "never appeared" : "still there"
                }
            case "dump":
                write("dump.txt", app.debugDescription)
            case "home":
                XCUIDevice.shared.press(.home)
            case "lock":
                XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton"))
            case "land":
                XCUIDevice.shared.orientation = .landscapeLeft
            case "port":
                XCUIDevice.shared.orientation = .portrait
            case "activate":
                app.activate()
            case "sleep":
                guard let seconds = numbers.first else { return "needs seconds" }
                usleep(UInt32(seconds * 1_000_000))
            default:
                return "unknown command"
            }
            return nil
        }

        if environment["DRIVER_ACTIVATE"] != "0" { app.activate() }
        write("ready", "")
        var last = ""
        while true {
            guard let text = try? String(contentsOfFile: path("cmd"), encoding: .utf8), text != last,
                text.hasSuffix("\n")
            else {
                usleep(20_000)
                continue
            }
            last = text
            let lines = text.split(separator: "\n").map(String.init)
            guard let sequence = lines.first else { continue }
            var failures: [String] = []
            for line in lines.dropFirst() {
                if line == "quit" {
                    write("ack", sequence + "\nquit\n")
                    return
                }
                if let failure = run(line) { failures.append(line + ": " + failure) }
            }
            write("ack", ([sequence] + failures).joined(separator: "\n") + "\n")
        }
    }
}
