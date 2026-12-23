namespace OhmKernel.Contracts;

/// A filter list Ohm can subscribe to. Each is downloaded from its
/// maintainers at runtime and kept up to date by the core; Ohm never ships a
/// copy. Lists use EasyList and uBlock Origin syntax, or are hosts files; the
/// AdGuard lists are AdGuard's own builds for uBlock Origin.
///
/// The device store spells a list as its `Name`, so a name never changes, even
/// where a list another one contains gave its place to that one. A list
/// travels as its index in `All`, so `All` is append-only.
public sealed class FilterList {
    #region Static Variables

    private const string GitHub = "https://raw.githubusercontent.com/";
    private const string UBlock = "https://ublockorigin.github.io/uAssets/filters/";
    /// What uBlock Origin's project publishes for downloads, its copies of
    /// EasyList's lists in one piece included, and its mirror.
    private const string UBlockCDN = "https://ublockorigin.github.io/uAssetsCDN/";
    private const string UBlockMirror = "https://cdn.jsdelivr.net/gh/uBlockOrigin/uAssetsCDN@main/";
    private const string EasyListDownloads = "https://easylist-downloads.adblockplus.org/";
    private const string DandelionSprout = GitHub + "DandelionSprout/adfilt/master/";
    internal const string AdGuard = "https://filters.adtidy.org/extension/ublock/filters/";

