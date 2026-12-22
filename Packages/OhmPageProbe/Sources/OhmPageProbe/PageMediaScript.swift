import Foundation

/// One video or audio of a page, as its element says it is now.
public struct PageMediaItem: Codable, Sendable, Hashable {
    /// One caption, subtitle or chapter track the page lists.
    public struct Track: Codable, Sendable, Hashable {
        public let kind: String
        public let label: String
        public let language: String
    }

    /// `video` or `audio`.
    public let kind: String
    public let label: String?
    /// Seconds, or nil while the page hasn't loaded it or for a live stream.
    public let duration: Double?
    public let position: Double
    public let isPaused: Bool
    public let isMuted: Bool
    public let tracks: [Track]
}

/// The captions of a page's main media, read from the tracks the page offers.
public struct PageTranscript: Codable, Sendable, Hashable {
    /// Words spoken from `at` seconds on.
    public struct Cue: Codable, Sendable, Hashable {
        public let at: Double
        public let text: String

        public init(at: Double, text: String) {
            self.at = at
            self.text = text
        }
    }

    public let url: String
    public let title: String
    public let duration: Double?
    public let language: String?
    /// Every track the page lists, whether or not its text could be read.
    public let tracks: [PageMediaItem.Track]
    public let cues: [Cue]
    /// Where to read on from, when the transcript is longer than one answer.
    public let nextOffset: Int?

    public init(
        url: String, title: String, duration: Double?, language: String?, tracks: [PageMediaItem.Track], cues: [Cue],
        nextOffset: Int?
    ) {
        self.url = url
        self.title = title
        self.duration = duration
        self.language = language
        self.tracks = tracks
        self.cues = cues
        self.nextOffset = nextOffset
    }

    public init?(decoding raw: Any?) {
        guard let raw, JSONSerialization.isValidJSONObject(raw),
            let data = try? JSONSerialization.data(withJSONObject: raw),
            let value = try? JSONDecoder().decode(Self.self, from: data)
        else { return nil }
        self = value
    }
}

/// Reads a page's media without playing it, showing its captions or changing which of its tracks is on.
public enum PageMediaScript {
    /// The page's media, the one the person most likely means first: playing, then largest on screen.
    static let mainMediaJSHelper = """
          const mediaEnd = (m) => Number.isFinite(m.duration) ? m.duration : (m.duration === Infinity && m.seekable.length ? m.seekable.end(m.seekable.length - 1) : 0);
          const pageMedia = () => {
            const found = [];
            const collect = (root) => {
              found.push(...root.querySelectorAll('video, audio'));
              for (const el of root.querySelectorAll('*')) {
                if (el.shadowRoot) collect(el.shadowRoot);
                if (el.tagName === 'IFRAME') { try { if (el.contentDocument) collect(el.contentDocument); } catch (_) {} }
              }
            };
            collect(document);
            const weight = (m) => { const r = m.getBoundingClientRect(); return (m.paused || m.ended ? 0 : 1e9) + (m.currentTime > 0 ? 1e8 : 0) + r.width * r.height + (mediaEnd(m) > 0 ? 1 : 0); };
            return found.map((m) => [m, weight(m)]).sort((a, b) => b[1] - a[1]).map((pair) => pair[0]);
          };
          const mediaTracks = (m) => Array.from(m.textTracks || []).map((t) => ({ kind: t.kind || 'subtitles', label: t.label || '', language: t.language || '' }));
        """

    /// The page's media as `PageMediaItem` values.
    static let summaryJSHelper = """
          const describeMedia = () => pageMedia().slice(0, 8).map((m) => ({
            kind: m.tagName.toLowerCase(), label: (m.getAttribute('aria-label') || m.title || '').slice(0, 200) || null,
            duration: Number.isFinite(m.duration) ? m.duration : null, position: m.currentTime || 0,
            isPaused: m.paused, isMuted: m.muted, tracks: mediaTracks(m).slice(0, 60)
          }));
        """

    /// How long the page's longest media runs, in seconds, or 0.
    public static let longestDurationScript = """
        (() => {
        \(mainMediaJSHelper)
          return Math.max(0, ...pageMedia().map(mediaEnd));
        })()
        """

