import Foundation

/// One structured API response captured by the page-world network tap, already redacted and size-bounded.
public struct NetworkTapEntry: Sendable, Codable, Equatable {
    public let id: Int
    public let url: String
    public let method: String
    public let status: Int
    /// Lowercased media type without parameters (`application/json`).
    public let contentType: String
    /// Redacted response body (JSON is re-serialized compactly), capped near `maxBodyBytes` UTF-8 bytes.
    public let bodyPreview: String
    /// UTF-8 size of the original, unredacted response body.
    public let byteLength: Int
    /// Page clock (`performance.timeOrigin + performance.now()`) when the body finished reading.
    public let timestampMs: Double
    public let redactedSecretCount: Int
    public let isGraphQL: Bool

    public init(
        id: Int,
        url: String,
        method: String,
        status: Int,
        contentType: String,
        bodyPreview: String,
        byteLength: Int,
        timestampMs: Double,
        redactedSecretCount: Int,
        isGraphQL: Bool
    ) {
        self.id = id
        self.url = url
        self.method = method
        self.status = status
        self.contentType = contentType
        self.bodyPreview = bodyPreview
        self.byteLength = byteLength
        self.timestampMs = timestampMs
        self.redactedSecretCount = redactedSecretCount
        self.isGraphQL = isGraphQL
    }
}

/// An agent observation that fuses the accessibility snapshot with the structured API payloads behind it.
public struct FusedPageObservation: Sendable, Codable, Equatable {
    public let snapshot: PageSnapshot
    public let networkEntries: [NetworkTapEntry]

    public init(snapshot: PageSnapshot, networkEntries: [NetworkTapEntry]) {
        self.snapshot = snapshot
        self.networkEntries = networkEntries
    }

    /// Rough token cost of `fusionSummary()` (characters / 4).
    public var estimatedTokens: Int {
        NetworkTapScript.estimateTokens(fusionSummary())
    }

    /// Compact agent-ready text: page header, AX tree, then the latest response per (method, URL).
    /// Same-origin URLs (API responses and link `href`s) are shortened to their path to save tokens.
    public func fusionSummary() -> String {
        var seen = Set<String>()
        let latest = networkEntries.reversed().filter { seen.insert("\($0.method) \($0.url)").inserted }.reversed()
        let origin = snapshot.origin.isEmpty || snapshot.origin == "null" ? nil : snapshot.origin

        var lines = ["page: \(snapshot.title) | \(snapshot.url)"]
        lines.append("ax tree (gen \(snapshot.generation)\(snapshot.truncated ? ", truncated" : "")):")
        lines.append(
            origin.map { snapshot.tree.replacingOccurrences(of: " href=\"\($0)/", with: " href=\"/") } ?? snapshot.tree)
        lines.append("api responses (\(latest.count)):")
        for entry in latest {
            var url = entry.url
            if let origin, url.hasPrefix(origin + "/") {
                url.removeFirst(origin.count)
            }
            var header = "[n\(entry.id)] \(entry.method) \(entry.status) \(url) \(entry.contentType) \(entry.byteLength)B"
            if entry.isGraphQL { header += " graphql" }
            if entry.redactedSecretCount > 0 { header += " redacted=\(entry.redactedSecretCount)" }
            lines.append(header)
            lines.append(entry.bodyPreview)
        }
        return lines.joined(separator: "\n")
    }
}

/// Page-world JavaScript generators and decoders for the network JSON/GraphQL tap.
///
/// The tap must run in `WKContentWorld.page` (ideally as an `.atDocumentStart` user script) because it
/// wraps the page's own `fetch` and `XMLHttpRequest`. It stores only redacted response bodies, never
/// request or response headers, so nothing in `window.__ohmNetTap` exceeds what the page already holds.
public enum NetworkTapScript {
    /// Rough LLM token estimate (characters / 4) shared by fused observations and baselines.
    public static func estimateTokens(_ text: String) -> Int {
        text.count / 4
    }

