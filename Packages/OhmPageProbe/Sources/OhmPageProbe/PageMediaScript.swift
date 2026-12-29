import Foundation

/// One video or audio of a page, as its element says it is now.
public struct PageMediaItem: Codable, Sendable, Hashable {
    /// One caption, subtitle or chapter track the page lists.
    public struct Track: Codable, Sendable, Hashable {
        public let kind: String
        public let label: String
        public let language: String

        public func redacting(_ transform: (String) -> String) -> Self {
            Self(kind: kind, label: transform(label), language: language)
        }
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

    public func redacting(_ transform: (String) -> String) -> Self {
        Self(
            kind: kind, label: label.map(transform), duration: duration, position: position, isPaused: isPaused,
            isMuted: isMuted, tracks: tracks.map { $0.redacting(transform) })
    }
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

    public func redacting(_ transform: (String) -> String) -> Self {
        Self(
            url: url, title: transform(title), duration: duration, language: language,
            tracks: tracks.map { $0.redacting(transform) },
            cues: cues.map { Cue(at: $0.at, text: transform($0.text)) },
            nextOffset: nextOffset)
    }
}

/// Reads a page's media without playing it, showing its captions or changing which of its tracks is on.
public enum PageMediaScript {
    /// The page's media, the one the person most likely means first: playing, then largest on screen.
    static let mainMediaJSHelper = """
        const mediaStart = (m) => m.seekable && m.seekable.length ? m.seekable.start(0) : 0;
        const mediaEnd = (m) => Number.isFinite(m.duration) ? m.duration : (m.duration === Infinity && m.seekable && m.seekable.length ? m.seekable.end(m.seekable.length - 1) : 0);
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
        const mainMedia = (all) => all[0] && !all[0].paused && !all[0].muted ? all[0] : all.find((m) => m.textTracks && m.textTracks.length) || all[0];
        const ytVideoId = () => {
        const host = String(location.hostname || '').toLowerCase();
        if (!host.endsWith('youtube.com') && host !== 'youtu.be') return null;
        if (host === 'youtu.be') return location.pathname.replace(/^\\//, '').split(/[/?#]/)[0] || null;
        const fromQuery = new URLSearchParams(location.search).get('v');
        if (fromQuery) return fromQuery;
        const m = location.pathname.match(/^\\/(?:shorts|live|embed)\\/([^/?#]+)/);
        return m ? m[1] : null;
        };
        const parseYTCaptionTracks = (txt, vid) => {
        if (!txt) return [];
        let from = 0;
        while (true) {
        const idx = txt.indexOf('"captionTracks":', from);
        if (idx < 0) return [];
        from = idx + 16;
        const start = txt.indexOf('[', idx);
        if (start < 0) continue;
        let depth = 0, inStr = false, esc = false, end = -1;
        for (let i = start; i < txt.length && i < start + 120000; i++) {
        const ch = txt[i];
        if (inStr) { if (esc) esc = false; else if (ch === '\\\\') esc = true; else if (ch === '"') inStr = false; continue; }
        if (ch === '"') inStr = true;
        else if (ch === '[') depth++;
        else if (ch === ']') { depth--; if (depth === 0) { end = i + 1; break; } }
        }
        if (end <= start) continue;
        try {
        const parsed = JSON.parse(txt.slice(start, end));
        if (!Array.isArray(parsed) || !parsed.length) continue;
        if (vid && parsed.some((t) => typeof t?.baseUrl === 'string' && t.baseUrl.includes('v=') && !t.baseUrl.includes('v=' + vid))) continue;
        return parsed;
        } catch (_) {}
        }
        };
        const ytCaptionTracks = () => {
        const host = String(location.hostname || '').toLowerCase();
        if (!host.endsWith('youtube.com') && host !== 'youtu.be') return [];
        const vid = ytVideoId();
        const fromPlayer = (() => {
        try {
        const p = document.querySelector('#movie_player');
        const pr = (p && typeof p.getPlayerResponse === 'function' ? p.getPlayerResponse() : null) || window.ytInitialPlayerResponse;
        const tracks = pr?.captions?.playerCaptionsTracklistRenderer?.captionTracks;
        if (!Array.isArray(tracks) || !tracks.length) return null;
        if (vid && tracks.some((t) => typeof t?.baseUrl === 'string' && t.baseUrl.includes('v=') && !t.baseUrl.includes('v=' + vid))) return null;
        return tracks;
        } catch (_) { return null; }
        })();
        if (fromPlayer?.length) return fromPlayer;
        try {
        for (const s of document.scripts) {
        const tracks = parseYTCaptionTracks(s.textContent || '', vid);
        if (tracks.length) return tracks;
        }
        } catch (_) {}
        return [];
        };
        const mediaTracks = (m) => {
        const native = Array.from(m.textTracks || []).map((t) => ({ kind: t.kind || 'subtitles', label: t.label || '', language: t.language || '' }));
        if (native.length) return native;
        return ytCaptionTracks().map((t) => ({
        kind: t.kind === 'asr' ? 'captions' : 'subtitles',
        label: String(t.name?.simpleText || t.name?.runs?.map((r) => r.text).join('') || ''),
        language: String(t.languageCode || '')
        }));
        };
        """

