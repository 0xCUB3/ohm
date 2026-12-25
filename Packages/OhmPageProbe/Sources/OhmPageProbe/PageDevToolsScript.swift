import Foundation
import OhmCore

// MARK: - Types

public struct PageDevToolsSource: Codable, Sendable, Hashable {
    public let file: String
    public let line: Int?
    public let column: Int?

    public init(file: String, line: Int? = nil, column: Int? = nil) {
        self.file = file
        self.line = line
        self.column = column
    }
}

public struct PageDevToolsOwnerFrame: Codable, Sendable, Hashable {
    public let name: String
    public let source: PageDevToolsSource?

    public init(name: String, source: PageDevToolsSource? = nil) {
        self.name = name
        self.source = source
    }
}

public struct PageDevToolsBounds: Codable, Sendable, Hashable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

public struct PageDevToolsContrast: Codable, Sendable, Hashable {
    public let ratio: Double
    public let foreground: String
    public let background: String
    public let aa: Bool
    public let aaLarge: Bool
    public let aaa: Bool

    public init(ratio: Double, foreground: String, background: String, aa: Bool, aaLarge: Bool, aaa: Bool) {
        self.ratio = ratio
        self.foreground = foreground
        self.background = background
        self.aa = aa
        self.aaLarge = aaLarge
        self.aaa = aaa
    }
}

public struct PageDevToolsDOMStep: Codable, Sendable, Hashable {
    public let index: Int
    public let shadow: Bool

    public init(index: Int, shadow: Bool = false) {
        self.index = index
        self.shadow = shadow
    }
}

public struct PageDevToolsErrorSummary: Codable, Sendable, Hashable {
    public let consoleErrors: Int
    public let hydrationErrors: Int
    public let failedRequests: Int
    public let total: Int
    public let headline: String?

    public init(consoleErrors: Int, hydrationErrors: Int, failedRequests: Int, headline: String?) {
        self.consoleErrors = max(0, consoleErrors)
        self.hydrationErrors = max(0, hydrationErrors)
        self.failedRequests = max(0, failedRequests)
        self.total = self.consoleErrors + self.failedRequests
        self.headline = headline
    }
}

public struct PageDevToolsInspection: Codable, Sendable, Hashable {
    public let found: Bool
    public let tag: String?
    public let id: String?
    public let classes: [String]
    public let componentName: String?
    public let framework: String?
    public let source: PageDevToolsSource?
    public let ownerStack: [PageDevToolsOwnerFrame]
    public let testID: String?
    public let selector: String?
    public let outerHTML: String?
    public let bounds: PageDevToolsBounds?
    public let styles: [String: String]
    public let role: String?
    public let accessibleName: String?
    public let contrast: PageDevToolsContrast?
    public let isPasswordOrVaultMasked: Bool
    public let sourceMapURL: String?
    public let error: String?

    public init(
        found: Bool, tag: String? = nil, id: String? = nil, classes: [String] = [],
        componentName: String? = nil, framework: String? = nil, source: PageDevToolsSource? = nil,
        ownerStack: [PageDevToolsOwnerFrame] = [], testID: String? = nil, selector: String? = nil,
        outerHTML: String? = nil, bounds: PageDevToolsBounds? = nil, styles: [String: String] = [:],
        role: String? = nil, accessibleName: String? = nil, contrast: PageDevToolsContrast? = nil,
        isPasswordOrVaultMasked: Bool = false, sourceMapURL: String? = nil, error: String? = nil
    ) {
        self.found = found
        self.tag = tag
        self.id = id
        self.classes = classes
        self.componentName = componentName
        self.framework = framework
        self.source = source
        self.ownerStack = ownerStack
        self.testID = testID
        self.selector = selector
        self.outerHTML = outerHTML
        self.bounds = bounds
        self.styles = styles
        self.role = role
        self.accessibleName = accessibleName
        self.contrast = contrast
        self.isPasswordOrVaultMasked = isPasswordOrVaultMasked
        self.sourceMapURL = sourceMapURL
        self.error = error
    }
}

/// On-demand DOM/component inspector and cleanly teardown-capable loopback dev telemetry scripts.
public enum PageDevToolsScript {
    // MARK: - Static Variables

    public static let maxTelemetryEntries = 100
    public static let maxTelemetryBytes = 4096
    public static let maxOuterHTMLChars = 600
    public static let maxOwnerStackFrames = 6
    public static let maxComponentNameChars = 160
    public static let maxSourcePathChars = 512
    public static let loopbackHandlerName = "ohmDevTelemetry"

    private static let hydrationMarkers: [String] = [
        "hydration failed",
        "hydration completed but contains mismatches",
        "hydration node mismatch",
        "hydration_mismatch",
        "hydration mismatch",
        "text content does not match",
        "didn't match",
        "did not match",
        "minified react error #418",
        "minified react error #419",
        "minified react error #422",
        "minified react error #423",
        "minified react error #425",
    ]

    private static let unsafeSchemes = ["javascript:", "data:", "vbscript:", "blob:"]

    private static let pathPrefixesToStrip = [
        "webpack-internal:///./",
        "webpack-internal:///",
        "app-pages-browser:///./",
        "app-pages-browser:///",
        "webpack://_N_E/./",
        "webpack://./",
        "webpack://",
        "rsc://React/Server/",
        "(app-pages-browser)/./",
        "(app-pages-browser)/",
        "(rsc)/./",
        "(rsc)/",
        "(ssr)/./",
        "(ssr)/",
        "file://",
        "/@fs",
    ]

    // MARK: - Actions - Origin & Validation

