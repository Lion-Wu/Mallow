//
//  JavaScriptRuntime.swift
//  Mallow
//
//  Created by Codex on 2026.06.24.
//

import Foundation
#if canImport(WebKit)
@preconcurrency import WebKit
#endif

protocol JavaScriptRuntimeToolServing: Sendable {
    func run(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload
}

struct SandboxedJavaScriptRuntimeTool: JavaScriptRuntimeToolServing {
    func run(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload {
        let code = try arguments.requiredString("code")
        let input = try arguments.jsonObject("input") ?? [:]
        let result = try await JavaScriptRuntime.evaluate(code: code, input: input)
        var payload: [String: JSONValue] = [
            "result_type": .string(result.resultType),
            "output": .string(result.output),
            "truncated": .bool(result.truncated)
        ]
        if let value = result.value {
            payload["result"] = value
        }
        if let resultDisplay = result.resultDisplay {
            payload["result_display"] = .string(resultDisplay)
        }
        let presentation = try Self.presentation(for: result, arguments: arguments)
        return ChatToolExecutionPayload(
            payload: payload,
            summary: NSLocalizedString("TOOLS_JAVASCRIPT_EVALUATED", value: "JavaScript code was evaluated.", comment: "Tool summary"),
            presentation: presentation
        )
    }

    private static func presentation(for result: JavaScriptExecutionResult, arguments: ChatToolArgumentReader) throws -> ChatToolPresentation? {
        guard let display = arguments.string("display") else { return nil }
        let invalid = ChatToolError.invalidArguments("Display requires 1–50 complete, uniform rows of scalar data matching the selected format.")
        guard !result.truncated, case let .array(rows)? = result.value, (1...50).contains(rows.count),
              case let .object(first) = rows.first, (1...8).contains(first.count) else { throw invalid }
        var labels = Set<String>()
        let items = try rows.enumerated().map { index, row -> ChatToolPresentationItem in
            guard case let .object(fields) = row, fields.keys == first.keys else { throw invalid }
            if display == "bar" {
                guard case let .string(label)? = fields["label"], !label.isEmpty, labels.insert(label).inserted,
                      case let .number(value)? = fields["value"], value.isFinite, fields.count == 2 else { throw invalid }
                return ChatToolPresentationItem(id: String(index), title: label, subtitle: String(value), metadata: [:])
            }
            let cells = try fields.mapValues { value -> String in
                switch value {
                case let .string(text): return text
                case .array, .object: throw invalid
                default: return value.prettyPrintedJSONString
                }
            }
            return ChatToolPresentationItem(id: String(index), title: String(index + 1), metadata: cells)
        }
        return ChatToolPresentation(title: arguments.string("title") ?? String(localized: "TOOLS_RESULT_DATA", defaultValue: "Result Data"),
                                    items: items, kind: display == "bar" ? .barChart : .table)
    }
}

struct JavaScriptExecutionResult: Sendable {
    let value: JSONValue?
    let resultType: String
    let resultDisplay: String?
    let output: String
    let truncated: Bool
}

private struct JavaScriptConsoleSnapshot: Decodable, Sendable {
    let output: String
    let truncated: Bool
}

enum JavaScriptRuntime {
    static let executionTimeoutSeconds: TimeInterval = 60

    private static let maximumCodeCharacters = 256_000
    private static let maximumInputBytes = 4_000_000

    static func evaluate(
        code: String,
        input: [String: Any],
        timeoutSeconds: TimeInterval = executionTimeoutSeconds
    ) async throws -> JavaScriptExecutionResult {
        guard !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw invalidScript("JavaScript code must not be empty.")
        }
        guard code.count <= maximumCodeCharacters else {
            throw invalidScript("JavaScript code must not exceed \(maximumCodeCharacters) characters.")
        }
        guard timeoutSeconds.isFinite, timeoutSeconds > 0 else {
            throw ChatToolError.failed("JavaScript execution timed out.")
        }

        let inputJSON = try normalizedInputJSON(input)

