/**
 * Date values. Apex Date, Datetime and Time are treated as immutable values.
 * In Apex, a Date is also instanceof Datetime, so checking for a Datetime also checks that it is not a Date.
 */
public with sharing class FjsDates {
    public static final Integer K_NONE = 0, K_DATE = 1, K_DATETIME = 2, K_TIME = 3;

    // Ids of namespace and value methods (ids of FjsBuiltins.Fn)
    public static final Integer F_DATE = 170, F_DATETIME = 171, F_TIME = 172, D_TODAY = 173, D_PARSE = 174, D_OF = 175,
        DT_NOW = 176, DT_PARSE = 177, T_PARSE = 178, T_OF = 179, V_ADDDAYS = 180, V_ADDMONTHS = 181, V_ADDYEARS = 182,
        V_DAYSBETWEEN = 183, V_ADDHOURS = 184, V_ADDMINUTES = 185, V_ADDSECONDS = 186, V_TODATE = 187;

    public static Boolean isId(Integer id) {
        return id >= F_DATE && id <= V_TODATE;
    }

    public static Integer kind(Object v) {
        if (v instanceof Date) {
            return K_DATE;
        }
        if (v instanceof Datetime) {
            return K_DATETIME;
        }
        if (v instanceof Time) {
            return K_TIME;
        }
        return K_NONE;
    }

    public static Boolean isDateValue(Object v) {
        return v instanceof Datetime || v instanceof Time;
    }

    private static String kindName(Integer k) {
        return k == K_DATE ? 'Date' : (k == K_DATETIME ? 'Datetime' : 'Time');
    }

    // ---- Strings, comparison and keys ----

    /** Date as 2026-11-29, Datetime in UTC as 2026-11-29T03:00:00.000Z, Time as 09:04:05.006. */
    public static String toStr(Object v) {
        Integer k = kind(v);
        if (k == K_DATE) {
            Date d = (Date) v;
            if (d.year() >= 1000) {
                // String.valueOf returns the form "2026-11-29 00:00:00". With a 4-digit year, the first 10 characters are the date
                return String.valueOf(d).left(10);
            }
            return pad(d.year(), 4) + '-' + pad(d.month(), 2) + '-' + pad(d.day(), 2);
        }
        if (k == K_DATETIME) {
            return ((Datetime) v).formatGmt('yyyy-MM-dd\'T\'HH:mm:ss.SSS\'Z\'');
        }
        Time t = (Time) v;
        return pad(t.hour(), 2) + ':' + pad(t.minute(), 2) + ':' + pad(t.second(), 2) + '.' + pad(t.millisecond(), 3);
    }

    private static String pad(Integer n, Integer width) {
        return String.valueOf(n).leftPad(width, '0');
    }

    /** A key for Map and Set, built from the kind and the value so that it matches ===. */
    public static String key(Object v) {
        Integer k = kind(v);
        if (k == K_DATETIME) {
            return 'T:' + ((Datetime) v).getTime();
        }
        return (k == K_DATE ? 'D:' : 'H:') + toStr(v);
    }

    public static Boolean equals(Object a, Object b) {
        Integer k = kind(a);
        if (k != kind(b)) {
            return false;
        }
        if (k == K_DATE) {
            return (Date) a == (Date) b;
        }
        if (k == K_DATETIME) {
            return ((Datetime) a).getTime() == ((Datetime) b).getTime();
        }
        return (Time) a == (Time) b;
    }

    /** Compares only values of the same kind. Returns -1, 0 or 1. */
    public static Integer compare(Object a, Object b, String op) {
        Integer k = kind(a);
        if (k == K_NONE || k != kind(b)) {
            throw FjsError.typeError('To compare dates with the operator "' + op + '", both sides must be the same kind (Date, Datetime or Time) (to compare with a string, convert it with Date.parse(...))');
        }
        if (k == K_DATE) {
            Date x = (Date) a;
            Date y = (Date) b;
            return x < y ? -1 : (x > y ? 1 : 0);
        }
        if (k == K_DATETIME) {
            Long x = ((Datetime) a).getTime();
            Long y = ((Datetime) b).getTime();
            return x < y ? -1 : (x > y ? 1 : 0);
        }
        Time x = (Time) a;
        Time y = (Time) b;
        return x < y ? -1 : (x > y ? 1 : 0);
    }

    // ---- Properties and methods ----

    private static Map<String, FjsBuiltins.Fn> methods;

    private static FjsBuiltins.Fn method(String name) {
        if (methods == null) {
            methods = new Map<String, FjsBuiltins.Fn>{
                'addDays' => new FjsBuiltins.Fn('addDays', V_ADDDAYS), 'addMonths' => new FjsBuiltins.Fn('addMonths', V_ADDMONTHS),
                'addYears' => new FjsBuiltins.Fn('addYears', V_ADDYEARS), 'daysBetween' => new FjsBuiltins.Fn('daysBetween', V_DAYSBETWEEN),
                'addHours' => new FjsBuiltins.Fn('addHours', V_ADDHOURS), 'addMinutes' => new FjsBuiltins.Fn('addMinutes', V_ADDMINUTES),
                'addSeconds' => new FjsBuiltins.Fn('addSeconds', V_ADDSECONDS), 'toDate' => new FjsBuiltins.Fn('toDate', V_TODATE)
            };
        }
        return methods.get(name);
    }

    private static final Map<Integer, Set<String>> METHODS_BY_KIND = new Map<Integer, Set<String>>{
        K_DATE => new Set<String>{ 'addDays', 'addMonths', 'addYears', 'daysBetween' },
        K_DATETIME => new Set<String>{ 'addDays', 'addHours', 'addMinutes', 'addSeconds', 'toDate' },
        K_TIME => new Set<String>()
    };

    public static Object getProp(Object v, String name) {
        Integer k = kind(v);
        if (k == K_DATE) {
            Date d = (Date) v;
            if (name.equals('year')) {
                return d.year();
            }
            if (name.equals('month')) {
                return d.month();
            }
            if (name.equals('day')) {
                return d.day();
            }
        } else if (k == K_TIME) {
            Time t = (Time) v;
            if (name.equals('hour')) {
                return t.hour();
            }
            if (name.equals('minute')) {
                return t.minute();
            }
            if (name.equals('second')) {
                return t.second();
            }
            if (name.equals('millisecond')) {
                return t.millisecond();
            }
        }
        if (METHODS_BY_KIND.get(k).contains(name)) {
            return method(name);
        }
        if (!(FjsBuiltins.stringMethod(name) instanceof FjsValues.Undefined)) {
            // Code that treats a date as a string gets a hint on how to fix it, instead of a silent undefined
            throw FjsError.typeError(kindName(k) + ' has no "' + name + '". To treat it as an ISO string, write String(d).' + name + '(...)');
        }
        return FjsValues.UNDEFINED;
    }

    public static Object invoke(FjsBuiltins.Fn f, Object receiver, List<Object> args) {
        Integer id = f.id;
        if (id == F_DATE || id == F_DATETIME || id == F_TIME) {
            throw FjsError.typeError(f.name + ' cannot be called as a function. ' + hint(id));
        }
        if (id == D_TODAY) {
            return Date.today();
        }
        if (id == DT_NOW) {
            return Datetime.now();
        }
        if (id == D_PARSE || id == DT_PARSE || id == T_PARSE) {
            Object s = arg(args, 0);
            Integer k = id == D_PARSE ? K_DATE : (id == DT_PARSE ? K_DATETIME : K_TIME);
            Object r = s instanceof String ? parse(k, (String) s) : null;
            if (r == null) {
                throw FjsError.rangeError('"' + FjsValues.toStr(s) + '" passed to ' + kindName(k) + '.parse is ' + formatHint(k));
            }
            return r;
        }
        if (id == D_OF) {
            Date d = makeDate(intArg(args, 0, 'Date.of'), intArg(args, 1, 'Date.of'), intArg(args, 2, 'Date.of'));
            if (d == null) {
                throw FjsError.rangeError('The year, month and day passed to Date.of are not a valid date');
            }
            return d;
        }
        if (id == T_OF) {
            Integer h = intArg(args, 0, 'Time.of');
            Integer mi = intArg(args, 1, 'Time.of');
            Integer s = args.size() > 2 ? intArg(args, 2, 'Time.of') : 0;
            Integer ms = args.size() > 3 ? intArg(args, 3, 'Time.of') : 0;
            Time t = makeTime(h, mi, s, ms);
            if (t == null) {
                throw FjsError.rangeError('The time passed to Time.of is not a valid time');
            }
            return t;
        }
        // Value methods
        Integer k = kind(receiver);
        if (k == K_NONE || !METHODS_BY_KIND.get(k).contains(f.name)) {
            throw FjsError.typeError('The method "' + f.name + '" cannot be used on this value');
        }
        if (id == V_DAYSBETWEEN) {
            Object other = arg(args, 0);
            if (kind(other) != K_DATE) {
                throw FjsError.typeError('The argument of daysBetween must be a Date');
            }
            return ((Date) receiver).daysBetween((Date) other);
        }
        if (id == V_TODATE) {
            Datetime dt = (Datetime) receiver;
            Object tz = arg(args, 0);
            if (FjsValues.isUndefined(tz)) {
                return dt.date();
            }
            if (!(tz instanceof String) || !TimeZone.getTimeZone((String) tz).getID().equals((String) tz)) {
                throw FjsError.rangeError('"' + FjsValues.toStr(tz) + '" passed to toDate is not a time zone name (such as Asia/Tokyo)');
            }
            return Date.valueOf(dt.format('yyyy-MM-dd', (String) tz));
        }
        Integer n = intArg(args, 0, f.name);
        if (k == K_DATE) {
            Date d = (Date) receiver;
            return id == V_ADDDAYS ? d.addDays(n) : (id == V_ADDMONTHS ? d.addMonths(n) : d.addYears(n));
        }
        Datetime dt = (Datetime) receiver;
        if (id == V_ADDDAYS) {
            return dt.addDays(n);
        }
        if (id == V_ADDHOURS) {
            return dt.addHours(n);
        }
        return id == V_ADDMINUTES ? dt.addMinutes(n) : dt.addSeconds(n);
    }

    public static String hint(Integer id) {
        if (id == F_DATE) {
            return 'Create dates with Date.today(), Date.parse(\'2026-11-29\') or Date.of(2026, 11, 29)';
        }
        if (id == F_DATETIME) {
            return 'Create datetimes with Datetime.now() or Datetime.parse(\'2026-11-29T03:00:00Z\')';
        }
        return 'Create times with Time.parse(\'09:00\') or Time.of(9, 0)';
    }

    private static String formatHint(Integer k) {
        if (k == K_DATE) {
            return 'not in the form "2026-11-29"';
        }
        if (k == K_DATETIME) {
            return 'not in the form "2026-11-29T03:00:00Z" or "2026-11-29T12:00:00+09:00" (a time zone is required)';
        }
        return 'not in the form "09:00" or "09:00:00.000"';
    }

    private static Object arg(List<Object> args, Integer i) {
        return i < args.size() ? args[i] : FjsValues.UNDEFINED;
    }

    private static Integer intArg(List<Object> args, Integer i, String what) {
        Object v = arg(args, i);
        if (!(v instanceof Decimal) || (Decimal) v != ((Decimal) v).round(System.RoundingMode.DOWN) || ((Decimal) v).abs() > 1000000000) {
            throw FjsError.typeError('Argument ' + (i + 1) + ' of ' + what + ' must be an integer');
        }
        return ((Decimal) v).intValue();
    }

    // ---- Building from strings ----

    private static final Pattern DATE_RE = Pattern.compile('(\\d{4})-(\\d{2})-(\\d{2})');
    private static final Pattern TIME_RE = Pattern.compile('(\\d{2}):(\\d{2})(?::(\\d{2})(?:\\.(\\d{1,3}))?)?');
    private static final Pattern DATETIME_RE = Pattern.compile(
        '(\\d{4})-(\\d{2})-(\\d{2})T(\\d{2}):(\\d{2})(?::(\\d{2})(?:\\.(\\d{1,3}))?)?(Z|([+-])(\\d{2}):(\\d{2}))'
    );

    /** null if the format is invalid. */
    public static Object parse(Integer k, String s) {
        if (k == K_DATE) {
            Matcher m = DATE_RE.matcher(s);
            if (!m.matches()) {
                return null;
            }
            return makeDate(Integer.valueOf(m.group(1)), Integer.valueOf(m.group(2)), Integer.valueOf(m.group(3)));
        }
        if (k == K_TIME) {
            Matcher m = TIME_RE.matcher(s);
            if (!m.matches()) {
                return null;
            }
            return makeTime(Integer.valueOf(m.group(1)), Integer.valueOf(m.group(2)), optInt(m.group(3)), millis(m.group(4)));
        }
        Matcher m = DATETIME_RE.matcher(s);
        if (!m.matches()) {
            return null;
        }
        Date d = makeDate(Integer.valueOf(m.group(1)), Integer.valueOf(m.group(2)), Integer.valueOf(m.group(3)));
        Time t = makeTime(Integer.valueOf(m.group(4)), Integer.valueOf(m.group(5)), optInt(m.group(6)), millis(m.group(7)));
        if (d == null || t == null) {
            return null;
        }
        Long offsetMs = 0;
        if (!m.group(8).equals('Z')) {
            Integer oh = Integer.valueOf(m.group(10));
            Integer om = Integer.valueOf(m.group(11));
            if (oh > 23 || om > 59) {
                return null;
            }
            offsetMs = (oh * 60L + om) * 60000L * (m.group(9).equals('-') ? -1 : 1);
        }
        Long utc = Datetime.newInstanceGmt(d, t).getTime() - offsetMs;
        return Datetime.newInstance(utc);
    }

    private static Integer optInt(String s) {
        return s == null ? 0 : Integer.valueOf(s);
    }

    private static Integer millis(String s) {
        return s == null ? 0 : Integer.valueOf(s.rightPad(3, '0'));
    }

    /** Apex Date.newInstance rolls February 30 over to March 2, so a rolled-over date returns null. */
    private static Date makeDate(Integer y, Integer mo, Integer d) {
        if (y < 1 || y > 9999 || mo < 1 || mo > 12 || d < 1 || d > 31) {
            return null;
        }
        Date r = Date.newInstance(y, mo, d);
        return r.year() == y && r.month() == mo && r.day() == d ? r : null;
    }

    private static Time makeTime(Integer h, Integer mi, Integer s, Integer ms) {
        if (h < 0 || h > 23 || mi < 0 || mi > 59 || s < 0 || s > 59 || ms < 0 || ms > 999) {
            return null;
        }
        return Time.newInstance(h, mi, s, ms);
    }
}