    /// Strict narrow loopback dev origin check (`localhost`, `*.localhost`, `127.x.y.z`, `[::1]`).
    /// Explicitly excludes LAN ranges such as `192.168.x.x` and `file://`.
    public static func isLoopbackDevOrigin(_ url: URL?) -> Bool {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return false
        }
        let host = (url.host ?? "").lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host.isEmpty { return false }
        if host == "localhost" || host.hasSuffix(".localhost") || host == "::1" { return true }
        let octets = host.split(separator: ".", omittingEmptySubsequences: false)
        return octets.count == 4 && octets.first == "127" && octets.allSatisfy { UInt8($0) != nil }
    }

    public static func isHydrationError(_ text: String) -> Bool {
        let lower = text.lowercased()
        return hydrationMarkers.contains { lower.contains($0) }
    }

    /// Normalizes an untrusted framework source path from the page, rejecting control chars and dangerous schemes.
    public static func normalizeSourcePath(_ raw: String) -> String? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty,
            !cleaned.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F })
        else { return nil }

        let lower = cleaned.lowercased()
        if unsafeSchemes.contains(where: { lower.hasPrefix($0) }) { return nil }

        // If it's an http/https dev-server URL, keep only its path (never credentials or query tokens).
        if lower.hasPrefix("http://") || lower.hasPrefix("https://"), let url = URL(string: cleaned) {
            cleaned = url.path
        } else {
            if let q = cleaned.firstIndex(of: "?") { cleaned = String(cleaned[..<q]) }
            if let h = cleaned.firstIndex(of: "#") { cleaned = String(cleaned[..<h]) }
        }

        if let decoded = cleaned.removingPercentEncoding,
            !decoded.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F })
        {
            cleaned = decoded
        }

        for prefix in pathPrefixesToStrip where cleaned.lowercased().hasPrefix(prefix.lowercased()) {
            cleaned = String(cleaned.dropFirst(prefix.count))
        }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        if cleaned.count > maxSourcePathChars {
            cleaned = String(cleaned.prefix(maxSourcePathChars))
        }
        return cleaned
    }

    /// Resolves `raw` relative to `workspaceRoot` and returns a safe relative path only if it stays inside the root.
    public static func resolveWorkspacePath(_ raw: String, workspaceRoot: String) -> String? {
        guard let normalized = normalizeSourcePath(raw) else { return nil }
        let rootURL = URL(fileURLWithPath: workspaceRoot, isDirectory: true).standardizedFileURL
            .resolvingSymlinksInPath()
        let rootPath = rootURL.path
        guard !rootPath.isEmpty else { return nil }
        let candidateURL =
            normalized.hasPrefix("/")
            ? URL(fileURLWithPath: normalized).standardizedFileURL.resolvingSymlinksInPath()
            : rootURL.appendingPathComponent(normalized).standardizedFileURL.resolvingSymlinksInPath()
        let candidatePath = candidateURL.path
        guard candidatePath == rootPath || candidatePath.hasPrefix(rootPath.hasSuffix("/") ? rootPath : rootPath + "/")
        else { return nil }
        if candidatePath == rootPath { return "" }
        let dropCount = rootPath.hasSuffix("/") ? rootPath.count : rootPath.count + 1
        return String(candidatePath.dropFirst(dropCount))
    }

    /// Sanitizes untrusted inspection output using `SecretRedactor` and strict length/path validation.
    public static func sanitizeInspection(
        _ raw: PageDevToolsInspection, knownSecrets: [String] = [], workspaceRoot: String? = nil
    ) -> PageDevToolsInspection {
        func scrub(_ value: String?, limit: Int) -> String? {
            guard let value else { return nil }
            let clean = SecretRedactor.redact(value, knownSecrets: knownSecrets)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { return nil }
            return clean.count > limit ? String(clean.prefix(limit)) : clean
        }

        func cleanSource(_ source: PageDevToolsSource?) -> PageDevToolsSource? {
            guard let source, let rawPath = normalizeSourcePath(source.file) else { return nil }
            let finalPath: String
            if let workspaceRoot {
                guard let relative = resolveWorkspacePath(rawPath, workspaceRoot: workspaceRoot) else { return nil }
                finalPath = relative
            } else {
                finalPath = rawPath
            }
            guard !finalPath.isEmpty else { return nil }
            let safePath = SecretRedactor.redact(finalPath, knownSecrets: knownSecrets)
            let line = source.line.flatMap { $0 > 0 ? $0 : nil }
            let col = source.column.flatMap { $0 > 0 ? $0 : nil }
            return PageDevToolsSource(file: safePath, line: line, column: col)
        }

        let cleanFrames = raw.ownerStack.prefix(maxOwnerStackFrames).compactMap { frame -> PageDevToolsOwnerFrame? in
            guard let name = scrub(frame.name, limit: maxComponentNameChars) else { return nil }
            return PageDevToolsOwnerFrame(name: name, source: cleanSource(frame.source))
        }

        var cleanStyles: [String: String] = [:]
        for (key, value) in raw.styles.prefix(32) {
            if let safeKey = scrub(key, limit: 48), let safeVal = scrub(value, limit: 160) {
                cleanStyles[safeKey] = safeVal
            }
        }

        let safeMapURL: String? = raw.sourceMapURL.flatMap { candidate in
            guard let url = URL(string: candidate), isLoopbackDevOrigin(url) else { return nil }
            return SecretRedactor.redact(url.absoluteString, knownSecrets: knownSecrets)
        }

        let safeHTML = raw.outerHTML.map {
            let scrubbed = SecretRedactor.redact($0, knownSecrets: knownSecrets)
            return scrubbed.count > maxOuterHTMLChars ? String(scrubbed.prefix(maxOuterHTMLChars)) : scrubbed
        }

        return PageDevToolsInspection(
            found: raw.found,
            tag: scrub(raw.tag, limit: 48),
            id: scrub(raw.id, limit: 120),
            classes: raw.classes.prefix(24).compactMap { scrub($0, limit: 80) },
            componentName: scrub(raw.componentName, limit: maxComponentNameChars),
            framework: scrub(raw.framework, limit: 24),
            source: cleanSource(raw.source),
            ownerStack: cleanFrames,
            testID: scrub(raw.testID, limit: 160),
            selector: scrub(raw.selector, limit: 400),
            outerHTML: safeHTML,
            bounds: raw.bounds,
            styles: cleanStyles,
            role: scrub(raw.role, limit: 64),
            accessibleName: scrub(raw.accessibleName, limit: 240),
            contrast: raw.contrast,
            isPasswordOrVaultMasked: raw.isPasswordOrVaultMasked,
            sourceMapURL: safeMapURL,
            error: scrub(raw.error, limit: 300))
    }

    public static func parseInspection(
        from raw: Any?, knownSecrets: [String] = [], workspaceRoot: String? = nil
    ) -> PageDevToolsInspection? {
        guard let raw, JSONSerialization.isValidJSONObject(raw),
            let data = try? JSONSerialization.data(withJSONObject: raw),
            let decoded = try? JSONDecoder().decode(PageDevToolsInspection.self, from: data)
        else { return nil }
        return sanitizeInspection(decoded, knownSecrets: knownSecrets, workspaceRoot: workspaceRoot)
    }

    /// Truncates `text` safely to at most `maxBytes` UTF-8 bytes.
    public static func truncateUTF8(_ text: String, maxBytes: Int = maxTelemetryBytes) -> String {
        guard text.utf8.count > maxBytes else { return text }
        var end = text.utf8.index(text.utf8.startIndex, offsetBy: max(0, maxBytes))
        while end > text.startIndex, end.samePosition(in: text) == nil {
            end = text.utf8.index(before: end)
        }
        return String(text[..<end])
    }

    // MARK: - Actions - Scripts

    /// Runs in `.agent` world to resolve a snapshot `ref` to a zero-mutation DOM path for `.page`-world inspection.
    public static func resolveRefPathScript(ref: String) -> String {
        """
        (() => {
          const REF = \(ProbeScript.encodeJSONString(ref));
          \(ProbeScript.resolveProbeEntryJSHelper)
          const entry = resolveProbeEntry(globalThis.__ohmProbeMap, REF);
          if (!entry || !entry.el || !entry.el.isConnected) {
            return { ok: false, error: 'Reference not found in current snapshot.' };
          }
          if (entry.frameChain && entry.frameChain.length > 0) {
            try {
              const docOrigin = originForDocument(entry.el.ownerDocument, location.origin);
              if (docOrigin !== location.origin) {
                return { ok: false, crossOrigin: true, error: 'Cannot inspect elements inside cross-origin frames.' };
              }
            } catch (_) {
              return { ok: false, crossOrigin: true, error: 'Cannot inspect elements inside cross-origin frames.' };
            }
          }
          const el = entry.el;
          if (el.ownerDocument && el.ownerDocument !== document) {
            return { ok: false, crossOrigin: true, error: 'Cannot inspect elements inside cross-origin frames.' };
          }
          const steps = [];
          let cur = el;
          while (cur && cur !== document.documentElement) {
            const parent = cur.parentNode;
            if (!parent) break;
            if (parent.nodeType === 11 && parent.host) {
              const kids = parent.children || [];
              let idx = -1;
              for (let i = 0; i < kids.length; i++) {
                if (kids[i] === cur) { idx = i; break; }
              }
              if (idx < 0) return { ok: false, error: 'Could not locate element in shadow root.' };
              steps.unshift({ index: idx, shadow: true });
              cur = parent.host;
              continue;
            }
            const kids = parent.children || [];
            let idx = -1;
            for (let i = 0; i < kids.length; i++) {
              if (kids[i] === cur) { idx = i; break; }
            }
            if (idx < 0) return { ok: false, error: 'Could not locate element in document.' };
            steps.unshift({ index: idx, shadow: false });
            cur = parent;
          }
          const rect = el.getBoundingClientRect();
          const off = viewportOffsetForFrameChain(entry.frameChain);
          return {
            ok: true,
            steps,
            x: rect.left + off.x + rect.width / 2,
            y: rect.top + off.y + rect.height / 2
          };
        })()
        """
    }

    /// On-demand element inspector returning framework component-to-source mapping, owner stack,
    /// redacted outerHTML, computed CSS, accessible role/name, bounds, and WCAG contrast ratio.
    /// Leaves ZERO persistent globals or DOM mutations in the page.
    public static func inspectElementScript(
        ref: String? = nil, selector: String? = nil, x: Double? = nil, y: Double? = nil,
        pathSteps: [PageDevToolsDOMStep]? = nil
    ) -> String {
        let stepsJSON: String
        if let pathSteps,
            let data = try? JSONEncoder().encode(pathSteps),
            let str = String(data: data, encoding: .utf8)
        {
            stepsJSON = str
        } else {
            stepsJSON = "null"
        }
        let xJSON = x.map { $0.isFinite ? String($0) : "null" } ?? "null"
        let yJSON = y.map { $0.isFinite ? String($0) : "null" } ?? "null"
        return """
            (() => {
              const REF = \(ref.map(ProbeScript.encodeJSONString) ?? "null");
              const SEL = \(selector.map(ProbeScript.encodeJSONString) ?? "null");
              const PX = \(xJSON);
              const PY = \(yJSON);
              const STEPS = \(stepsJSON);
              const MAX_HTML = \(maxOuterHTMLChars);
              const MAX_FRAMES = \(maxOwnerStackFrames);

              const cleanStr = (v, maxLen = 240) => {
                if (typeof v !== 'string') return null;
                const s = v.replace(/\\s+/g, ' ').trim();
                return s ? (s.length > maxLen ? s.slice(0, maxLen) : s) : null;
              };

              const redactText = (str) => {
                if (typeof str !== 'string' || !str) return '';
                let out = str;
                out = out.replace(/-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[\\s\\S]*?(?:-----END [A-Z0-9 ]*PRIVATE KEY-----|$)/g, '[REDACTED]');
                out = out.replace(/\\b(?:gh[pousr]|github_pat)_[A-Za-z0-9_]{20,}/g, '[REDACTED]');
                out = out.replace(/\\bsk-(?:ant-|proj-)?(?=[A-Za-z0-9_-]*[0-9])[A-Za-z0-9_-]{20,}/g, '[REDACTED]');
                out = out.replace(/\\bAIza[0-9A-Za-z_-]{30,}/g, '[REDACTED]');
                out = out.replace(/\\bxox[abposr]-[A-Za-z0-9-]{10,}/g, '[REDACTED]');
                out = out.replace(/\\b(?:AKIA|ASIA)[0-9A-Z]{16}\\b/g, '[REDACTED]');
                out = out.replace(/\\b(Bearer|Basic)\\s+[A-Za-z0-9._~+\\/=-]{16,}/gi, '$1 [REDACTED]');
                out = out.replace(/([?&](?:token|key|api_?key|access_token|refresh_token|id_token|code|secret|password|passwd|auth|session|cookie|sig|signature|client_secret)=)[^&#\\s"']*/gi, '$1[REDACTED]');
                return out;
              };

              const cssEscape = (v) => {
                if (typeof CSS !== 'undefined' && typeof CSS.escape === 'function') return CSS.escape(v);
                return String(v).replace(/[^a-zA-Z0-9_-]/g, '\\\\$&');
              };

              const buildSelector = (el) => {
                if (!el || el.nodeType !== 1) return null;
                if (el.id) {
                  const byId = '#' + cssEscape(el.id);
                  try { if (document.querySelectorAll(byId).length === 1) return byId; } catch (_) {}
                }
                const testId = el.getAttribute('data-testid');
                if (testId) {
                  const byTest = '[data-testid="' + String(testId).replace(/\\\\/g, '\\\\\\\\').replace(/"/g, '\\\\"') + '"]';
                  try { if (document.querySelectorAll(byTest).length === 1) return byTest; } catch (_) {}
                }
                const parts = [];
                let cur = el;
                for (let depth = 0; cur && cur.nodeType === 1 && cur !== document.documentElement && depth < 6; depth++) {
                  const tag = cur.tagName.toLowerCase();
                  if (cur.id) { parts.unshift('#' + cssEscape(cur.id)); break; }
                  let part = tag;
                  if (typeof cur.className === 'string') {
                    const cls = cur.className.split(/\\s+/).filter((c) => c && !c.startsWith('__') && c.length < 40).slice(0, 2);
                    if (cls.length) part += '.' + cls.map(cssEscape).join('.');
                  }
                  const parent = cur.parentElement;
                  if (parent) {
                    const sameTag = Array.from(parent.children).filter((k) => k.tagName === cur.tagName);
                    if (sameTag.length > 1) part += ':nth-of-type(' + (sameTag.indexOf(cur) + 1) + ')';
                  }
                  parts.unshift(part);
                  cur = parent;
                }
                return parts.join(' > ') || el.tagName.toLowerCase();
              };

              const resolveTarget = () => {
                if (Array.isArray(STEPS) && STEPS.length > 0) {
                  let cur = document.documentElement;
                  for (const step of STEPS) {
                    if (!cur) return null;
                    const root = step.shadow ? cur.shadowRoot : cur;
                    if (!root || !root.children || step.index < 0 || step.index >= root.children.length) return null;
                    cur = root.children[step.index];
                  }
                  return cur && cur.nodeType === 1 ? cur : null;
                }
                if (SEL) {
                  try { return document.querySelector(SEL); } catch (_) { return null; }
                }
                if (PX !== null && PY !== null) {
                  let hit = document.elementFromPoint(PX, PY);
                  while (hit && hit.shadowRoot) {
                    const inner = hit.shadowRoot.elementFromPoint(PX, PY);
                    if (!inner || inner === hit) break;
                    hit = inner;
                  }
                  return hit || null;
                }
                if (REF) {
                  const byAttr = document.querySelector('[data-ohm-ref="' + String(REF).replace(/"/g, '') + '"]');
                  if (byAttr) return byAttr;
                  if (globalThis.__ohmProbeMap instanceof Map && globalThis.__ohmProbeMap.has(REF)) {
                    return globalThis.__ohmProbeMap.get(REF)?.el || null;
                  }
                }
                return null;
              };

              const parseStackFrame = (stack) => {
                if (!stack) return null;
                const text = typeof stack === 'string' ? stack : (typeof stack.stack === 'string' ? stack.stack : null);
                if (!text) return null;
                const lines = text.split(/\\r?\\n/);
                for (const rawLine of lines) {
                  const line = rawLine.trim();
                  if (!line || line === 'Error' || line.includes('react-dom') || line.includes('react_jsx') ||
                      line.includes('react.development') || line.includes('chunk-')) continue;
                  // V8/Chromium: at Component (http://localhost:3000/src/App.tsx:12:5)
                  let m = /^at\\s+(?:async\\s+)?(?:([^\\s(]+)\\s+)?\\(?(.+?):(\\d+):(\\d+)\\)?$/.exec(line);
                  if (m) {
                    return { name: m[1] || null, file: m[2], line: parseInt(m[3], 10), column: parseInt(m[4], 10) };
                  }
                  // JavaScriptCore/Safari: Component@http://localhost:3000/src/App.tsx:12:5
                  m = /^(?:([^@\\s]+)@)?(.+?):(\\d+):(\\d+)$/.exec(line);
                  if (m && (m[2].includes('/') || m[2].includes('.'))) {
                    return { name: m[1] || null, file: m[2], line: parseInt(m[3], 10), column: parseInt(m[4], 10) };
                  }
                }
                return null;
              };

              const isUserComponentName = (name) => {
                if (!name || typeof name !== 'string') return false;
                return name !== 'Anonymous' && name !== 'Fragment' && name !== 'React.Fragment' && name.length <= 160;
              };

              const fiberComponentName = (fiber) => {
                if (!fiber) return null;
                const t = fiber.type || fiber.elementType;
                if (!t) return null;
                if (typeof t === 'string') return null;
                if (typeof t === 'function') return cleanStr(t.displayName || t.name, 160);
                if (typeof t === 'object') {
                  return cleanStr(t.displayName || t.name || t.render?.displayName || t.render?.name || t.type?.displayName || t.type?.name, 160);
                }
                return null;
              };

              const fiberSource = (fiber) => {
                if (!fiber) return null;
                const ds = fiber._debugSource;
                if (ds && typeof ds.fileName === 'string') {
                  return {
                    file: ds.fileName,
                    line: typeof ds.lineNumber === 'number' ? ds.lineNumber : null,
                    column: typeof ds.columnNumber === 'number' ? ds.columnNumber : null,
                    rawURL: ds.fileName.startsWith('http') ? ds.fileName : null
                  };
                }
                const parsed = parseStackFrame(fiber._debugStack);
                if (parsed && parsed.file) {
                  return {
                    file: parsed.file,
                    line: parsed.line || null,
                    column: parsed.column || null,
                    rawURL: parsed.file.startsWith('http') ? parsed.file : null
                  };
                }
                return null;
              };

              const inspectReact = (el) => {
                let cur = el;
                let fiber = null;
                while (cur && cur.nodeType === 1 && !fiber) {
                  const keys = Object.keys(cur);
                  for (const k of keys) {
                    if (k.startsWith('__reactFiber$') || k.startsWith('__reactInternalInstance$')) {
                      fiber = cur[k];
                      break;
                    }
                  }
                  cur = cur.parentElement;
                }
                if (!fiber) return null;
                const frames = [];
                const seen = new Set();
                let source = fiberSource(fiber);
                let walk = fiber._debugOwner || fiber.return;
                let guard = 0;
                while (walk && frames.length < MAX_FRAMES && guard++ < 64) {
                  const name = fiberComponentName(walk);
                  const src = fiberSource(walk);
                  if (!source && src) source = src;
                  if (isUserComponentName(name)) {
                    const key = name + '|' + (src?.file || '') + '|' + (src?.line || '');
                    if (!seen.has(key)) {
                      seen.add(key);
                      frames.push({ name, source: src ? { file: src.file, line: src.line, column: src.column } : null, rawURL: src?.rawURL || null });
                    }
                  }
                  walk = walk._debugOwner || walk.return;
                }
                // Include component directly on the fiber itself if it's a component fiber.
                const directName = fiberComponentName(fiber);
                if (isUserComponentName(directName)) {
                  const src = fiberSource(fiber);
                  frames.unshift({ name: directName, source: src ? { file: src.file, line: src.line, column: src.column } : null, rawURL: src?.rawURL || null });
                }
                const trimmed = frames.slice(0, MAX_FRAMES);
                const top = trimmed[0] || null;
                const primarySource = top?.source || (source ? { file: source.file, line: source.line, column: source.column } : null);
                const rawURL = top?.rawURL || source?.rawURL || null;
                let sourceMapURL = null;
                if (rawURL) {
                  try {
                    const u = new URL(rawURL, location.href);
                    if (u.origin === location.origin && /^(localhost|127\\.\\d+\\.\\d+\\.\\d+|\\[::1\\]|.+\\.localhost)$/i.test(u.hostname)) {
                      sourceMapURL = u.origin + u.pathname + '.map';
                    }
                  } catch (_) {}
                }
                return {
                  framework: 'react',
                  componentName: top?.name || null,
                  source: primarySource,
                  ownerStack: trimmed.map((f) => ({ name: f.name, source: f.source })),
                  sourceMapURL
                };
              };

              const inspectSvelte = (el) => {
                let cur = el;
                const frames = [];
                while (cur && cur.nodeType === 1 && frames.length < MAX_FRAMES) {
                  const meta = cur.__svelte_meta;
                  if (meta && meta.loc && typeof meta.loc.file === 'string') {
                    const file = meta.loc.file;
                    const base = file.split('/').pop()?.replace(/\\.svelte$/i, '') || file;
                    const src = {
                      file,
                      line: typeof meta.loc.line === 'number' ? meta.loc.line + 1 : null,
                      column: typeof meta.loc.char === 'number' ? meta.loc.char + 1 : null
                    };
                    if (!frames.length || frames[frames.length - 1].source?.file !== file) {
                      frames.push({ name: base, source: src });
                    }
                  }
                  cur = cur.parentElement;
                }
                if (!frames.length) return null;
                return {
                  framework: 'svelte',
                  componentName: frames[0].name,
                  source: frames[0].source,
                  ownerStack: frames,
                  sourceMapURL: null
                };
              };

              const inspectVue = (el) => {
                let cur = el;
                let inst = null;
                while (cur && cur.nodeType === 1 && !inst) {
                  if (cur.__vueParentComponent) inst = cur.__vueParentComponent;
                  else if (cur.__vue__) inst = cur.__vue__;
                  cur = cur.parentElement;
                }
                if (!inst) return null;
                const frames = [];
                let walk = inst;
                let guard = 0;
                while (walk && frames.length < MAX_FRAMES && guard++ < 40) {
                  const type = walk.type || walk.$options || {};
                  const file = typeof type.__file === 'string' ? type.__file : null;
                  const name = cleanStr(type.__name || type.name || (file ? file.split('/').pop()?.replace(/\\.vue$/i, '') : null), 160);
                  if (name || file) {
                    frames.push({
                      name: name || 'Anonymous',
                      source: file ? { file, line: 1, column: 1 } : null
                    });
                  }
                  walk = walk.parent || walk.$parent || null;
                }
                if (!frames.length) return null;
                return {
                  framework: 'vue',
                  componentName: frames[0].name,
                  source: frames[0].source,
                  ownerStack: frames,
                  sourceMapURL: null
                };
              };

              const isSensitiveNode = (node) => {
                if (!node || node.nodeType !== 1) return false;
                if (node.hasAttribute('data-ohm-vault-filled')) return true;
                const tag = node.tagName.toLowerCase();
                if (tag === 'input') {
                  const t = (node.getAttribute('type') || node.type || '').toLowerCase();
                  if (t === 'password') return true;
                  const ac = (node.getAttribute('autocomplete') || '').toLowerCase();
                  if (/current-password|new-password|one-time-code|cc-number|cc-csc|cc-exp/.test(ac)) return true;
                  const nm = ((node.getAttribute('name') || '') + ' ' + (node.getAttribute('id') || '')).toLowerCase();
                  if (/password|passwd|secret|token|api[-_]?key|cvv|cvc|ssn/.test(nm)) return true;
                }
                return false;
              };

              const redactHTML = (el) => {
                let masked = isSensitiveNode(el);
                const clone = el.cloneNode(true);
                const check = (node) => {
                  if (!node || node.nodeType !== 1) return;
                  if (isSensitiveNode(node)) {
                    masked = true;
                    if (node.hasAttribute('value')) node.setAttribute('value', '[REDACTED]');
                    if (node.hasAttribute('data-ohm-vault-filled')) node.textContent = '[REDACTED]';
                  }
                  for (const attr of Array.from(node.attributes || [])) {
                    const name = attr.name.toLowerCase();
                    if (/^(data-token|data-secret|data-api-?key|data-auth)/.test(name)) {
                      masked = true;
                      node.setAttribute(attr.name, '[REDACTED]');
                    } else if (attr.value) {
                      const red = redactText(attr.value);
                      if (red !== attr.value) node.setAttribute(attr.name, red);
                    }
                  }
                  for (const child of Array.from(node.children || [])) check(child);
                };
                check(clone);
                if (isSensitiveNode(el) && clone.tagName.toLowerCase() === 'input') {
                  clone.setAttribute('value', '[REDACTED]');
                }
                let html = redactText(clone.outerHTML || '');
                if (html.length > MAX_HTML) html = html.slice(0, MAX_HTML - 1) + '…';
                return { html, masked };
              };

              const parseColor = (raw) => {
                if (!raw || typeof raw !== 'string') return null;
                const s = raw.trim().toLowerCase();
                if (s === 'transparent') return [0, 0, 0, 0];
                let m = /^rgba?\\(\\s*([\\d.]+)[,\\s]+([\\d.]+)[,\\s]+([\\d.]+)(?:\\s*[,\\/]\\s*([\\d.]+%?))?\\s*\\)$/.exec(s);
                if (m) {
                  let a = 1;
                  if (m[4] !== undefined) a = m[4].endsWith('%') ? parseFloat(m[4]) / 100 : parseFloat(m[4]);
                  return [Number(m[1]), Number(m[2]), Number(m[3]), Math.max(0, Math.min(1, a))];
                }
                m = /^#([0-9a-f]{3,8})$/.exec(s);
                if (m) {
                  const h = m[1];
                  if (h.length === 3) return [parseInt(h[0]+h[0],16), parseInt(h[1]+h[1],16), parseInt(h[2]+h[2],16), 1];
                  if (h.length === 6) return [parseInt(h.slice(0,2),16), parseInt(h.slice(2,4),16), parseInt(h.slice(4,6),16), 1];
                  if (h.length === 8) return [parseInt(h.slice(0,2),16), parseInt(h.slice(2,4),16), parseInt(h.slice(4,6),16), parseInt(h.slice(6,8),16)/255];
                }
                return null;
              };

              const blend = (top, bottom) => {
                const a = top[3] + bottom[3] * (1 - top[3]);
                if (a <= 0) return [0, 0, 0, 0];
                return [
                  (top[0] * top[3] + bottom[0] * bottom[3] * (1 - top[3])) / a,
                  (top[1] * top[3] + bottom[1] * bottom[3] * (1 - top[3])) / a,
                  (top[2] * top[3] + bottom[2] * bottom[3] * (1 - top[3])) / a,
                  a
                ];
              };

              const luminance = ([r, g, b]) => {
                const ch = (v) => {
                  const c = v / 255;
                  return c <= 0.03928 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4);
                };
                return 0.2126 * ch(r) + 0.7152 * ch(g) + 0.0722 * ch(b);
              };

              const formatRGBA = (c) => {
                const r = Math.round(c[0]), g = Math.round(c[1]), b = Math.round(c[2]);
                return c[3] >= 0.999 ? 'rgb(' + r + ', ' + g + ', ' + b + ')' : 'rgba(' + r + ', ' + g + ', ' + b + ', ' + Number(c[3].toFixed(2)) + ')';
              };

              const computeContrast = (el, cs) => {
                const fg = parseColor(cs.color);
                if (!fg) return null;
                let bg = [0, 0, 0, 0];
                let cur = el;
                while (cur && cur.nodeType === 1) {
                  const parsed = parseColor(getComputedStyle(cur).backgroundColor);
                  if (parsed && parsed[3] > 0) {
                    bg = blend(bg, parsed);
                    if (bg[3] >= 0.999) break;
                  }
                  cur = cur.parentElement;
                }
                if (bg[3] < 0.999) bg = blend(bg, [255, 255, 255, 1]);
                const effFg = fg[3] < 0.999 ? blend(fg, bg) : fg;
                const l1 = luminance(effFg), l2 = luminance(bg);
                const ratio = Math.round(((Math.max(l1, l2) + 0.05) / (Math.min(l1, l2) + 0.05)) * 100) / 100;
                const fontSize = parseFloat(cs.fontSize) || 16;
                const fontWeight = parseInt(cs.fontWeight, 10) || 400;
                const isLarge = fontSize >= 24 || (fontSize >= 18.66 && fontWeight >= 700);
                return {
                  ratio,
                  foreground: formatRGBA(effFg),
                  background: formatRGBA(bg),
                  aa: ratio >= (isLarge ? 3.0 : 4.5),
                  aaLarge: ratio >= 3.0,
                  aaa: ratio >= (isLarge ? 4.5 : 7.0)
                };
              };

              const inferRole = (el) => {
                const explicit = cleanStr(el.getAttribute('role'), 64);
                if (explicit) return explicit;
                const tag = el.tagName.toLowerCase();
                if (tag === 'a' && el.hasAttribute('href')) return 'link';
                if (tag === 'button') return 'button';
                if (tag === 'textarea') return 'textbox';
                if (tag === 'img') return 'img';
                if (tag === 'nav') return 'navigation';
                if (tag === 'select') return el.multiple ? 'listbox' : 'combobox';
                if (/^h[1-6]$/.test(tag)) return 'heading';
                if (tag === 'input') {
                  const t = (el.getAttribute('type') || el.type || 'text').toLowerCase();
                  const m = { submit: 'button', reset: 'button', button: 'button', checkbox: 'checkbox', radio: 'radio', search: 'searchbox', range: 'slider' };
                  return m[t] || 'textbox';
                }
                return tag;
              };

              const inferAccessibleName = (el) => {
                const aria = cleanStr(el.getAttribute('aria-label'), 240);
                if (aria) return aria;
                const lby = el.getAttribute('aria-labelledby');
                if (lby) {
                  const txt = lby.split(/\\s+/).map((id) => document.getElementById(id)?.textContent || '').join(' ');
                  const clean = cleanStr(txt, 240);
                  if (clean) return clean;
                }
                if (el.id) {
                  try {
                    const label = document.querySelector('label[for="' + cssEscape(el.id) + '"]');
                    if (label) {
                      const clean = cleanStr(label.textContent, 240);
                      if (clean) return clean;
                    }
                  } catch (_) {}
                }
                if (isSensitiveNode(el)) return '[REDACTED]';
                const alt = cleanStr(el.getAttribute('alt'), 240);
                if (alt) return alt;
                const title = cleanStr(el.getAttribute('title'), 240);
                if (title) return title;
                return cleanStr(el.textContent, 240);
              };

              const el = resolveTarget();
              if (!el) {
                return {
                  found: false, classes: [], ownerStack: [], styles: {}, isPasswordOrVaultMasked: false,
                  error: 'Target element not found.'
                };
              }

              const fw = inspectReact(el) || inspectSvelte(el) || inspectVue(el);
              const dataSource = cleanStr(el.getAttribute('data-source'), 512);
              let fallbackSource = null;
              if (!fw?.source && dataSource) {
                const m = /^(.+?)(?::(\\d+)(?::(\\d+))?)?$/.exec(dataSource);
                if (m) fallbackSource = { file: m[1], line: m[2] ? parseInt(m[2], 10) : null, column: m[3] ? parseInt(m[3], 10) : null };
              }
              const cs = getComputedStyle(el);
              const rect = el.getBoundingClientRect();
              const styles = {
                display: cs.display,
                position: cs.position,
                flexDirection: cs.flexDirection,
                gap: cs.gap,
                padding: cs.padding,
                margin: cs.margin,
                fontSize: cs.fontSize,
                lineHeight: cs.lineHeight,
                fontWeight: cs.fontWeight,
                fontFamily: cs.fontFamily,
                color: cs.color,
                backgroundColor: cs.backgroundColor,
                borderRadius: cs.borderRadius,
                zIndex: cs.zIndex,
                opacity: cs.opacity
              };
              const { html, masked } = redactHTML(el);
              const classes = typeof el.className === 'string'
                ? el.className.split(/\\s+/).filter(Boolean).slice(0, 24)
                : [];
              return {
                found: true,
                tag: el.tagName.toLowerCase(),
                id: cleanStr(el.id, 120),
                classes,
                componentName: fw?.componentName || null,
                framework: fw?.framework || null,
                source: fw?.source || fallbackSource,
                ownerStack: fw?.ownerStack || [],
                testID: cleanStr(el.getAttribute('data-testid'), 160),
                selector: buildSelector(el),
                outerHTML: html,
                bounds: {
                  x: Math.round(rect.x * 100) / 100,
                  y: Math.round(rect.y * 100) / 100,
                  width: Math.round(rect.width * 100) / 100,
                  height: Math.round(rect.height * 100) / 100
                },
                styles,
                role: inferRole(el),
                accessibleName: inferAccessibleName(el),
                contrast: computeContrast(el, cs),
                isPasswordOrVaultMasked: masked,
                sourceMapURL: fw?.sourceMapURL || null
              };
            })()
            """
    }

    /// Loopback / opted-in WebKit dev telemetry script.
    /// Captures console.*, window.onerror, unhandledrejection, fetch/XMLHttpRequest (with real HTTP method,
    /// status, duration, failure, isSameOrigin), and passive LCP/CLS Web Vitals.
    /// Exposes a clean `teardown()` via `Symbol.for('ohm.devTelemetryController')`.
    public static func devTelemetryScript(
        handlerName: String = loopbackHandlerName, maxBytes: Int = maxTelemetryBytes, requireLoopback: Bool = true
    ) -> String {
        let handlerLiteral = ProbeScript.encodeJSONString(handlerName)
        return """
            (() => {
              const CTRL_KEY = Symbol.for('ohm.devTelemetryController');
              if (globalThis[CTRL_KEY]) return false;
              if (\(requireLoopback ? "true" : "false")) {
                const h = (location.hostname || '').toLowerCase().replace(/^\\[|\\]$/g, '');
                const okProto = location.protocol === 'http:' || location.protocol === 'https:';
                const okHost = h === 'localhost' || h.endsWith('.localhost') || h === '::1' || /^127\\.\\d{1,3}\\.\\d{1,3}\\.\\d{1,3}$/.test(h);
                if (!okProto || !okHost) return false;
              }
              const MAX_BYTES = \(maxBytes);
              const HANDLER = \(handlerLiteral);

              const encoder = typeof TextEncoder !== 'undefined' ? new TextEncoder() : null;
              const clamp = (value) => {
                let s = typeof value === 'string' ? value : String(value ?? '');
                if (!s) return '';
                if (encoder && encoder.encode(s).length > MAX_BYTES) {
                  let lo = 0, hi = Math.min(s.length, MAX_BYTES);
                  while (lo < hi) {
                    const mid = (lo + hi + 1) >> 1;
                    if (encoder.encode(s.slice(0, mid)).length <= MAX_BYTES) lo = mid;
                    else hi = mid - 1;
                  }
                  s = s.slice(0, lo);
                } else if (s.length > MAX_BYTES) {
                  s = s.slice(0, MAX_BYTES);
                }
                return s;
              };

              const SENSITIVE_PARAMS = /([?&](?:token|key|api_?key|apikey|access_token|refresh_token|id_token|code|secret|password|passwd|auth|authorization|session|cookie|sig|signature|bearer|client_secret)=)[^&#\\s"']*/gi;
              const scrub = (raw) => {
                if (raw === null || raw === undefined) return '';
                let s = String(raw);
                s = s.replace(/-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[\\s\\S]*?(?:-----END [A-Z0-9 ]*PRIVATE KEY-----|$)/g, '[REDACTED]');
                s = s.replace(/\\b(?:gh[pousr]|github_pat)_[A-Za-z0-9_]{20,}/g, '[REDACTED]');
                s = s.replace(/\\bsk-(?:ant-|proj-)?(?=[A-Za-z0-9_-]*[0-9])[A-Za-z0-9_-]{20,}/g, '[REDACTED]');
                s = s.replace(/\\bAIza[0-9A-Za-z_-]{30,}/g, '[REDACTED]');
                s = s.replace(/\\bxox[abposr]-[A-Za-z0-9-]{10,}/g, '[REDACTED]');
                s = s.replace(/\\b(?:AKIA|ASIA)[0-9A-Z]{16}\\b/g, '[REDACTED]');
                s = s.replace(/\\b(Bearer|Basic)\\s+[A-Za-z0-9._~+\\/=-]{16,}/gi, '$1 [REDACTED]');
                s = s.replace(/\\b(Authorization|Cookie|Set-Cookie|X-API-Key)\\s*[:=]\\s*[^\\r\\n,;]+/gi, '$1: [REDACTED]');
                s = s.replace(SENSITIVE_PARAMS, '$1[REDACTED]');
                try {
                  const pwInputs = document.querySelectorAll('input[type="password"], [data-ohm-vault-filled]');
                  for (const node of pwInputs) {
                    const v = node.value;
                    if (typeof v === 'string' && v.length >= 4 && s.includes(v)) {
                      s = s.split(v).join('[REDACTED]');
                    }
                  }
                } catch (_) {}
                return clamp(s);
              };

              const isHydration = (text) => {
                const l = String(text || '').toLowerCase();
                return l.includes('hydration failed') ||
                  l.includes('hydration completed but contains mismatches') ||
                  l.includes('hydration node mismatch') ||
                  l.includes('hydration_mismatch') ||
                  l.includes('hydration mismatch') ||
                  l.includes('text content does not match') ||
                  l.includes("didn't match") ||
                  l.includes('did not match') ||
                  l.includes('minified react error #418') ||
                  l.includes('minified react error #419') ||
                  l.includes('minified react error #422') ||
                  l.includes('minified react error #423') ||
                  l.includes('minified react error #425');
              };

              const isSameOriginURL = (urlStr) => {
                try { return new URL(urlStr, location.href).origin === location.origin; } catch (_) { return false; }
              };

              const formatArg = (arg) => {
                if (typeof arg === 'string') return arg;
                if (arg instanceof Error) return arg.message || String(arg);
                try { return JSON.stringify(arg); } catch (_) { return String(arg); }
              };

              const post = (payload) => {
                try {
                  globalThis.webkit?.messageHandlers?.[HANDLER]?.postMessage(payload);
                } catch (_) {}
              };

              const parseFirstFrame = (stack) => {
                if (typeof stack !== 'string') return { source: null, line: 0 };
                const lines = stack.split(/\\r?\\n/);
                for (const line of lines) {
                  const t = line.trim();
                  if (!t || t === 'Error') continue;
                  let m = /\\(?([^\\s()]+):(\\d+):(\\d+)\\)?$/.exec(t);
                  if (m) return { source: scrub(m[1]), line: parseInt(m[2], 10) || 0 };
                }
                return { source: null, line: 0 };
              };

              // Patch console methods (saved for exact teardown).
              const origConsole = {};
              const levels = ['error', 'warn', 'log', 'info', 'debug'];
              for (const lvl of levels) {
                origConsole[lvl] = console[lvl];
                const mapped = lvl === 'warn' ? 'warning' : lvl;
                console[lvl] = function ohmConsoleHook(...args) {
                  try {
                    const text = scrub(args.map(formatArg).join(' '));
                    const errArg = args.find((a) => a instanceof Error);
                    const stack = errArg && typeof errArg.stack === 'string' ? scrub(errArg.stack) : null;
                    const frame = errArg ? parseFirstFrame(errArg.stack) : { source: null, line: 0 };
                    post({
                      kind: 'console',
                      level: mapped,
                      text,
                      source: frame.source,
                      line: frame.line,
                      stack,
                      isHydrationError: isHydration(text)
                    });
                  } catch (_) {}
                  return origConsole[lvl].apply(this, args);
                };
              }

              // Named error listeners (cleanly removed on teardown).
              const onError = (event) => {
                const text = scrub(String(event.message || 'Error'));
                const stack = event.error && typeof event.error.stack === 'string' ? scrub(event.error.stack) : null;
                post({
                  kind: 'console',
                  level: 'error',
                  text,
                  source: event.filename ? scrub(event.filename) : null,
                  line: event.lineno || 0,
                  stack,
                  isHydrationError: isHydration(text)
                });
              };
              const onRejection = (event) => {
                const rawMsg = event.reason?.message ?? event.reason;
                const text = scrub('Uncaught (in promise) ' + String(rawMsg));
                const stack = event.reason && typeof event.reason.stack === 'string' ? scrub(event.reason.stack) : null;
                post({
                  kind: 'console',
                  level: 'error',
                  text,
                  source: null,
                  line: 0,
                  stack,
                  isHydrationError: isHydration(text)
                });
              };
              addEventListener('error', onError);
              addEventListener('unhandledrejection', onRejection);

              // Wrap fetch (never reads bodies or headers).
              const origFetch = typeof globalThis.fetch === 'function' ? globalThis.fetch : null;
              if (origFetch) {
                globalThis.fetch = function ohmFetchHook(input, init) {
                  const rawURL = typeof input === 'string' ? input : (input && typeof input.url === 'string' ? input.url : String(input));
                  const method = String((init && init.method) || (input && typeof input.method === 'string' ? input.method : 'GET')).toUpperCase();
                  const startWall = Date.now();
                  const startPerf = performance.now();
                  const sameOrigin = isSameOriginURL(rawURL);
                  const safeURL = scrub(rawURL);
                  return origFetch.apply(this, arguments).then((response) => {
                    post({
                      kind: 'network',
                      method,
                      url: safeURL,
                      type: 'fetch',
                      status: response ? response.status : 0,
                      duration: Math.max(0, performance.now() - startPerf),
                      bytes: 0,
                      start: startWall,
                      failure: null,
                      isSameOrigin: sameOrigin
                    });
                    return response;
                  }, (err) => {
                    post({
                      kind: 'network',
                      method,
                      url: safeURL,
                      type: 'fetch',
                      status: 0,
                      duration: Math.max(0, performance.now() - startPerf),
                      bytes: 0,
                      start: startWall,
                      failure: scrub(err?.message || String(err || 'Network error')),
                      isSameOrigin: sameOrigin
                    });
                    throw err;
                  });
                };
              }

              // Wrap XMLHttpRequest via WeakMap (zero custom properties on XHR instances).
              const origXHROpen = typeof XMLHttpRequest !== 'undefined' ? XMLHttpRequest.prototype.open : null;
              const origXHRSend = typeof XMLHttpRequest !== 'undefined' ? XMLHttpRequest.prototype.send : null;
              const xhrMeta = new WeakMap();
              if (origXHROpen && origXHRSend) {
                XMLHttpRequest.prototype.open = function ohmXHROpen(method, url) {
                  try {
                    const rawURL = String(url ?? '');
                    xhrMeta.set(this, {
                      method: String(method || 'GET').toUpperCase(),
                      url: scrub(rawURL),
                      isSameOrigin: isSameOriginURL(rawURL),
                      startWall: 0,
                      startPerf: 0
                    });
                  } catch (_) {}
                  return origXHROpen.apply(this, arguments);
                };
                XMLHttpRequest.prototype.send = function ohmXHRSend() {
                  const meta = xhrMeta.get(this);
                  if (meta) {
                    meta.startWall = Date.now();
                    meta.startPerf = performance.now();
                    let failedText = null;
                    const onErr = () => { failedText = 'Network error'; };
                    const onAbort = () => { failedText = 'Aborted'; };
                    const onTimeout = () => { failedText = 'Timeout'; };
                    const onLoadEnd = () => {
                      this.removeEventListener('error', onErr);
                      this.removeEventListener('abort', onAbort);
                      this.removeEventListener('timeout', onTimeout);
                      this.removeEventListener('loadend', onLoadEnd);
                      post({
                        kind: 'network',
                        method: meta.method,
                        url: meta.url,
                        type: 'xmlhttprequest',
                        status: this.status || 0,
                        duration: Math.max(0, performance.now() - meta.startPerf),
                        bytes: 0,
                        start: meta.startWall,
                        failure: failedText,
                        isSameOrigin: meta.isSameOrigin
                      });
                    };
                    this.addEventListener('error', onErr);
                    this.addEventListener('abort', onAbort);
                    this.addEventListener('timeout', onTimeout);
                    this.addEventListener('loadend', onLoadEnd);
                  }
                  return origXHRSend.apply(this, arguments);
                };
              }

              // Passive Web Vitals (LCP & CLS).
              const observers = [];
              let clsValue = 0;
              if (typeof PerformanceObserver === 'function') {
                try {
                  const lcpObs = new PerformanceObserver((list) => {
                    const entries = list.getEntries();
                    const last = entries[entries.length - 1];
                    if (last && typeof last.startTime === 'number') {
                      post({ kind: 'vital', vitalName: 'LCP', vitalValue: Math.round(last.startTime * 100) / 100 });
                    }
                  });
                  lcpObs.observe({ type: 'largest-contentful-paint', buffered: true });
                  observers.push(lcpObs);
                } catch (_) {}
                try {
                  const clsObs = new PerformanceObserver((list) => {
                    for (const entry of list.getEntries()) {
                      if (!entry.hadRecentInput && typeof entry.value === 'number') {
                        clsValue += entry.value;
                        post({ kind: 'vital', vitalName: 'CLS', vitalValue: Math.round(clsValue * 10000) / 10000 });
                      }
                    }
                  });
                  clsObs.observe({ type: 'layout-shift', buffered: true });
                  observers.push(clsObs);
                } catch (_) {}
              }

              const teardown = () => {
                for (const lvl of levels) {
                  if (origConsole[lvl]) console[lvl] = origConsole[lvl];
                }
                removeEventListener('error', onError);
                removeEventListener('unhandledrejection', onRejection);
                if (origFetch) globalThis.fetch = origFetch;
                if (origXHROpen) XMLHttpRequest.prototype.open = origXHROpen;
                if (origXHRSend) XMLHttpRequest.prototype.send = origXHRSend;
                for (const obs of observers) {
                  try { obs.disconnect(); } catch (_) {}
                }
                observers.length = 0;
                delete globalThis[CTRL_KEY];
                return true;
              };

              Object.defineProperty(globalThis, CTRL_KEY, {
                value: { teardown },
                configurable: true,
                enumerable: false,
                writable: false
              });
              return true;
            })()
            """
    }

    public static func devTelemetryTeardownScript() -> String {
        """
        (() => {
          const CTRL_KEY = Symbol.for('ohm.devTelemetryController');
          const ctrl = globalThis[CTRL_KEY];
          if (ctrl && typeof ctrl.teardown === 'function') return Boolean(ctrl.teardown());
          return false;
        })()
        """
    }
}