        #if canImport(WebKit)
        let session = await JavaScriptWebSession()
        return try await session.execute(code: code, inputJSON: inputJSON, timeoutSeconds: timeoutSeconds)
        #else
        throw ChatToolError.unsupported("JavaScript execution is not available on this platform.")
        #endif
    }

    private static func normalizedInputJSON(_ input: [String: Any]) throws -> String {
        guard JSONSerialization.isValidJSONObject(input),
              let data = try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys]),
              data.count <= maximumInputBytes,
              let json = String(data: data, encoding: .utf8) else {
            throw invalidScript("JavaScript input must be a JSON object no larger than \(maximumInputBytes) bytes.")
        }
        return json
    }

    fileprivate static func executionResult(
        rawResult: Any?,
        console: JavaScriptConsoleSnapshot,
        resultIsUnbridgeable: Bool = false
    ) -> JavaScriptExecutionResult {
        func make(
            _ value: JSONValue? = nil,
            type: String,
            display: String? = nil,
            truncated: Bool = false
        ) -> JavaScriptExecutionResult {
            JavaScriptExecutionResult(
                value: value,
                resultType: type,
                resultDisplay: display,
                output: console.output,
                truncated: truncated || console.truncated
            )
        }

        if resultIsUnbridgeable {
            return make(type: "unavailable")
        }
        guard let rawResult,
              !String(describing: type(of: rawResult)).localizedCaseInsensitiveContains("undefined") else {
            return make(type: "undefined")
        }
        if let number = rawResult as? NSNumber,
           CFGetTypeID(number) != CFBooleanGetTypeID(),
           !number.doubleValue.isFinite {
            return make(type: "number", display: String(describing: number))
        }
        var snapshot = JavaScriptResultSnapshot()
        do {
            let value = try snapshot.capture(rawResult) ?? .null
            return make(value, type: value.jsonTypeName, truncated: snapshot.truncated)
        } catch {
            return make(type: "unavailable", display: String(describing: rawResult))
        }
    }
}

private extension JSONValue {
    var jsonTypeName: String {
        switch self {
        case .number: return "number"
        case .bool: return "boolean"
        case .string: return "string"
        case .array: return "array"
        case .object: return "object"
        case .null: return "null"
        }
    }
}

private struct JavaScriptResultSnapshot {
    private var remainingNodes = 4_000
    private var remainingStringUnits = 64_000
    private(set) var truncated = false

    mutating func capture(_ value: Any, depth: Int = 0) throws -> JSONValue? {
        guard remainingNodes > 0 else {
            truncated = true
            return nil
        }
        remainingNodes -= 1

        if value is NSNull {
            return .null
        }
        if let value = value as? NSNumber {
            if CFGetTypeID(value) == CFBooleanGetTypeID() {
                return .bool(value.boolValue)
            }
            let number = value.doubleValue
            guard number.isFinite else {
                throw invalidScript("The JavaScript result contains a non-finite number.")
            }
            return .number(number)
        }
        if let value = value as? String {
            return .string(captureString(value))
        }
        if let values = value as? [Any] {
            guard depth < 32 else {
                truncated = true
                return .null
            }
            if values.count > 200 { truncated = true }
            var output: [JSONValue] = []
            output.reserveCapacity(min(values.count, 200))
            for value in values.prefix(200) {
                guard let captured = try capture(value, depth: depth + 1) else { break }
                output.append(captured)
            }
            return .array(output)
        }
        if let values = value as? [String: Any] {
            guard depth < 32 else {
                truncated = true
                return .null
            }
            let keys = values.keys.sorted()
            if keys.count > 200 { truncated = true }
            var output: [String: JSONValue] = [:]
            output.reserveCapacity(min(keys.count, 200))
            for key in keys.prefix(200) {
                let keyLength = key.utf16.count
                guard keyLength <= remainingStringUnits else {
                    truncated = true
                    break
                }
                remainingStringUnits -= keyLength
                guard let rawValue = values[key],
                      let captured = try capture(rawValue, depth: depth + 1) else { break }
                output[key] = captured
            }
            return .object(output)
        }
        if let value = value as? Date {
            return .string(captureString(ChatToolTimeFormatter.utcISO8601String(from: value)))
        }
        throw invalidScript("The JavaScript result contains an unsupported value.")
    }

