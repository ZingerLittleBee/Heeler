import Foundation
import HeelerCore

package enum PiModelSwitch {
    private static let folderUnderHome = ".heeler/pi-models"
    private static let maximumStateBytes = 4 * 1024 * 1024

    package struct Model: Equatable, Hashable, Sendable {
        package let provider: String
        package let id: String
        package let name: String

        package var key: String { "\(provider)/\(id)" }
    }

    package struct State: Equatable, Sendable {
        package var models: [Model]
        package var current: Model?
        package var thinking: String?
        package var levels: [String]
        package var canSetThinking: Bool
    }

    package enum Outcome: Equatable, Sendable {
        case delivered
        case busy
        case absent
        case refused(code: String, reason: String?)
        case unknown
    }

    package enum Read: Equatable, Sendable {
        case ready(State)
        case absent
        case unknown
    }

    package struct Request: Equatable, Sendable {
        package var model: Model?
        package var thinking: String?

        package init(model: Model? = nil, thinking: String? = nil) {
            self.model = model
            self.thinking = thinking
        }

        package var json: Data {
            var object: [String: Any] = [:]
            if let model {
                object["provider"] = model.provider
                object["modelId"] = model.id
            }
            if let thinking { object["thinking"] = thinking }
            return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        }
    }

    private static func quoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    package static func readScript(sessionID: String) -> Data {
        Data("""
            d="${HEELER_PI_MODELS_DIR:-$HOME/.heeler/pi-models}"
            s=\(quoted(PiQuestionAnswer.stem(for: sessionID)))
            if [ -e "$d/$s.json" ]; then echo HEELER_PIM_STATE; cat "$d/$s.json"; echo; else echo HEELER_PIM_ABSENT; fi

            """.utf8)
    }

    package static func switchScript(sessionID: String, request: Request) -> Data {
        let json = String(decoding: request.json, as: UTF8.self)
        return Data("""
            d="${HEELER_PI_MODELS_DIR:-$HOME/.heeler/pi-models}"
            s=\(quoted(PiQuestionAnswer.stem(for: sessionID)))
            [ -e "$d/$s.json" ] || { echo HEELER_PIM_ABSENT; exit 0; }
            rm -f "$d/$s.result.json"
            printf '%s' \(quoted(json)) > "$d/$s.tmp" && mv "$d/$s.tmp" "$d/$s.switch.json" || { echo HEELER_PIM_ABSENT; exit 0; }
            i=0
            while [ "$i" -lt 80 ]; do
              if [ -e "$d/$s.result.json" ]; then echo HEELER_PIM_RESULT; cat "$d/$s.result.json"; echo; exit 0; fi
              sleep 0.1
              i=$((i + 1))
            done
            echo HEELER_PIM_PENDING

            """.utf8)
    }

    package static func read(sessionID: String, over services: any HostServices) async throws -> Read {
        let home = try await services.hostHomeDirectory()
        let path = RemoteFilePath.join(home, folderUnderHome, "\(PiQuestionAnswer.stem(for: sessionID)).json")
        let slice = try await services.readHostFileRange(
            RemoteFileRange(path: path, offset: 0, maxBytes: maximumStateBytes))
        guard slice.length != nil else { return .absent }
        return read(state: slice.data)
    }

    package static func handOff(
        sessionID: String, request: Request, over services: any HostServices
    ) async throws -> Outcome {
        let stem = PiQuestionAnswer.stem(for: sessionID)
        let handedOff = try await services.handOffFile(
            HostFileHandoff(
                folderUnderHome: folderUnderHome, marker: "\(stem).json", request: "\(stem).switch.json",
                result: "\(stem).result.json", contents: request.json, patience: .seconds(8)))
        return switch handedOff {
        case .absent: .absent
        case .answered(let result): outcome(result: result)
        case .pending: .unknown
        }
    }

    package static func read(stdout: String) -> Read {
        let lines = stdout.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        if lines.contains("HEELER_PIM_ABSENT") { return .absent }
        guard let marker = lines.firstIndex(of: "HEELER_PIM_STATE"), lines.indices.contains(marker + 1)
        else { return .unknown }
        return read(state: Data(lines[marker + 1].utf8))
    }

    private static func read(state: Data) -> Read {
        guard let object = try? JSONSerialization.jsonObject(with: state) as? [String: Any] else { return .unknown }
        func model(_ value: Any?) -> Model? {
            guard let entry = value as? [String: Any], let provider = entry["provider"] as? String,
                let id = entry["id"] as? String, !provider.isEmpty, !id.isEmpty
            else { return nil }
            return Model(provider: provider, id: id, name: (entry["name"] as? String) ?? id)
        }
        var seen = Set<String>()
        let models = ((object["models"] as? [Any]) ?? []).compactMap(model).filter { seen.insert($0.key).inserted }
        let current = model(object["current"]).map { found in models.first { $0.key == found.key } ?? found }
        return .ready(
            State(
                models: models, current: current, thinking: object["thinking"] as? String,
                levels: ((object["levels"] as? [Any]) ?? []).compactMap { $0 as? String },
                canSetThinking: object["canSetThinking"] as? Bool ?? false))
    }

    package static func outcome(stdout: String) -> Outcome {
        let lines = stdout.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        if lines.contains("HEELER_PIM_ABSENT") { return .absent }
        guard let marker = lines.firstIndex(of: "HEELER_PIM_RESULT"), lines.indices.contains(marker + 1)
        else { return .unknown }
        return outcome(result: Data(lines[marker + 1].utf8))
    }

    private static func outcome(result: Data) -> Outcome {
        guard let object = try? JSONSerialization.jsonObject(with: result) as? [String: Any] else { return .unknown }
        if object["ok"] as? Bool == true { return .delivered }
        let code = object["code"] as? String ?? "refused"
        if code == "busy" { return .busy }
        return .refused(code: code, reason: object["reason"] as? String)
    }
}
