/**
 * Map and Set for scripts.
 * Keys are compared as in ECMAScript (SameValueZero). Primitive keys are looked up in an Apex Map by a string built
 * from the kind and the value.
 * Object keys are compared by reference and found by scanning a list.
 * Entries are kept in insertion order. Deleted positions are marked and left in place, so deleting or adding during
 * iteration visits entries in the same order as ECMAScript.
 */
public with sharing class FjsCollections {
    private static final Object DELETED = new Deleted();
    private class Deleted {
    }

    public virtual class Base {
        public List<Object> keys = new List<Object>();
        public List<Object> vals = new List<Object>();
        public Integer size = 0;
        private Map<String, Integer> primIndex = new Map<String, Integer>();
        public Boolean isMap = true;
        // A read-only Map or Set (in a value the host defined): set, add, delete and clear are TypeErrors
        public Boolean readOnly = false;

        public Integer find(Object key) {
            String pk = primitiveKey(key);
            if (pk != null) {
                Integer i = primIndex.get(pk);
                return i == null ? -1 : i;
            }
            for (Integer i = 0; i < keys.size(); i++) {
                if (keys[i] === key) {
                    return i;
                }
            }
            return -1;
        }

        public Boolean has(Object key) {
            return find(key) >= 0;
        }

        public Object getValue(Object key) {
            Integer i = find(key);
            return i < 0 ? FjsValues.UNDEFINED : vals[i];
        }

        public void put(Object key, Object value) {
            Integer i = find(key);
            if (i >= 0) {
                vals[i] = value;
                return;
            }
            FjsQuota.step(1);
            String pk = primitiveKey(key);
            if (pk != null) {
                primIndex.put(pk, keys.size());
            }
            keys.add(key);
            vals.add(value);
            size++;
        }

        public Boolean remove(Object key) {
            Integer i = find(key);
            if (i < 0) {
                return false;
            }
            String pk = primitiveKey(key);
            if (pk != null) {
                primIndex.remove(pk);
            }
            keys[i] = DELETED;
            vals[i] = null;
            size--;
            return true;
        }

        public void clearAll() {
            // Marks every position, so that the remaining entries are not visited even in the middle of iteration
            Integer work = 0;
            for (Integer i = 0; i < keys.size(); i++) {
                keys[i] = DELETED;
                vals[i] = null;
                if (++work == FjsQuota.INTERVAL) {
                    FjsQuota.step(work);
                    work = 0;
                }
            }
            FjsQuota.step(work);
            primIndex.clear();
            size = 0;
        }

        /** True if position i has not been deleted. */
        public Boolean alive(Integer i) {
            return keys[i] !== DELETED;
        }
    }

    public class ScriptMap extends Base {
    }

    public class ScriptSet extends Base {
        public ScriptSet() {
            isMap = false;
        }
    }

    /** Turns a primitive key into a string built from its kind and value. Returns null for objects. */
    public static String primitiveKey(Object key) {
        if (key == null) {
            return 'null';
        }
        if (key instanceof String) {
            return 's:' + (String) key;
        }
        if (key instanceof Integer) {
            return 'n:' + (Integer) key;
        }
        if (key instanceof Decimal) {
            Decimal d = (Decimal) key;
            if (d == d.round(System.RoundingMode.DOWN) && d.abs() < 1000000000000000000L) {
                return 'n:' + d.longValue();
            }
            // A short form that does not expand zeros for the exponent
            return 'n:' + d.stripTrailingZeros().toString();
        }
        if (key instanceof FjsValues.NonFinite) {
            return 'n:' + FjsValues.toStr(key);
        }
        if (key instanceof Boolean) {
            return (Boolean) key ? 'b:t' : 'b:f';
        }
        if (key instanceof FjsValues.Undefined) {
            return 'u';
        }
        if (FjsDates.isDateValue(key)) {
            return FjsDates.key(key);
        }
        return null;
    }

    // ---- new Map(...), new Set(...) ----

    public static Object construct(Boolean isMap, Object source) {
        Base c = isMap ? (Base) new ScriptMap() : (Base) new ScriptSet();
        if (FjsValues.isNullish(source)) {
            return c;
        }
        for (Object item : FjsBuiltins.iterate(source, isMap ? 'new Map' : 'new Set')) {
            if (isMap) {
                if (!(item instanceof FjsArray)) {
                    throw FjsError.typeError('Elements of new Map must be [key, value] arrays');
                }
                List<Object> pair = ((FjsArray) item).items;
                c.put(pair.size() > 0 ? pair[0] : FjsValues.UNDEFINED, pair.size() > 1 ? pair[1] : FjsValues.UNDEFINED);
            } else {
                c.put(item, item);
            }
        }
        return c;
    }

    /** A snapshot of the current elements for spread, Array.from and conversion to an array (an array of [key, value] for Map). */
    public static List<Object> snapshot(Base c, String what) {
        List<Object> out = new List<Object>();
        Integer work = 0;
        for (Integer i = 0; i < c.keys.size(); i++) {
            if (++work == FjsQuota.INTERVAL) {
                FjsQuota.step(work);
                work = 0;
            }
            if (!c.alive(i)) {
                continue;
            }
            if (what == 'keys') {
                out.add(c.keys[i]);
            } else if (what == 'values') {
                out.add(c.vals[i]);
            } else {
                out.add(new FjsArray(new List<Object>{ c.keys[i], c.isMap ? c.vals[i] : c.keys[i] }));
            }
        }
        FjsQuota.step(work);
        return out;
    }

    /** The values iterated by for...of, spread and Array.from ([key, value] for Map, the value for Set). */
    public static List<Object> iterationValues(Base c) {
        return snapshot(c, c.isMap ? 'entries' : 'values');
    }

    // ---- Methods ----

    public static final Integer C_GET = 141, C_SET = 142, C_HAS = 143, C_DELETE = 144, C_CLEAR = 145, C_FOREACH = 146,
        C_KEYS = 147, C_VALUES = 148, C_ENTRIES = 149, C_ADD = 150;

    private static Map<String, FjsBuiltins.Fn> mapMethods;
    private static Map<String, FjsBuiltins.Fn> setMethods;

    public static Object method(Base c, String name) {
        if (mapMethods == null) {
            mapMethods = new Map<String, FjsBuiltins.Fn>();
            setMethods = new Map<String, FjsBuiltins.Fn>();
            for (String n : new List<String>{ 'get', 'set', 'has', 'delete', 'clear', 'forEach', 'keys', 'values', 'entries' }) {
                mapMethods.put(n, new FjsBuiltins.Fn(n, idOf(n)));
            }
            for (String n : new List<String>{ 'add', 'has', 'delete', 'clear', 'forEach', 'keys', 'values', 'entries' }) {
                setMethods.put(n, new FjsBuiltins.Fn(n, idOf(n)));
            }
        }
        Map<String, FjsBuiltins.Fn> table = c.isMap ? mapMethods : setMethods;
        return table.containsKey(name) ? (Object) table.get(name) : FjsValues.UNDEFINED;
    }

    private static Integer idOf(String n) {
        return new Map<String, Integer>{
            'get' => C_GET, 'set' => C_SET, 'has' => C_HAS, 'delete' => C_DELETE, 'clear' => C_CLEAR,
            'forEach' => C_FOREACH, 'keys' => C_KEYS, 'values' => C_VALUES, 'entries' => C_ENTRIES, 'add' => C_ADD
        }.get(n);
    }

    public static Boolean isMethodId(Integer id) {
        return id >= C_GET && id <= C_ADD;
    }

    public static Object invoke(FjsVm vm, FjsBuiltins.Fn f, Object receiver, List<Object> args) {
        if (!(receiver instanceof Base)) {
            throw FjsError.typeError('The method "' + f.name + '" can only be used on a Map or a Set');
        }
        Base c = (Base) receiver;
        Object a0 = args.isEmpty() ? FjsValues.UNDEFINED : args[0];
        Integer id = f.id;
        if (c.readOnly && (id == C_SET || id == C_ADD || id == C_DELETE || id == C_CLEAR)) {
            throw FjsError.typeError('Cannot modify a read-only ' + (c.isMap ? 'Map' : 'Set') + ' (' + f.name + ')');
        }
        if (id == C_GET) {
            return c.getValue(a0);
        }
        if (id == C_SET) {
            c.put(a0, args.size() > 1 ? args[1] : FjsValues.UNDEFINED);
            return c;
        }
        if (id == C_ADD) {
            c.put(a0, a0);
            return c;
        }
        if (id == C_HAS) {
            return c.has(a0);
        }
        if (id == C_DELETE) {
            return c.remove(a0);
        }
        if (id == C_CLEAR) {
            c.clearAll();
            return FjsValues.UNDEFINED;
        }
        if (id == C_KEYS) {
            return new FjsArray(snapshot(c, 'keys'));
        }
        if (id == C_VALUES) {
            return new FjsArray(snapshot(c, c.isMap ? 'values' : 'keys'));
        }
        if (id == C_ENTRIES) {
            return new FjsArray(snapshot(c, 'entries'));
        }
        if (id == C_FOREACH) {
            if (!FjsValues.isCallable(a0)) {
                throw FjsError.typeError('The argument of forEach must be a function');
            }
            Object thisArg = args.size() > 1 ? args[1] : FjsValues.UNDEFINED;
            // Elements added midway are visited and deleted elements are not (as in ECMAScript)
            for (Integer i = 0; i < c.keys.size(); i++) {
                FjsQuota.step(1);
                if (!c.alive(i)) {
                    continue;
                }
                Object k = c.keys[i];
                Object v = c.isMap ? c.vals[i] : k;
                vm.callFunction(a0, thisArg, new List<Object>{ v, k, c });
            }
            return FjsValues.UNDEFINED;
        }
        throw FjsError.typeError('The function "' + f.name + '" cannot be called');
    }

    // ---- Boundary ----

    /** Converts a Map whose keys are all strings into an Apex Map<String, Object> (values are kept as they are). */
    public static Map<String, Object> toStringKeyedMap(ScriptMap m, String where0) {
        Map<String, Object> out = new Map<String, Object>();
        Integer work = 0;
        for (Integer i = 0; i < m.keys.size(); i++) {
            if (++work == FjsQuota.INTERVAL) {
                FjsQuota.step(work);
                work = 0;
            }
            if (!m.alive(i)) {
                continue;
            }
            Object k = m.keys[i];
            if (!(k instanceof String)) {
                throw FjsError.typeError('The keys of a Map in ' + where0 + ' must all be strings');
            }
            out.put((String) k, m.vals[i]);
        }
        FjsQuota.step(work);
        return out;
    }

    public static List<Object> setValues(ScriptSet s) {
        return snapshot(s, 'keys');
    }

    public static ScriptSet fromApexSet(List<Object> items) {
        ScriptSet s = new ScriptSet();
        for (Object item : items) {
            s.put(item, item);
        }
        return s;
    }
}
