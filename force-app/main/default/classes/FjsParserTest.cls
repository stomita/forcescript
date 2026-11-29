@IsTest
private class FjsParserTest {
    /**
     * Compares FjsParser syntax trees with the expected values that tools/parser-fixtures produced with acorn
     * (static resource FjsParserFixtures).
     */
    @IsTest
    static void matchesAcornFixtures() {
        StaticResource res = [SELECT Body FROM StaticResource WHERE Name = 'FjsParserFixtures' LIMIT 1];
        List<Object> fixtures = (List<Object>) JSON.deserializeUntyped(res.Body.toString());
        List<String> failures = new List<String>();
        Integer checked = 0;
        for (Object o : fixtures) {
            Map<String, Object> fx = (Map<String, Object>) o;
            String mode = (String) fx.get('mode');
            String src = (String) fx.get('src');
            Boolean expectError = (Boolean) fx.get('error');
            checked++;
            Object actual;
            FjsException err = null;
            try {
                actual = mode == 'program'
                    ? (Object) FjsParser.parseProgram(src).get('body')
                    : (Object) FjsParser.parseExpression(src);
            } catch (FjsException e) {
                err = e;
            }
            String label = mode + ' ' + JSON.serialize(src);
            if (expectError) {
                if (err == null) {
                    failures.add(label + ': expected a syntax error, but it parsed');
                }
                continue;
            }
            if (err != null) {
                failures.add(label + ': expected to parse, but got a syntax error: ' + err.getMessage());
                continue;
            }
            List<String> diffs = new List<String>();
            compare(normalize(actual), fx.get('ast'), '$', diffs);
            if (!diffs.isEmpty()) {
                failures.add(label + ': ' + String.join(diffs, '; '));
            }
        }
        System.assert(checked > 0, 'Expected values were not loaded');
        System.assert(failures.isEmpty(), failures.size() + ' mismatches:\n' + String.join(failures, '\n'));
    }

    // Removes positions, source text, and markers used during parsing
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
                if (k.equals('start') || k.equals('end') || k.equals('__paren')) {
                    continue;
                }
                if (k.equals('raw') && 'Literal'.equals(m.get('type'))) {
                    continue;
                }
                out.put(k, normalize(m.get(k)));
            }
            return out;
        }
        return v;
    }

    private static Boolean isNumber(Object v) {
        return v instanceof Integer || v instanceof Long || v instanceof Decimal || v instanceof Double;
    }

    private static Decimal toDecimal(Object v) {
        if (v instanceof Integer) {
            return (Integer) v;
        }
        if (v instanceof Long) {
            return (Long) v;
        }
        if (v instanceof Double) {
            return Decimal.valueOf((Double) v);
        }
        return (Decimal) v;
    }

    private static void compare(Object a, Object b, String path, List<String> diffs) {
        if (diffs.size() >= 3) {
            return;
        }
        if (a == null || b == null) {
            if (a != null || b != null) {
                diffs.add(path + ': ' + JSON.serialize(a) + ' vs ' + JSON.serialize(b));
            }
            return;
        }
        if (isNumber(a) && isNumber(b)) {
            if (toDecimal(a) != toDecimal(b)) {
                diffs.add(path + ': ' + a + ' vs ' + b);
            }
            return;
        }
        if (a instanceof String && b instanceof String) {
            if (!((String) a).equals((String) b)) {
                diffs.add(path + ': ' + JSON.serialize(a) + ' vs ' + JSON.serialize(b));
            }
            return;
        }
        if (a instanceof Boolean && b instanceof Boolean) {
            if ((Boolean) a != (Boolean) b) {
                diffs.add(path + ': ' + a + ' vs ' + b);
            }
            return;
        }
        if (a instanceof List<Object> && b instanceof List<Object>) {
            List<Object> la = (List<Object>) a;
            List<Object> lb = (List<Object>) b;
            if (la.size() != lb.size()) {
                diffs.add(path + ': element count ' + la.size() + ' vs ' + lb.size());
                return;
            }
            for (Integer i = 0; i < la.size(); i++) {
                compare(la[i], lb[i], path + '[' + i + ']', diffs);
            }
            return;
        }
        if (a instanceof Map<String, Object> && b instanceof Map<String, Object>) {
            Map<String, Object> ma = (Map<String, Object>) a;
            Map<String, Object> mb = (Map<String, Object>) b;
            Set<String> keys = new Set<String>(ma.keySet());
            keys.addAll(mb.keySet());
            for (String k : keys) {
                if (!ma.containsKey(k) || !mb.containsKey(k)) {
                    diffs.add(path + '.' + k + ': only on one side');
                    continue;
                }
                compare(ma.get(k), mb.get(k), path + '.' + k, diffs);
            }
            return;
        }
        diffs.add(path + ': different kinds ' + JSON.serialize(a) + ' vs ' + JSON.serialize(b));
    }

    @IsTest
    static void reportsLineAndColumn() {
        try {
            FjsParser.parseProgram('let a = 1\nlet b = )');
            System.assert(false, 'Expected a syntax error');
        } catch (FjsException e) {
            System.assertEquals('SyntaxError', e.errorKind);
            System.assertEquals(2, e.line);
            System.assertEquals(9, e.col);
        }
    }

    @IsTest
    static void explainsUnsupportedSyntax() {
        assertMessage('var x = 1', 'var is not supported');
        assertMessage('a\n(b)', 'put a semicolon');
        assertMessage('return a & b', 'Bitwise operators');
        assertMessage('for (k in o) {}', 'for...in');
    }

    private static void assertMessage(String src, String expected) {
        try {
            FjsParser.parseProgram(src);
            System.assert(false, 'Expected a syntax error: ' + src);
        } catch (FjsException e) {
            System.assert(e.getMessage().contains(expected), src + ' message: ' + e.getMessage());
        }
    }

    @IsTest
    static void lexerNumbers() {
        List<FjsLexer.Token> toks = new FjsLexer('0x10 1_000 1.5 1e3 2147483648').tokens;
        System.assertEquals(16, toks[0].num);
        System.assertEquals(1000, toks[1].num);
        System.assertEquals(1.5, toks[2].num);
        System.assertEquals(1000, toks[3].num);
        System.assertEquals(Decimal.valueOf('2147483648'), toks[4].num);
        System.assertEquals(FjsLexer.EOF, toks[5].kind);
    }

    @IsTest
    static void rejectsTooDeepNesting() {
        String src = 'return ' + '('.repeat(FjsParser.MAX_DEPTH + 5) + '1' + ')'.repeat(FjsParser.MAX_DEPTH + 5);
        try {
            FjsParser.parseProgram(src);
            System.assert(false, 'Expected a syntax error');
        } catch (FjsException e) {
            System.assert(e.getMessage().contains('Nested too deeply'), e.getMessage());
        }
    }
}
