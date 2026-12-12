import type {
    ByteSizeStyle,
    DateTextStyle,
    DurationTextStyle,
    NumberTextStyle,
    TextJoinStyle,
} from "./contracts.generated";

// #region Types

/** English plural templates extracted from the string catalog, keyed by CLDR plural category. */
export interface PluralForms {
    readonly zero?: string;
    readonly one?: string;
    readonly two?: string;
    readonly few?: string;
    readonly many?: string;
    readonly other: string;
}

interface DurationParts {
    hours?: number;
    minutes?: number;
    seconds?: number;
}

interface DurationFormatter {
    format(duration: DurationParts): string;
}

interface DurationFormatterConstructor {
    new (locales?: string, options?: { readonly style?: string }): DurationFormatter;
}

interface IntlWithDurationFormat {
    readonly DurationFormat: DurationFormatterConstructor;
}

// #endregion

/** Formats core-composed text values for the desktop interface, matching Foundation format styles on Apple platforms. */
export class TextFormat {
    // #region Static Variables

    private static readonly placeholderPattern = /%(?:(\d+)\$)?(?:@|lld)/g;
    private static readonly byteUnits: readonly string[] = Object.freeze([
        "byte",
        "kilobyte",
        "megabyte",
        "gigabyte",
        "terabyte",
    ]);
    private static readonly secondsPerMinute = 60;
    private static readonly secondsPerHour = 3600;

    /** The interface's formatter for the host locale. */
    public static readonly shared = new TextFormat();

    // #endregion

    // #region Variables

    private readonly locale: string | undefined;
    private pluralRules?: Intl.PluralRules;
    private readonly integerFormatter: Intl.NumberFormat;
    private listFormatter?: Intl.ListFormat;
    private readonly dateFormatters = new Map<number, Intl.DateTimeFormat>();
    private readonly byteFormatters = new Map<string, Intl.NumberFormat>();
    private readonly durationFormatters = new Map<number, DurationFormatter>();
    private readonly numberFormatters = new Map<number, Intl.NumberFormat>();

    // #endregion

    // #region Constructors

    /** Creates a formatter for `locale` (or the host locale when omitted), using English plural rules for catalog forms. */
    public constructor(locale?: string) {
        this.locale = locale;
        this.integerFormatter = new Intl.NumberFormat(this.locale, { maximumFractionDigits: 0 });
    }

    // #endregion

    // #region Actions - Formatting

    /** Substitutes `%@`, `%lld`, and positional `%N$@`/`%N$lld` placeholders in `template` with `args`. */
    public format(template: string, args: readonly (string | number)[]): string {
        let sequentialIndex = 0;
        return template.replace(
            TextFormat.placeholderPattern,
            (match: string, position: string | undefined): string => {
                const index = position !== undefined ? Number(position) - 1 : sequentialIndex++;
                const value = args[index];
                if (value === undefined) {
                    return match;
                }
                if (typeof value === "number") {
                    return this.integerFormatter.format(value);
                }
                return value;
            },
        );
    }

    /** Selects the English plural template in `forms` for `count` and formats it with `args`. */
    public plural(forms: PluralForms, count: number, args: readonly (string | number)[]): string {
        const rules = (this.pluralRules ??= new Intl.PluralRules("en"));
        const category = rules.select(count);
        const template = forms[category] ?? forms.other;
        return this.format(template, args);
    }

    /** Formats a calendar `value` according to `style`, caching the `Intl.DateTimeFormat` per style. */
    public date(value: Date, style: DateTextStyle): string {
        let formatter = this.dateFormatters.get(style.tag);
        if (formatter === undefined) {
            const options: Intl.DateTimeFormatOptions = {};
            if (style.jsYear !== null) {
                options.year = style.jsYear as Intl.DateTimeFormatOptions["year"];
            }
            if (style.jsMonth !== null) {
                options.month = style.jsMonth as Intl.DateTimeFormatOptions["month"];
            }
            if (style.jsDay !== null) {
                options.day = style.jsDay as Intl.DateTimeFormatOptions["day"];
            }
            if (style.jsHour !== null) {
                options.hour = style.jsHour as Intl.DateTimeFormatOptions["hour"];
            }
            if (style.jsMinute !== null) {
                options.minute = style.jsMinute as Intl.DateTimeFormatOptions["minute"];
            }
            formatter = new Intl.DateTimeFormat(this.locale, options);
            this.dateFormatters.set(style.tag, formatter);
        }
        return formatter.format(value);
    }

    /** Formats a byte count using `style`'s decimal (1000) or binary (1024) unit base. */
    public byteSize(bytes: bigint, style: ByteSizeStyle): string {
        const unitBase = style.unitBase;
        let size = Math.max(Number(bytes), 0);
        let unitIndex = 0;
        while (size >= unitBase && unitIndex < TextFormat.byteUnits.length - 1) {
            size /= unitBase;
            unitIndex += 1;
        }
        if (unitIndex === 0) {
            return this.byteUnitFormatter("byte", "long", 0).format(Math.trunc(size));
        }
        const unit = TextFormat.byteUnits[unitIndex] ?? "terabyte";
        const maximumFractionDigits = size >= 100 ? 0 : 1;
        return this.byteUnitFormatter(unit, "short", maximumFractionDigits).format(size);
    }

