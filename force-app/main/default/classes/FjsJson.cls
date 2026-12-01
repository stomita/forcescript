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
            FjsBudget.step(items.size());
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
        } else if (FjsDates.isDateValue(v)) {
            out.add(JSON.serialize(FjsDates.toStr(v)));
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
        FjsBudget.step(m.size());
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

    // The same limit as stringify. Apex's instanceof inspects the elements of a collection recursively, so a value
    // nested a few thousand levels deep stops the transaction with an error nobody can catch. The value is therefore
    // built from the tokens here, and the nesting is limited while building, instead of with JSON.deserializeUntyped
    public static final Integer MAX_PARSE_DEPTH = 100;

    public static Object parse(String text) {
        try {
            return build(JSON.createParser(text));
        } catch (JSONException e) {
            throw FjsError.syntaxError('Cannot parse as JSON: ' + e.getMessage());
        }
    }

    private static Object build(JSONParser p) {
        // The open arrays and objects, outermost first, with the property name each was put under. The innermost
        // one is also held in topList or topMap, so that values are added without reading the lists
        List<Object> open = new List<Object>();
        List<String> openNames = new List<String>();
        List<Object> topList;
        Map<String, Object> topMap;
        String name;
        Object root;
        Boolean done = false;
        Integer counted = 0;
        JSONToken tok;
        while ((tok = p.nextToken()) != null) {
            if (done) {
                throw FjsError.syntaxError('Cannot parse as JSON: unexpected text after the value');
            }
            if (++counted == 64) {
                FjsBudget.step(64);
                counted = 0;
            }
            Object v;
            // The most frequent tokens first
            if (tok == JSONToken.FIELD_NAME) {
                name = p.getText();
                continue;
            } else if (tok == JSONToken.VALUE_STRING) {
                v = p.getText();
            } else if (tok == JSONToken.VALUE_NUMBER_INT) {
                // getIntegerValue fails beyond the Integer range
                v = p.getText().length() < 10 ? (Object) p.getIntegerValue() : FjsValues.num(p.getDecimalValue());
            } else if (tok == JSONToken.VALUE_NUMBER_FLOAT) {
                v = FjsValues.num(p.getDecimalValue());
            } else if (tok == JSONToken.VALUE_TRUE || tok == JSONToken.VALUE_FALSE) {
                v = tok == JSONToken.VALUE_TRUE;
            } else if (tok == JSONToken.VALUE_NULL) {
                v = null;
            } else if (tok == JSONToken.START_ARRAY || tok == JSONToken.START_OBJECT) {
                if (open.size() >= MAX_PARSE_DEPTH) {
                    throw FjsError.rangeError('The JSON is nested too deeply (the limit is ' + MAX_PARSE_DEPTH + ' levels)');
                }
                List<Object> newList = tok == JSONToken.START_ARRAY ? new List<Object>() : null;
                Map<String, Object> newMap = newList == null ? new Map<String, Object>() : null;
                Object c = newList != null ? (Object) newList : (Object) newMap;
                if (topList != null) {
                    topList.add(c);
                } else if (topMap != null) {
                    topMap.put(name, c);
                } else {
                    root = c;
                }
                open.add(c);
                openNames.add(name);
                topList = newList;
                topMap = newMap;
                continue;
            } else {
                // END_ARRAY or END_OBJECT. The parent is at most MAX_PARSE_DEPTH levels deep, so instanceof is safe
                Integer last = open.size() - 1;
                open.remove(last);
                name = openNames.remove(last);
                topList = null;
                topMap = null;
                if (last == 0) {
                    done = true;
                } else if (open[last - 1] instanceof List<Object>) {
                    topList = (List<Object>) open[last - 1];
                } else {
                    topMap = (Map<String, Object>) open[last - 1];
                }
                continue;
            }
            if (topList != null) {
                topList.add(v);
            } else if (topMap != null) {
                topMap.put(name, v);
            } else {
                root = v;
                done = true;
            }
        }
        FjsBudget.step(counted);
        if (!done) {
            throw FjsError.syntaxError('Cannot parse as JSON: unexpected end of the text');
        }
        return root;
    }
}
