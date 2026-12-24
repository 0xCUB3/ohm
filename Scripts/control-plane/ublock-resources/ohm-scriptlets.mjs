// Ohm's own scriptlets, which the content filter loads beside uBlock Origin's
// under the names Ohm's baseline rules use. Each runs in the page as its
// source text, so it can use nothing from this file.

/// Asks YouTube for each video as its previews do, which carry no ads. YouTube
/// answers a request whose ads never play by holding the stream back for
/// several seconds, and then blames the connection ("Experiencing
/// interruptions?"). uBlock Origin's lists make the same request, but only once
/// a video has stalled, and then load it again. A preview starts muted, so the
/// answers to the requests this changed lose that. Shorts, YouTube TV and
/// Premium, which shows no ads, keep their requests, as does a video that waits
/// for the person to sign in or confirm their age.
function ohmYouTubePlayerRequest() {
    const preview = 'eAFgAQ';
    const waits = new Set(['LOGIN_REQUIRED', 'CONTENT_CHECK_REQUIRED']);
    const changed = new Set();
    const isPremium = () =>
        self.ytInitialData?.topbar?.desktopTopbarRenderer?.logo?.topbarLogoRenderer?.iconImage?.iconType === 'YOUTUBE_PREMIUM_LOGO'
        || document.getElementById('masthead')?.getAttribute('logo-type') === 'YOUTUBE_PREMIUM_LOGO';
    const applies = () => /^\/(?:shorts|tv)(?:\/|$)/.test(location.pathname) === false
        && isPremium() === false
        && waits.has(document.getElementById('movie_player')?.getPlayerResponse?.()?.playabilityStatus?.status) === false;
    const change = body => {
        if (typeof body?.context?.client !== 'object') { return; }
        for (const request of [body, body.playerRequest]) {
            if (typeof request?.playbackContext?.contentPlaybackContext !== 'object') { continue; }
            if (typeof request.videoId !== 'string' || applies() === false) { continue; }
            request.params = preview;
            changed.add(request.videoId);
        }
    };
    const unmute = answer => {
        if (changed.size === 0) { return answer; }
        for (const part of Array.isArray(answer) ? answer : [answer]) {
            for (const response of [part, part?.playerResponse]) {
                const audio = response?.playerConfig?.audioConfig;
                if (audio?.muteOnStart && changed.has(response.videoDetails?.videoId)) { delete audio.muteOnStart; }
            }
        }
        return answer;
    };
    const quietly = (use, value) => { try { use(value); } catch { } };
    JSON.stringify = new Proxy(JSON.stringify, {
        apply(target, self, args) {
            quietly(change, args[0]);
            return Reflect.apply(target, self, args);
        }
    });
    JSON.parse = new Proxy(JSON.parse, {
        apply(target, self, args) {
            const answer = Reflect.apply(target, self, args);
            quietly(unmute, answer);
            return answer;
        }
    });
    Response.prototype.json = new Proxy(Response.prototype.json, {
        apply(target, self, args) {
            return Reflect.apply(target, self, args).then(answer => {
                quietly(unmute, answer);
                return answer;
            });
        }
    });
}

export const ohmScriptlets = [
    { name: 'ohm-youtube-player-request.js', fn: ohmYouTubePlayerRequest, requiresTrust: true },
];