    /// Mutes and pauses whatever the document plays, now and later, for a copy of a page nobody hears.
    public static let silenceScript = """
        (() => {
          if (globalThis.__ohmSilenced) return true;
          globalThis.__ohmSilenced = true;
          const hush = (m) => { if (m && m.tagName && /^(VIDEO|AUDIO)$/.test(m.tagName)) { m.muted = true; m.pause(); } };
          for (const kind of ['play', 'playing', 'volumechange']) {
            document.addEventListener(kind, (e) => { if (kind !== 'volumechange' || !e.target.muted) hush(e.target); }, true);
          }
          document.querySelectorAll('video, audio').forEach(hush);
          return true;
        })()
        """

    /// The captions of the page's main media in `language`, or its first language, from character `offset` on. It
    /// reads the tracks' own files and cues already loaded; a track that is off stays off.
    public static func transcriptScript(language: String?, offset: Int, maxChars: Int) -> String {
        let wanted = (try? JSONEncoder().encode(language)).map { String(decoding: $0, as: UTF8.self) } ?? "null"
        return """
            (async () => {
              const WANTED = \(wanted), OFFSET = \(max(0, offset)), MAX_CHARS = \(min(max(maxChars, 1_000), 60_000));
            \(mainMediaJSHelper)
              const all = pageMedia();
              const media = all.find((m) => m.textTracks && m.textTracks.length) || all[0];
              const answer = (language, cues, nextOffset) => ({ url: location.href, title: document.title,
                duration: media && Number.isFinite(media.duration) ? media.duration : null, language, tracks: media ? mediaTracks(media) : [], cues, nextOffset });
              if (!media) return answer(null, [], null);

              const words = (raw) => {
                const el = document.createElement('textarea');
                el.innerHTML = String(raw).replace(/<[^>]*>/g, '');
                return el.value.replace(/\\s+/g, ' ').trim();
              };
              const clock = (raw) => raw.replace(',', '.').split(':').reduce((sum, part) => sum * 60 + parseFloat(part), 0);
              const parse = (vtt) => vtt.replace(/\\r\\n?/g, '\\n').split(/\\n{2,}/).flatMap((block) => {
                const lines = block.split('\\n');
                const at = lines.findIndex((line) => line.includes('-->'));
                const start = at < 0 ? NaN : clock(lines[at].split('-->')[0].trim());
                return Number.isFinite(start) ? [{ at: start, text: words(lines.slice(at + 1).join(' ')) }] : [];
              });
              const read = async (track) => {
                const element = Array.from(media.querySelectorAll('track')).find((el) => el.track === track);
                if (element?.src) {
                  try {
                    const reply = await fetch(element.src, { credentials: media.crossOrigin === 'use-credentials' ? 'include' : 'same-origin', signal: AbortSignal.timeout(8000) });
                    const cues = reply.ok ? parse(await reply.text()) : [];
                    if (cues.length) return cues;
                  } catch (_) {}
                }
                return Array.from(track.cues || []).map((cue) => ({ at: cue.startTime, text: words(cue.text || '') }));
              };

              const speech = Array.from(media.textTracks || []).filter((t) => t.kind === 'captions' || t.kind === 'subtitles' || !t.kind);
              const base = (code) => String(code || '').toLowerCase().split('-')[0];
              const rank = (t) => (WANTED && t.language.toLowerCase() === WANTED.toLowerCase() ? 4 : 0) + (WANTED && base(t.language) === base(WANTED) ? 2 : 0) + (t.mode === 'showing' ? 1 : 0);
              const ordered = speech.map((t, i) => [t, rank(t), i]).sort((a, b) => b[1] - a[1] || a[2] - b[2]).map((entry) => entry[0]);
              for (const track of ordered) {
                const cues = await read(track);
                // Rolling captions repeat the line before; each thing said is kept once, in runs long enough to read.
                const runs = [];
                let previous = '';
                for (const cue of cues) {
                  if (!cue.text || cue.text === previous) continue;
                  const fresh = previous && cue.text.startsWith(previous) ? cue.text.slice(previous.length).trim() : cue.text;
                  previous = cue.text;
                  const run = runs[runs.length - 1];
                  if (run && cue.at - run.at < 12 && run.text.length + fresh.length < 240) run.text += ' ' + fresh;
                  else runs.push({ at: Math.floor(cue.at), text: fresh });
                }
                if (!runs.length) continue;
                const page = [];
                let position = 0;
                for (const run of runs) {
                  const size = run.text.length + 1;
                  if (position >= OFFSET) {
                    if (page.length && position + size - OFFSET > MAX_CHARS) return answer(track.language || null, page, position);
                    page.push(run);
                  }
                  position += size;
                }
                return answer(track.language || null, page, null);
              }
              return answer(null, [], null);
            })()
            """
    }
}