    public static readonly FilterList EasyList = new(name: "easylist", title: "EasyList", FilterListGroup.Ads,
        ContentBlockKind.Ads, source: "https://easylist.to/easylist/easylist.txt",
        mirror: UBlockMirror + "thirdparties/easylist.txt",
        summary: "Blocks ads, from the EasyList project.", isRecommended: true);
    public static readonly FilterList EasyPrivacy = new(name: "easyprivacy", title: "EasyPrivacy", FilterListGroup.Privacy,
        ContentBlockKind.Trackers, source: "https://easylist.to/easylist/easyprivacy.txt",
        mirror: UBlockMirror + "thirdparties/easyprivacy.txt",
        summary: "Blocks trackers, from the EasyList project.", isRecommended: true);
    public static readonly FilterList UBlockFilters = new(name: "ublock-filters", title: "uBlock filters – Ads",
        FilterListGroup.Ads,
        ContentBlockKind.Ads, source: UBlock + "filters.min.txt", mirror: UBlockMirror + "filters/filters.min.txt",
        summary: "Blocks ads, from the uBlock Origin project. Works alongside EasyList.", isRecommended: true);
    public static readonly FilterList UBlockPrivacy = new(name: "ublock-privacy", title: "uBlock filters – Privacy",
        FilterListGroup.Privacy,
        ContentBlockKind.Trackers, source: UBlock + "privacy.min.txt", mirror: UBlockMirror + "filters/privacy.min.txt",
        summary: "Blocks trackers, from the uBlock Origin project.", isRecommended: true);
    public static readonly FilterList UBlockBadware = new(name: "ublock-badware", title: "uBlock filters – Badware risks",
        FilterListGroup.Security,
        ContentBlockKind.Scams, source: UBlock + "badware.min.txt", mirror: UBlockMirror + "filters/badware.min.txt",
        summary: "Blocks sites known to spread adware or malware or to steal logins, from the uBlock Origin project.",
        isRecommended: true);
    public static readonly FilterList UBlockQuickFixes = new(name: "ublock-quick-fixes", title: "uBlock filters – Quick fixes",
        FilterListGroup.Ads,
        ContentBlockKind.Ads, source: UBlock + "quick-fixes.min.txt", mirror: UBlockMirror + "filters/quick-fixes.min.txt",
        summary: "Short-term rules that fix sites broken by other lists, from the uBlock Origin project.", isRecommended: true);
    public static readonly FilterList UBlockUnbreak = new(name: "ublock-unbreak", title: "uBlock filters – Unbreak",
        FilterListGroup.Ads,
        ContentBlockKind.Ads, source: UBlock + "unbreak.min.txt", mirror: UBlockMirror + "filters/unbreak.min.txt",
        summary: "Keeps sites working when other lists break them, from the uBlock Origin project.", isRecommended: true);
    public static readonly FilterList AdGuardBase = new(name: "adguard-base", title: "AdGuard Base Filter", FilterListGroup.Ads,
        ContentBlockKind.Ads, source: AdGuard + "2_without_easylist.txt",
        summary: "Blocks ads on English-language websites, from the AdGuard project. Works alongside EasyList.");
    public static readonly FilterList AdGuardGerman = new(name: "easylist-germany", title: "AdGuard German filter",
        FilterListGroup.Regional,
        ContentBlockKind.Ads, source: AdGuard + "6.txt",
        summary: "Blocks ads on German websites. Includes EasyList Germany.", isRecommended: true, languages: ["de"]);
    public static readonly FilterList AdGuardFrench = new(name: "liste-fr", title: "AdGuard French filter",
        FilterListGroup.Regional,
        ContentBlockKind.Ads, source: AdGuard + "16.txt",
        summary: "Blocks ads on French websites. Includes Liste FR.", isRecommended: true, languages: ["fr"]);
    public static readonly FilterList AdGuardItalian = new(name: "easylist-italy", title: "AdGuard Italian filter",
        FilterListGroup.Regional,
        ContentBlockKind.Ads, source: AdGuard + "26.txt",
        summary: "Blocks ads on Italian websites. Includes EasyList Italy.", isRecommended: true, languages: ["it"]);
    public static readonly FilterList AdGuardDutch = new(name: "easylist-dutch", title: "AdGuard Dutch filter",
        FilterListGroup.Regional,
        ContentBlockKind.Ads, source: AdGuard + "8.txt",
        summary: "Blocks ads on Dutch websites. Includes EasyList Dutch.", isRecommended: true, languages: ["nl"]);
    public static readonly FilterList AdGuardSpanishPortuguese = new(name: "easylist-spanish",
        title: "AdGuard Spanish/Portuguese filter", FilterListGroup.Regional,
        ContentBlockKind.Ads, source: AdGuard + "9.txt",
        summary: "Blocks ads on Spanish and Portuguese websites, Brazilian Portuguese included.", isRecommended: true,
        languages: ["es", "pt"]);
    public static readonly FilterList AdGuardPolish = new(name: "easylist-polish", title: "AdGuard Polish filter",
        FilterListGroup.Regional,
        ContentBlockKind.Ads, source: AdGuard + "27.txt",
        summary: "Blocks ads on Polish websites. Includes the official Polish filters.", isRecommended: true, languages: ["pl"]);
    public static readonly FilterList AdGuardChinese = new(name: "easylist-china", title: "AdGuard Chinese filter",
        FilterListGroup.Regional,
        ContentBlockKind.Ads, source: AdGuard + "224.txt",
        summary: "Blocks ads on Chinese websites. Includes EasyList China.", isRecommended: true, languages: ["zh"]);
    public static readonly FilterList AdGuardJapanese = new(name: "adguard-japanese", title: "AdGuard Japanese filter",
        FilterListGroup.Regional,
        ContentBlockKind.Ads, source: AdGuard + "7.txt",
        summary: "Blocks ads on Japanese websites.", isRecommended: true, languages: ["ja"]);
    public static readonly FilterList RuAdList = new(name: "adguard-russian", title: "RU AdList", FilterListGroup.Regional,
        ContentBlockKind.Ads, source: "https://cdn.jsdelivr.net/gh/dimisa-RUAdList/RUAdListCDN@main/lists/ruadlist.ubo.min.txt", mirror: GitHub + "easylist/ruadlist/master/RuAdList-uBO.txt",
        summary: "Blocks ads on Russian websites, from the EasyList project.", isRecommended: true, languages: ["ru", "uk",
        "be", "kk", "uz"]);
    public static readonly FilterList AdGuardTurkish = new(name: "adguard-turkish", title: "AdGuard Turkish filter",
        FilterListGroup.Regional,
        ContentBlockKind.Ads, source: AdGuard + "13.txt",
        summary: "Blocks ads on Turkish websites.", isRecommended: true, languages: ["tr"]);
    public static readonly FilterList EasyListCookie = new(name: "easylist-cookie", title: "EasyList – Cookie Notices",
        FilterListGroup.Annoyances,
        ContentBlockKind.CookieNotices, source: UBlockCDN + "thirdparties/easylist-cookies.txt",
        mirror: UBlockMirror + "thirdparties/easylist-cookies.txt",
        summary: "Hides cookie notices, from the EasyList project.");
    public static readonly FilterList AdGuardMobile = new(name: "adguard-mobile", title: "AdGuard Mobile Filter",
        FilterListGroup.Ads,
        ContentBlockKind.Ads, source: AdGuard + "11.txt",
        summary: "Blocks ads from mobile ad networks. Recommended for iPhone.", isForPhones: true);
    public static readonly FilterList BraveFirstParty = new(name: "brave-first-party", title: "Brave First-Party Filters",
        FilterListGroup.Ads,
        ContentBlockKind.Ads, source: GitHub + "brave/adblock-lists/master/brave-lists/brave-firstparty.txt",
        mirror: "https://cdn.jsdelivr.net/gh/brave/adblock-lists@master/brave-lists/brave-firstparty.txt",
        summary: "Hides the ads and sign-in prompts sites serve themselves, from the Brave project.", isRecommended: true);
    public static readonly FilterList AdTrackingHosts = new(name: "wblock-hosts", title: "wBlock Ad and Tracking Hosts",
        FilterListGroup.Privacy,
        ContentBlockKind.Trackers, source: GitHub + "0xCUB3/wBlock/main/filters/ad-tracking-hosts.txt",
        mirror: "https://cdn.jsdelivr.net/gh/0xCUB3/wBlock@main/filters/ad-tracking-hosts.txt",
        summary: "Blocks ad and tracking hosts that other lists miss, from the wBlock project.", isRecommended: true);
    public static readonly FilterList LanBlock = new(name: "lan-block", title: "Block Outsider Intrusion into LAN",
        FilterListGroup.Privacy,
        ContentBlockKind.Trackers, source: UBlockCDN + "filters/lan-block.txt", mirror: UBlockMirror + "filters/lan-block.txt",
        summary: "Stops public websites from reaching devices on your local network, from the uBlock Origin project.");
    public static readonly FilterList MaliciousUrls = new(name: "urlhaus", title: "Online Malicious URL Blocklist",
        FilterListGroup.Security,
        ContentBlockKind.Scams, source: "https://malware-filter.gitlab.io/urlhaus-filter/urlhaus-filter-agh-online.txt",
        mirror: "https://curbengh.github.io/malware-filter/urlhaus-filter-agh-online.txt",
        summary: "Blocks addresses that spread malware now, using data from URLhaus.", isRecommended: true);
    public static readonly FilterList PhishingUrls = new(name: "phishing", title: "Phishing URL Blocklist",
        FilterListGroup.Security,
        ContentBlockKind.Scams, source: "https://malware-filter.gitlab.io/phishing-filter/phishing-filter.txt",
        mirror: "https://curbengh.github.io/phishing-filter/phishing-filter.txt",
        summary: "Blocks phishing pages, using data from OpenPhish, IPThreat and PhishTank.");
    public static readonly FilterList AntiMalware = new(name: "dandelion-sprout-malware",
        title: "Dandelion Sprout’s Anti-Malware List", FilterListGroup.Security,
        ContentBlockKind.Scams, source: DandelionSprout + "Dandelion%20Sprout's%20Anti-Malware%20List.txt",
        summary: "Blocks malware domains, malware redirects and some scams.");
    public static readonly FilterList PeterLowe = new(name: "peter-lowe", title: "Peter Lowe’s Blocklist",
        FilterListGroup.Multipurpose,
        source: "https://pgl.yoyo.org/adservers/serverlist.php?hostformat=adblockplus&mimetype=plaintext",
        summary: "Blocks ads, trackers and other unwanted hosts.", isRecommended: true);
    public static readonly FilterList DanPollock = new(name: "dan-pollock", title: "Dan Pollock’s hosts file",
        FilterListGroup.Multipurpose,
        source: "https://someonewhocares.org/hosts/hosts",
        summary: "Blocks ads, trackers and other unwanted hosts.");
    public static readonly FilterList UBlockCookies = new(name: "ublock-cookies", title: "uBlock filters – Cookie Notices",
        FilterListGroup.Annoyances,
        ContentBlockKind.CookieNotices, source: UBlockCDN + "filters/annoyances-cookies.txt",
        mirror: UBlockMirror + "filters/annoyances-cookies.txt",
        summary: "Hides cookie notices, from the uBlock Origin project.", isRecommended: true);
    public static readonly FilterList AdGuardCookies = new(name: "adguard-cookies", title: "AdGuard Cookie Notices",
        FilterListGroup.Annoyances,
        ContentBlockKind.CookieNotices, source: AdGuard + "18.txt",
        summary: "Hides cookie notices, from the AdGuard project.", isRecommended: true);
    public static readonly FilterList AdGuardPopups = new(name: "adguard-popups", title: "AdGuard Popups",
        FilterListGroup.Annoyances,
        ContentBlockKind.Popups, source: AdGuard + "19.txt",
        summary: "Hides pop-ups that sites don’t need to work.", isRecommended: true);
    public static readonly FilterList EasyListNewsletters = new(name: "easylist-newsletters",
        title: "EasyList – Newsletter Notices", FilterListGroup.Annoyances,
        ContentBlockKind.Popups, source: UBlockCDN + "thirdparties/easylist-newsletters.txt",
        mirror: UBlockMirror + "thirdparties/easylist-newsletters.txt",
        summary: "Hides newsletter sign-up prompts.");
    public static readonly FilterList EasyListNotifications = new(name: "easylist-notifications",
        title: "EasyList – Notifications", FilterListGroup.Annoyances,
        ContentBlockKind.Popups, source: UBlockCDN + "thirdparties/easylist-notifications.txt",
        mirror: UBlockMirror + "thirdparties/easylist-notifications.txt",
        summary: "Hides prompts that ask to show notifications.");
    public static readonly FilterList AdGuardAppBanners = new(name: "adguard-app-banners", title: "AdGuard Mobile App Banners",
        FilterListGroup.Annoyances,
        ContentBlockKind.AppBanners, source: AdGuard + "20.txt",
        summary: "Hides banners that push a site’s mobile app.", isRecommended: true);
    public static readonly FilterList AdGuardSocial = new(name: "adguard-social", title: "AdGuard Social Media Filter",
        FilterListGroup.Annoyances,
        ContentBlockKind.Social, source: AdGuard + "4.txt",
        summary: "Hides social media buttons and widgets, such as Like and Share.", isRecommended: true);
    public static readonly FilterList EasyListSocial = new(name: "easylist-social", title: "EasyList – Social Widgets",
        FilterListGroup.Annoyances,
        ContentBlockKind.Social, source: UBlockCDN + "thirdparties/easylist-social.txt",
        mirror: UBlockMirror + "thirdparties/easylist-social.txt",
        summary: "Hides social media buttons and widgets, from the EasyList project.");
    public static readonly FilterList AdGuardWidgets = new(name: "adguard-widgets", title: "AdGuard Widgets",
        FilterListGroup.Annoyances,
        ContentBlockKind.Chat, source: AdGuard + "22.txt",
        summary: "Hides third-party widgets such as assistants and support chats.", isRecommended: true);
    public static readonly FilterList EasyListChat = new(name: "easylist-chat", title: "EasyList – Chat Widgets",
        FilterListGroup.Annoyances,
        ContentBlockKind.Chat, source: UBlockCDN + "thirdparties/easylist-chat.txt",
        mirror: UBlockMirror + "thirdparties/easylist-chat.txt",
        summary: "Hides live chat and support widgets.");
    public static readonly FilterList UBlockAnnoyances = new(name: "ublock-annoyances", title: "uBlock filters – Annoyances",
        FilterListGroup.Annoyances,
        ContentBlockKind.Annoyances, source: UBlock + "annoyances.min.txt", mirror: UBlockMirror + "filters/annoyances.min.txt",
        summary: "Hides overlays, promotional banners and other annoyances, from the uBlock Origin project.",
        isRecommended: true);
    public static readonly FilterList AdGuardOtherAnnoyances = new(name: "adguard-other-annoyances",
        title: "AdGuard Other Annoyances", FilterListGroup.Annoyances,
        ContentBlockKind.Annoyances, source: AdGuard + "21.txt",
        summary: "Hides promotions, copy restrictions and other annoyances. Also hides Google’s AI Overviews.",
        isRecommended: true);
    public static readonly FilterList EasyListAnnoyances = new(name: "easylist-annoyances",
        title: "EasyList – Other Annoyances", FilterListGroup.Annoyances,
        ContentBlockKind.Annoyances, source: UBlockCDN + "thirdparties/easylist-annoyances.txt",
        mirror: UBlockMirror + "thirdparties/easylist-annoyances.txt",
        summary: "Hides in-page pop-ups, app banners and other annoyances, from the EasyList project.");
    public static readonly FilterList StevosAI = new(name: "stevo-ai", title: "Stevo’s AI Blocklist", FilterListGroup.Annoyances,
        ContentBlockKind.AI, source: GitHub + "Stevoisiak/Stevos-AI-Blocklist/main/GenAI-Blocklist.txt",
        mirror: "https://cdn.jsdelivr.net/gh/Stevoisiak/Stevos-AI-Blocklist@main/GenAI-Blocklist.txt",
        summary: "Hides AI features and AI-generated content.", isRecommended: true);
    public static readonly FilterList AdGuardExperimental = new(name: "adguard-experimental",
        title: "AdGuard Experimental Filter", FilterListGroup.Experimental,
        source: AdGuard + "5.txt",
        summary: "Tests new rules before they reach the main lists. It may break sites.");
    public static readonly FilterList UBlockExperimental = new(name: "ublock-experimental",
        title: "uBlock filters – Experimental", FilterListGroup.Experimental,
        source: UBlock + "experimental.min.txt", mirror: UBlockMirror + "filters/experimental.min.txt",
        summary: "Tests new rules before they reach the main lists. It may break sites.");
    public static readonly FilterList Albanian = new(name: "adblock-albania", title: "Adblock List for Albania",
        FilterListGroup.Regional,
        ContentBlockKind.Ads, source: GitHub + "AnXh3L0/blocklist/master/albanian-easylist-addition/Albania.txt",
        summary: "Blocks ads on Albanian and Kosovar websites.", languages: ["sq"]);
    public static readonly FilterList ListeAr = new(name: "liste-ar", title: "Liste AR", FilterListGroup.Regional,
        ContentBlockKind.Ads, source: EasyListDownloads + "Liste_AR.txt",
        summary: "Blocks ads on Arabic websites.", isRecommended: true, languages: ["ar"]);
    public static readonly FilterList Bulgarian = new(name: "bulgarian-list", title: "Bulgarian list", FilterListGroup.Regional,
        ContentBlockKind.Ads, source: "https://stanev.org/abp/adblock_bg.txt",
        summary: "Blocks ads on Bulgarian websites.", isRecommended: true, languages: ["bg"]);
    public static readonly FilterList CzechSlovak = new(name: "easylist-czech-slovak", title: "EasyList Czech and Slovak",
        FilterListGroup.Regional,
        ContentBlockKind.Ads, source: GitHub + "tomasko126/easylistczechandslovak/master/filters.txt",
        summary: "Blocks ads on Czech and Slovak websites.", isRecommended: true, languages: ["cs", "sk"]);
    public static readonly FilterList Raajje = new(name: "raajje-adlist", title: "Raajje AdList", FilterListGroup.Regional,
        ContentBlockKind.Ads, source: GitHub + "lonum1rus/Raajje-AdList/master/filter.txt",
        summary: "Blocks ads on Dhivehi (Maldivian) websites.", languages: ["dv"]);
    public static readonly FilterList Estonian = new(name: "estonian-list", title: "Estonian List", FilterListGroup.Regional,
        ContentBlockKind.Ads, source: "https://ubo-et.lepik.io/list.txt",
        summary: "Blocks ads on Estonian websites.", isRecommended: true, languages: ["et"]);
    public static readonly FilterList Finnish = new(name: "adblock-finland", title: "Adblock List for Finland",
        FilterListGroup.Regional,
        ContentBlockKind.Ads, source: GitHub + "finnish-easylist-addition/finnish-easylist-addition/gh-pages/Finland_adb.txt",
        summary: "Blocks ads on Finnish websites.", isRecommended: true, languages: ["fi"]);
    public static readonly FilterList Greek = new(name: "greek-filter", title: "Greek AdBlock Filter", FilterListGroup.Regional,
        ContentBlockKind.Ads, source: "https://www.void.gr/kargig/void-gr-filters.txt",
        summary: "Blocks ads on Greek websites.", isRecommended: true, languages: ["el"]);
    public static readonly FilterList Hebrew = new(name: "easylist-hebrew", title: "EasyList Hebrew", FilterListGroup.Regional,
        ContentBlockKind.Ads, source: GitHub + "easylist/EasyListHebrew/master/EasyListHebrew.txt",
        summary: "Blocks ads on Hebrew websites.", isRecommended: true, languages: ["he"]);
    public static readonly FilterList Hungarian = new(name: "hufilter", title: "Hungarian filter", FilterListGroup.Regional,
        ContentBlockKind.Ads, source: "https://cdn.jsdelivr.net/gh/hufilter/hufilter@gh-pages/hufilter-ublock.txt",
        summary: "Blocks ads on Hungarian websites.", isRecommended: true, languages: ["hu"]);
    public static readonly FilterList Icelandic = new(name: "icelandic-list", title: "Icelandic ABP List",
        FilterListGroup.Regional,
        ContentBlockKind.Ads, source: GitHub + "brave/adblock-lists/master/custom/is.txt",
        summary: "Blocks ads on Icelandic websites.", isRecommended: true, languages: ["is"]);
    public static readonly FilterList IndianList = new(name: "indianlist", title: "IndianList", FilterListGroup.Regional,
        ContentBlockKind.Ads, source: EasyListDownloads + "indianlist.txt",
        summary: "Blocks ads on Indian, Sri Lankan and Nepali websites.", isRecommended: true, languages: ["hi", "bn", "gu",
        "pa", "as", "mr", "ta", "ml", "te", "kn", "or", "ne", "si"]);
    public static readonly FilterList Abpindo = new(name: "abpindo", title: "ABPindo", FilterListGroup.Regional,
        ContentBlockKind.Ads, source: GitHub + "ABPindo/indonesianadblockrules/master/subscriptions/abpindo.txt",
        summary: "Blocks ads on Indonesian and Malay websites.", isRecommended: true, languages: ["id", "ms"]);
    public static readonly FilterList AdBlockID = new(name: "adblockid", title: "AdBlockID", FilterListGroup.Regional,
        ContentBlockKind.Ads, source: GitHub + "realodix/AdBlockID/main/dist/adblockid.adfl.txt",
        summary: "Blocks ads on Indonesian and Malay websites.", languages: ["id", "ms"]);
    public static readonly FilterList Korean = new(name: "filterslists-ko", title: "filterslists-KO", FilterListGroup.Regional,
        ContentBlockKind.Ads, source: "https://cdn.jsdelivr.net/npm/@filteringdev/filterslists-ko@latest/dist/filterslist-uBlockOrigin-classic.txt",
        summary: "Blocks ads on Korean websites.", isRecommended: true, languages: ["ko"]);
    public static readonly FilterList Latvian = new(name: "latvian-list", title: "Latvian List", FilterListGroup.Regional,
        ContentBlockKind.Ads, source: GitHub + "Latvian-List/adblock-latvian/master/lists/latvian-list.txt",
        summary: "Blocks ads on Latvian websites.", isRecommended: true, languages: ["lv"]);
    public static readonly FilterList Lithuanian = new(name: "easylist-lithuania", title: "EasyList Lithuania",
        FilterListGroup.Regional,
        ContentBlockKind.Ads, source: "https://cdn.jsdelivr.net/gh/EasyList-Lithuania/easylist_lithuania@master/easylistlithuania.txt",
        summary: "Blocks ads on Lithuanian websites.", isRecommended: true, languages: ["lt"]);
    public static readonly FilterList Macedonian = new(name: "macedonian-filters", title: "Macedonian adBlock Filters",
        FilterListGroup.Regional,
        ContentBlockKind.Ads, source: GitHub + "DeepSpaceHarbor/Macedonian-adBlock-Filters/master/Filters",
        summary: "Blocks ads on Macedonian websites.", isRecommended: true, languages: ["mk"]);
    public static readonly FilterList Nordic = new(name: "nordic-filters", title: "Dandelion Sprout’s Nordic Filters",
        FilterListGroup.Regional,
        ContentBlockKind.Ads, source: GitHub + "DandelionSprout/adfilt/master/NorwegianList.txt",
        summary: "Blocks ads on Norwegian, Danish and other Nordic websites.", isRecommended: true, languages: ["no", "nb",
        "nn", "da", "fo", "se"]);
    public static readonly FilterList Persian = new(name: "persianblocker", title: "PersianBlockerNG", FilterListGroup.Regional,
        ContentBlockKind.Ads, source: "https://cdn.jsdelivr.net/gh/PersianBlocker/PersianBlocker@main/PersianBlocker.txt",
        summary: "Blocks ads on Persian websites.", isRecommended: true, languages: ["fa", "ps", "tg"]);
    public static readonly FilterList Kad = new(name: "kad", title: "KAD - Anti-Scam", FilterListGroup.Regional,
        ContentBlockKind.Scams, source: GitHub + "FiltersHeroes/KAD/master/KAD.txt",
        summary: "Blocks scams aimed at Polish readers, such as fake stores and text messages.", languages: ["pl"]);
    public static readonly FilterList Romanian = new(name: "road-block", title: "road-block light", FilterListGroup.Regional,
        ContentBlockKind.Ads, source: GitHub + "tcptomato/ROad-Block/master/road-block-filters-light.txt",
        summary: "Blocks ads on Romanian websites.", isRecommended: true, languages: ["ro"]);
    public static readonly FilterList RuCounters = new(name: "ruadlist-counters", title: "RU AdList: Counters",
        FilterListGroup.Regional,
        ContentBlockKind.Trackers, source: GitHub + "easylist/ruadlist/master/cntblock.txt",
        summary: "Blocks visitor counters on Russian-language websites.", languages: ["ru", "uk", "kk", "uz"]);
    public static readonly FilterList SerboCroatian = new(name: "serbo-croatian",
        title: "Dandelion Sprout’s Serbo-Croatian List", FilterListGroup.Regional,
        ContentBlockKind.Ads, source: GitHub + "DandelionSprout/adfilt/master/SerboCroatianList.txt",
        summary: "Blocks ads on Serbian, Croatian, Bosnian and Montenegrin websites.", isRecommended: true, languages: ["sr",
        "hr", "bs", "cnr"]);
    public static readonly FilterList Slovenian = new(name: "slovenian-list", title: "Slovenian List", FilterListGroup.Regional,
        ContentBlockKind.Ads, source: GitHub + "betterwebleon/slovenian-list/master/filters.txt",
        summary: "Blocks ads on Slovenian websites.", isRecommended: true, languages: ["sl"]);
    public static readonly FilterList Swedish = new(name: "frellwits-swedish", title: "Frellwit’s Swedish Filter",
        FilterListGroup.Regional,
        ContentBlockKind.Ads, source: GitHub + "lassekongo83/Frellwits-filter-lists/swefilter/swefilter.min.txt",
        summary: "Blocks ads on Swedish websites.", isRecommended: true, languages: ["sv"]);
    public static readonly FilterList Thai = new(name: "easylist-thailand", title: "EasyList Thailand", FilterListGroup.Regional,
        ContentBlockKind.Ads, source: GitHub + "easylist-thailand/easylist-thailand/master/subscription/easylist-thailand.txt",
        summary: "Blocks ads on Thai websites.", isRecommended: true, languages: ["th"]);
    public static readonly FilterList Vietnamese = new(name: "abpvn", title: "ABPVN List", FilterListGroup.Regional,
        ContentBlockKind.Ads, source: GitHub + "abpvn/abpvn/master/filter/abpvn_ublock.txt",
        summary: "Blocks ads on Vietnamese websites.", isRecommended: true, languages: ["vi"]);

