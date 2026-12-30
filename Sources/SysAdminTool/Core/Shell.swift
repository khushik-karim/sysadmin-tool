import Foundation
import Combine

/// Однократный запуск системной утилиты с ожиданием результата.
enum Shell {
    struct Result {
        let output: String
        let status: Int32
    }

    /// timeout — через сколько секунд принудительно завершить утилиту (nil — ждать сколько угодно).
    static func run(_ path: String, _ args: [String], timeout: Double? = nil) async -> Result {
        #if os(iOS) || NATIVE_TOOLS
        // На iPhone команд нет: их заменяет NativeTools.
        final class Buffer: @unchecked Sendable { var text = "" }
        return await withCheckedContinuation { cont in
            let b = Buffer()
            let t = NativeTools.start(path, args, emit: { b.text += $0 }, done: { cont.resume(returning: Result(output: b.text, status: $0)) })
            if let timeout { DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { t.stop() } }
        }
        #else
        return await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: path)
                process.arguments = args
                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = pipe
                process.standardInput = FileHandle.nullDevice
                do {
                    try process.run()
                } catch {
                    cont.resume(returning: Result(output: "Ошибка запуска \(path): \(error.localizedDescription)", status: -1))
                    return
                }
                if let timeout {
                    DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                        if process.isRunning { process.terminate() }
                    }
                }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                cont.resume(returning: Result(output: String(decoding: data, as: UTF8.self),
                                              status: process.terminationStatus))
            }
        }
        #endif
    }
}

/// Потоковый запуск утилиты (ping, traceroute, whois): вывод приходит построчно.
@MainActor
final class CommandRunner: ObservableObject {
    @Published var output = ""
    @Published private(set) var isRunning = false

    var onLine: ((String) -> Void)?
    var onFinish: (() -> Void)?

    #if os(iOS) || NATIVE_TOOLS
    private var native: NativeTools?
    #else
    private var process: Process?
    #endif
    private var partial = ""
    private var launch = 0
    private let maxOutput = 400_000

    func run(_ path: String, _ args: [String], header: String? = nil) {
        stop()
        output = header.map { $0 + "\n" } ?? ""
        partial = ""

        #if os(iOS) || NATIVE_TOOLS
        // Номер запуска: вывод остановленной команды не должен попасть в новую.
        launch += 1
        let current = launch
        isRunning = true
        native = NativeTools.start(path, args, emit: { [weak self] text in
            DispatchQueue.main.async { MainActor.assumeIsolated { if self?.launch == current { self?.append(text) } } }
        }, done: { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { if self?.launch == current { self?.finish() } } }
        })
        #else
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.finish() }
                }
            } else {
                let chunk = String(decoding: data, as: UTF8.self)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.append(chunk) }
                }
            }
        }

        do {
            try process.run()
            self.process = process
            isRunning = true
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            output += "Ошибка запуска: \(error.localizedDescription)\n"
        }
        #endif
    }

    func stop() {
        #if os(iOS) || NATIVE_TOOLS
        native?.stop()
        #else
        if let p = process, p.isRunning {
            p.interrupt()          // SIGINT — ping успеет напечатать статистику
            let ref = p
            DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) {
                if ref.isRunning { ref.terminate() }
            }
        }
        #endif
    }

    func clear() { output = "" }

    private func append(_ chunk: String) {
        output += chunk
        if output.count > maxOutput {
            output = String(output.suffix(maxOutput / 2))
        }
        partial += chunk
        while let idx = partial.firstIndex(of: "\n") {
            let line = String(partial[..<idx])
            partial = String(partial[partial.index(after: idx)...])
            onLine?(line)
        }
    }

    private func finish() {
        if !partial.isEmpty {
            onLine?(partial)
            partial = ""
        }
        #if os(iOS) || NATIVE_TOOLS
        native = nil
        #else
        process = nil
        #endif
        isRunning = false
        onFinish?()
    }
}

/// Базовый класс моделей, пробрасывающий изменения вложенного CommandRunner.
@MainActor
class RunnerModel: ObservableObject {
    let runner = CommandRunner()
    private var bag: AnyCancellable?

    init() {
        bag = runner.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }
}

enum Validator {
    /// Хост/IP/домен: без пробелов и не начинается с «-» (защита от передачи опций в утилиты).
    static func host(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: s), let h = url.host, s.contains("://") { s = h }
        guard !s.isEmpty, !s.hasPrefix("-"), s.count < 256 else { return nil }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-:_%[]"))
        guard s.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        return s.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
    }

    static func isIPv4(_ s: String) -> Bool {
        var addr = in_addr()
        return inet_pton(AF_INET, s, &addr) == 1
    }

    static func isIPv6(_ s: String) -> Bool {
        var addr = in6_addr()
        return inet_pton(AF_INET6, s, &addr) == 1
    }
}

extension Array where Element == CChar {
    var asString: String {
        String(decoding: prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}