    /** Formats a duration in seconds into at most `style.maximumUnitCount` leading units. */
    public duration(seconds: number, style: DurationTextStyle): string {
        let formatter = this.durationFormatters.get(style.tag);
        if (formatter === undefined) {
            const durationFormat = (Intl as unknown as IntlWithDurationFormat).DurationFormat;
            formatter = new durationFormat(this.locale, { style: style.jsStyle });
            this.durationFormatters.set(style.tag, formatter);
        }
        return formatter.format(this.decomposeDuration(seconds, style.maximumUnitCount));
    }

    /** Formats a numeric or percentage `value` according to `style`. */
    public number(value: number, style: NumberTextStyle): string {
        let formatter = this.numberFormatters.get(style.tag);
        if (formatter === undefined) {
            formatter = new Intl.NumberFormat(this.locale, {
                style: style.jsStyle as Intl.NumberFormatOptions["style"],
                maximumFractionDigits: style.maximumFractionDigits,
            });
            this.numberFormatters.set(style.tag, formatter);
        }
        return formatter.format(value);
    }

    /** Joins non-empty `parts` with `style`'s localized separator template or conjunction formatter. */
    public join(style: TextJoinStyle, parts: readonly string[]): string {
        const nonEmpty = parts.filter((part: string): boolean => part.length > 0);
        const first = nonEmpty[0];
        if (first === undefined) {
            return "";
        }
        if (nonEmpty.length === 1) {
            return first;
        }
        if (style.isConjunction) {
            const formatter = (this.listFormatter ??= new Intl.ListFormat(this.locale, {
                style: "long",
                type: "conjunction",
            }));
            return formatter.format(nonEmpty);
        }
        const separator = style.separatorFormat;
        if (separator === null) {
            throw new Error(`TextJoinStyle ${style.name} has no separator format.`);
        }
        let result = first;
        for (let index = 1; index < nonEmpty.length; index += 1) {
            const part = nonEmpty[index];
            if (part !== undefined) {
                result = this.format(separator, [result, part]);
            }
        }
        return result;
    }

    private byteUnitFormatter(
        unit: string,
        unitDisplay: Intl.NumberFormatOptions["unitDisplay"],
        maximumFractionDigits: number,
    ): Intl.NumberFormat {
        const key = `${unit}:${unitDisplay ?? ""}:${maximumFractionDigits}`;
        let formatter = this.byteFormatters.get(key);
        if (formatter === undefined) {
            formatter = new Intl.NumberFormat(this.locale, {
                style: "unit",
                unit,
                unitDisplay,
                maximumFractionDigits,
            });
            this.byteFormatters.set(key, formatter);
        }
        return formatter;
    }

    private decomposeDuration(seconds: number, maximumUnitCount: number): DurationParts {
        const totalSeconds = Math.max(1, Math.round(seconds));
        if (totalSeconds < TextFormat.secondsPerMinute) {
            return { seconds: totalSeconds };
        }
        if (totalSeconds < TextFormat.secondsPerHour) {
            if (maximumUnitCount <= 1) {
                const roundedMinutes = Math.round(totalSeconds / TextFormat.secondsPerMinute);
                if (roundedMinutes >= TextFormat.secondsPerMinute) {
                    return { hours: 1 };
                }
                return { minutes: roundedMinutes };
            }
            const minutes = Math.floor(totalSeconds / TextFormat.secondsPerMinute);
            const remainingSeconds = totalSeconds % TextFormat.secondsPerMinute;
            if (remainingSeconds === 0) {
                return { minutes };
            }
            return { minutes, seconds: remainingSeconds };
        }
        if (maximumUnitCount <= 1) {
            return { hours: Math.round(totalSeconds / TextFormat.secondsPerHour) };
        }
        if (maximumUnitCount === 2) {
            const totalMinutes = Math.round(totalSeconds / TextFormat.secondsPerMinute);
            const hours = Math.floor(totalMinutes / TextFormat.secondsPerMinute);
            const minutes = totalMinutes % TextFormat.secondsPerMinute;
            if (minutes === 0) {
                return { hours };
            }
            return { hours, minutes };
        }
        const hours = Math.floor(totalSeconds / TextFormat.secondsPerHour);
        const remainder = totalSeconds % TextFormat.secondsPerHour;
        const minutes = Math.floor(remainder / TextFormat.secondsPerMinute);
        const remainingSeconds = remainder % TextFormat.secondsPerMinute;
        const result: DurationParts = { hours };
        if (minutes > 0) {
            result.minutes = minutes;
        }
        if (remainingSeconds > 0) {
            result.seconds = remainingSeconds;
        }
        return result;
    }

    // #endregion
}