    public static IReadOnlyList<FilterList> All { get; } = [
        EasyList, EasyPrivacy, UBlockFilters, UBlockPrivacy, UBlockBadware, UBlockQuickFixes, UBlockUnbreak,
        AdGuardBase, AdGuardGerman, AdGuardFrench, AdGuardItalian, AdGuardDutch, AdGuardSpanishPortuguese,
        AdGuardPolish, AdGuardChinese, AdGuardJapanese, RuAdList, AdGuardTurkish, EasyListCookie, AdGuardMobile,
        BraveFirstParty, AdTrackingHosts, LanBlock, MaliciousUrls, PhishingUrls, AntiMalware, PeterLowe, DanPollock,
        UBlockCookies, AdGuardCookies, AdGuardPopups, EasyListNewsletters, EasyListNotifications, AdGuardAppBanners,
        AdGuardSocial, EasyListSocial, AdGuardWidgets, EasyListChat, UBlockAnnoyances, AdGuardOtherAnnoyances,
        EasyListAnnoyances, StevosAI, AdGuardExperimental, UBlockExperimental, Albanian, ListeAr, Bulgarian,
        CzechSlovak, Raajje, Estonian, Finnish, Greek, Hebrew, Hungarian, Icelandic, IndianList, Abpindo, AdBlockID,
        Korean, Latvian, Lithuanian, Macedonian, Nordic, Persian, Kad, Romanian, RuCounters, SerboCroatian,
        Slovenian, Swedish, Thai, Vietnamese
    ];

