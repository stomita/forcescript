/**
 * JSON.stringify and JSON.parse.
 */
public with sharing class FjsJson {
    public static Object stringify(Object v, Object space) {
        String indent = '';
        if (space instanceof Decimal) {
            Integer n = Math.min(Math.max(((Decimal) space).intValue(), 0), 10);
            indent = ' '.repeat(n);
        } else if (space instanceof String) {
            indent = ((String) space).left(10);
        }
        List<String> out = new List<String>();
        Boolean written = write(v, out, indent, '', 0);
        return written ? (Object) String.join(out, '') : FjsValues.UNDEFINED;
    }

    private static Boolean skipped(Object v) {
        return FjsValues.isUndefined(v) || FjsValues.isCallable(v);
    }

    private static Boolean write(Object v, List<String> out, String indent, String current, Integer level) {
        if (level > 100) {
            throw FjsError.typeError('The value to convert to JSON is nested too deeply (possibly a circular reference)');
        }
        if (skipped(v)) {
            return false;
        }
        if (v == null) {
            out.add('null');
        } else if (v instanceof String) {
            out.add(JSON.serialize((String) v));
        } else if (v instanceof Boolean) {
            out.add((Boolean) v ? 'true' : 'false');
        } else if (v instanceof FjsValues.NonFinite) {
            out.add('null');
        } else if (FjsValues.isNumber(v)) {
            out.add(FjsValues.toStr(v));
        } else if (v instanceof List<Object>) {
            List<Object> items = (List<Object>) v;
            if (items.isEmpty()) {
                out.add('[]');
                return true;
            }
            String nested = current + indent;
            out.add('[');
            for (Integer i = 0; i < items.size(); i++) {
                if (i > 0) {
                    out.add(',');
                }
                if (indent.length() > 0) {
                    out.add('\n' + nested);
                }
                if (!write(items[i], out, indent, nested, level + 1)) {
                    out.add('null');
                }
            }
            if (indent.length() > 0) {
                out.add('\n' + current);
            }
            out.add(']');
        } else if (v instanceof Map<String, Object>) {
            writeObject((Map<String, Object>) v, out, indent, current, level);
        } else if (v instanceof Date || v instanceof Datetime) {
            out.add(JSON.serialize(v));
        } else if (v instanceof FjsError) {
            writeObject(((FjsError) v).props, out, indent, current, level);
        } else {
            FjsHostAdapter a = FjsValues.adapterFor(v);
            if (a != null) {
                writeObject(FjsValues.hostEntries(a, v), out, indent, current, level);
            } else {
                out.add('{}');
            }
        }
        return true;
    }

    private static void writeObject(Map<String, Object> m, List<String> out, String indent, String current, Integer level) {
        String nested = current + indent;
        out.add('{');
        Boolean first = true;
        for (String k : m.keySet()) {
            Object item = m.get(k);
            if (skipped(item)) {
                continue;
            }
            if (!first) {
                out.add(',');
            }
            first = false;
            if (indent.length() > 0) {
                out.add('\n' + nested);
            }
            out.add(JSON.serialize(k) + (indent.length() > 0 ? ': ' : ':'));
            write(item, out, indent, nested, level + 1);
        }
        if (!first && indent.length() > 0) {
            out.add('\n' + current);
        }
        out.add('}');
    }

    public static Object parse(String text) {
        Object raw;
        try {
            raw = JSON.deserializeUntyped(text);
        } catch (Exception e) {
            throw FjsError.syntaxError('Cannot parse as JSON: ' + e.getMessage());
        }
        return normalize(raw);
    }

    private static Object normalize(Object v) {
        if (v instanceof List<Object>) {
            List<Object> out = new List<Object>();
            for (Object item : (List<Object>) v) {
                out.add(normalize(item));
            }
            return out;
        }
        if (v instanceof Map<String, Object>) {
            Map<String, Object> m = (Map<String, Object>) v;
            Map<String, Object> out = new Map<String, Object>();
            for (String k : m.keySet()) {
                out.put(k, normalize(m.get(k)));
            }
            return out;
        }
        if (v instanceof Decimal && !(v instanceof Integer)) {
            return FjsValues.num((Decimal) v);
        }
        return v;
    }
}