    /// Idempotent interceptor. Re-running it only updates the caps and returns `"already-installed"`.
    public static func installScript(maxEntries: Int = 24, maxBodyBytes: Int = 8192) -> String {
        #"""
        (() => {
          const MAX_ENTRIES = Math.max(1, \#(max(1, maxEntries)));
          const MAX_BODY = Math.max(256, \#(max(256, maxBodyBytes)));
          const existing = window.__ohmNetTap;
          if (existing && existing.version === 1) {
            existing.maxEntries = MAX_ENTRIES;
            existing.maxBody = MAX_BODY;
            while (existing.entries.length > MAX_ENTRIES) existing.entries.shift();
            return 'already-installed';
          }
          const tap = { version: 1, entries: [], nextId: 1, maxEntries: MAX_ENTRIES, maxBody: MAX_BODY };
          try {
            Object.defineProperty(window, '__ohmNetTap', { value: tap, configurable: false, enumerable: false, writable: false });
          } catch (_) {
            return 'unavailable';
          }

          const R = '[REDACTED]';
          const PARSE_LIMIT = 2000000;
          const enc = new TextEncoder();
          const dec = new TextDecoder();
          const now = () => performance.timeOrigin + performance.now();

          const SKIP_URL = /\.(png|jpe?g|gif|webp|avif|svg|ico|bmp|woff2?|ttf|otf|eot|css|m?js|map|wasm|mp4|webm|mp3|wav|ogg|pdf|zip|webmanifest)(\?|#|$)/i;
          const ANALYTICS_URL = /google-analytics|googletagmanager|doubleclick|googlesyndication|facebook\.com\/tr|connect\.facebook\.net|segment\.(io|com)|mixpanel|amplitude|hotjar|fullstory|sentry|datadoghq|newrelic|nr-data|clarity\.ms|plausible|posthog|heapanalytics|optimizely|bat\.bing|\/(collect|beacon|pixel|telemetry|analytics|track|rum)(\/|\?|#|$)/i;
          const API_TYPE = /json|graphql|^text\/(plain|csv|xml)$|^application\/xml$/;

          const absURL = (u) => { try { return new URL(String(u), location.href).href; } catch (_) { return String(u); } };
          const baseType = (ct) => String(ct || '').split(';')[0].trim().toLowerCase();
          const skippedURL = (url) => SKIP_URL.test(url) || ANALYTICS_URL.test(url);
          const shouldCapture = (url, ct) => API_TYPE.test(ct) && !skippedURL(url);

          const SECRET_KEY = /passw(or)?d|passphrase|secret|apikey|accesstoken|refreshtoken|idtoken|authtoken|sessiontoken|sessionid|csrftoken|xsrftoken|bearer|authorization|cookie|ssn$|socialsecurity|cvv|cvc|cardnumber|creditcard|ccnumber|privatekey/;
          const NON_ALNUM = /[^a-z0-9]/g;
          const BENIGN_TOKEN = /(page|cursor|next|prev|continuation|sync)token$/;
          // API payloads repeat the same few keys in every row, so each key is classified once.
          const secretKeyCache = new Map();
          const isSecretKey = (k) => {
            let secret = secretKeyCache.get(k);
            if (secret === undefined) {
              const n = String(k).toLowerCase().replace(NON_ALNUM, '');
              secret = SECRET_KEY.test(n) || (n.endsWith('token') && !BENIGN_TOKEN.test(n));
              if (secretKeyCache.size < 4096) secretKeyCache.set(k, secret);
            }
            return secret;
          };
          const BEARER = /\bBearer\s+(?!\[REDACTED\])[A-Za-z0-9._~+\/=-]{8,}/gi;
          const JWT = /\beyJ[A-Za-z0-9_-]{4,}\.[A-Za-z0-9_-]{4,}\.[A-Za-z0-9_-]*/g;
          const TEXT_KV = /(["']?)([A-Za-z0-9_-]*(?:passw(?:or)?d|passphrase|secret|token|api[_-]?key|ssn|cvv|cvc|card_?number|credit_?card|authorization|cookie))\1(\s*[:=]\s*)(?:"((?:[^"\\]|\\.)*)("|$)|'([^']*)('|$)|(?!\[REDACTED\]|Bearer \[REDACTED\])([^\s"'&,;{}\[\]]+))/gi;

          // Every substring BEARER, JWT, or TEXT_KV needs to match; strings without one skip all three passes.
          const SECRET_HINT = /bearer|eyj|passw|passphrase|secret|token|api[_-]?key|ssn|cvv|cvc|card_?number|credit_?card|authorization|cookie/i;
          const redactText = (s, box) => {
            if (!SECRET_HINT.test(s)) return s;
            let out = s.replace(BEARER, () => { box.n++; return 'Bearer ' + R; });
            out = out.replace(JWT, () => { box.n++; return R; });
            out = out.replace(TEXT_KV, (m, q, key, sep, dq, dqEnd, sq, sqEnd, bare) => {
              const value = dq !== undefined ? dq : (sq !== undefined ? sq : bare);
              if (!value || value.includes(R)) return m;
              box.n++;
              if (dq !== undefined) return q + key + q + sep + '"' + R + dqEnd;
              if (sq !== undefined) return q + key + q + sep + "'" + R + sqEnd;
              return q + key + q + sep + R;
            });
            return out;
          };

          const redactValue = (v, box, depth) => {
            if (depth > 64) return R;
            if (typeof v === 'string') return redactText(v, box);
            if (Array.isArray(v)) return v.map((x) => redactValue(x, box, depth + 1));
            if (v && typeof v === 'object') {
              const out = {};
              for (const k of Object.keys(v)) {
                const x = v[k];
                if (isSecretKey(k) && x !== null && x !== '' && typeof x !== 'boolean') {
                  box.n++;
                  out[k] = R;
                } else {
                  out[k] = redactValue(x, box, depth + 1);
                }
              }
              return out;
            }
            return v;
          };

          const clipBytes = (s, max) => {
            if (s.length * 3 <= max) return s;
            const bytes = enc.encode(s);
            if (bytes.length <= max) return s;
            let out = dec.decode(bytes.subarray(0, max));
            if (out.endsWith('�')) out = out.slice(0, -1);
            return out;
          };

          const looksGraphQLBody = (body) => {
            if (typeof body !== 'string' || body.length > 65536) return false;
            const t = body.trim();
            if (t[0] !== '{' && t[0] !== '[') return false;
            try {
              const parsed = JSON.parse(t);
              const op = Array.isArray(parsed) ? parsed[0] : parsed;
              if (!op || typeof op !== 'object') return false;
              if (typeof op.query === 'string' && /^\s*(query|mutation|subscription|fragment|\{)/.test(op.query)) return true;
              return Boolean(op.extensions && op.extensions.persistedQuery);
            } catch (_) {
              return false;
            }
          };
          const isGraphQL = (url, ct, reqBody) =>
            /graphql/.test(ct) || /\/(graphql|gql)(\/|\?|#|$)/i.test(url) || looksGraphQLBody(reqBody);

          const FIRST_NON_SPACE = /\S/;
          const record = (url, method, status, ct, text, reqBody) => {
            const box = { n: 0 };
            const byteLength = enc.encode(text).length;
            const max = tap.maxBody;
            let body;
            let truncated = false;
            const head = FIRST_NON_SPACE.exec(text)?.[0];
            if (byteLength <= PARSE_LIMIT && (head === '{' || head === '[')) {
              try { body = JSON.stringify(redactValue(JSON.parse(text), box, 0)); } catch (_) {}
            }
            if (body === undefined) {
              const src = text.length > max ? text.slice(0, max) : text;
              truncated = src.length < text.length;
              body = redactText(src, box);
            }
            const clipped = clipBytes(body, max);
            if (clipped.length < body.length) truncated = true;
            tap.entries.push({
              id: tap.nextId++,
              url,
              method,
              status,
              contentType: ct,
              bodyPreview: truncated ? clipped + ' …[truncated]' : clipped,
              byteLength,
              timestampMs: now(),
              redactedSecretCount: box.n,
              isGraphQL: isGraphQL(url, ct, reqBody)
            });
            while (tap.entries.length > tap.maxEntries) tap.entries.shift();
          };

          const origFetch = window.fetch;
          if (typeof origFetch === 'function') {
            window.fetch = function (input, init) {
              let url = '';
              let method = 'GET';
              let bodyPromise = null;
              let skip = false;
              try {
                const isRequest = typeof Request !== 'undefined' && input instanceof Request;
                url = absURL(isRequest ? input.url : input);
                // Assets and analytics beacons never reach the buffer: skip them before any body is cloned.
                skip = skippedURL(url);
                method = String((init && init.method) || (isRequest && input.method) || 'GET').toUpperCase();
                if (skip) {
                  // Nothing to read.
                } else if (init && typeof init.body === 'string') {
                  bodyPromise = Promise.resolve(init.body);
                } else if (isRequest && !(init && 'body' in init) && method !== 'GET' && method !== 'HEAD') {
                  bodyPromise = input.clone().text().catch(() => null);
                }
              } catch (_) {}
              const result = origFetch.apply(this, arguments);
              if (skip) return result;
              result.then((res) => {
                try {
                  if (method === 'HEAD' || res.type === 'opaque' || res.type === 'opaqueredirect') return;
                  if (res.status === 204 || res.status === 304) return;
                  const finalURL = res.url || url;
                  const ct = baseType(res.headers.get('content-type'));
                  if (!shouldCapture(finalURL, ct)) return;
                  const copy = res.clone();
                  Promise.all([copy.text(), bodyPromise || Promise.resolve(null)])
                    .then(([text, reqBody]) => record(finalURL, method, res.status, ct, text, reqBody))
                    .catch(() => {});
                } catch (_) {}
              }, () => {});
              return result;
            };
          }

          const XHR = window.XMLHttpRequest && window.XMLHttpRequest.prototype;
          if (XHR) {
            const xhrMeta = new WeakMap();
            const hooked = new WeakSet();
            const origOpen = XHR.open;
            const origSend = XHR.send;
            const onDone = (xhr, meta) => {
              if (xhr.status === 0 || xhr.status === 204 || xhr.status === 304 || meta.method === 'HEAD') return;
              const finalURL = xhr.responseURL || meta.url;
              const ct = baseType(xhr.getResponseHeader('content-type'));
              if (!shouldCapture(finalURL, ct)) return;
              const rt = xhr.responseType;
              let text;
              if (rt === '' || rt === 'text') text = xhr.responseText;
              else if (rt === 'json') text = xhr.response == null ? '' : JSON.stringify(xhr.response);
              else return;
              record(finalURL, meta.method, xhr.status, ct, text, meta.reqBody);
            };
            // Hooked at the first open(): readyState 4 fires before load/loadend, so the response is read
            // before page handlers resolve promises whose continuations may reopen (and reset) this XHR.
            XHR.open = function (method, url) {
              try {
                xhrMeta.set(this, { method: String(method || 'GET').toUpperCase(), url: absURL(url), sent: false, done: false, reqBody: null });
                if (!hooked.has(this)) {
                  hooked.add(this);
                  this.addEventListener('readystatechange', function () {
                    if (this.readyState !== 4) return;
                    const m = xhrMeta.get(this);
                    if (!m || !m.sent || m.done) return;
                    m.done = true;
                    try { onDone(this, m); } catch (_) {}
                  });
                }
              } catch (_) {}
              return origOpen.apply(this, arguments);
            };
            XHR.send = function (body) {
              try {
                const meta = xhrMeta.get(this);
                if (meta) {
                  meta.sent = true;
                  meta.reqBody = typeof body === 'string' ? body : null;
                }
              } catch (_) {}
              return origSend.apply(this, arguments);
            };
          }
          return 'installed';
        })()
        """#
    }

    /// Returns a JSON array string of captured entries newer than `sinceMs` whose URL contains `urlContains`.
    /// Run in `WKContentWorld.page`; returns `"[]"` when the tap is not installed.
    public static func readScript(sinceMs: Double? = nil, urlContains: String? = nil) -> String {
        let since = sinceMs.map { "\($0)" } ?? "null"
        let needle = urlContains.flatMap(jsonLiteral) ?? "null"
        return """
        (() => {
          const tap = window.__ohmNetTap;
          if (!tap || !Array.isArray(tap.entries)) return '[]';
          const since = \(since);
          const needle = \(needle);
          return JSON.stringify(tap.entries.filter((e) =>
            (since === null || e.timestampMs > since) && (needle === null || String(e.url).includes(needle))));
        })()
        """
    }

    /// Empties the ring buffer and returns how many entries were dropped. Run in `WKContentWorld.page`.
    public static func clearScript() -> String {
        """
        (() => {
          const tap = window.__ohmNetTap;
          if (!tap || !Array.isArray(tap.entries)) return 0;
          const n = tap.entries.length;
          tap.entries.length = 0;
          return n;
        })()
        """
    }

    /// Decodes `readScript` output, dropping malformed entries (the buffer lives in the page world).
    public static func decodeEntries(fromJSON json: String) -> [NetworkTapEntry] {
        guard let rows = try? JSONDecoder().decode([LossyEntry].self, from: Data(json.utf8)) else { return [] }
        return rows.compactMap(\.entry)
    }

    private struct LossyEntry: Decodable {
        let entry: NetworkTapEntry?
        init(from decoder: any Decoder) throws {
            entry = try? NetworkTapEntry(from: decoder)
        }
    }

    private static func jsonLiteral(_ string: String) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: string, options: .fragmentsAllowed) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
