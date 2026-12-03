/**
 * Determines the JavaScript kind of a value, and implements conversion to boolean, operators, comparison,
 * conversion to string, and property reads and writes.
 * Numbers are held as Integer, Long or Decimal. Infinity, -Infinity and NaN are held as a dedicated value (NonFinite)
 * (because Apex instanceof cannot tell Double from Decimal).
 */
public with sharing class FjsValues {
    public class Undefined {
        public override String toString() {
            return 'undefined';
        }
    }

    /** The state of let and const before their declaration. */
    public class Uninitialized {
    }

    public class NonFinite {
        // 1: Infinity, -1: -Infinity, 0: NaN
        public Integer sign;
        private NonFinite(Integer sign) {
            this.sign = sign;
        }
    }

    public static final Undefined UNDEFINED = new Undefined();
    public static final Uninitialized TDZ = new Uninitialized();
    public static final NonFinite INFINITY = new NonFinite(1);
    public static final NonFinite NEG_INFINITY = new NonFinite(-1);
    public static final NonFinite NAN = new NonFinite(0);

    // ---- Kinds ----

    /** Whether the value is a single record (one SObject). Script values never hold a bare list (see FjsArray). */
    public static Boolean isRecord(Object v) {
        return v instanceof SObject;
    }

    // ---- Host objects: records, and instances of host classes that implement FjsHostObject ----

    /** Whether the value is a host object that scripts read by name. */
    public static Boolean isHostObject(Object v) {
        return v instanceof SObject || v instanceof FjsHostObject;
    }

    public static Object hostGet(Object v, String name) {
        if (v instanceof SObject) {
            return FjsRecords.get((SObject) v, name);
        }
        Object r = ((FjsHostObject) v).get(name);
        return r instanceof Undefined ? r : FjsMarshal.toScript(r, 0);
    }

    public static Boolean hostHas(Object v, String name) {
        if (v instanceof SObject) {
            return FjsRecords.has((SObject) v, name);
        }
        return ((FjsHostObject) v).has(name);
    }

    public static List<String> hostKeys(Object v) {
        if (v instanceof SObject) {
            return FjsRecords.keys((SObject) v);
        }
        return ((FjsHostObject) v).keys();
    }

    /** Turns a host object into the properties of a plain object (used by spread and JSON.stringify). */
    public static Map<String, Object> hostEntries(Object v) {
        Map<String, Object> out = new Map<String, Object>();
        for (String k : hostKeys(v)) {
            out.put(k, hostGet(v, k));
        }
        return out;
    }

    public static Boolean isUndefined(Object v) {
        return v instanceof Undefined;
    }

    public static Boolean isNullish(Object v) {
        return v == null || v instanceof Undefined;
    }

    public static Boolean isNumber(Object v) {
        return v instanceof Decimal || v instanceof NonFinite;
    }

    public static Boolean isNaN(Object v) {
        return v instanceof NonFinite && ((NonFinite) v).sign == 0;
    }

    public static Boolean isCallable(Object v) {
        return v instanceof FjsVm.Closure || v instanceof FjsBuiltins.Fn || v instanceof FjsMarshal.HostFn || v instanceof FjsHostConstructor;
    }

    public static String typeOf(Object v) {
        if (v == null) {
            return 'object';
        }
        if (v instanceof Undefined) {
            return 'undefined';
        }
        if (v instanceof String) {
            return 'string';
        }
        if (v instanceof Boolean) {
            return 'boolean';
        }
        if (isNumber(v)) {
            return 'number';
        }
        if (isCallable(v)) {
            return 'function';
        }
        return 'object';
    }

    public static Boolean toBoolean(Object v) {
        if (v == null || v instanceof Undefined) {
            return false;
        }
        if (v instanceof Boolean) {
            return (Boolean) v;
        }
        if (v instanceof String) {
            return ((String) v).length() > 0;
        }
        if (v instanceof NonFinite) {
            return ((NonFinite) v).sign != 0;
        }
        if (v instanceof Decimal) {
            return (Decimal) v != 0;
        }
        return true;
    }

    // ---- Numbers ----

    /** Turns a Decimal result into an Integer when it is a whole number in Integer range (equality is unchanged; this is for display and speed). */
    public static Object num(Decimal d) {
        if (d.scale() <= 0 && d.abs() <= 2147483647) {
            return d.intValue();
        }
        return d;
    }

    private static Object requireNumber(Object v, String op) {
        if (!isNumber(v)) {
            throw FjsError.typeError('The operator "' + op + '" can only be used on numbers (got ' + typeOf(v) + ')');
        }
        return v;
    }

    private static Object nonFiniteArith(String op, Object a, Object b) {
        Double x = toDouble(a);
        Double y = toDouble(b);
        Double r;
        if (op.equals('+')) {
            r = x + y;
        } else if (op.equals('-')) {
            r = x - y;
        } else if (op.equals('*')) {
            r = x * y;
        } else if (op.equals('/')) {
            if (y == 0) {
                return divideByZero(x);
            }
            r = x / y;
        } else {
            return NAN;
        }
        return fromDouble(r);
    }

    private static Object divideByZero(Double x) {
        if (x == null || x == 0) {
            return NAN;
        }
        return x > 0 ? (Object) INFINITY : (Object) NEG_INFINITY;
    }

    /** NonFinite to Double, and Decimal to Double as is. Returns null for NaN (the caller treats it as NaN). */
    public static Double toDouble(Object v) {
        if (v instanceof NonFinite) {
            Integer s = ((NonFinite) v).sign;
            if (s == 0) {
                return null;
            }
            return s > 0 ? Double.valueOf('Infinity') : Double.valueOf('-Infinity');
        }
        return ((Decimal) v).doubleValue();
    }

    public static Object fromDouble(Double d) {
        if (d == null) {
            return NAN;
        }
        String s = String.valueOf(d);
        if (s.equals('NaN')) {
            return NAN;
        }
        if (s.equals('Infinity')) {
            return INFINITY;
        }
        if (s.equals('-Infinity')) {
            return NEG_INFINITY;
        }
        return num(Decimal.valueOf(d));
    }

    public static Object add(Object a, Object b) {
        if (a instanceof Integer && b instanceof Integer) {
            Long r = (Integer) a;
            r = r + (Integer) b;
            if (r >= -2147483647L - 1 && r <= 2147483647L) {
                return r.intValue();
            }
            return Decimal.valueOf(r);
        }
        if (a instanceof String || b instanceof String) {
            return toStr(a) + toStr(b);
        }
        requireNumber(a, '+');
        requireNumber(b, '+');
        if (a instanceof NonFinite || b instanceof NonFinite) {
            return nonFiniteArith('+', a, b);
        }
        return (Decimal) a + (Decimal) b;
    }

    public static Object arith(String op, Object a, Object b) {
        requireNumber(a, op);
        requireNumber(b, op);
        if (a instanceof NonFinite || b instanceof NonFinite) {
            return op.equals('%') || op.equals('**') ? nonFiniteOther(op, a, b) : nonFiniteArith(op, a, b);
        }
        Decimal x = (Decimal) a;
        Decimal y = (Decimal) b;
        if (op.equals('-')) {
            if (a instanceof Integer && b instanceof Integer) {
                return num(x - y);
            }
            return x - y;
        }
        if (op.equals('*')) {
            if (a instanceof Integer && b instanceof Integer) {
                return num(x * y);
            }
            return x * y;
        }
        if (op.equals('/')) {
            if (y == 0) {
                return divideByZero(x.doubleValue());
            }
            return num(x / y);
        }
        if (op.equals('%')) {
            if (y == 0) {
                return NAN;
            }
            return num(x - y * (x / y).round(System.RoundingMode.DOWN));
        }
        // **
        if (y.abs() <= 1000 && y == y.round(System.RoundingMode.DOWN)) {
            Integer e = y.intValue();
            if (x == 0 && e < 0) {
                return INFINITY;
            }
            if (Math.abs(e) <= 1000) {
                Decimal r = x.pow(Math.abs(e));
                return num(e < 0 ? 1 / r : r);
            }
        }
        return fromDouble(Math.pow(x.doubleValue(), y.doubleValue()));
    }

    private static Object nonFiniteOther(String op, Object a, Object b) {
        // anything ** 0 is 1, even NaN ** 0
        if (op.equals('**') && !(b instanceof NonFinite) && (Decimal) b == 0) {
            return 1;
        }
        if (isNaN(a) || isNaN(b)) {
            return NAN;
        }
        if (op.equals('%')) {
            // finite % infinite is the dividend, infinite % anything is NaN
            return a instanceof NonFinite ? (Object) NAN : a;
        }
        return fromDouble(Math.pow(toDouble(a), toDouble(b)));
    }

    public static Object negate(Object v) {
        requireNumber(v, '-');
        if (v instanceof NonFinite) {
            Integer s = ((NonFinite) v).sign;
            return s == 0 ? (Object) NAN : (s > 0 ? (Object) NEG_INFINITY : (Object) INFINITY);
        }
        if (v instanceof Integer && (Integer) v != -2147483647 - 1) {
            return -(Integer) v;
        }
        return num(-(Decimal) v);
    }

    public static Object plus(Object v) {
        return requireNumber(v, '+');
    }

    public static Object increment(Object v, Integer delta) {
        requireNumber(v, delta > 0 ? '++' : '--');
        return add(v, delta);
    }

    public static Integer compare(Object a, Object b, String op) {
        // Returns -1, 0 or 1. Returns 2 if either is NaN (every comparison is false)
        if (a instanceof String && b instanceof String) {
            Integer c = ((String) a).compareTo((String) b);
            return c < 0 ? -1 : (c > 0 ? 1 : 0);
        }
        if (isNumber(a) && isNumber(b)) {
            if (isNaN(a) || isNaN(b)) {
                return 2;
            }
            if (a instanceof NonFinite || b instanceof NonFinite) {
                Integer sa = a instanceof NonFinite ? ((NonFinite) a).sign * 2 : 0;
                Integer sb = b instanceof NonFinite ? ((NonFinite) b).sign * 2 : 0;
                if (sa == sb) {
                    return 0;
                }
                if (sa == 0 && sb == 0) {
                    return 0;
                }
                return sa < sb ? -1 : 1;
            }
            Decimal x = (Decimal) a;
            Decimal y = (Decimal) b;
            return x < y ? -1 : (x > y ? 1 : 0);
        }
        if (FjsDates.isDateValue(a) || FjsDates.isDateValue(b)) {
            return FjsDates.compare(a, b, op);
        }
        throw FjsError.typeError('The operator "' + op + '" requires both sides to be numbers, both strings, or both dates of the same kind');
    }

    public static Boolean strictEquals(Object a, Object b) {
        if (a == null || b == null) {
            return a == null && b == null;
        }
        if (a instanceof String) {
            return b instanceof String && ((String) a).equals((String) b);
        }
        if (a instanceof Decimal) {
            return b instanceof Decimal && (Decimal) a == (Decimal) b;
        }
        if (a instanceof NonFinite) {
            return b instanceof NonFinite && ((NonFinite) a).sign != 0 && ((NonFinite) a).sign == ((NonFinite) b).sign;
        }
        if (a instanceof Boolean) {
            return b instanceof Boolean && (Boolean) a == (Boolean) b;
        }
        if (FjsDates.isDateValue(a)) {
            return FjsDates.equals(a, b);
        }
        return a === b;
    }

    public static Boolean looseEquals(Object a, Object b) {
        if (isNullish(a) || isNullish(b)) {
            return isNullish(a) && isNullish(b);
        }
        return strictEquals(a, b);
    }

    // ---- Conversion to strings ----

    public static String toStr(Object v) {
        return toStr(v, 0);
    }

    private static String toStr(Object v, Integer level) {
        if (v == null) {
            return 'null';
        }
        if (v instanceof String) {
            return (String) v;
        }
        if (v instanceof Undefined) {
            return 'undefined';
        }
        if (v instanceof Boolean) {
            return (Boolean) v ? 'true' : 'false';
        }
        if (v instanceof Integer) {
            return String.valueOf((Integer) v);
        }
        if (v instanceof NonFinite) {
            Integer s = ((NonFinite) v).sign;
            return s == 0 ? 'NaN' : (s > 0 ? 'Infinity' : '-Infinity');
        }
        if (v instanceof Decimal) {
            Decimal d = (Decimal) v;
            if (d == 0) {
                return '0';
            }
            return d.stripTrailingZeros().toPlainString();
        }
        if (FjsDates.isDateValue(v)) {
            return FjsDates.toStr(v);
        }
        if (v instanceof FjsArray) {
            if (level > 100) {
                throw FjsError.rangeError('The array is nested too deeply to convert to a string');
            }
            List<String> parts = new List<String>();
            for (Object item : ((FjsArray) v).items) {
                FjsQuota.step(1);
                parts.add(isNullish(item) ? '' : toStr(item, level + 1));
            }
            return String.join(parts, ',');
        }
        if (v instanceof FjsError) {
            return v.toString();
        }
        if (v instanceof FjsCollections.ScriptMap) {
            return '[object Map]';
        }
        if (v instanceof FjsRegex) {
            return v.toString();
        }
        if (v instanceof FjsCollections.ScriptSet) {
            return '[object Set]';
        }
        if (isCallable(v)) {
            return 'function';
        }
        return '[object Object]';
    }

    /** Conversion to a property name. */
    public static String toKey(Object key) {
        return key instanceof String ? (String) key : toStr(key);
    }

    // ---- Properties ----

    public static Object getProp(Object obj, Object key) {
        if (obj instanceof FjsObject) {
            Map<String, Object> m = ((FjsObject) obj).props;
            String k = toKey(key);
            Object v = m.get(k);
            if (v == null && !m.containsKey(k)) {
                return UNDEFINED;
            }
            return v;
        }
        if (obj instanceof FjsArray) {
            List<Object> items = ((FjsArray) obj).items;
            Integer idx = toIndex(key);
            if (idx != null) {
                return idx < items.size() ? items[idx] : UNDEFINED;
            }
            String k = toKey(key);
            if (k.equals('length')) {
                return items.size();
            }
            return FjsBuiltins.arrayMethod(k);
        }
        if (obj instanceof String) {
            String s = (String) obj;
            Integer idx = toIndex(key);
            if (idx != null) {
                return idx < s.length() ? (Object) s.substring(idx, idx + 1) : (Object) UNDEFINED;
            }
            String k = toKey(key);
            if (k.equals('length')) {
                return s.length();
            }
            return FjsBuiltins.stringMethod(k);
        }
        if (isNumber(obj)) {
            return FjsBuiltins.numberMethod(toKey(key));
        }
        if (isNullish(obj)) {
            throw FjsError.typeError('Cannot read property "' + toKey(key) + '" of ' + toStr(obj));
        }
        if (obj instanceof FjsError) {
            return ((FjsError) obj).get(toKey(key));
        }
        if (obj instanceof FjsBuiltins.Fn) {
            return ((FjsBuiltins.Fn) obj).getStatic(toKey(key));
        }
        if (obj instanceof FjsBuiltins.Namespace) {
            return ((FjsBuiltins.Namespace) obj).get(toKey(key));
        }
        if (obj instanceof FjsCollections.Base) {
            String k = toKey(key);
            if (k.equals('size')) {
                return ((FjsCollections.Base) obj).size;
            }
            return FjsCollections.method((FjsCollections.Base) obj, k);
        }
        if (FjsDates.isDateValue(obj)) {
            return FjsDates.getProp(obj, toKey(key));
        }
        if (obj instanceof FjsRegex) {
            return FjsBuiltins.regexProp((FjsRegex) obj, toKey(key));
        }
        if (isHostObject(obj)) {
            return hostGet(obj, toKey(key));
        }
        return UNDEFINED;
    }

    /**
     * delete obj[key]. Removes a property of a plain object. For an array index, the element becomes undefined
     * (ForceScript arrays have no holes, so the length stays and `i in arr` stays true). Records, other host
     * objects and the other values cannot be changed, so deleting from them is a TypeError.
     */
    public static void deleteProp(Object obj, Object key) {
        if (obj instanceof FjsObject) {
            writableProps((FjsObject) obj).remove(toKey(key));
            return;
        }
        if (obj instanceof FjsArray) {
            List<Object> items = writableItems((FjsArray) obj);
            Integer idx = toIndex(key);
            if (idx != null) {
                if (idx < items.size()) {
                    items[idx] = UNDEFINED;
                }
                return;
            }
            if (toKey(key).equals('length')) {
                throw FjsError.typeError('Cannot delete property "length" of an array');
            }
            return;
        }
        throw FjsError.typeError('Cannot delete property "' + toKey(key) + '" of ' + (isNullish(obj) ? toStr(obj) : typeOf(obj)));
    }

    public static Object setProp(Object obj, Object key, Object value) {
        if (obj instanceof FjsObject) {
            writableProps((FjsObject) obj).put(toKey(key), value);
            return value;
        }
        if (obj instanceof FjsArray) {
            List<Object> items = writableItems((FjsArray) obj);
            Integer idx = toIndex(key);
            if (idx != null) {
                while (items.size() <= idx) {
                    FjsQuota.step(1);
                    items.add(UNDEFINED);
                }
                items[idx] = value;
                return value;
            }
            if (toKey(key).equals('length')) {
                Integer len = toIndex(value);
                if (len == null) {
                    throw FjsError.rangeError('Invalid array length');
                }
                while (items.size() > len) {
                    items.remove(items.size() - 1);
                }
                while (items.size() < len) {
                    FjsQuota.step(1);
                    items.add(UNDEFINED);
                }
                return value;
            }
            throw FjsError.typeError('Arrays cannot have properties other than indexes and length');
        }
        if (obj instanceof FjsError) {
            ((FjsError) obj).put(toKey(key), value);
            return value;
        }
        if (isNullish(obj)) {
            throw FjsError.typeError('Cannot write property "' + toKey(key) + '" of ' + toStr(obj));
        }
        if (isHostObject(obj)) {
            throw FjsError.typeError('Cannot assign to a host object such as a record (for a record, copy it with changes, as in new SObject.Account(rec, { ... }))');
        }
        throw FjsError.typeError('Cannot write property "' + toKey(key) + '" of ' + typeOf(obj));
    }

    /** The properties of a plain object that the script is about to modify. */
    public static Map<String, Object> writableProps(FjsObject o) {
        if (o.readOnly) {
            throw FjsError.typeError('Cannot modify a read-only object');
        }
        return o.props;
    }

    /** The elements of an array that the script is about to modify. */
    public static List<Object> writableItems(FjsArray a) {
        if (a.readOnly) {
            throw FjsError.typeError('Cannot modify a read-only array');
        }
        return a.items;
    }

    /** The integer if the value can be read as an array index, otherwise null. */
    public static Integer toIndex(Object key) {
        if (key instanceof Integer) {
            Integer i = (Integer) key;
            return i >= 0 ? i : null;
        }
        if (key instanceof Decimal) {
            Decimal d = (Decimal) key;
            if (d >= 0 && d == d.round(System.RoundingMode.DOWN) && d <= 2147483647) {
                return d.intValue();
            }
            return null;
        }
        if (key instanceof String) {
            String s = (String) key;
            if (s.length() > 0 && s.length() <= 10 && s.isNumeric() && (s.length() == 1 || !s.startsWith('0'))) {
                Long l = Long.valueOf(s);
                return l <= 2147483647L ? l.intValue() : null;
            }
        }
        return null;
    }

    public static Boolean hasProperty(Object obj, Object key) {
        if (obj instanceof FjsObject) {
            return ((FjsObject) obj).props.containsKey(toKey(key));
        }
        if (obj instanceof FjsArray) {
            Integer idx = toIndex(key);
            if (idx != null) {
                return idx < ((FjsArray) obj).items.size();
            }
            return toKey(key).equals('length');
        }
        if (obj instanceof FjsError) {
            String k = toKey(key);
            return k.equals('name') || k.equals('message') || ((FjsError) obj).props.containsKey(k);
        }
        if (obj instanceof FjsBuiltins.Fn || obj instanceof FjsBuiltins.Namespace || obj instanceof FjsVm.Closure || obj instanceof FjsMarshal.HostFn || obj instanceof FjsHostConstructor || obj instanceof FjsCollections.Base || FjsDates.isDateValue(obj)) {
            return !(getProp(obj, key) instanceof Undefined);
        }
        if (isHostObject(obj)) {
            return hostHas(obj, toKey(key));
        }
        throw FjsError.typeError('The right side of in must be an object');
    }

    public static Boolean isInstanceOf(Object v, Object ctor) {
        if (!isCallable(ctor)) {
            throw FjsError.typeError('The right side of instanceof must be a function');
        }
        if (v == null || v instanceof Undefined || v instanceof String || v instanceof Boolean || isNumber(v)) {
            return false;
        }
        if (ctor instanceof FjsHostConstructor) {
            return ((FjsHostConstructor) ctor).isInstance(v);
        }
        if (!(ctor instanceof FjsBuiltins.Fn) || !((FjsBuiltins.Fn) ctor).isConstructorLike) {
            throw FjsError.typeError('The right side of instanceof can only be a builtin constructor');
        }
        return FjsBuiltins.isInstance(v, (FjsBuiltins.Fn) ctor);
    }

    /**
     * The value returned to the outside: arrays become List<Object> and plain objects Map<String, Object>, and
     * undefined becomes null (including inside containers).
     */
    public static Object toHost(Object v) {
        return toHost(v, 0);
    }

    // A key whose value is undefined is left out (as JSON.stringify does)
    private static Map<String, Object> toHostEntries(Map<String, Object> m, Integer level) {
        Map<String, Object> out = new Map<String, Object>();
        for (String k : m.keySet()) {
            Object item = m.get(k);
            if (!(item instanceof Undefined)) {
                out.put(k, toHost(item, level + 1));
            }
        }
        return out;
    }

    private static Object toHost(Object v, Integer level) {
        if (level > 100) {
            FjsException e = new FjsException('The result is nested too deeply (possibly a circular reference)');
            e.errorKind = 'ResultError';
            throw e;
        }
        FjsQuota.step(1);
        if (v instanceof Undefined) {
            return null;
        }
        if (v instanceof FjsArray) {
            List<Object> out = new List<Object>();
            for (Object item : ((FjsArray) v).items) {
                out.add(toHost(item, level + 1));
            }
            return out;
        }
        if (v instanceof FjsObject) {
            return toHostEntries(((FjsObject) v).props, level);
        }
        if (v instanceof FjsCollections.ScriptMap) {
            return toHostEntries(FjsCollections.toStringKeyedMap((FjsCollections.ScriptMap) v, 'the result'), level);
        }
        if (v instanceof FjsCollections.ScriptSet) {
            List<Object> out = new List<Object>();
            for (Object item : FjsCollections.setValues((FjsCollections.ScriptSet) v)) {
                out.add(toHost(item, level + 1));
            }
            return out;
        }
        if (v instanceof NonFinite) {
            throw FjsError.typeError('Infinity and NaN cannot be passed to the host');
        }
        return v;
    }
}
