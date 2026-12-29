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

private struct JavaScriptBridgeEnvelope: Decodable, Sendable {
    let ok: Bool
    let resultType: String?
    let value: JSONValue?
    let resultDisplay: String?
    let truncated: Bool?
    let errorMessage: String?
    let errorLine: Int?
    let errorColumn: Int?
    let console: JavaScriptConsoleSnapshot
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

    fileprivate static func decodeBridgeEnvelope(_ payload: Any?) throws -> JavaScriptExecutionResult {
        guard let jsonString = payload as? String,
              let data = jsonString.data(using: .utf8) else {
            throw ChatToolError.failed("The JavaScript execution output could not be decoded.")
        }
        let envelope = try JSONDecoder().decode(JavaScriptBridgeEnvelope.self, from: data)
        guard envelope.ok else {
            var details = [envelope.errorMessage ?? "JavaScript execution failed."]
            if let line = envelope.errorLine, let column = envelope.errorColumn {
                details.append("Line \(line), column \(column)")
            } else if let line = envelope.errorLine {
                details.append("Line \(line)")
            }
            if !envelope.console.output.isEmpty {
                details.append("Console output before the exception:\n\(envelope.console.output)")
            }
            throw invalidScript(details.joined(separator: "\n"))
        }
        let resultType = envelope.resultType ?? "undefined"
        let resolvedValue: JSONValue? = envelope.value ?? (resultType == "null" ? .null : nil)
        return JavaScriptExecutionResult(
            value: resolvedValue,
            resultType: resultType,
            resultDisplay: envelope.resultDisplay,
            output: envelope.console.output,
            truncated: (envelope.truncated ?? false) || envelope.console.truncated
        )
    }
}

#if canImport(WebKit)
@MainActor
private final class JavaScriptWebSession: NSObject, WKNavigationDelegate {
    // Keep one clean view to avoid tearing down WebKit's helper processes after every call.
    // Concurrent executions always own separate views.
    private static var idleWebView: WKWebView?
    private var webView: WKWebView?
    private var continuation: CheckedContinuation<JavaScriptExecutionResult, Error>?
    private var timeoutTask: Task<Void, Never>?
    private var executionScript = ""
    private var documentLoad: WKNavigation?
    private var awaitingDocumentPolicy = false
    private var completedResult: Result<JavaScriptExecutionResult, Error>?

    func execute(
        code: String,
        inputJSON: String,
        timeoutSeconds: TimeInterval
    ) async throws -> JavaScriptExecutionResult {
        executionScript = try Self.executionScript(code: code, inputJSON: inputJSON)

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
        let webView = Self.idleWebView ?? Self.makeWebView()
        Self.idleWebView = nil
        self.webView = webView
        webView.navigationDelegate = self
        loadDocument(Self.sandboxDocument, in: webView)
    }

    private static func makeWebView() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false