    /// The page's media as `PageMediaItem` values.
    static let summaryJSHelper = """
        const describeMedia = (all = pageMedia()) => all.slice(0, 8).map((m) => ({
        kind: m.tagName.toLowerCase(), label: (m.getAttribute('aria-label') || m.title || '').slice(0, 200) || null,
        duration: Number.isFinite(m.duration) ? m.duration : null, position: m.currentTime || 0,
        isPaused: m.paused, isMuted: m.muted, tracks: mediaTracks(m).slice(0, 60)
        }));
        """

    /// What a media's captions say in the wanted language, or its first with any words, joined into short runs. Nil when
    /// no track gives its text. It reads the tracks' own files and cues already loaded; a track that is off stays off.
    private static let captionsJSHelper = """
        const speechTracks = (m) => {
        const native = Array.from(m.textTracks || []).filter((t) => t.kind === 'captions' || t.kind === 'subtitles' || !t.kind);
        return native.length ? native : ytCaptionTracks();
        };
        const captionRuns = async (media, wanted, keeps = () => true) => {
        const words = (raw) => {
        const el = document.createElement('textarea');
        el.innerHTML = String(raw).replace(/<[^>]*>/g, '');
        return el.value.replace(/\\s+/g, ' ').trim();
        };
        const validTime = (t) => Number.isFinite(t) && t >= 0 && t <= 1e9;
        const clock = (raw) => raw.replace(',', '.').split(':').reduce((sum, part) => sum * 60 + parseFloat(part), 0);
        const parse = (vtt) => vtt.replace(/\\r\\n?/g, '\\n').split(/\\n{2,}/).flatMap((block) => {
        const lines = block.split('\\n');
        const at = lines.findIndex((line) => line.includes('-->'));
        const [start, end] = at < 0 ? [NaN, NaN] : lines[at].split('-->').map((side) => clock(side.trim().split(/\\s/)[0]));
        return validTime(start) ? [{ at: start, end: validTime(end) ? end : start, text: words(lines.slice(at + 1).join(' ')) }] : [];
        });
        const parseYT = (raw) => {
        const trimmed = String(raw || '').trim();
        if (trimmed.startsWith('{')) {
        try {
        const json = JSON.parse(trimmed);
        return (json.events || []).flatMap((ev) => {
        const start = Number(ev.tStartMs) / 1000;
        const dur = Number(ev.dDurationMs || 0) / 1000;
        const text = words((ev.segs || []).map((s) => s.utf8 || '').join(''));
        return validTime(start) && text ? [{ at: start, end: start + (Number.isFinite(dur) ? dur : 0), text }] : [];
        });
        } catch (_) {}
        }
        try {
        const doc = new DOMParser().parseFromString(trimmed, 'text/xml');
        return Array.from(doc.querySelectorAll('text')).flatMap((node) => {
        const start = parseFloat(node.getAttribute('start') || '');
        const dur = parseFloat(node.getAttribute('dur') || '0');
        const text = words(node.textContent || '');
        return validTime(start) && text ? [{ at: start, end: start + (Number.isFinite(dur) ? dur : 0), text }] : [];
        });
        } catch (_) { return []; }
        };
        const read = async (track) => {
        if (track && typeof track.baseUrl === 'string' && track.baseUrl) {
        try {
        const sep = track.baseUrl.includes('?') ? '&' : '?';
        const reply = await fetch(track.baseUrl + sep + 'fmt=json3', { credentials: 'same-origin', signal: AbortSignal.timeout(8000) });
        if (reply.ok) {
        const cues = parseYT(await reply.text());
        if (cues.length) return cues;
        }
        } catch (_) {}
        return [];
        }
        const element = Array.from(media.querySelectorAll('track')).find((el) => el.track === track);
        if (element?.src) {
        try {
        const reply = await fetch(element.src, { credentials: media.crossOrigin === 'use-credentials' ? 'include' : 'same-origin', signal: AbortSignal.timeout(8000) });
        const cues = reply.ok ? parse(await reply.text()) : [];
        if (cues.length) return cues;
        } catch (_) {}
        }
        return Array.from(track.cues || []).flatMap((cue) => validTime(cue.startTime) ? [{ at: cue.startTime, end: validTime(cue.endTime) ? cue.endTime : cue.startTime, text: words(cue.text || '') }] : []);
        };
        const base = (code) => String(code || '').toLowerCase().split('-')[0];
        const langOf = (t) => String(t.language || t.languageCode || '');
        const rank = (t) => (wanted && langOf(t).toLowerCase() === wanted.toLowerCase() ? 8 : 0) + (wanted && base(langOf(t)) === base(wanted) ? 4 : 0) + (!wanted && base(langOf(t)) === 'en' ? 3 : 0) + (t.kind !== 'asr' ? 2 : 0) + (t.mode === 'showing' ? 1 : 0);
        let candidates = speechTracks(media);
        if (!candidates.length) {
        const vid = ytVideoId();
        if (vid) {
        try {
        const reply = await fetch(location.href, { credentials: 'same-origin', signal: AbortSignal.timeout(4000) });
        if (reply.ok) candidates = parseYTCaptionTracks(await reply.text(), vid);
        } catch (_) {}
        }
        }
        const ordered = candidates.map((t, i) => [t, rank(t), i]).sort((a, b) => b[1] - a[1] || a[2] - b[2]).map((entry) => entry[0]);
        for (const track of ordered) {
        const cues = (await read(track)).filter((cue) => cue.text);
        if (!cues.length) continue;
        const runs = [];
        let previous = '';
        for (const cue of cues) {
        if (cue.text === previous || !keeps(cue)) continue;
        const fresh = previous && cue.text.startsWith(previous) ? cue.text.slice(previous.length).trim() : cue.text;
        previous = cue.text;
        const run = runs[runs.length - 1];
        if (run && cue.at - run.at < 12 && run.text.length + fresh.length < 240) run.text += ' ' + fresh;
        else runs.push({ at: Math.floor(cue.at), text: fresh });
        }
        return { language: langOf(track) || null, runs };
        }
        return null;
        };
        """