    private mutating func captureString(_ value: String) -> String {
        let maximumUnits = min(4_000, remainingStringUnits)
        var usedUnits = 0
        var endIndex = value.unicodeScalars.startIndex
        while endIndex < value.unicodeScalars.endIndex {
            let scalar = value.unicodeScalars[endIndex]
            let scalarUnits = scalar.value > 0xFFFF ? 2 : 1
            guard usedUnits + scalarUnits <= maximumUnits else { break }
            usedUnits += scalarUnits
            endIndex = value.unicodeScalars.index(after: endIndex)
        }
        remainingStringUnits -= usedUnits
        if endIndex < value.unicodeScalars.endIndex {
            truncated = true
        }
        return String(value.unicodeScalars[..<endIndex])
    }
}

#if canImport(WebKit)
@MainActor
private final class JavaScriptWebSession: NSObject, WKNavigationDelegate {
    private let contentWorld = WKContentWorld.world(name: "MallowJavaScriptRuntime")
    private var webView: WKWebView?
    private var continuation: CheckedContinuation<JavaScriptExecutionResult, Error>?
    private var timeoutTask: Task<Void, Never>?
    private var evaluationTask: Task<Void, Never>?
    private var setupScript = ""
    private var userCode = ""
    private var didStartEvaluation = false