    #endregion

    #region Variables

    public string Name { get; }

    /// The list's own name, which its maintainers give it.
    public string Title { get; }

    /// What the list does, in a sentence.
    [Localized]
    public string Summary { get; }

    /// Where the settings list it.
    public FilterListGroup Group { get; }

    /// What the list keeps off a page, which the switch for that kind turns on
    /// and off with it; null for one no single switch covers.
    public ContentBlockKind? Kind { get; }

    /// Where its maintainers publish it.
    public string Source { get; }

    /// Where its maintainers, or uBlock Origin's, publish it too, for when
    /// `Source` does not answer.
    public string? Mirror { get; }

    /// Which lists of a kind its switch turns on: the ones uBlock Origin,
    /// Brave or wBlock choose, and never two that name the same things.
    public bool IsRecommended { get; }

    /// Whether the list is for phones, where it is recommended.
    public bool IsForPhones { get; }

    /// The languages, as ISO 639 codes, whose readers get a regional list.
    public IReadOnlyList<string> Languages { get; }

    #endregion

    #region Constructors

    private FilterList(string name, string title, FilterListGroup group, ContentBlockKind? kind = null, string source = "",
        string? mirror = null, string summary = "", bool isRecommended = false, bool isForPhones = false,
        IReadOnlyList<string>? languages = null) {
        Name = name;
        Title = title;
        Summary = summary;
        Group = group;
        Kind = kind;
        Source = source;
        Mirror = mirror;
        IsRecommended = isRecommended;
        IsForPhones = isForPhones;
        Languages = languages ?? [];
    }

    #endregion

    #region Actions - Lookup

    /// The list its maintainers publish at `address`.
    internal static FilterList? At(string address) => All.FirstOrDefault(list => list.Source == address || list.Mirror == address);

    public static FilterList? Named(string? name) => All.FirstOrDefault(list => list.Name == name);

    /// Whether the switch for the list's kind turns it on, on a phone or not.
    public bool IsRecommendedOn(bool isMobile) => IsRecommended || (IsForPhones && isMobile);

    /// Whether the list is on until the person chooses, for a device whose
    /// readers prefer `languages`, as BCP 47 tags: a recommended list of a kind
    /// Ohm blocks from the start, or of no kind, or for one of the languages.
    public bool IsOnByDefault(IReadOnlyList<string> languages, bool isMobile) {
        if (!IsRecommendedOn(isMobile)) return false;
        return Languages.Count == 0 ? Kind?.IsOnByDefault ?? true
            : languages.Any(tag => Languages.Contains(tag.Split('-', '_')[0].ToLowerInvariant()));
    }

    #endregion
}