    /// How long the page's longest 0-based finite media runs, in seconds, or 0. Live DVR streams don't map bare prose times.
    public static let longestDurationScript = """
        (() => {
        \(mainMediaJSHelper)
        return Math.max(0, ...pageMedia().map((m) => Number.isFinite(m.duration) && mediaStart(m) <= 60 ? m.duration : 0));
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

    /// The captions of the page's main media in `language`, or its first language, from character `offset` on.
    public static func transcriptScript(language: String?, offset: Int, maxChars: Int) -> String {
        """
        (async () => {
        const WANTED = \(ProbeScript.encodeJSONString(language)), OFFSET = \(max(0, offset)), MAX_CHARS = \(max(maxChars, 1_000));
        \(mainMediaJSHelper)
        \(captionsJSHelper)
        const all = pageMedia();
        const media = all.find((m) => m.textTracks && m.textTracks.length) || all[0];
        const answer = (language, cues, nextOffset) => ({ url: location.href, title: document.title,
        duration: media && Number.isFinite(media.duration) ? media.duration : null, language, tracks: media ? mediaTracks(media) : [], cues, nextOffset });
        const captions = media ? await captionRuns(media, WANTED) : null;
        if (!captions) return answer(null, [], null);
        const page = [];
        let position = 0;
        for (const run of captions.runs) {
        const size = run.text.length + 1;
        if (position >= OFFSET) {
        if (page.length && position + size - OFFSET > MAX_CHARS) return answer(captions.language, page, position);
        page.push(run);
        }
        position += size;
        }
        return answer(captions.language, page, null);
        })()
        """
    }

    /// The page's media, the main one first, and what is said in it around the moment `request` names. When that is
    /// too long, what is farthest from the moment is left out.
    public static func momentScript(_ request: PageMediaMoment.Request) -> String {
        """
        (async () => {
        const AROUND = \(request.around.map { "\($0)" } ?? "null"), REACH = \(request.window / 2), MAX_CHARS = \(request.maxChars);
        \(mainMediaJSHelper)
        \(summaryJSHelper)
        \(captionsJSHelper)
        const all = pageMedia();
        const media = mainMedia(all);
        const around = AROUND ?? (media?.currentTime || 0);
        const described = describeMedia(media ? [media, ...all.filter((m) => m !== media)] : []);
        const answer = (transcriptStatus, language = null, cues = [], isTruncated = false) => ({ url: location.href, title: document.title,
        media: described, around, transcriptStatus, language, cues, isTruncated });
        if (!media) return answer('noMedia');
        if (!speechTracks(media).length) return answer('noCaptionTracks');
        const from = Math.max(0, around - REACH), to = around + REACH;
        const captions = await captionRuns(media, \(ProbeScript.encodeJSONString(request.language)), (cue) => cue.at < to && (cue.at >= from || cue.end > from));
        if (!captions) return answer('unreadable');
        const { language, runs } = captions;
        if (!runs.length) return answer('nothingSaidHere', language);
        let size = runs.reduce((sum, run) => sum + run.text.length + 1, 0), isTruncated = false;
        while (runs.length > 1 && size > MAX_CHARS) {
        size -= (around - runs[0].at > runs[runs.length - 1].at - around ? runs.shift() : runs.pop()).text.length + 1;
        isTruncated = true;
        }
        if (runs[0].text.length > MAX_CHARS) {
        runs[0].text = Array.from(runs[0].text).slice(0, MAX_CHARS).join('');
        isTruncated = true;
        }
        return answer('available', language, runs, isTruncated);
        })()
        """
    }
}