    func execute(
        code: String,
        inputJSON: String,
        timeoutSeconds: TimeInterval
    ) async throws -> JavaScriptExecutionResult {
        setupScript = try Self.setupScript(inputJSON: inputJSON)
        // A lexical block lets local declarations shadow locked WebKit and helper
        // globals without changing the script's final expression into a return.
        userCode = "\"use strict\";{\(code)\n}"

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                startWebView()
                timeoutTask = Task { @MainActor [weak self] in
                    let nanoseconds = UInt64(min(timeoutSeconds, 86_400) * 1_000_000_000)
                    try? await Task.sleep(nanoseconds: nanoseconds)
                    guard !Task.isCancelled else { return }
                    self?.finish(.failure(ChatToolError.failed(
                        String(format: "JavaScript execution timed out after %.0f seconds.", timeoutSeconds)
                    )))
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.finish(.failure(CancellationError()))
            }
        }
    }

    private func startWebView() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = self
        self.webView = webView
        webView.loadHTMLString(Self.sandboxDocument, baseURL: nil)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !didStartEvaluation else { return }
        didStartEvaluation = true
        evaluationTask = Task { @MainActor [weak self, weak webView] in
            guard let self, let webView else { return }
            await self.runEvaluation(in: webView)
        }
    }

    private func runEvaluation(in webView: WKWebView) async {
        do {
            _ = try await webView.evaluateJavaScript(setupScript, in: nil, contentWorld: contentWorld)
        } catch {
            guard !Task.isCancelled else { return }
            let console = try? await readConsoleSnapshot(in: webView)
            finish(.failure(Self.scriptError(from: error, console: console)))
            return
        }

        let rawResult: Any?
        var resultIsUnbridgeable = false
        do {
            rawResult = try await webView.evaluateJavaScript(userCode, in: nil, contentWorld: contentWorld)
        } catch {
            guard !Task.isCancelled else { return }
            if Self.isUnsupportedResultError(error) {
                rawResult = nil
                resultIsUnbridgeable = true
            } else {
                let console = try? await readConsoleSnapshot(in: webView)
                finish(.failure(Self.scriptError(from: error, console: console)))
                return
            }
        }

        do {
            let snapshot = try await readConsoleSnapshot(in: webView)
            guard !Task.isCancelled else { return }
            finish(.success(JavaScriptRuntime.executionResult(
                rawResult: rawResult,
                console: snapshot,
                resultIsUnbridgeable: resultIsUnbridgeable
            )))
        } catch {
            guard !Task.isCancelled else { return }
            finish(.failure(error))
        }
    }

    private func readConsoleSnapshot(in webView: WKWebView) async throws -> JavaScriptConsoleSnapshot {
        guard let value = try await webView.evaluateJavaScript(Self.consoleSnapshotScript, in: nil, contentWorld: contentWorld) as? String,
              let data = value.data(using: .utf8) else {
            throw ChatToolError.failed("The JavaScript console output could not be decoded.")
        }
        return try JSONDecoder().decode(JavaScriptConsoleSnapshot.self, from: data)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(.failure(ChatToolError.failed(error.localizedDescription)))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(.failure(ChatToolError.failed(error.localizedDescription)))
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finish(.failure(ChatToolError.failed("The isolated JavaScript process terminated.")))
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        let url = navigationAction.request.url
        decisionHandler(url == nil || url?.scheme == "about" ? .allow : .cancel)
    }

    private func finish(_ result: Result<JavaScriptExecutionResult, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        timeoutTask?.cancel()
        timeoutTask = nil
        evaluationTask?.cancel()
        evaluationTask = nil
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView = nil
        continuation.resume(with: result)
    }

    private static func isUnsupportedResultError(_ error: Error) -> Bool {
        let nsError = error as NSError
        return nsError.domain == WKError.errorDomain
            && nsError.code == WKError.javaScriptResultTypeIsUnsupported.rawValue
    }

    private static func scriptError(from error: Error, console: JavaScriptConsoleSnapshot?) -> ChatToolError {
        let nsError = error as NSError
        guard nsError.domain == WKError.errorDomain,
              nsError.code == WKError.javaScriptExceptionOccurred.rawValue else {
            return .failed(nsError.localizedDescription)
        }

        let rawMessage = nsError.userInfo["WKJavaScriptExceptionMessage"] as? String
        let line = (nsError.userInfo["WKJavaScriptExceptionLineNumber"] as? NSNumber)?.intValue
        let column = (nsError.userInfo["WKJavaScriptExceptionColumnNumber"] as? NSNumber)?.intValue
        let source = nsError.userInfo["WKJavaScriptExceptionSourceURL"]
            .map { String(describing: $0) }
            .flatMap { $0 == "about:blank" ? nil : $0 }

        var details = [rawMessage ?? nsError.localizedDescription]
        if let line, let column {
            details.append("Line \(line), column \(column)")
        } else if let line {
            details.append("Line \(line)")
        }
        if let source, !source.isEmpty {
            details.append("Source: \(source)")
        }
        if let console, !console.output.isEmpty {
            details.append("Console output before the exception:\n\(console.output)")
        }
        return invalidScript(details.joined(separator: "\n"))
    }

    private static let sandboxDocument = """
    <!doctype html>
    <html>
    <head>
      <meta charset="utf-8">
      <meta http-equiv="Content-Security-Policy" content="default-src 'none'; connect-src 'none'; img-src 'none'; media-src 'none'; font-src 'none'; style-src 'none'; object-src 'none'; frame-src 'none'; child-src 'none'; worker-src 'none'; manifest-src 'none'; base-uri 'none'; form-action 'none'">
    </head>
    <body></body>
    </html>
    """

    private static let consoleSnapshotScript = "this.__mallowJavaScriptConsoleSnapshot__()"

    private static func setupScript(inputJSON: String) throws -> String {
        let encodedInputData = try JSONEncoder().encode(inputJSON)
        guard let encodedInput = String(data: encodedInputData, encoding: .utf8) else {
            throw ChatToolError.failed("The JavaScript input could not be encoded.")
        }
        return #"""
    {
    const input = JSON.parse(\#(encodedInput));
    const __mallowNativeJSONStringify = JSON.stringify.bind(JSON);
    const __mallowNativeString = String;
    const __mallowConsoleLines = [];
    let __mallowConsoleUnits = 0;
    let __mallowConsoleTruncated = false;
    const __mallowTruncateConsoleLine = (line, maximumUnits) => {
      let end = Math.min(line.length, maximumUnits);
      if (end > 0 && end < line.length) {
        const previousUnit = line.charCodeAt(end - 1);
        const nextUnit = line.charCodeAt(end);
        const splitsSurrogatePair = previousUnit >= 0xD800 && previousUnit <= 0xDBFF
          && nextUnit >= 0xDC00 && nextUnit <= 0xDFFF;
        if (splitsSurrogatePair) end -= 1;
      }
      return line.slice(0, end);
    };
    const __mallowFormatConsoleValue = value => {
      if (typeof value === "string") return value;
      if (typeof value === "undefined") return "undefined";
      if (typeof value === "function") return `[Function${value.name ? `: ${value.name}` : ""}]`;
      if (typeof value === "symbol" || typeof value === "bigint") return __mallowNativeString(value);
      if (value instanceof Error) return `${value.name}: ${value.message}`;
      const seen = new WeakSet();
      try {
        const encoded = __mallowNativeJSONStringify(value, (_, nested) => {
          if (typeof nested === "bigint" || typeof nested === "symbol") return __mallowNativeString(nested);
          if (typeof nested === "function") return `[Function${nested.name ? `: ${nested.name}` : ""}]`;
          if (typeof nested === "undefined") return "undefined";
          if (nested !== null && typeof nested === "object") {
            if (seen.has(nested)) return "[Circular]";
            seen.add(nested);
          }
          return nested;
        });
        return encoded === undefined ? __mallowNativeString(value) : encoded;
      } catch (_) {
        try {
          return __mallowNativeString(value);
        } catch (_) {
          return "[Unprintable]";
        }
      }
    };
    const __mallowWriteConsole = (level, values) => {
      if (__mallowConsoleLines.length >= 200 || __mallowConsoleUnits >= 64000) {
        __mallowConsoleTruncated = true;
        return;
      }
      const prefix = level === "log" ? "" : `[${level}] `;
      const line = prefix + values.map(__mallowFormatConsoleValue).join(" ");
      const available = Math.min(4000, 64000 - __mallowConsoleUnits);
      const visible = __mallowTruncateConsoleLine(line, available);
      __mallowConsoleLines.push(visible);
      __mallowConsoleUnits += visible.length;
      if (visible.length < line.length) __mallowConsoleTruncated = true;
    };
    const __mallowConsole = Object.freeze({
      log: (...values) => __mallowWriteConsole("log", values),
      info: (...values) => __mallowWriteConsole("info", values),
      warn: (...values) => __mallowWriteConsole("warn", values),
      error: (...values) => __mallowWriteConsole("error", values)
    });
    const __mallowDefineLocked = (name, value) =>
      Object.defineProperty(this, name, { value, writable: false, configurable: false });
    __mallowDefineLocked("console", __mallowConsole);
    __mallowDefineLocked("print", (...values) => __mallowWriteConsole("log", values));
    __mallowDefineLocked("__mallowJavaScriptConsoleSnapshot__", () => __mallowNativeJSONStringify({
      output: __mallowConsoleLines.join("\n"),
      truncated: __mallowConsoleTruncated
    }));
    const numbers = (values, name) => {
      if (!Array.isArray(values) || values.some(value => typeof value !== "number" || !Number.isFinite(value))) {
        throw new TypeError(`${name} requires an array of finite numbers.`);
      }
      return values;
    };
    const finite = (value, name) => {
      if (typeof value !== "number" || !Number.isFinite(value)) {
        throw new RangeError(`${name} produced a non-finite number.`);
      }
      return value;
    };
    const sum = values => finite(numbers(values, "sum").reduce((total, value) => total + value, 0), "sum");
    const product = values => finite(numbers(values, "product").reduce((total, value) => total * value, 1), "product");
    const mean = values => {
      const checked = numbers(values, "mean");
      if (checked.length === 0) throw new RangeError("mean requires a nonempty array.");
      return finite(sum(checked) / checked.length, "mean");
    };
    const median = values => {
      const checked = [...numbers(values, "median")].sort((left, right) => left - right);
      if (checked.length === 0) throw new RangeError("median requires a nonempty array.");
      const middle = Math.floor(checked.length / 2);
      if (checked.length % 2 !== 0) return checked[middle];
      const lower = checked[middle - 1];
      const upper = checked[middle];
      return finite(Math.sign(lower) === Math.sign(upper) ? lower + (upper - lower) / 2 : (lower + upper) / 2, "median");
    };
    const stdev = values => {
      const checked = numbers(values, "stdev");
      if (checked.length === 0) throw new RangeError("stdev requires a nonempty array.");
      const average = mean(checked);
      return finite(Math.sqrt(checked.reduce((total, value) => total + (value - average) ** 2, 0) / checked.length), "stdev");
    };
    const percentile = (values, requestedPercentile) => {
      const checked = [...numbers(values, "percentile")].sort((left, right) => left - right);
      if (checked.length === 0 || !Number.isFinite(requestedPercentile) || requestedPercentile < 0 || requestedPercentile > 100) {
        throw new RangeError("percentile requires a nonempty array and a percentile from 0 to 100.");
      }
      const rank = requestedPercentile / 100 * (checked.length - 1);
      const lower = Math.floor(rank);
      const upper = Math.ceil(rank);
      return finite(lower === upper ? checked[lower] : checked[lower] + (checked[upper] - checked[lower]) * (rank - lower), "percentile");
    };
    const range = (start, end, step = start <= end ? 1 : -1) => {
      if (![start, end, step].every(Number.isFinite) || step === 0) {
        throw new RangeError("range requires finite start/end values and a nonzero step.");
      }
      const output = [];
      for (let value = start; step > 0 ? value <= end : value >= end; value += step) {
        output.push(finite(value, "range"));
      }
      return output;
    };
    const round = (value, digits = 0) => {
      if (!Number.isInteger(digits) || digits < -15 || digits > 15) {
        throw new RangeError("round digits must be an integer from -15 to 15.");
      }
      const scale = 10 ** digits;
      return finite(Math.round(value * scale) / scale, "round");
    };

    for (const prototype of [
      Function.prototype,
      Object.getPrototypeOf(async function () {}),
      Object.getPrototypeOf(function* () {}),
      Object.getPrototypeOf(async function* () {})
    ]) {
      try {
        Object.defineProperty(prototype, "constructor", { value: undefined, writable: false, configurable: false });
      } catch (_) {}
    }
    const unavailableGlobals = [
      "eval", "Function", "WebAssembly", "fetch", "XMLHttpRequest", "WebSocket", "EventSource",
      "Worker", "SharedWorker", "indexedDB", "caches", "localStorage", "sessionStorage", "webkit",
      "FileReader", "Image", "Audio", "open", "alert", "confirm", "prompt", "setTimeout", "setInterval",
      "requestAnimationFrame", "require", "module", "process", "Deno", "globalThis", "window", "self",
      "top", "parent", "frames", "document", "location", "navigator"
    ];
    for (const name of unavailableGlobals) {
      try { __mallowDefineLocked(name, undefined); } catch (_) {}
    }
    const publicBindings = {
      input, sum, product, mean, median, stdev, percentile, range, round,
      pi: Math.PI, e: Math.E
    };
    for (const name of ["abs", "sqrt", "floor", "ceil", "sin", "cos", "tan", "asin", "acos", "atan", "log", "log10", "exp", "pow", "min", "max"]) {
      publicBindings[name] = Math[name];
    }
    for (const [name, value] of Object.entries(publicBindings)) {
      __mallowDefineLocked(name, value);
    }
    }
    true;
    """#
    }
}
#endif

private func invalidScript(_ message: String) -> ChatToolError {
    .invalidArguments(message)
}
