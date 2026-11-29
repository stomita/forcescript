/**
 * Conversion at the boundary. Plain arrays become List<Object> and plain objects become Map<String, Object>.
 * Records (SObjects) inside keep the same reference.
 */
public with sharing class FjsMarshal {
    public static final Integer MAX_DEPTH = 50;

    public static Object toScript(Object v, Integer level) {
        if (level > MAX_DEPTH) {
            throw new FjsException('The input is nested too deeply (possibly a circular reference)');
        }
        if (v == null || v instanceof String || v instanceof Boolean || v instanceof SObject) {
            return v;
        }
        if (v instanceof Integer) {
            return v;
        }
        if (v instanceof Decimal) {
            String s = String.valueOf(v);
            if (s.equals('NaN')) {
                return FjsValues.NAN;
            }
            if (s.equals('Infinity')) {
                return FjsValues.INFINITY;
            }
            if (s.equals('-Infinity')) {
                return FjsValues.NEG_INFINITY;
            }
            return FjsValues.num(Decimal.valueOf(s));
        }
        if (v instanceof List<Object>) {
            List<Object> out = new List<Object>();
            for (Object item : (List<Object>) v) {
                out.add(toScript(item, level + 1));
            }
            return out;
        }
        if (v instanceof Map<String, Object>) {
            Map<String, Object> m = (Map<String, Object>) v;
            Map<String, Object> out = new Map<String, Object>();
            for (String k : m.keySet()) {
                out.put(k, toScript(m.get(k), level + 1));
            }
            return out;
        }
        return v;
    }
}
