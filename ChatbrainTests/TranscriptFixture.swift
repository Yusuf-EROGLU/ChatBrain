import Foundation
import XCTest

/// Produces a temporary JSONL file for tests.
///
/// Lines are given as dictionaries: the parser already consumes decoded JSON, so real line
/// shapes can be reproduced exactly without descending into escaping hell. Where raw-text
/// fidelity matters, `writeRaw` is used instead.
struct TranscriptFixture {
    let directory: URL

    init(name: String = UUID().uuidString) throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("chatbrain-tests", isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Writes JSONL from dictionaries.
    @discardableResult
    func write(sessionId: String = "11111111-2222-3333-4444-555555555555", lines: [[String: Any]]) throws -> URL {
        let text = try lines
            .map { try String(data: JSONSerialization.data(withJSONObject: $0), encoding: .utf8) ?? "" }
            .joined(separator: "\n")
        return try writeRaw(sessionId: sessionId, text: text + "\n")
    }

    /// Writes raw JSONL text as-is (for corrupt-line tests and copies of real data).
    @discardableResult
    func writeRaw(sessionId: String = "11111111-2222-3333-4444-555555555555", text: String) throws -> URL {
        let projectDirectory = directory.appendingPathComponent("-tmp-fixture-project", isDirectory: true)
        try FileManager.default.createDirectory(at: projectDirectory, withIntermediateDirectories: true)
        let url = projectDirectory.appendingPathComponent("\(sessionId).jsonl")
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}

// MARK: - Line builders

extension TranscriptFixture {
    /// A prompt the user typed on the keyboard (string content).
    static func typedPrompt(_ text: String, uuid: String = UUID().uuidString, timestamp: String? = nil) -> [String: Any] {
        var line: [String: Any] = [
            "type": "user",
            "uuid": uuid,
            "isSidechain": false,
            "promptSource": "typed",
            "message": ["role": "user", "content": text],
        ]
        if let timestamp { line["timestamp"] = timestamp }
        return line
    }

    /// A genuine prompt with a pasted image: the content arrives in **array** form.
    static func typedPromptWithImage(_ text: String, uuid: String = UUID().uuidString) -> [String: Any] {
        [
            "type": "user",
            "uuid": uuid,
            "isSidechain": false,
            "promptSource": "typed",
            "imagePasteIds": [1],
            "message": [
                "role": "user",
                "content": [
                    ["type": "text", "text": text],
                    ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": "iVBOR"]],
                ],
            ],
        ]
    }

    /// A tool-result line — `toolUseResult` is populated, the content is a `tool_result` block.
    static func toolResult(uuid: String = UUID().uuidString) -> [String: Any] {
        [
            "type": "user",
            "uuid": uuid,
            "isSidechain": false,
            "toolUseResult": ["stdout": "ok", "stderr": "", "interrupted": false],
            "message": [
                "role": "user",
                "content": [["type": "tool_result", "tool_use_id": "toolu_1", "content": "ok"]],
            ],
        ]
    }

    static func assistantText(_ text: String, uuid: String = UUID().uuidString, timestamp: String? = nil) -> [String: Any] {
        var line: [String: Any] = [
            "type": "assistant",
            "uuid": uuid,
            "isSidechain": false,
            "message": [
                "role": "assistant",
                "model": "claude-opus-5",
                "content": [
                    ["type": "thinking", "thinking": "internal reasoning, noise"],
                    ["type": "text", "text": text],
                ],
            ],
        ]
        if let timestamp { line["timestamp"] = timestamp }
        return line
    }

    static func metadata(_ type: String, key: String, value: String) -> [String: Any] {
        ["type": type, key: value]
    }
}