        return WKWebView(frame: .zero, configuration: configuration)
    }

    private func loadDocument(_ html: String, in webView: WKWebView) {
        awaitingDocumentPolicy = true
        documentLoad = webView.loadHTMLString(html, baseURL: nil)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let navigation, navigation === documentLoad, self.webView === webView else { return }
        documentLoad = nil
        if let completedResult {
            finish(completedResult, reusable: true)
            return
        }
        // Use the callback API with weak self so timeout/cancellation immediately
        // releases the WKWebView and terminates a wedged WebContent process.
        webView.evaluateJavaScript(executionScript, in: nil, in: .defaultClient) { [weak self] result in
            MainActor.assumeIsolated {
                self?.handleEvaluationResult(result)
            }
        }
    }

    private func handleEvaluationResult(_ result: Result<Any, Error>) {
        guard continuation != nil, let webView else { return }
        switch result {
        case let .success(payload):
            let decoded = Result { try JavaScriptRuntime.decodeBridgeEnvelope(payload) }
            guard Self.idleWebView == nil else { return finish(decoded) }
            // Discard the script's document and globals before returning the view to the idle slot.
            completedResult = decoded
            loadDocument("", in: webView)
        case let .failure(error):
            finish(.failure(Self.scriptError(from: error)))
        }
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
        guard awaitingDocumentPolicy,
              navigationAction.targetFrame?.isMainFrame == true,
              navigationAction.navigationType == .other,
              let url = navigationAction.request.url,
              url.absoluteString == "about:blank" else {
            decisionHandler(.cancel)
            return
        }
        awaitingDocumentPolicy = false
        decisionHandler(.allow)
    }

    private func finish(_ result: Result<JavaScriptExecutionResult, Error>, reusable: Bool = false) {
        guard let continuation else { return }
        self.continuation = nil
        timeoutTask?.cancel()
        timeoutTask = nil
        webView?.navigationDelegate = nil
        if reusable && Self.idleWebView == nil {
            Self.idleWebView = webView
        } else {
            webView?.stopLoading()
        }
        documentLoad = nil
        webView = nil
        continuation.resume(with: result)
    }

    private static func scriptError(from error: Error) -> ChatToolError {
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

    private static func executionScript(code: String, inputJSON: String) throws -> String {
        let encodedInputData = try JSONEncoder().encode(inputJSON)
        let encodedCodeData = try JSONEncoder().encode(code)
        guard let encodedInput = String(data: encodedInputData, encoding: .utf8),
              let encodedCode = String(data: encodedCodeData, encoding: .utf8) else {
            throw ChatToolError.failed("The JavaScript input could not be encoded.")
        }
        return #"""
    (() => {
    const input = JSON.parse(\#(encodedInput));
    const __mallowUserSource = \#(encodedCode);
    const __mallowNativeEval = eval;
    const __mallowNativeJSONStringify = JSON.stringify.bind(JSON);
    const __mallowNativeString = String;
    const __mallowNativeDatePrototypeToISOString = Date.prototype.toISOString;
    const __mallowNativeDatePrototypeGetTime = Date.prototype.getTime;
    const __mallowNativeArrayIsArray = Array.isArray;
    const __mallowNativeArrayBufferIsView = ArrayBuffer.isView;
    const __mallowNativeObjectKeys = Object.keys;
    const __mallowNativeObjectDefineProperty = Object.defineProperty;
    const __mallowNativeObjectFreeze = Object.freeze;
    const __mallowNativeObjectEntries = Object.entries;
    const __mallowNativeObjectGetPrototypeOf = Object.getPrototypeOf;
    const __mallowNativeNumberIsFinite = Number.isFinite;
    const __mallowNativeNumberIsInteger = Number.isInteger;
    const __mallowGlobal = this;

    const __mallowConsoleLines = [];
    let __mallowConsoleUnits = 0;
    let __mallowConsoleTruncated = false;
    const __mallowTruncateUnits = (text, maximumUnits) => {
      let end = Math.min(text.length, maximumUnits);
      if (end > 0 && end < text.length) {
        const previousUnit = text.charCodeAt(end - 1);
        const nextUnit = text.charCodeAt(end);
        const splitsSurrogatePair = previousUnit >= 0xD800 && previousUnit <= 0xDBFF
          && nextUnit >= 0xDC00 && nextUnit <= 0xDFFF;
        if (splitsSurrogatePair) end -= 1;
      }
      return text.slice(0, end);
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
      const visible = __mallowTruncateUnits(line, available);
      __mallowConsoleLines.push(visible);
      __mallowConsoleUnits += visible.length;
      if (visible.length < line.length) __mallowConsoleTruncated = true;
    };
    const __mallowConsole = __mallowNativeObjectFreeze({
      log: (...values) => __mallowWriteConsole("log", values),
      info: (...values) => __mallowWriteConsole("info", values),
      warn: (...values) => __mallowWriteConsole("warn", values),
      error: (...values) => __mallowWriteConsole("error", values)
    });
    const __mallowDefineLocked = (name, value) =>
      __mallowNativeObjectDefineProperty(__mallowGlobal, name, { value, writable: false, configurable: false });
    __mallowDefineLocked("console", __mallowConsole);
    __mallowDefineLocked("print", (...values) => __mallowWriteConsole("log", values));

    const numbers = (values, name) => {
      if (!__mallowNativeArrayIsArray(values) || values.some(value => typeof value !== "number" || !__mallowNativeNumberIsFinite(value))) {
        throw new TypeError(`${name} requires an array of finite numbers.`);
      }
      return values;
    };
    const finite = (value, name) => {
      if (typeof value !== "number" || !__mallowNativeNumberIsFinite(value)) {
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
      if (checked.length === 0 || !__mallowNativeNumberIsFinite(requestedPercentile) || requestedPercentile < 0 || requestedPercentile > 100) {
        throw new RangeError("percentile requires a nonempty array and a percentile from 0 to 100.");
      }
      const rank = requestedPercentile / 100 * (checked.length - 1);
      const lower = Math.floor(rank);
      const upper = Math.ceil(rank);
      return finite(lower === upper ? checked[lower] : checked[lower] + (checked[upper] - checked[lower]) * (rank - lower), "percentile");
    };
    const range = (start, end, step = start <= end ? 1 : -1) => {
      if (![start, end, step].every(__mallowNativeNumberIsFinite) || step === 0) {
        throw new RangeError("range requires finite start/end values and a nonzero step.");
      }
      const maxElements = 1000000;
      const output = [];
      for (let value = start; step > 0 ? value <= end : value >= end; value += step) {
        if (output.length >= maxElements) {
          throw new RangeError(`range cannot exceed ${maxElements} elements.`);
        }
        output.push(finite(value, "range"));
      }
      return output;
    };
    const round = (value, digits = 0) => {
      if (!__mallowNativeNumberIsInteger(digits) || digits < -15 || digits > 15) {
        throw new RangeError("round digits must be an integer from -15 to 15.");
      }
      const scale = 10 ** digits;
      return finite(Math.round(value * scale) / scale, "round");
    };

    for (const prototype of [
      Function.prototype,
      __mallowNativeObjectGetPrototypeOf(async function () {}),
      __mallowNativeObjectGetPrototypeOf(function* () {}),
      __mallowNativeObjectGetPrototypeOf(async function* () {})
    ]) {
      try {
        __mallowNativeObjectDefineProperty(prototype, "constructor", { value: undefined, writable: false, configurable: false });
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
    for (const [name, value] of __mallowNativeObjectEntries(publicBindings)) {
      __mallowDefineLocked(name, value);
    }

    const __mallowCaptureValue = rawValue => {
      const consoleSnapshot = {
        output: __mallowConsoleLines.join("\n"),
        truncated: __mallowConsoleTruncated
      };
      if (typeof rawValue === "undefined") {
        return { ok: true, resultType: "undefined", truncated: false, console: consoleSnapshot };
      }
      if (typeof rawValue === "number" && !__mallowNativeNumberIsFinite(rawValue)) {
        return {
          ok: true,
          resultType: "number",
          resultDisplay: __mallowNativeString(rawValue),
          truncated: false,
          console: consoleSnapshot
        };
      }
      let remainingNodes = 4000;
      let remainingStringUnits = 64000;
      let truncated = false;
      const ancestors = new Set();
      const UNSUPPORTED = {};
      const SKIPPED = {};

      const captureString = text => {
        const maximumUnits = Math.min(4000, remainingStringUnits);
        const visible = __mallowTruncateUnits(text, maximumUnits);
        remainingStringUnits -= visible.length;
        if (visible.length < text.length) truncated = true;
        return visible;
      };

      const capture = (value, depth) => {
        if (remainingNodes <= 0) {
          truncated = true;
          return SKIPPED;
        }
        remainingNodes -= 1;

        if (value === null || typeof value === "undefined") return null;
        if (typeof value === "boolean") return value;
        if (typeof value === "number") {
          if (!__mallowNativeNumberIsFinite(value)) throw UNSUPPORTED;
          return Object.is(value, -0) ? 0 : value;
        }
        if (typeof value === "string") return captureString(value);
        if (typeof value !== "object") throw UNSUPPORTED;
        if (value instanceof Date) {
          const time = __mallowNativeDatePrototypeGetTime.call(value);
          if (!__mallowNativeNumberIsFinite(time)) throw UNSUPPORTED;
          return captureString(__mallowNativeDatePrototypeToISOString.call(value));
        }
        if (__mallowNativeArrayBufferIsView(value) || value instanceof RegExp || value instanceof Map || value instanceof Set || value instanceof Error) {
          throw UNSUPPORTED;
        }
        if (ancestors.has(value)) throw UNSUPPORTED;
        if (depth >= 32) {
          truncated = true;
          return null;
        }
        ancestors.add(value);
        try {
          if (__mallowNativeArrayIsArray(value)) {
            if (value.length > 200) truncated = true;
            const limit = Math.min(value.length, 200);
            const output = [];
            for (let index = 0; index < limit; index += 1) {
              const captured = capture(value[index], depth + 1);
              if (captured === SKIPPED) break;
              output.push(captured);
            }
            return output;
          }
          const keys = __mallowNativeObjectKeys(value).sort();
          if (keys.length > 200) truncated = true;
          const limit = Math.min(keys.length, 200);
          const output = {};
          for (let index = 0; index < limit; index += 1) {
            const key = keys[index];
            if (key.length > remainingStringUnits) {
              truncated = true;
              break;
            }
            remainingStringUnits -= key.length;
            const captured = capture(value[key], depth + 1);
            if (captured === SKIPPED) break;
            output[key] = captured;
          }
          return output;
        } finally {
          ancestors.delete(value);
        }
      };

      const jsonTypeName = value => {
        if (value === null) return "null";
        if (__mallowNativeArrayIsArray(value)) return "array";
        return typeof value;
      };

      try {
        const captured = capture(rawValue, 0);
        const value = captured === SKIPPED ? null : captured;
        return {
          ok: true,
          resultType: jsonTypeName(value),
          value,
          truncated,
          console: consoleSnapshot
        };
      } catch (captureError) {
        if (captureError === UNSUPPORTED) {
          return {
            ok: true,
            resultType: "unavailable",
            truncated: false,
            console: consoleSnapshot
          };
        }
        throw captureError;
      }
    };

    const __mallowWrappedUserCode = "\"use strict\";{const window=void 0,document=void 0,location=void 0,top=void 0,self=void 0,globalThis=void 0,frames=void 0,parent=void 0;{" + __mallowUserSource + "\n}}";
    try {
      const __mallowRawResult = __mallowNativeEval(__mallowWrappedUserCode);
      return __mallowNativeJSONStringify(__mallowCaptureValue(__mallowRawResult));
    } catch (error) {
      const message = error instanceof Error
        ? (error.message ? `${error.name}: ${error.message}` : error.name)
        : __mallowNativeString(error);
      const line = error && typeof error.line === "number" ? error.line : null;
      const column = error && typeof error.column === "number" ? error.column : null;
      return __mallowNativeJSONStringify({
        ok: false,
        errorMessage: message,
        errorLine: line,
        errorColumn: column,
        console: {
          output: __mallowConsoleLines.join("\n"),
          truncated: __mallowConsoleTruncated
        }
      });
    }
    })()
    """#
    }
}
#endif

private func invalidScript(_ message: String) -> ChatToolError {
    .invalidArguments(message)
}
