/**
 * Builtin functions and objects.
 * Function values are represented as Fn and dispatched by id when called. Calling back into a lambda uses the VM's
 * callFunction.
 */
public with sharing class FjsBuiltins {
    public class Fn {
        public String name;
        public Integer id;
        public Boolean isConstructorLike = false;
        public Map<String, Object> statics;
        public Fn(String name, Integer id) {
            this.name = name;
            this.id = id;
        }
        public Object getStatic(String key) {
            if (statics != null && statics.containsKey(key)) {
                return statics.get(key);
            }
            return FjsValues.UNDEFINED;
        }
    }

    public class Namespace {
        public String name;
        public Map<String, Object> members = new Map<String, Object>();
        public Namespace(String name) {
            this.name = name;
        }
        public Object get(String key) {
            return members.containsKey(key) ? members.get(key) : FjsValues.UNDEFINED;
        }
    }

    // Array methods
    public static final Integer A_PUSH = 1, A_POP = 2, A_SLICE = 3, A_CONCAT = 4, A_JOIN = 5, A_INCLUDES = 6,
        A_INDEXOF = 7, A_MAP = 8, A_FILTER = 9, A_REDUCE = 10, A_FOREACH = 11, A_FIND = 12, A_FINDINDEX = 13,
        A_SOME = 14, A_EVERY = 15, A_FLATMAP = 16, A_SORT = 17;
    // String methods
    public static final Integer S_UPPER = 31, S_LOWER = 32, S_TRIM = 33, S_STARTS = 34, S_ENDS = 35,
        S_INCLUDES = 36, S_INDEXOF = 37, S_SLICE = 38, S_SUBSTRING = 39, S_SPLIT = 40, S_REPLACE = 41,
        S_REPLACEALL = 42, S_PADSTART = 43, S_PADEND = 44, S_AT = 45, S_CHARAT = 46, S_CHARCODEAT = 47,
        S_CODEPOINTAT = 48, S_LASTINDEXOF = 49, S_REPEAT = 50, S_TRIMSTART = 51, S_TRIMEND = 52, S_CONCAT = 53;
    // More array methods (ids 300 to 329 also go to the array methods)
    public static final Integer A_AT = 300, A_REVERSE = 301, A_TOSORTED = 302, A_TOREVERSED = 303, A_FLAT = 304,
        A_LASTINDEXOF = 305, A_FINDLAST = 306, A_FINDLASTINDEX = 307, A_REDUCERIGHT = 308, A_SHIFT = 309,
        A_UNSHIFT = 310, A_SPLICE = 311, A_FILL = 312, A_KEYS = 313, A_VALUES = 314, A_ENTRIES = 315;
    public static final Integer AR_OF = 93, S_FROMCHARCODE = 94;
    // Number methods and functions, and more Object and Map functions
    public static final Integer N_TOFIXED = 95, N_TOLOCALESTRING = 96, N_TOSTRING = 97, N_ISINTEGER = 98,
        N_ISSAFEINTEGER = 99, F_PARSEINT = 120, F_PARSEFLOAT = 121, O_FROMENTRIES = 85, O_ASSIGN = 86,
        O_GROUPBY = 87, MAP_GROUPBY = 88;
    // Regular expressions (FjsRegex) and the string methods that take them
    public static final Integer F_REGEXP = 122, RE_ESCAPE = 123, RE_TEST = 124, RE_TOSTRING = 125, S_MATCH = 54,
        S_MATCHALL = 55, S_SEARCH = 56;
    private static Map<String, Fn> regexMethods;

    private class RegexMeter implements FjsRegex.Meter {
        public void step(Integer n) {
            FjsQuota.step(n);
        }
    }
    private static Map<String, Fn> numberMethods;
    // Other functions
    public static final Integer M_ROUND = 61, M_FLOOR = 62, M_CEIL = 63, M_ABS = 64, M_MIN = 65, M_MAX = 66,
        M_SQRT = 67, F_NUMBER = 70, F_STRING = 71, F_BOOLEAN = 72, N_ISNAN = 73, N_ISFINITE = 74,
        F_OBJECT = 80, O_KEYS = 81, O_VALUES = 82, O_ENTRIES = 83, O_ISFROZEN = 84,
        F_ARRAY = 90, AR_ISARRAY = 91, AR_FROM = 92, J_STRINGIFY = 100, J_PARSE = 101, F_ERROR = 110,
        F_MAP = 160, F_SET = 161;
    // Math functions computed with Double (or exactly with Decimal where possible)
    public static final Integer M_TRUNC = 200, M_SIGN = 201, M_POW = 202, M_EXP = 203, M_EXPM1 = 204, M_LOG = 205,
        M_LOG10 = 206, M_LOG2 = 207, M_LOG1P = 208, M_CBRT = 209, M_HYPOT = 210, M_SIN = 211, M_COS = 212,
        M_TAN = 213, M_ASIN = 214, M_ACOS = 215, M_ATAN = 216, M_ATAN2 = 217, M_SINH = 218, M_COSH = 219,
        M_TANH = 220, M_ASINH = 221, M_ACOSH = 222, M_ATANH = 223, M_RANDOM = 224;

    private static Map<String, Fn> arrayMethods;
    private static Map<String, Fn> stringMethods;
    private static Map<String, Object> globals;
    private static Map<String, Fn> constructors = new Map<String, Fn>();

    private static Fn fn(String name, Integer id) {
        return new Fn(name, id);
    }

    /** Whether the array method can run in a dedicated iteration frame. */
    public static Boolean isIterationMethod(Integer id) {
        return id == A_MAP || id == A_FILTER || id == A_REDUCE || id == A_FOREACH || id == A_FIND ||
            id == A_FINDINDEX || id == A_SOME || id == A_EVERY || id == A_FLATMAP || id == A_SORT;
    }

    public static Object arrayMethod(String name) {
        if (arrayMethods == null) {
            arrayMethods = new Map<String, Fn>{
                'push' => fn('push', A_PUSH), 'pop' => fn('pop', A_POP), 'slice' => fn('slice', A_SLICE),
                'concat' => fn('concat', A_CONCAT), 'join' => fn('join', A_JOIN), 'includes' => fn('includes', A_INCLUDES),
                'indexOf' => fn('indexOf', A_INDEXOF), 'map' => fn('map', A_MAP), 'filter' => fn('filter', A_FILTER),
                'reduce' => fn('reduce', A_REDUCE), 'forEach' => fn('forEach', A_FOREACH), 'find' => fn('find', A_FIND),
                'findIndex' => fn('findIndex', A_FINDINDEX), 'some' => fn('some', A_SOME), 'every' => fn('every', A_EVERY),
                'flatMap' => fn('flatMap', A_FLATMAP), 'sort' => fn('sort', A_SORT),
                'at' => fn('at', A_AT), 'reverse' => fn('reverse', A_REVERSE), 'toSorted' => fn('toSorted', A_TOSORTED),
                'toReversed' => fn('toReversed', A_TOREVERSED), 'flat' => fn('flat', A_FLAT),
                'lastIndexOf' => fn('lastIndexOf', A_LASTINDEXOF), 'findLast' => fn('findLast', A_FINDLAST),
                'findLastIndex' => fn('findLastIndex', A_FINDLASTINDEX), 'reduceRight' => fn('reduceRight', A_REDUCERIGHT),
                'shift' => fn('shift', A_SHIFT), 'unshift' => fn('unshift', A_UNSHIFT), 'splice' => fn('splice', A_SPLICE),
                'fill' => fn('fill', A_FILL), 'keys' => fn('keys', A_KEYS), 'values' => fn('values', A_VALUES),
                'entries' => fn('entries', A_ENTRIES)
            };
        }
        return arrayMethods.containsKey(name) ? (Object) arrayMethods.get(name) : FjsValues.UNDEFINED;
    }

    public static Object numberMethod(String name) {
        if (numberMethods == null) {
            numberMethods = new Map<String, Fn>{
                'toFixed' => fn('toFixed', N_TOFIXED), 'toLocaleString' => fn('toLocaleString', N_TOLOCALESTRING),
                'toString' => fn('toString', N_TOSTRING)
            };
        }
        return numberMethods.containsKey(name) ? (Object) numberMethods.get(name) : FjsValues.UNDEFINED;
    }

    /** Properties and methods of a regular expression value. */
    public static Object regexProp(FjsRegex re, String name) {
        if (regexMethods == null) {
            regexMethods = new Map<String, Fn>{ 'test' => fn('test', RE_TEST), 'toString' => fn('toString', RE_TOSTRING) };
        }
        if (regexMethods.containsKey(name)) {
            return regexMethods.get(name);
        }
        switch on name {
            when 'source' {
                return re.source;
            }
            when 'flags' {
                return re.flags;
            }
            when 'global' {
                return re.isGlobal;
            }
            when 'ignoreCase' {
                return re.ignoreCase;
            }
            when 'multiline' {
                return re.multiline;
            }
            when 'dotAll' {
                return re.dotAll;
            }
            when 'sticky', 'unicode', 'hasIndices', 'unicodeSets' {
                return false;
            }
        }
        return FjsValues.UNDEFINED;
    }

    private static FjsError.ThrowException regexError(FjsRegex.RegexException e) {
        return e.kind == 'SyntaxError' ? FjsError.syntaxError(e.getMessage()) : FjsError.rangeError(e.getMessage());
    }

    private static FjsRegex compileRegex(String source, String flags) {
        try {
            return FjsRegex.compile(source, flags);
        } catch (FjsRegex.RegexException e) {
            throw regexError(e);
        }
    }

    /** RegExp(pattern, flags) and new RegExp(pattern, flags): always a new object, as in JavaScript. */
    private static FjsRegex makeRegExp(List<Object> args) {
        Object p = arg(args, 0);
        Object f = arg(args, 1);
        if (p instanceof FjsRegex) {
            FjsRegex r = (FjsRegex) p;
            return compileRegex(r.source, FjsValues.isUndefined(f) ? r.flags : FjsValues.toStr(f)).copy();
        }
        return compileRegex(FjsValues.isUndefined(p) ? '(?:)' : FjsValues.toStr(p), FjsValues.isUndefined(f) ? '' : FjsValues.toStr(f)).copy();
    }

    /**
     * Replaces each match. A string replacement expands $$, $&, $1 and so on; a function is called with the match,
     * the groups (undefined if unmatched), the start index and the whole string, and its result is converted to a
     * string, as in JavaScript.
     */
    private static String replaceMatches(FjsVm vm, String s, List<FjsRegex.Match> matches, Object repl) {
        if (matches.isEmpty()) {
            return s;
        }
        List<String> parts = new List<String>();
        Integer last = 0;
        Integer work = 0;
        for (FjsRegex.Match m : matches) {
            if (++work == FjsQuota.INTERVAL) {
                FjsQuota.step(work);
                work = 0;
            }
            parts.add(s.substring(last, m.startIndex));
            if (repl instanceof String) {
                parts.add(FjsRegex.expand((String) repl, s, m, m.groups.size() - 1));
            } else {
                List<Object> callArgs = matchArray(m);
                callArgs.add(m.startIndex);
                callArgs.add(s);
                parts.add(FjsValues.toStr(vm.callFunction(repl, FjsValues.UNDEFINED, callArgs)));
            }
            last = m.endIndex;
        }
        FjsQuota.step(work);
        parts.add(s.substring(last));
        return String.join(parts, '');
    }

    /** The groups of a match (an unmatched group is undefined). */
    private static List<Object> matchArray(FjsRegex.Match m) {
        List<Object> out = new List<Object>();
        for (String g : m.groups) {
            out.add(g == null ? (Object) FjsValues.UNDEFINED : g);
        }
        return out;
    }

    /** match, matchAll, search, and replace, replaceAll and split with a regular expression. */
    private static Object invokeStringRegex(FjsVm vm, Fn f, String s, FjsRegex re, List<Object> args) {
        Integer id = f.id;
        try {
            if (id == S_SEARCH) {
                FjsRegex.Match m = re.exec(s, 0);
                return m == null ? -1 : m.startIndex;
            }
            if (id == S_MATCH && !re.isGlobal) {
                FjsRegex.Match m = re.exec(s, 0);
                return m == null ? null : new FjsArray(matchArray(m));
            }
            if (id == S_MATCH || id == S_MATCHALL) {
                if (id == S_MATCHALL && !re.isGlobal) {
                    throw FjsError.typeError('matchAll needs a regular expression with the g flag');
                }
                List<Object> out = new List<Object>();
                Integer work = 0;
                for (FjsRegex.Match m : re.matchAll(s)) {
                    out.add(id == S_MATCH ? (Object) m.groups[0] : (Object) new FjsArray(matchArray(m)));
                    if (++work == FjsQuota.INTERVAL) {
                        FjsQuota.step(work);
                        work = 0;
                    }
                }
                FjsQuota.step(work);
                return id == S_MATCH && out.isEmpty() ? null : new FjsArray(out);
            }
            if (id == S_REPLACE || id == S_REPLACEALL) {
                if (id == S_REPLACEALL && !re.isGlobal) {
                    throw FjsError.typeError('replaceAll needs a regular expression with the g flag');
                }
                Object repl = arg(args, 1);
                if (!FjsValues.isCallable(repl)) {
                    return re.replace(s, FjsValues.toStr(repl), re.isGlobal);
                }
                List<FjsRegex.Match> matches = new List<FjsRegex.Match>();
                if (re.isGlobal) {
                    matches = re.matchAll(s);
                } else {
                    FjsRegex.Match m = re.exec(s, 0);
                    if (m != null) {
                        matches.add(m);
                    }
                }
                return replaceMatches(vm, s, matches, repl);
            }
            // split
            Object limArg = arg(args, 1);
            Integer lim = FjsValues.isUndefined(limArg) ? null : Math.max(0, Math.min(toInteger(limArg), 2147483647).intValue());
            List<Object> out = new List<Object>();
            Integer work = 0;
            for (String part : re.split(s, lim)) {
                out.add(part == null ? (Object) FjsValues.UNDEFINED : part);
                if (++work == FjsQuota.INTERVAL) {
                    FjsQuota.step(work);
                    work = 0;
                }
            }
            FjsQuota.step(work);
            return new FjsArray(out);
        } catch (FjsRegex.RegexException e) {
            throw regexError(e);
        }
    }

    public static Object stringMethod(String name) {
        if (stringMethods == null) {
            stringMethods = new Map<String, Fn>{
                'toUpperCase' => fn('toUpperCase', S_UPPER), 'toLowerCase' => fn('toLowerCase', S_LOWER),
                'trim' => fn('trim', S_TRIM), 'startsWith' => fn('startsWith', S_STARTS), 'endsWith' => fn('endsWith', S_ENDS),
                'includes' => fn('includes', S_INCLUDES), 'indexOf' => fn('indexOf', S_INDEXOF), 'slice' => fn('slice', S_SLICE),
                'substring' => fn('substring', S_SUBSTRING), 'split' => fn('split', S_SPLIT), 'replace' => fn('replace', S_REPLACE),
                'replaceAll' => fn('replaceAll', S_REPLACEALL), 'padStart' => fn('padStart', S_PADSTART), 'padEnd' => fn('padEnd', S_PADEND),
                'at' => fn('at', S_AT), 'charAt' => fn('charAt', S_CHARAT), 'charCodeAt' => fn('charCodeAt', S_CHARCODEAT),
                'codePointAt' => fn('codePointAt', S_CODEPOINTAT), 'lastIndexOf' => fn('lastIndexOf', S_LASTINDEXOF),
                'repeat' => fn('repeat', S_REPEAT), 'trimStart' => fn('trimStart', S_TRIMSTART), 'trimEnd' => fn('trimEnd', S_TRIMEND),
                'concat' => fn('concat', S_CONCAT), 'match' => fn('match', S_MATCH), 'matchAll' => fn('matchAll', S_MATCHALL),
                'search' => fn('search', S_SEARCH)
            };
        }
        return stringMethods.containsKey(name) ? (Object) stringMethods.get(name) : FjsValues.UNDEFINED;
    }

    /** The table of builtin names. The second place scripts look up names. */
    public static Map<String, Object> globals() {
        if (globals != null) {
            return globals;
        }
        globals = new Map<String, Object>();
        Namespace mathNs = new Namespace('Math');
        mathNs.members.putAll(new Map<String, Object>{
            'round' => fn('round', M_ROUND), 'floor' => fn('floor', M_FLOOR), 'ceil' => fn('ceil', M_CEIL),
            'abs' => fn('abs', M_ABS), 'min' => fn('min', M_MIN), 'max' => fn('max', M_MAX), 'sqrt' => fn('sqrt', M_SQRT),
            'trunc' => fn('trunc', M_TRUNC), 'sign' => fn('sign', M_SIGN), 'pow' => fn('pow', M_POW),
            'exp' => fn('exp', M_EXP), 'expm1' => fn('expm1', M_EXPM1), 'log' => fn('log', M_LOG),
            'log10' => fn('log10', M_LOG10), 'log2' => fn('log2', M_LOG2), 'log1p' => fn('log1p', M_LOG1P),
            'cbrt' => fn('cbrt', M_CBRT), 'hypot' => fn('hypot', M_HYPOT), 'sin' => fn('sin', M_SIN),
            'cos' => fn('cos', M_COS), 'tan' => fn('tan', M_TAN), 'asin' => fn('asin', M_ASIN),
            'acos' => fn('acos', M_ACOS), 'atan' => fn('atan', M_ATAN), 'atan2' => fn('atan2', M_ATAN2),
            'sinh' => fn('sinh', M_SINH), 'cosh' => fn('cosh', M_COSH), 'tanh' => fn('tanh', M_TANH),
            'asinh' => fn('asinh', M_ASINH), 'acosh' => fn('acosh', M_ACOSH), 'atanh' => fn('atanh', M_ATANH),
            'random' => fn('random', M_RANDOM),
            'PI' => Decimal.valueOf('3.141592653589793'), 'E' => Decimal.valueOf('2.718281828459045'),
            'LN2' => Decimal.valueOf('0.6931471805599453'), 'LN10' => Decimal.valueOf('2.302585092994046'),
            'LOG2E' => Decimal.valueOf('1.4426950408889634'), 'LOG10E' => Decimal.valueOf('0.4342944819032518'),
            'SQRT2' => Decimal.valueOf('1.4142135623730951'), 'SQRT1_2' => Decimal.valueOf('0.7071067811865476')
        });
        Namespace jsonNs = new Namespace('JSON');
        jsonNs.members.putAll(new Map<String, Object>{ 'stringify' => fn('stringify', J_STRINGIFY), 'parse' => fn('parse', J_PARSE) });
        Fn numberFn = ctorLike('Number', F_NUMBER);
        Fn parseIntFn = fn('parseInt', F_PARSEINT);
        Fn parseFloatFn = fn('parseFloat', F_PARSEFLOAT);
        numberFn.statics = new Map<String, Object>{
            'isNaN' => fn('isNaN', N_ISNAN), 'isFinite' => fn('isFinite', N_ISFINITE), 'isInteger' => fn('isInteger', N_ISINTEGER),
            'isSafeInteger' => fn('isSafeInteger', N_ISSAFEINTEGER), 'parseInt' => parseIntFn, 'parseFloat' => parseFloatFn
        };
        Fn objectFn = ctorLike('Object', F_OBJECT);
        objectFn.statics = new Map<String, Object>{
            'keys' => fn('keys', O_KEYS), 'values' => fn('values', O_VALUES), 'entries' => fn('entries', O_ENTRIES),
            'isFrozen' => fn('isFrozen', O_ISFROZEN), 'fromEntries' => fn('fromEntries', O_FROMENTRIES),
            'assign' => fn('assign', O_ASSIGN), 'groupBy' => fn('groupBy', O_GROUPBY)
        };
        Fn regexpFn = ctorLike('RegExp', F_REGEXP);
        regexpFn.statics = new Map<String, Object>{ 'escape' => fn('escape', RE_ESCAPE) };
        FjsRegex.meter = new RegexMeter();
        Fn mapFn = ctorLike('Map', F_MAP);
        mapFn.statics = new Map<String, Object>{ 'groupBy' => fn('groupBy', MAP_GROUPBY) };
        Fn arrayFn = ctorLike('Array', F_ARRAY);
        arrayFn.statics = new Map<String, Object>{
            'isArray' => fn('isArray', AR_ISARRAY), 'from' => fn('from', AR_FROM), 'of' => fn('of', AR_OF)
        };
        Fn stringFn = ctorLike('String', F_STRING);
        stringFn.statics = new Map<String, Object>{ 'fromCharCode' => fn('fromCharCode', S_FROMCHARCODE) };
        globals.putAll(new Map<String, Object>{
            'Math' => mathNs, 'JSON' => jsonNs, 'Number' => numberFn, 'String' => stringFn,
            'Boolean' => ctorLike('Boolean', F_BOOLEAN), 'Object' => objectFn, 'Array' => arrayFn,
            'Infinity' => FjsValues.INFINITY, 'NaN' => FjsValues.NAN, 'undefined' => FjsValues.UNDEFINED,
            'Map' => mapFn, 'Set' => ctorLike('Set', F_SET), 'parseInt' => parseIntFn, 'parseFloat' => parseFloatFn,
            'RegExp' => regexpFn
        });
        Fn dateFn = ctorLike('Date', FjsDates.F_DATE);
        dateFn.statics = new Map<String, Object>{
            'today' => fn('today', FjsDates.D_TODAY), 'parse' => fn('parse', FjsDates.D_PARSE), 'of' => fn('of', FjsDates.D_OF)
        };
        Fn datetimeFn = ctorLike('Datetime', FjsDates.F_DATETIME);
        datetimeFn.statics = new Map<String, Object>{ 'now' => fn('now', FjsDates.DT_NOW), 'parse' => fn('parse', FjsDates.DT_PARSE) };
        Fn timeFn = ctorLike('Time', FjsDates.F_TIME);
        timeFn.statics = new Map<String, Object>{ 'parse' => fn('parse', FjsDates.T_PARSE), 'of' => fn('of', FjsDates.T_OF) };
        globals.putAll(new Map<String, Object>{ 'Date' => dateFn, 'Datetime' => datetimeFn, 'Time' => timeFn });
        for (String errName : new List<String>{ 'Error', 'TypeError', 'RangeError', 'ReferenceError', 'SyntaxError' }) {
            globals.put(errName, ctorLike(errName, F_ERROR));
        }
        return globals;
    }

    private static Fn ctorLike(String name, Integer id) {
        Fn f = fn(name, id);
        f.isConstructorLike = true;
        constructors.put(name, f);
        return f;
    }

    public static Boolean isInstance(Object v, Fn ctor) {
        String n = ctor.name;
        if (n.equals('Object')) {
            return true;
        }
        if (n.equals('Array')) {
            return v instanceof FjsArray;
        }
        if (ctor.id == F_MAP) {
            return v instanceof FjsCollections.ScriptMap;
        }
        if (ctor.id == F_REGEXP) {
            return v instanceof FjsRegex;
        }
        if (ctor.id == F_SET) {
            return v instanceof FjsCollections.ScriptSet;
        }
        if (ctor.id == F_ERROR) {
            return v instanceof FjsError && ((FjsError) v).isKindOf(n);
        }
        if (ctor.id == FjsDates.F_DATE) {
            return FjsDates.kind(v) == FjsDates.K_DATE;
        }
        if (ctor.id == FjsDates.F_DATETIME) {
            return FjsDates.kind(v) == FjsDates.K_DATETIME;
        }
        if (ctor.id == FjsDates.F_TIME) {
            return FjsDates.kind(v) == FjsDates.K_TIME;
        }

        return false;
    }

    // ---- new ----

    public static Object construct(Object callee, List<Object> args) {
        if (callee instanceof FjsHostConstructor) {
            // Converted like any value from the host, so that a List or Map it returns becomes an array or an object
            FjsHostConstructor ctor = (FjsHostConstructor) callee;
            List<Object> hostArgs = FjsMarshal.constructorArgs(ctor, args);
            Object made;
            try {
                made = ctor.construct(hostArgs);
            } catch (Exception e) {
                // Host constructors are host code: what they throw (other than ForceScript's own errors) ends the run as ExternalError
                throw FjsException.isOwn(e) ? e : FjsException.externalError('Host constructor ' + ctor.constructorName(), e);
            }
            return FjsMarshal.toScript(made, 0);
        }
        if (callee instanceof Fn && ((Fn) callee).id == F_ERROR) {
            Fn f = (Fn) callee;
            Object msg = args.isEmpty() ? FjsValues.UNDEFINED : args[0];
            return new FjsError(f.name, FjsValues.isUndefined(msg) ? (Object) '' : FjsValues.toStr(msg));
        }
        if (callee instanceof Fn && (((Fn) callee).id == F_MAP || ((Fn) callee).id == F_SET)) {
            return FjsCollections.construct(((Fn) callee).id == F_MAP, args.isEmpty() ? FjsValues.UNDEFINED : args[0]);
        }
        if (callee instanceof Fn && ((Fn) callee).id == F_REGEXP) {
            return makeRegExp(args);
        }
        if (callee instanceof Fn && FjsDates.isId(((Fn) callee).id)) {
            throw FjsError.typeError('new ' + ((Fn) callee).name + '(...) is not supported. ' + FjsDates.hint(((Fn) callee).id));
        }
        if (callee instanceof Fn && ((Fn) callee).isConstructorLike) {
            throw FjsError.typeError('new ' + ((Fn) callee).name + '(...) is not supported');
        }
        throw FjsError.typeError('new can only be used with a constructor');
    }

    // ---- Calls ----

    private static Object arg(List<Object> args, Integer i) {
        return i < args.size() ? args[i] : FjsValues.UNDEFINED;
    }

    private static FjsArray requireArray(Object receiver, String method) {
        if (!(receiver instanceof FjsArray)) {
            throw FjsError.typeError('The array method "' + method + '" can only be used on arrays');
        }
        return (FjsArray) receiver;
    }

    private static String requireString(Object receiver, String method) {
        if (!(receiver instanceof String)) {
            throw FjsError.typeError('The string method "' + method + '" can only be used on strings');
        }
        return (String) receiver;
    }

    private static Object requireCallable(Object f, String method) {
        if (!FjsValues.isCallable(f)) {
            throw FjsError.typeError('The argument of ' + method + ' must be a function');
        }
        return f;
    }

    private static Integer relIndex(Object v, Integer len, Integer dflt) {
        if (v instanceof Integer) {
            Integer i = (Integer) v;
            return i < 0 ? Math.max(len + i, 0) : Math.min(i, len);
        }
        if (v instanceof FjsValues.Undefined) {
            return dflt;
        }
        Decimal d = toInteger(v);
        Integer i = d < -len ? -len : (d > len ? len : d.intValue());
        return i < 0 ? Math.max(len + i, 0) : Math.min(i, len);
    }

    private static Decimal toInteger(Object v) {
        Object n = toNumber(v);
        if (n instanceof FjsValues.NonFinite) {
            Integer s = ((FjsValues.NonFinite) n).sign;
            return s == 0 ? 0 : (s > 0 ? 2147483647 : -2147483647);
        }
        return ((Decimal) n).round(System.RoundingMode.DOWN);
    }

    public static Object toNumber(Object v) {
        if (FjsValues.isNumber(v)) {
            return v;
        }
        if (v == null) {
            return 0;
        }
        if (FjsValues.isUndefined(v)) {
            return FjsValues.NAN;
        }
        if (v instanceof Boolean) {
            return (Boolean) v ? 1 : 0;
        }
        if (v instanceof String) {
            String s = ((String) v).trim();
            if (s.length() == 0) {
                return 0;
            }
            if (s.equals('Infinity') || s.equals('+Infinity')) {
                return FjsValues.INFINITY;
            }
            if (s.equals('-Infinity')) {
                return FjsValues.NEG_INFINITY;
            }
            try {
                FjsLexer lx = new FjsLexer(s.startsWith('-') || s.startsWith('+') ? s.substring(1) : s);
                if (lx.tokens.size() == 2 && lx.tokens[0].kind == FjsLexer.NUM && !lx.tokens[0].text.contains('_')) {
                    Object num = lx.tokens[0].num;
                    return s.startsWith('-') ? FjsValues.negate(num) : num;
                }
            } catch (FjsException e) {
                return FjsValues.NAN;
            }
            return FjsValues.NAN;
        }
        return FjsValues.NAN;
    }

    // ---- Math functions other than round, floor, ceil, abs, min, max and sqrt ----

    private static final Double LN2_DOUBLE = Math.log(2);
    // Apex Math throws on some arguments outside the domain (asin(2), sqrt(-1), a Double division by zero)
    // instead of returning NaN, so those cases return this value first
    private static final Double NAN_DOUBLE = Double.valueOf('NaN');

    private static Object invokeMath(Integer id, List<Object> args) {
        if (id == M_RANDOM) {
            return FjsValues.fromDouble(Math.random());
        }
        if (id == M_HYPOT) {
            return hypot(args);
        }
        Object x = toNumber(arg(args, 0));
        if (id == M_POW) {
            return FjsValues.arith('**', x, toNumber(arg(args, 1)));
        }
        if (id == M_TRUNC || id == M_SIGN) {
            // Computed exactly with Decimal
            if (x instanceof FjsValues.NonFinite) {
                Integer s = ((FjsValues.NonFinite) x).sign;
                return id == M_TRUNC || s == 0 ? x : (Object) s;
            }
            Decimal d = (Decimal) x;
            if (id == M_TRUNC) {
                return FjsValues.num(d.round(System.RoundingMode.DOWN));
            }
            return d > 0 ? 1 : (d < 0 ? -1 : 0);
        }
        Double a = FjsValues.toDouble(x);
        if (a == null) {
            return FjsValues.NAN;
        }
        if (id == M_ATAN2) {
            Double b = FjsValues.toDouble(toNumber(arg(args, 1)));
            return b == null ? (Object) FjsValues.NAN : FjsValues.fromDouble(Math.atan2(a, b));
        }
        return FjsValues.fromDouble(mathOfDouble(id, a));
    }

    private static Double mathOfDouble(Integer id, Double a) {
        switch on id {
            when 203 {
                return Math.exp(a);
            }
            when 204 {
                // exp(a) - 1 loses precision near 0, so a short series is used there
                return Math.abs(a) < 0.00001 ? a + a * a / 2 + a * a * a / 6 : Math.exp(a) - 1;
            }
            when 205 {
                return Math.log(a);
            }
            when 206 {
                return Math.log10(a);
            }
            when 207 {
                Double r = Math.log(a) / LN2_DOUBLE;
                // Exact for powers of two (log(8) / log(2) is not exactly 3 in Double)
                if (a > 0 && a < Double.valueOf('Infinity')) {
                    Long k = Math.roundToLong(r);
                    if (Math.pow(2, k) == a) {
                        return Double.valueOf(k);
                    }
                }
                return r;
            }
            when 208 {
                // log(1 + a) loses precision near 0, so a short series is used there
                return Math.abs(a) < 0.00001 ? a - a * a / 2 + a * a * a / 3 : Math.log(1 + a);
            }
            when 209 {
                return Math.cbrt(a);
            }
            when 211 {
                return Math.sin(a);
            }
            when 212 {
                return Math.cos(a);
            }
            when 213 {
                return Math.tan(a);
            }
            when 214 {
                return Math.abs(a) > 1 ? NAN_DOUBLE : Math.asin(a);
            }
            when 215 {
                return Math.abs(a) > 1 ? NAN_DOUBLE : Math.acos(a);
            }
            when 216 {
                return Math.atan(a);
            }
            when 218 {
                return Math.sinh(a);
            }
            when 219 {
                return Math.cosh(a);
            }
            when 220 {
                return Math.tanh(a);
            }
            when 221 {
                if (a == 0) {
                    return a;
                }
                Double m = Math.abs(a);
                Double r = Math.log(m + Math.sqrt(m * m + 1));
                return a < 0 ? -r : r;
            }
            when 222 {
                return a < 1 ? NAN_DOUBLE : Math.log(a + Math.sqrt(a * a - 1));
            }
            when else {
                // atanh
                if (a == 1 || a == -1) {
                    return Double.valueOf(a > 0 ? 'Infinity' : '-Infinity');
                }
                return Math.abs(a) > 1 ? NAN_DOUBLE : 0.5 * Math.log((1 + a) / (1 - a));
            }
        }
    }

    private static Object hypot(List<Object> args) {
        // An infinite argument wins over NaN, as in ECMAScript
        Boolean nan = false;
        Decimal sum = 0;
        for (Object a : args) {
            Object n = toNumber(a);
            if (n instanceof FjsValues.NonFinite) {
                if (((FjsValues.NonFinite) n).sign != 0) {
                    return FjsValues.INFINITY;
                }
                nan = true;
            } else {
                Decimal d = (Decimal) n;
                sum += d * d;
            }
        }
        if (nan) {
            return FjsValues.NAN;
        }
        return FjsValues.fromDouble(Math.sqrt(sum.doubleValue()));
    }

    private static Boolean sameValueZero(Object a, Object b) {
        if (FjsValues.isNaN(a) && FjsValues.isNaN(b)) {
            return true;
        }
        return FjsValues.strictEquals(a, b);
    }

    public static Object invoke(FjsVm vm, Fn f, Object receiver, List<Object> args) {
        Integer id = f.id;
        // Dispatches by id range (comparisons are written inline, because calling a small predicate method costs about 3µs per call)
        if (id < 30 || (id >= A_AT && id < 330)) {
            return invokeArray(vm, f, requireArray(receiver, f.name), args);
        }
        if (id < 60) {
            return invokeString(vm, f, requireString(receiver, f.name), args);
        }
        if (id >= FjsCollections.C_GET && id <= FjsCollections.C_ADD) {
            return FjsCollections.invoke(vm, f, receiver, args);
        }
        if (id == F_MAP || id == F_SET) {
            throw FjsError.typeError(f.name + ' must be called with new');
        }
        if (id >= FjsDates.F_DATE && id <= FjsDates.V_TODATE) {
            return FjsDates.invoke(f, receiver, args);
        }
        if (id >= M_TRUNC && id <= M_RANDOM) {
            return invokeMath(id, args);
        }
        switch on id {
            when 61, 62, 63, 64, 67 {
                Object n = toNumber(arg(args, 0));
                if (n instanceof FjsValues.NonFinite) {
                    if (id == 67 && ((FjsValues.NonFinite) n).sign < 0) {
                        return FjsValues.NAN;
                    }
                    return id == 64 && ((FjsValues.NonFinite) n).sign < 0 ? FjsValues.INFINITY : n;
                }
                Decimal d = (Decimal) n;
                if (id == 61) {
                    return FjsValues.num((d + 0.5).round(System.RoundingMode.FLOOR));
                }
                if (id == 62) {
                    return FjsValues.num(d.round(System.RoundingMode.FLOOR));
                }
                if (id == 63) {
                    return FjsValues.num(d.round(System.RoundingMode.CEILING));
                }
                if (id == 64) {
                    return FjsValues.num(d.abs());
                }
                if (d < 0) {
                    return FjsValues.NAN;
                }
                return FjsValues.num(Decimal.valueOf(Math.sqrt(d.doubleValue())));
            }
            when 65, 66 {
                Object best = id == 65 ? (Object) FjsValues.INFINITY : (Object) FjsValues.NEG_INFINITY;
                for (Object a : args) {
                    Object n = toNumber(a);
                    if (FjsValues.isNaN(n)) {
                        return FjsValues.NAN;
                    }
                    Integer c = FjsValues.compare(n, best, id == 65 ? 'min' : 'max');
                    if ((id == 65 && c < 0) || (id == 66 && c > 0)) {
                        best = n;
                    }
                }
                return best;
            }
            when 70 {
                return args.isEmpty() ? (Object) 0 : toNumber(args[0]);
            }
            when 71 {
                return args.isEmpty() ? '' : FjsValues.toStr(args[0]);
            }
            when 72 {
                return FjsValues.toBoolean(arg(args, 0));
            }
            when 73 {
                return FjsValues.isNaN(arg(args, 0));
            }
            when 74 {
                Object v = arg(args, 0);
                return v instanceof Decimal;
            }
            when 80 {
                Object v = arg(args, 0);
                if (FjsValues.isNullish(v)) {
                    return new FjsObject();
                }
                if (v instanceof String || v instanceof Boolean || FjsValues.isNumber(v)) {
                    throw FjsError.typeError('Wrapping a primitive with Object is not supported');
                }
                return v;
            }
            when 81, 82, 83 {
                Object v = arg(args, 0);
                List<Object> out = new List<Object>();
                Integer work = 0;
                if (v instanceof FjsObject && id != 83) {
                    Map<String, Object> m = ((FjsObject) v).props;
                    FjsQuota.step(1 + m.size() / 1024);
                    if (id == 81) {
                        out.addAll(new List<String>(m.keySet()));
                    } else {
                        out.addAll(m.values());
                    }
                } else if (v instanceof FjsObject) {
                    Map<String, Object> m = ((FjsObject) v).props;
                    for (String k : m.keySet()) {
                        out.add(id == 81 ? (Object) k : (id == 82 ? m.get(k) : (Object) pair(k, m.get(k))));
                        if (++work == FjsQuota.INTERVAL) {
                            FjsQuota.step(work);
                            work = 0;
                        }
                    }
                } else if (v instanceof FjsArray) {
                    List<Object> l = ((FjsArray) v).items;
                    for (Integer i = 0; i < l.size(); i++) {
                        out.add(id == 81 ? (Object) String.valueOf(i) : (id == 82 ? l[i] : (Object) pair(String.valueOf(i), l[i])));
                        if (++work == FjsQuota.INTERVAL) {
                            FjsQuota.step(work);
                            work = 0;
                        }
                    }
                } else if (FjsValues.isNullish(v)) {
                    throw FjsError.typeError('Cannot convert null or undefined to an object');
                } else {
                    if (FjsValues.isHostObject(v)) {
                        for (String k : FjsValues.hostKeys(v)) {
                            if (id == 81) {
                                out.add(k);
                                continue;
                            }
                            Object fv = FjsValues.hostGet(v, k);
                            out.add(id == 82 ? fv : (Object) pair(k, fv));
                        }
                    }
                }
                FjsQuota.step(work);
                return new FjsArray(out);
            }
            when 84 {
                Object v = arg(args, 0);
                if (v instanceof FjsArray) {
                    return ((FjsArray) v).readOnly;
                }
                if (v instanceof FjsObject) {
                    return ((FjsObject) v).readOnly;
                }
                if (FjsValues.isHostObject(v)) {
                    return true;
                }
                return !(v instanceof FjsObject || v instanceof FjsError);
            }
            when 90 {
                throw FjsError.typeError('Array(...) is not supported (use an array literal)');
            }
            when 91 {
                return arg(args, 0) instanceof FjsArray;
            }
            when 92 {
                List<Object> items = iterate(arg(args, 0), 'Array.from');
                Object mapFn = arg(args, 1);
                if (FjsValues.isUndefined(mapFn)) {
                    return new FjsArray(new List<Object>(items));
                }
                requireCallable(mapFn, 'Array.from');
                Object thisArg = arg(args, 2);
                List<Object> out = new List<Object>();
                for (Integer i = 0; i < items.size(); i++) {
                    out.add(vm.callFunction(mapFn, thisArg, new List<Object>{ items[i], i }));
                }
                return new FjsArray(out);
            }
            when 93 {
                return new FjsArray(new List<Object>(args));
            }
            when 122 {
                return makeRegExp(args);
            }
            when 123 {
                return FjsRegex.escape(FjsValues.toStr(arg(args, 0)));
            }
            when 124, 125 {
                if (!(receiver instanceof FjsRegex)) {
                    throw FjsError.typeError('The method "' + f.name + '" can only be used on a regular expression');
                }
                FjsRegex re = (FjsRegex) receiver;
                if (id == 125) {
                    return re.toString();
                }
                try {
                    return re.test(FjsValues.toStr(arg(args, 0)));
                } catch (FjsRegex.RegexException e) {
                    throw regexError(e);
                }
            }
            when 95, 96, 97 {
                return invokeNumber(f, receiver, args);
            }
            when 98, 99 {
                Object v = arg(args, 0);
                if (!(v instanceof Decimal)) {
                    return false;
                }
                Decimal d = (Decimal) v;
                return d == d.round(System.RoundingMode.DOWN) && (id == 98 || d.abs() <= 9007199254740991L);
            }
            when 120 {
                return parseIntValue(FjsValues.toStr(arg(args, 0)), arg(args, 1));
            }
            when 121 {
                return parseFloatValue(FjsValues.toStr(arg(args, 0)));
            }
            when 85 {
                Map<String, Object> out = new Map<String, Object>();
                Integer work = 0;
                for (Object item : iterate(arg(args, 0), 'Object.fromEntries')) {
                    if (++work == FjsQuota.INTERVAL) {
                        FjsQuota.step(work);
                        work = 0;
                    }
                    if (!(item instanceof FjsArray)) {
                        throw FjsError.typeError('Elements of Object.fromEntries must be [key, value] arrays');
                    }
                    List<Object> pair = ((FjsArray) item).items;
                    out.put(FjsValues.toKey(pair.size() > 0 ? pair[0] : FjsValues.UNDEFINED), pair.size() > 1 ? pair[1] : FjsValues.UNDEFINED);
                }
                FjsQuota.step(work);
                return new FjsObject(out);
            }
            when 86 {
                Object target = arg(args, 0);
                if (FjsValues.isNullish(target)) {
                    throw FjsError.typeError('Cannot convert null or undefined to an object');
                }
                if (!(target instanceof FjsObject)) {
                    throw FjsError.typeError('The target of Object.assign must be a plain object (records and other host objects cannot be modified)');
                }
                Map<String, Object> props = FjsValues.writableProps((FjsObject) target);
                for (Integer i = 1; i < args.size(); i++) {
                    FjsVm.spreadInto(props, args[i]);
                }
                return target;
            }
            when 87, 88 {
                List<Object> items = iterate(arg(args, 0), f.name);
                Object cb = requireCallable(arg(args, 1), f.name);
                Map<String, Object> groups = new Map<String, Object>();
                FjsCollections.ScriptMap mapGroups = new FjsCollections.ScriptMap();
                for (Integer i = 0; i < items.size(); i++) {
                    FjsQuota.step(1);
                    Object k = vm.callFunction(cb, FjsValues.UNDEFINED, new List<Object>{ items[i], i });
                    if (id == 87) {
                        String key = FjsValues.toKey(k);
                        if (!groups.containsKey(key)) {
                            groups.put(key, new FjsArray());
                        }
                        ((FjsArray) groups.get(key)).items.add(items[i]);
                    } else {
                        if (!mapGroups.has(k)) {
                            mapGroups.put(k, new FjsArray());
                        }
                        ((FjsArray) mapGroups.getValue(k)).items.add(items[i]);
                    }
                }
                return id == 87 ? (Object) new FjsObject(groups) : (Object) mapGroups;
            }
            when 94 {
                List<Integer> codes = new List<Integer>();
                for (Object a : args) {
                    Decimal d = toInteger(a);
                    // Code units are taken modulo 2^16, as in ECMAScript
                    Long u = Math.mod(d.longValue(), 65536L);
                    codes.add((Integer) (u < 0 ? u + 65536 : u));
                }
                return String.fromCharArray(codes);
            }
            when 100 {
                Object replacer = arg(args, 1);
                if (!FjsValues.isNullish(replacer)) {
                    throw FjsError.typeError('The second argument of JSON.stringify is not supported');
                }
                return FjsJson.stringify(arg(args, 0), arg(args, 2));
            }
            when 101 {
                if (args.size() > 1 && !FjsValues.isNullish(args[1])) {
                    throw FjsError.typeError('The second argument of JSON.parse is not supported');
                }
                return FjsJson.parse(FjsValues.toStr(arg(args, 0)));
            }
            when 110 {
                Object msg = arg(args, 0);
                return new FjsError(f.name, FjsValues.isUndefined(msg) ? (Object) '' : FjsValues.toStr(msg));
            }
        }
        throw FjsError.typeError('The function "' + f.name + '" cannot be called');
    }

    private static FjsArray pair(Object key, Object value) {
        return new FjsArray(new List<Object>{ key, value });
    }

    /** The values iterated by for...of, spread and Array.from (arrays and strings). */
    public static List<Object> iterate(Object v, String what) {
        if (v instanceof FjsArray) {
            return ((FjsArray) v).items;
        }
        if (v instanceof FjsCollections.Base) {
            return FjsCollections.iterationValues((FjsCollections.Base) v);
        }
        if (v instanceof String) {
            List<Object> out = new List<Object>();
            String s = (String) v;
            Integer i = 0;
            Integer work = 0;
            while (i < s.length()) {
                Integer c = s.charAt(i);
                Integer len = (c >= 55296 && c <= 56319 && i + 1 < s.length()) ? 2 : 1;
                out.add(s.substring(i, i + len));
                i += len;
                if (++work == FjsQuota.INTERVAL) {
                    FjsQuota.step(work);
                    work = 0;
                }
            }
            FjsQuota.step(work);
            return out;
        }
        throw FjsError.typeError(FjsValues.typeOf(v) + ' is not iterable (' + what + ')');
    }

    private static Object invokeArray(FjsVm vm, Fn f, FjsArray arr, List<Object> args) {
        Integer id = f.id;
        List<Object> a = arr.items;
        Integer len = a.size();
        if ((id == A_PUSH || id == A_POP || id == A_SORT || id == A_REVERSE || id == A_SHIFT || id == A_UNSHIFT ||
            id == A_SPLICE || id == A_FILL) && arr.readOnly) {
            throw FjsError.typeError('Cannot modify a read-only array (' + f.name + ')');
        }
        if (id >= A_AT) {
            return invokeArrayMore(vm, f, arr, args);
        }
        if (id == A_PUSH) {
            a.addAll(args);
            return a.size();
        }
        if (id == A_POP) {
            return len == 0 ? FjsValues.UNDEFINED : a.remove(len - 1);
        }
        if (id == A_SLICE) {
            Integer s = relIndex(arg(args, 0), len, 0);
            Integer e = relIndex(arg(args, 1), len, len);
            List<Object> out = new List<Object>();
            Integer work = 0;
            for (Integer i = s; i < e; i++) {
                out.add(a[i]);
                if (++work == FjsQuota.INTERVAL) {
                    FjsQuota.step(work);
                    work = 0;
                }
            }
            FjsQuota.step(work);
            return new FjsArray(out);
        }
        if (id == A_CONCAT) {
            List<Object> out = new List<Object>(a);
            for (Object x : args) {
                if (x instanceof FjsArray) {
                    out.addAll(((FjsArray) x).items);
                } else {
                    out.add(x);
                }
            }
            return new FjsArray(out);
        }
        if (id == A_JOIN) {
            Object sepArg = arg(args, 0);
            String sep = FjsValues.isUndefined(sepArg) ? ',' : FjsValues.toStr(sepArg);
            List<String> parts = new List<String>();
            for (Object x : a) {
                FjsQuota.step(1);
                parts.add(FjsValues.isNullish(x) ? '' : FjsValues.toStr(x));
            }
            return String.join(parts, sep);
        }
        if (id == A_INCLUDES || id == A_INDEXOF) {
            Object target = arg(args, 0);
            // For a string or a boolean, Apex equality (case-sensitive for strings) gives the same result as === and
            // SameValueZero. Numbers keep the loop: Apex tells 1 from 1.0 and 1.0 from 1.00
            // Not on read-only arrays: the child relationship arrays of a record hold a typed list such as List<Contact>
            if ((target instanceof String || target instanceof Boolean) && FjsValues.isUndefined(arg(args, 1)) && !arr.readOnly) {
                FjsQuota.step(1 + len / 1024);
                return id == A_INCLUDES ? (Object) a.contains(target) : (Object) a.indexOf(target);
            }
            Integer work = 0;
            for (Integer i = relIndex(arg(args, 1), len, 0); i < len; i++) {
                Boolean hit = id == A_INCLUDES ? sameValueZero(a[i], target) : FjsValues.strictEquals(a[i], target);
                if (hit) {
                    FjsQuota.step(work);
                    return id == A_INCLUDES ? (Object) true : (Object) i;
                }
                if (++work == FjsQuota.INTERVAL) {
                    FjsQuota.step(work);
                    work = 0;
                }
            }
            FjsQuota.step(work);
            return id == A_INCLUDES ? (Object) false : (Object) (-1);
        }
        if (id == A_SORT) {
            sortItems(vm, a, arg(args, 0));
            return arr;
        }
        Object cb = requireCallable(arg(args, 0), f.name);
        if (id == A_REDUCE) {
            Integer i = 0;
            Object acc;
            if (args.size() >= 2) {
                acc = args[1];
            } else {
                if (len == 0) {
                    throw FjsError.typeError('reduce of an empty array needs an initial value');
                }
                acc = a[0];
                i = 1;
            }
            for (; i < len && i < a.size(); i++) {
                acc = vm.callFunction(cb, FjsValues.UNDEFINED, new List<Object>{ acc, a[i], i, arr });
            }
            return acc;
        }
        Object thisArg = arg(args, 1);
        List<Object> out = new List<Object>();
        for (Integer i = 0; i < len; i++) {
            FjsQuota.step(1);
            if (i >= a.size()) {
                if (id == A_FIND || id == A_FINDINDEX) {
                    Object r0 = vm.callFunction(cb, thisArg, new List<Object>{ FjsValues.UNDEFINED, i, arr });
                    if (FjsValues.toBoolean(r0)) {
                        return id == A_FIND ? FjsValues.UNDEFINED : (Object) i;
                    }
                    continue;
                }
                if (id == A_MAP) {
                    out.add(FjsValues.UNDEFINED);
                }
                continue;
            }
            Object v = a[i];
            Object r = vm.callFunction(cb, thisArg, new List<Object>{ v, i, arr });
            if (id == A_MAP) {
                out.add(r);
            } else if (id == A_FILTER) {
                if (FjsValues.toBoolean(r)) {
                    out.add(v);
                }
            } else if (id == A_FIND) {
                if (FjsValues.toBoolean(r)) {
                    return v;
                }
            } else if (id == A_FINDINDEX) {
                if (FjsValues.toBoolean(r)) {
                    return i;
                }
            } else if (id == A_SOME) {
                if (FjsValues.toBoolean(r)) {
                    return true;
                }
            } else if (id == A_EVERY) {
                if (!FjsValues.toBoolean(r)) {
                    return false;
                }
            } else if (id == A_FLATMAP) {
                if (r instanceof FjsArray) {
                    out.addAll(((FjsArray) r).items);
                } else {
                    out.add(r);
                }
            }
        }
        if (id == A_FOREACH) {
            return FjsValues.UNDEFINED;
        }
        if (id == A_FIND) {
            return FjsValues.UNDEFINED;
        }
        if (id == A_FINDINDEX) {
            return -1;
        }
        if (id == A_SOME) {
            return false;
        }
        if (id == A_EVERY) {
            return true;
        }
        return new FjsArray(out);
    }

    /** at, reverse, toSorted, toReversed, flat, lastIndexOf, findLast, findLastIndex, reduceRight, shift, unshift, splice, fill, keys, values, entries. */
    private static Object invokeArrayMore(FjsVm vm, Fn f, FjsArray arr, List<Object> args) {
        Integer id = f.id;
        List<Object> a = arr.items;
        Integer len = a.size();
        if (id == A_AT) {
            Decimal d = toInteger(arg(args, 0));
            Decimal i = d < 0 ? len + d : d;
            return i < 0 || i >= len ? FjsValues.UNDEFINED : a[i.intValue()];
        }
        if (id == A_REVERSE || id == A_TOREVERSED) {
            List<Object> out = new List<Object>();
            Integer work = 0;
            for (Integer i = len - 1; i >= 0; i--) {
                out.add(a[i]);
                if (++work == FjsQuota.INTERVAL) {
                    FjsQuota.step(work);
                    work = 0;
                }
            }
            FjsQuota.step(work);
            if (id == A_TOREVERSED) {
                return new FjsArray(out);
            }
            work = 0;
            for (Integer i = 0; i < len; i++) {
                a[i] = out[i];
                if (++work == FjsQuota.INTERVAL) {
                    FjsQuota.step(work);
                    work = 0;
                }
            }
            FjsQuota.step(work);
            return arr;
        }
        if (id == A_TOSORTED) {
            List<Object> copy = new List<Object>(a);
            sortItems(vm, copy, arg(args, 0));
            return new FjsArray(copy);
        }
        if (id == A_FLAT) {
            Object depthArg = arg(args, 0);
            Decimal depth = FjsValues.isUndefined(depthArg) ? 1 : toInteger(depthArg);
            List<Object> out = new List<Object>();
            flatInto(out, a, depth);
            return new FjsArray(out);
        }
        if (id == A_LASTINDEXOF) {
            Object target = arg(args, 0);
            Integer start = len - 1;
            if (args.size() >= 2) {
                Decimal d = toInteger(args[1]);
                Decimal st = d < 0 ? len + d : (d > len - 1 ? len - 1 : d);
                start = st < -1 ? -1 : st.intValue();
            }
            Integer work = 0;
            for (Integer i = start; i >= 0; i--) {
                if (FjsValues.strictEquals(a[i], target)) {
                    FjsQuota.step(work);
                    return i;
                }
                if (++work == FjsQuota.INTERVAL) {
                    FjsQuota.step(work);
                    work = 0;
                }
            }
            FjsQuota.step(work);
            return -1;
        }
        if (id == A_SHIFT) {
            return len == 0 ? FjsValues.UNDEFINED : a.remove(0);
        }
        if (id == A_UNSHIFT) {
            List<Object> merged = new List<Object>(args);
            merged.addAll(a);
            a.clear();
            a.addAll(merged);
            return a.size();
        }
        if (id == A_SPLICE) {
            Integer start = relIndex(arg(args, 0), len, 0);
            Integer deleteCount;
            if (args.isEmpty()) {
                deleteCount = 0;
            } else if (args.size() == 1) {
                deleteCount = len - start;
            } else {
                Decimal d = toInteger(args[1]);
                deleteCount = d < 0 ? 0 : (d > len - start ? len - start : d.intValue());
            }
            List<Object> removed = new List<Object>();
            List<Object> merged = new List<Object>();
            Integer work = 0;
            for (Integer i = 0; i < start; i++) {
                merged.add(a[i]);
                if (++work == FjsQuota.INTERVAL) {
                    FjsQuota.step(work);
                    work = 0;
                }
            }
            for (Integer i = start; i < start + deleteCount; i++) {
                removed.add(a[i]);
                if (++work == FjsQuota.INTERVAL) {
                    FjsQuota.step(work);
                    work = 0;
                }
            }
            for (Integer i = 2; i < args.size(); i++) {
                merged.add(args[i]);
                if (++work == FjsQuota.INTERVAL) {
                    FjsQuota.step(work);
                    work = 0;
                }
            }
            for (Integer i = start + deleteCount; i < len; i++) {
                merged.add(a[i]);
                if (++work == FjsQuota.INTERVAL) {
                    FjsQuota.step(work);
                    work = 0;
                }
            }
            FjsQuota.step(work + merged.size());
            a.clear();
            a.addAll(merged);
            return new FjsArray(removed);
        }
        if (id == A_FILL) {
            Object value = arg(args, 0);
            Integer s = relIndex(arg(args, 1), len, 0);
            Integer e = relIndex(arg(args, 2), len, len);
            Integer work = 0;
            for (Integer i = s; i < e; i++) {
                a[i] = value;
                if (++work == FjsQuota.INTERVAL) {
                    FjsQuota.step(work);
                    work = 0;
                }
            }
            FjsQuota.step(work);
            return arr;
        }
        if (id == A_KEYS || id == A_VALUES || id == A_ENTRIES) {
            // A snapshot array instead of an iterator; for...of, spread and Array.from treat both the same way
            List<Object> out = new List<Object>();
            Integer work = 0;
            for (Integer i = 0; i < len; i++) {
                out.add(id == A_KEYS ? (Object) i : (id == A_VALUES ? a[i] : (Object) pair(i, a[i])));
                if (++work == FjsQuota.INTERVAL) {
                    FjsQuota.step(work);
                    work = 0;
                }
            }
            FjsQuota.step(work);
            return new FjsArray(out);
        }
        Object cb = requireCallable(arg(args, 0), f.name);
        if (id == A_REDUCERIGHT) {
            Integer i = len - 1;
            Object acc;
            if (args.size() >= 2) {
                acc = args[1];
            } else {
                if (len == 0) {
                    throw FjsError.typeError('reduceRight of an empty array needs an initial value');
                }
                acc = a[i];
                i--;
            }
            for (; i >= 0; i--) {
                FjsQuota.step(1);
                if (i < a.size()) {
                    acc = vm.callFunction(cb, FjsValues.UNDEFINED, new List<Object>{ acc, a[i], i, arr });
                }
            }
            return acc;
        }
        // findLast and findLastIndex
        Object thisArg = arg(args, 1);
        for (Integer i = len - 1; i >= 0; i--) {
            FjsQuota.step(1);
            Object v = i < a.size() ? a[i] : FjsValues.UNDEFINED;
            if (FjsValues.toBoolean(vm.callFunction(cb, thisArg, new List<Object>{ v, i, arr }))) {
                return id == A_FINDLAST ? v : (Object) i;
            }
        }
        return id == A_FINDLAST ? FjsValues.UNDEFINED : (Object) (-1);
    }

    /** Appends the elements of items to out, opening nested arrays up to depth levels (without recursion). */
    private static void flatInto(List<Object> out, List<Object> items, Decimal depth) {
        // The arrays being read, outermost first, and the next position in each
        List<List<Object>> lists = new List<List<Object>>{ items };
        List<Integer> positions = new List<Integer>{ 0 };
        while (!lists.isEmpty()) {
            Integer top = lists.size() - 1;
            List<Object> cur = lists[top];
            Integer i = positions[top];
            if (i >= cur.size()) {
                lists.remove(top);
                positions.remove(top);
                continue;
            }
            positions[top] = i + 1;
            Object x = cur[i];
            FjsQuota.step(1);
            if (x instanceof FjsArray && depth > top) {
                lists.add(((FjsArray) x).items);
                positions.add(0);
            } else {
                out.add(x);
            }
        }
    }

    /**
     * Sorts the elements in place. undefined is not compared and goes to the end. Without a comparator, the elements
     * are ordered by their string forms (UTF-16 code unit order, as in ECMAScript) with a native sort of the distinct
     * strings; with one, by a stable bottom-up merge sort that merges in the same order as the VM's sort of a script
     * function comparator (FjsVm).
     */
    private static void sortItems(FjsVm vm, List<Object> a, Object cmp) {
        Boolean byString = FjsValues.isUndefined(cmp);
        if (!byString) {
            requireCallable(cmp, 'sort');
        }
        List<Object> values = new List<Object>();
        Integer undefCount = 0;
        for (Object v : a) {
            if (FjsValues.isUndefined(v)) {
                undefCount++;
            } else {
                values.add(v);
            }
        }
        values = byString ? sortByString(values) : mergeSort(vm, values, cmp);
        for (Integer i = 0; i < undefCount; i++) {
            values.add(FjsValues.UNDEFINED);
        }
        for (Integer i = 0; i < values.size() && i < a.size(); i++) {
            a[i] = values[i];
        }
    }

    // Groups the values by their string forms in order of appearance and sorts the distinct strings natively, so the
    // sort is stable and no Apex code runs per comparison
    private static List<Object> sortByString(List<Object> values) {
        Map<String, List<Object>> groups = new Map<String, List<Object>>();
        List<String> keys = new List<String>();
        for (Object v : values) {
            FjsQuota.step(1);
            String k = FjsValues.toStr(v);
            List<Object> g = groups.get(k);
            if (g == null) {
                g = new List<Object>();
                groups.put(k, g);
                keys.add(k);
            }
            g.add(v);
        }
        keys.sort();
        List<Object> out = new List<Object>();
        for (String k : keys) {
            out.addAll(groups.get(k));
        }
        return out;
    }

    // A stable bottom-up merge sort calling the comparator for each comparison (runs of width 1, 2, 4, ..., merged
    // left to right; the right element is taken only when the comparator returns more than 0)
    private static List<Object> mergeSort(FjsVm vm, List<Object> values, Object cmp) {
        Integer len = values.size();
        List<Object> items = values;
        List<Object> buf = new List<Object>(values);
        for (Integer width = 1; width < len; width *= 2) {
            for (Integer lo = 0; lo < len; lo += 2 * width) {
                Integer mid = Math.min(lo + width, len);
                Integer hi = Math.min(lo + 2 * width, len);
                Integer i = lo;
                Integer j = mid;
                Integer k = lo;
                while (i < mid && j < hi) {
                    FjsQuota.step(1);
                    if (comparesGreater(vm.callFunction(cmp, FjsValues.UNDEFINED, new List<Object>{ items[i], items[j] }))) {
                        buf[k++] = items[j++];
                    } else {
                        buf[k++] = items[i++];
                    }
                }
                while (i < mid) {
                    buf[k++] = items[i++];
                }
                while (j < hi) {
                    buf[k++] = items[j++];
                }
            }
            List<Object> t = items;
            items = buf;
            buf = t;
        }
        return items;
    }

    // Whether a comparator result means the left element comes after the right one (NaN counts as 0)
    private static Boolean comparesGreater(Object r) {
        if (r instanceof Integer) {
            return (Integer) r > 0;
        }
        Object n = toNumber(r);
        return n instanceof FjsValues.NonFinite ? ((FjsValues.NonFinite) n).sign > 0 : (Decimal) n > 0;
    }

    // The root locale (no language), for case mapping that does not depend on the running user's locale
    private static final String CASE_LOCALE = '';

    /**
     * split with a string separator, by Apex String.split on the quoted separator (limit -1 keeps the trailing empty
     * parts, as JavaScript does). With an empty separator, Apex adds a trailing empty part, which is dropped, and gives
     * [""] for an empty string, where JavaScript gives [].
     */
    private static List<Object> nativeSplit(String s, String sep, Integer lim) {
        FjsQuota.step(1 + s.length() / 1024);
        List<Object> out = new List<Object>();
        if (sep.length() == 0) {
            if (s.length() == 0) {
                return out;
            }
            out.addAll(s.split('', -1));
            out.remove(out.size() - 1);
        } else {
            out.addAll(s.split(Pattern.quote(sep), -1));
        }
        if (out.size() <= lim) {
            return out;
        }
        List<Object> head = new List<Object>();
        for (Integer i = 0; i < lim; i++) {
            head.add(out[i]);
        }
        return head;
    }

    // Above this length, String.split with a regex can stop the transaction with an uncatchable "Regex too complicated"
    // Not final so that tests can lower it and reach the loop without building a very long string
    @TestVisible
    private static Integer nativeSplitMaxLength = 200000;

    private static Object invokeString(FjsVm vm, Fn f, String s, List<Object> args) {
        Integer id = f.id;
        Integer len = s.length();
        if (id == S_UPPER) {
            // A fixed locale, so the result does not depend on the running user's locale (with Turkish, i would become U+0130)
            return s.toUpperCase(CASE_LOCALE);
        }
        if (id == S_LOWER) {
            return s.toLowerCase(CASE_LOCALE);
        }
        if (id == S_TRIM || id == S_TRIMSTART || id == S_TRIMEND) {
            // The whitespace of ECMAScript (Apex trim removes only characters up to U+0020, not U+3000 and the like).
            // The scans are native (indexOfAnyBut), so a long run of whitespace costs no Apex loop
            Integer st = 0;
            Integer en = len;
            if (id != S_TRIMEND) {
                st = s.indexOfAnyBut(JS_WHITESPACE);
                if (st < 0) {
                    return '';
                }
            }
            if (id != S_TRIMSTART && en > st && isJsWhitespace(s.charAt(en - 1))) {
                Integer trailing = s.reverse().indexOfAnyBut(JS_WHITESPACE);
                if (trailing < 0) {
                    return '';
                }
                en = len - trailing;
            }
            return st == 0 && en == len ? s : s.substring(st, en);
        }
        if (id == S_AT || id == S_CHARAT || id == S_CHARCODEAT || id == S_CODEPOINTAT) {
            Decimal d = toInteger(arg(args, 0));
            Decimal i = id == S_AT && d < 0 ? len + d : d;
            if (i < 0 || i >= len) {
                return id == S_CHARAT ? '' : (id == S_CHARCODEAT ? (Object) FjsValues.NAN : FjsValues.UNDEFINED);
            }
            Integer k = i.intValue();
            if (id == S_CHARCODEAT) {
                return s.charAt(k);
            }
            if (id == S_CODEPOINTAT) {
                return s.codePointAt(k);
            }
            return s.substring(k, k + 1);
        }
        if (id == S_LASTINDEXOF) {
            String t = FjsValues.toStr(arg(args, 0));
            Object posArg = arg(args, 1);
            Object posNum = FjsValues.isUndefined(posArg) ? (Object) FjsValues.NAN : toNumber(posArg);
            Integer pos = FjsValues.isNaN(posNum) ? len : relIndexNonNeg(posNum, len, len);
            // Apex lastIndexOf(substring, from) gives the JavaScript result for every position 0..len, including an empty substring
            FjsQuota.step(1 + len / 1024);
            return s.lastIndexOf(t, pos);
        }
        if (id == S_REPEAT) {
            Object n = toNumber(arg(args, 0));
            if (FjsValues.isNaN(n)) {
                return '';
            }
            if (n instanceof FjsValues.NonFinite || (Decimal) n < 0) {
                throw FjsError.rangeError('Invalid count for repeat: ' + FjsValues.toStr(n));
            }
            Integer count = ((Decimal) n).round(System.RoundingMode.DOWN).intValue();
            Long total = (Long) count * len;
            // Apex strings hold at most 10,000,000 characters, and String.repeat past that throws an uncatchable
            // LimitException, so the length is checked before the call (+ reports the same error)
            if (total > 10000000) {
                throw FjsError.rangeError('Invalid string length');
            }
            if (count == 0) {
                return '';
            }
            // One native call: count the size before it
            FjsQuota.step(1 + (total / 1024).intValue());
            return s.repeat(count);
        }
        if (id == S_CONCAT) {
            String out = s;
            for (Object x : args) {
                out += FjsValues.toStr(x);
            }
            return out;
        }
        if (id == S_STARTS || id == S_ENDS || id == S_INCLUDES || id == S_INDEXOF) {
            String t = FjsValues.toStr(arg(args, 0));
            if (id == S_STARTS) {
                Integer fromIdx = relIndexNonNeg(arg(args, 1), len, 0);
                return s.substring(fromIdx).startsWith(t);
            }
            if (id == S_ENDS) {
                Integer endPos = relIndexNonNeg(arg(args, 1), len, len);
                return s.substring(0, endPos).endsWith(t);
            }
            Integer fromIdx = relIndexNonNeg(arg(args, 1), len, 0);
            Integer at = s.indexOf(t, fromIdx);
            return id == S_INCLUDES ? (Object) (at >= 0) : (Object) at;
        }
        if (id == S_SLICE) {
            Integer st = relIndex(arg(args, 0), len, 0);
            Integer en = relIndex(arg(args, 1), len, len);
            return st < en ? s.substring(st, en) : '';
        }
        if (id == S_SUBSTRING) {
            Integer st = relIndexNonNeg(arg(args, 0), len, 0);
            Integer en = relIndexNonNeg(arg(args, 1), len, len);
            return s.substring(Math.min(st, en), Math.max(st, en));
        }
        if (id == S_MATCH || id == S_MATCHALL || id == S_SEARCH) {
            Object p = arg(args, 0);
            FjsRegex re = p instanceof FjsRegex ? (FjsRegex) p
                : compileRegex(FjsValues.isUndefined(p) ? '(?:)' : FjsValues.toStr(p), id == S_MATCHALL ? 'g' : '');
            return invokeStringRegex(vm, f, s, re, args);
        }
        if ((id == S_SPLIT || id == S_REPLACE || id == S_REPLACEALL) && arg(args, 0) instanceof FjsRegex) {
            return invokeStringRegex(vm, f, s, (FjsRegex) args[0], args);
        }
        if (id == S_SPLIT) {
            Object sepArg = arg(args, 0);
            Object limArg = arg(args, 1);
            Integer lim = FjsValues.isUndefined(limArg) ? 2147483647 : Math.max(0, Math.min(toInteger(limArg), 2147483647).intValue());
            List<Object> out = new List<Object>();
            if (lim == 0) {
                return new FjsArray(out);
            }
            if (FjsValues.isUndefined(sepArg)) {
                return new FjsArray(new List<Object>{ s });
            }
            String sep = FjsValues.toStr(sepArg);
            if (len < nativeSplitMaxLength) {
                return new FjsArray(nativeSplit(s, sep, lim));
            }
            Integer work = 0;
            if (sep.length() == 0) {
                for (Integer i = 0; i < len && out.size() < lim; i++) {
                    out.add(s.substring(i, i + 1));
                    if (++work == FjsQuota.INTERVAL) {
                        FjsQuota.step(work);
                        work = 0;
                    }
                }
                FjsQuota.step(work);
                return new FjsArray(out);
            }
            Integer start = 0;
            while (out.size() < lim) {
                Integer at = s.indexOf(sep, start);
                if (at < 0) {
                    out.add(s.substring(start));
                    break;
                }
                out.add(s.substring(start, at));
                start = at + sep.length();
                if (++work == FjsQuota.INTERVAL) {
                    FjsQuota.step(work);
                    work = 0;
                }
            }
            FjsQuota.step(work);
            return new FjsArray(out);
        }
        if (id == S_REPLACE || id == S_REPLACEALL) {
            String pattern = FjsValues.toStr(arg(args, 0));
            Object repl = arg(args, 1);
            if (id == S_REPLACEALL && !FjsValues.isCallable(repl)) {
                String replStr = FjsValues.toStr(repl);
                // Apex replace inserts the replacement literally, so it is used only when there is no $ pattern to expand
                if (!replStr.contains('$')) {
                    FjsQuota.step(1 + len / 1024);
                    return s.replace(pattern, replStr);
                }
            }
            List<FjsRegex.Match> matches = new List<FjsRegex.Match>();
            Integer at = s.indexOf(pattern);
            while (at >= 0) {
                FjsRegex.Match m = new FjsRegex.Match();
                m.startIndex = at;
                m.endIndex = at + pattern.length();
                m.groups.add(pattern);
                matches.add(m);
                if (id == S_REPLACE) {
                    break;
                }
                at = pattern.length() == 0 ? (at + 1 <= len ? at + 1 : -1) : s.indexOf(pattern, m.endIndex);
                FjsQuota.step(1);
            }
            return replaceMatches(vm, s, matches, FjsValues.isCallable(repl) ? repl : FjsValues.toStr(repl));
        }
        if (id == S_PADSTART || id == S_PADEND) {
            Integer target = toInteger(arg(args, 0)).intValue();
            Object fillArg = arg(args, 1);
            String fill = FjsValues.isUndefined(fillArg) ? ' ' : FjsValues.toStr(fillArg);
            if (target <= len || fill.length() == 0) {
                return s;
            }
            String pad = fill.repeat((target - len) / fill.length() + 1).substring(0, target - len);
            return id == S_PADSTART ? pad + s : s + pad;
        }
        throw FjsError.typeError('The function "' + f.name + '" cannot be called');
    }

    // ---- Numbers ----

    private static final String DIGITS36 = '0123456789abcdefghijklmnopqrstuvwxyz';

    /** toFixed, toLocaleString and toString of numbers. */
    private static Object invokeNumber(Fn f, Object x, List<Object> args) {
        if (!FjsValues.isNumber(x)) {
            throw FjsError.typeError('The method "' + f.name + '" can only be used on numbers');
        }
        Integer id = f.id;
        if (id == N_TOSTRING) {
            Object r = arg(args, 0);
            if (FjsValues.isUndefined(r)) {
                return FjsValues.toStr(x);
            }
            Decimal radix = toInteger(r);
            if (radix < 2 || radix > 36) {
                throw FjsError.rangeError('The radix of toString must be between 2 and 36');
            }
            if (radix == 10 || x instanceof FjsValues.NonFinite) {
                return FjsValues.toStr(x);
            }
            Decimal d = (Decimal) x;
            if (d != d.round(System.RoundingMode.DOWN) || d.abs() > 9007199254740991L) {
                throw FjsError.rangeError('toString with a radix other than 10 supports only safe integers');
            }
            Long n = d.abs().longValue();
            Integer base = radix.intValue();
            String out = n == 0 ? '0' : '';
            while (n > 0) {
                Integer digit = Math.mod(n, (Long) base).intValue();
                out = DIGITS36.substring(digit, digit + 1) + out;
                n = n / base;
            }
            return d < 0 ? '-' + out : out;
        }
        if (id == N_TOFIXED) {
            Object fArg = arg(args, 0);
            Decimal digits = FjsValues.isUndefined(fArg) ? 0 : toInteger(fArg);
            if (digits < 0 || digits > 100) {
                throw FjsError.rangeError('The digits of toFixed must be between 0 and 100');
            }
            if (x instanceof FjsValues.NonFinite) {
                return FjsValues.toStr(x);
            }
            // Rounded in decimal, half away from zero ((1.005).toFixed(2) is "1.01", unlike binary floating point)
            Decimal d = (Decimal) x;
            String out = d.setScale(digits.intValue(), System.RoundingMode.HALF_UP).toPlainString();
            return d < 0 && !out.startsWith('-') ? '-' + out : out;
        }
        // toLocaleString: a fixed format independent of the user's locale (the en-US format of JavaScript)
        for (Object a : args) {
            if (!FjsValues.isUndefined(a)) {
                throw FjsError.typeError('toLocaleString does not support a locale or options (it always uses the format 1,234.567)');
            }
        }
        if (x instanceof FjsValues.NonFinite) {
            Integer sign = ((FjsValues.NonFinite) x).sign;
            return sign == 0 ? 'NaN' : (sign > 0 ? '\u221E' : '-\u221E');
        }
        Decimal d = (Decimal) x;
        String plain = d.abs().setScale(3, System.RoundingMode.HALF_UP).stripTrailingZeros().toPlainString();
        String intPart = plain.contains('.') ? plain.substringBefore('.') : plain;
        String frac = plain.contains('.') ? '.' + plain.substringAfter('.') : '';
        String grouped = '';
        while (intPart.length() > 3) {
            grouped = ',' + intPart.right(3) + grouped;
            intPart = intPart.left(intPart.length() - 3);
        }
        return (d < 0 ? '-' : '') + intPart + grouped + frac;
    }

    private static Object parseIntValue(String s, Object radixArg) {
        Integer i = 0;
        Integer len = s.length();
        while (i < len && isJsWhitespace(s.charAt(i))) {
            i++;
        }
        Boolean negative = false;
        if (i < len && (s.charAt(i) == 43 || s.charAt(i) == 45)) {
            negative = s.charAt(i) == 45;
            i++;
        }
        Decimal r = toInteger(radixArg);
        Integer radix = r.intValue();
        Boolean stripPrefix = true;
        if (radix != 0) {
            if (radix < 2 || radix > 36) {
                return FjsValues.NAN;
            }
            stripPrefix = radix == 16;
        } else {
            radix = 10;
        }
        if (stripPrefix && i + 1 < len && s.charAt(i) == 48 && (s.charAt(i + 1) == 120 || s.charAt(i + 1) == 88)) {
            i += 2;
            radix = 16;
        }
        Decimal acc = 0;
        Integer start = i;
        while (i < len) {
            Integer digit = DIGITS36.indexOf(s.substring(i, i + 1).toLowerCase());
            if (digit < 0 || digit >= radix) {
                break;
            }
            acc = acc * radix + digit;
            i++;
        }
        if (i == start) {
            return FjsValues.NAN;
        }
        return FjsValues.num(negative ? -acc : acc);
    }

    private static Object parseFloatValue(String s) {
        Integer i = 0;
        Integer len = s.length();
        while (i < len && isJsWhitespace(s.charAt(i))) {
            i++;
        }
        Integer start = i;
        Boolean negative = false;
        if (i < len && (s.charAt(i) == 43 || s.charAt(i) == 45)) {
            negative = s.charAt(i) == 45;
            i++;
        }
        if (s.substring(i).startsWith('Infinity')) {
            return negative ? FjsValues.NEG_INFINITY : FjsValues.INFINITY;
        }
        Integer digits = 0;
        while (i < len && s.charAt(i) >= 48 && s.charAt(i) <= 57) {
            i++;
            digits++;
        }
        if (i < len && s.charAt(i) == 46) {
            i++;
            while (i < len && s.charAt(i) >= 48 && s.charAt(i) <= 57) {
                i++;
                digits++;
            }
        }
        if (digits == 0) {
            return FjsValues.NAN;
        }
        Integer mantissaEnd = i;
        Integer exponent = 0;
        if (i < len && (s.charAt(i) == 101 || s.charAt(i) == 69)) {
            Integer j = i + 1;
            Boolean expNegative = false;
            if (j < len && (s.charAt(j) == 43 || s.charAt(j) == 45)) {
                expNegative = s.charAt(j) == 45;
                j++;
            }
            Integer expStart = j;
            while (j < len && s.charAt(j) >= 48 && s.charAt(j) <= 57 && j - expStart < 6) {
                j++;
            }
            if (j > expStart) {
                exponent = Integer.valueOf(s.substring(expStart, j)) * (expNegative ? -1 : 1);
            }
        }
        String mantissa = s.substring(negative || s.charAt(start) == 43 ? start + 1 : start, mantissaEnd);
        if (mantissa.endsWith('.')) {
            mantissa += '0';
        }
        if (mantissa.startsWith('.')) {
            mantissa = '0' + mantissa;
        }
        Decimal d = Decimal.valueOf(mantissa);
        if (negative) {
            d = -d;
        }
        if (exponent > 308 && d != 0) {
            return d < 0 ? FjsValues.NEG_INFINITY : FjsValues.INFINITY;
        }
        if (exponent < -330) {
            return 0;
        }
        if (exponent > 0) {
            d = d * Decimal.valueOf(10).pow(exponent);
        } else if (exponent < 0) {
            d = d.divide(Decimal.valueOf(10).pow(-exponent), d.scale() - exponent);
        }
        return FjsValues.num(d);
    }

    // The characters isJsWhitespace accepts, for native scans with indexOfAnyBut
    private static final String JS_WHITESPACE = String.fromCharArray(new List<Integer>{
        9, 10, 11, 12, 13, 32, 160, 5760, 8192, 8193, 8194, 8195, 8196, 8197, 8198, 8199, 8200, 8201, 8202,
        8232, 8233, 8239, 8287, 12288, 65279
    });

    private static Boolean isJsWhitespace(Integer c) {
        return c == 32 || (c >= 9 && c <= 13) || c == 160 || c == 5760 || (c >= 8192 && c <= 8202) ||
            c == 8232 || c == 8233 || c == 8239 || c == 8287 || c == 12288 || c == 65279;
    }

    private static Integer relIndexNonNeg(Object v, Integer len, Integer dflt) {
        if (v instanceof Integer) {
            Integer i = (Integer) v;
            return i < 0 ? 0 : Math.min(i, len);
        }
        if (v instanceof FjsValues.Undefined) {
            return dflt;
        }
        Decimal d = toInteger(v);
        return d < 0 ? 0 : (d > len ? len : d.intValue());
    }
}
