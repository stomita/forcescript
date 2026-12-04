/**
 * The ForceScript parser. Statements are parsed by recursive descent, expressions by operator precedence (Pratt parsing).
 * Syntax trees are ESTree-shaped Map<String, Object> values ('type', the ESTree properties, and 'start' and 'end'
 * for the position).
 * There are two modes: program mode (the whole source is a function body) and expression mode (the whole source is
 * a single expression).
 */
public with sharing class FjsParser {
    // The one limit on how deeply constructs can nest: brackets, blocks, function bodies, and expressions inside one
    // another (each counts at least one level). Parsing, analysis and compilation recurse once per such level, and
    // passing the Apex call stack limit would end the transaction with an error nobody can catch. Chains of operators,
    // property accesses and calls (a + b + c, a.b.c()) are handled with loops and do not count
    public static final Integer MAX_DEPTH = 100;

    private static final Set<String> RESERVED = new Set<String>{
        'break', 'case', 'catch', 'class', 'const', 'continue', 'debugger', 'default', 'delete', 'do',
        'else', 'enum', 'export', 'extends', 'false', 'finally', 'for', 'function', 'if', 'import', 'in',
        'instanceof', 'new', 'null', 'return', 'super', 'switch', 'this', 'throw', 'true', 'try', 'typeof',
        'var', 'void', 'while', 'with', 'yield', 'let', 'static', 'implements', 'interface', 'package',
        'private', 'protected', 'public', 'await'
    };

    private static final Set<String> ASSIGN_OPS = new Set<String>{
        '=', '+=', '-=', '*=', '/=', '%=', '**=', '??=', '||=', '&&='
    };
    private static final Set<String> BITWISE_ASSIGN_OPS = new Set<String>{ '&=', '|=', '^=', '<<=', '>>=', '>>>=' };
    private static final Set<String> BITWISE_OPS = new Set<String>{ '&', '|', '^', '<<', '>>', '>>>' };

    private static final Map<String, Integer> BIN_PREC = new Map<String, Integer>{
        '??' => 1, '||' => 2, '&&' => 3,
        '==' => 6, '!=' => 6, '===' => 6, '!==' => 6,
        '<' => 7, '>' => 7, '<=' => 7, '>=' => 7, 'instanceof' => 7, 'in' => 7,
        '+' => 9, '-' => 9, '*' => 10, '/' => 10, '%' => 10, '**' => 11
    };

    private static final Map<String, String> UNSUPPORTED_STATEMENTS = new Map<String, String>{
        'var' => 'var is not supported (use let or const)',
        'class' => 'class is not supported',
        'with' => 'with is not supported',
        'debugger' => 'debugger is not supported',
        'import' => 'import is not supported',
        'export' => 'export is not supported'
    };

    private FjsLexer lexer;
    private List<FjsLexer.Token> toks;
    private Integer p = 0;
    private Integer lastEnd = 0;
    private Integer depth = 0;
    // Nesting depth inside brackets and the like in the current statement. Only at 0 are ( and [ after a line break a syntax error
    private Integer nest = 0;
    private Integer loopDepth = 0;
    private Integer switchDepth = 0;
    private List<Set<String>> scopes = new List<Set<String>>();

    private FjsParser(String source) {
        lexer = new FjsLexer(source);
        toks = lexer.tokens;
    }

    /** Program mode. Parses the whole source as a function body and returns a Program node. */
    public static Map<String, Object> parseProgram(String source) {
        FjsParser ps = new FjsParser(source);
        ps.pushScope();
        List<Object> body = ps.parseStatementList(false);
        ps.popScope();
        return new Map<String, Object>{ 'type' => 'Program', 'body' => body, 'start' => 0, 'end' => ps.lastEnd };
    }

    /** Expression mode. Parses the whole source as a single expression and returns that expression's node. */
    public static Map<String, Object> parseExpression(String source) {
        FjsParser ps = new FjsParser(source);
        if (ps.cur().kind == FjsLexer.EOF) {
            throw ps.fail('Expected an expression');
        }
        // Expression mode has no statement separators, so ( and [ after a line break continue the expression, as in ECMAScript
        ps.nest = 1;
        Map<String, Object> e = ps.parseExpr();
        if (ps.cur().kind != FjsLexer.EOF) {
            throw ps.fail('Unexpected content after the expression (expression mode allows a single expression only)');
        }
        return e;
    }

    // ---- Token operations ----

    private FjsLexer.Token cur() {
        return toks[p];
    }

    private FjsLexer.Token peekAt(Integer k) {
        Integer i = p + k;
        return i < toks.size() ? toks[i] : toks[toks.size() - 1];
    }

    private FjsLexer.Token advance() {
        FjsLexer.Token t = toks[p];
        if (p < toks.size() - 1) {
            p++;
            FjsQuota.step(1);
        }
        lastEnd = t.endPos;
        return t;
    }

    private Boolean isP(String v) {
        FjsLexer.Token t = toks[p];
        return t.kind == FjsLexer.PUNCT && t.text.equals(v);
    }

    private Boolean isPAt(Integer k, String v) {
        FjsLexer.Token t = peekAt(k);
        return t.kind == FjsLexer.PUNCT && t.text.equals(v);
    }

    private Boolean isName(String v) {
        FjsLexer.Token t = toks[p];
        return t.kind == FjsLexer.NAME && t.text.equals(v);
    }

    private void expectP(String v) {
        if (!isP(v)) {
            throw fail('Expected "' + v + '"');
        }
        advance();
    }

    private FjsException fail(String message) {
        FjsLexer.Token t = cur();
        if (t.kind == FjsLexer.EOF) {
            return failAt(message + ' (the source ends unexpectedly)', t.startPos);
        }
        return failAt(message, t.startPos);
    }

    private FjsException failAt(String message, Integer offset) {
        List<Integer> lc = lexer.lineCol(offset);
        return FjsException.syntaxError(message, lc[0], lc[1]);
    }

    private void enter() {
        depth++;
        if (depth > MAX_DEPTH) {
            throw fail('Nested too deeply (the limit is ' + MAX_DEPTH + ' levels of brackets, blocks, functions and nested expressions)');
        }
    }

    private void leave() {
        depth--;
    }

    // ---- Nodes ----

    private static Map<String, Object> node(String kind, Integer startPos) {
        return new Map<String, Object>{ 'type' => kind, 'start' => startPos };
    }

    private Map<String, Object> finish(Map<String, Object> nd) {
        nd.put('end', lastEnd);
        return nd;
    }

    private static Integer startOf(Map<String, Object> nd) {
        return (Integer) nd.get('start');
    }

    private static String typeOf(Map<String, Object> nd) {
        return (String) nd.get('type');
    }

    private static Boolean isParen(Map<String, Object> nd) {
        return nd.get('__paren') == true;
    }

    // ---- Scopes (finding duplicate declarations in the same scope) ----

    private void pushScope() {
        scopes.add(new Set<String>());
    }

    private void popScope() {
        scopes.remove(scopes.size() - 1);
    }

    private void declare(String name, Integer offset) {
        Set<String> top = scopes[scopes.size() - 1];
        if (top.contains(name)) {
            throw failAt('"' + name + '" is already declared', offset);
        }
        top.add(name);
    }

    // ---- Statements ----

    private List<Object> parseStatementList(Boolean inBlock) {
        List<Object> body = new List<Object>();
        while (true) {
            if (inBlock && isP('}')) {
                break;
            }
            if (cur().kind == FjsLexer.EOF) {
                if (inBlock) {
                    throw fail('Expected "}"');
                }
                break;
            }
            body.add(parseStatement(true));
        }
        return body;
    }

    private void consumeSemicolon() {
        if (isP(';')) {
            advance();
            return;
        }
        if (isP('}') || cur().kind == FjsLexer.EOF || cur().nlBefore) {
            return;
        }
        throw fail('Expected a statement separator (a semicolon or a line break)');
    }

    private Map<String, Object> parseStatement(Boolean allowDeclaration) {
        enter();
        nest = 0;
        Map<String, Object> result = parseStatementInner(allowDeclaration);
        leave();
        return result;
    }

    private Map<String, Object> parseStatementInner(Boolean allowDeclaration) {
        FjsLexer.Token t = cur();
        if (t.kind == FjsLexer.PUNCT) {
            if (t.text.equals('{')) {
                return parseBlock();
            }
            if (t.text.equals(';')) {
                Map<String, Object> e = node('EmptyStatement', t.startPos);
                advance();
                return finish(e);
            }
        }
        if (t.kind == FjsLexer.NAME) {
            String w = t.text;
            if (UNSUPPORTED_STATEMENTS.containsKey(w)) {
                throw fail(UNSUPPORTED_STATEMENTS.get(w));
            }
            if (w.equals('let') || w.equals('const')) {
                if (!allowDeclaration) {
                    throw fail('A declaration is not allowed here (wrap it in a block { })');
                }
                Map<String, Object> decl = parseVariableDeclaration();
                consumeSemicolon();
                return finish(decl);
            }
            if (w.equals('if')) {
                return parseIf();
            }
            if (w.equals('while')) {
                return parseWhile();
            }
            if (w.equals('do')) {
                return parseDoWhile();
            }
            if (w.equals('for')) {
                return parseFor();
            }
            if (w.equals('switch')) {
                return parseSwitch();
            }
            if (w.equals('function')) {
                if (!allowDeclaration) {
                    throw fail('A declaration is not allowed here (wrap it in a block { })');
                }
                return parseFunction(true);
            }
            if (w.equals('return')) {
                return parseReturn();
            }
            if (w.equals('break') || w.equals('continue')) {
                return parseBreakContinue(w);
            }
            if (w.equals('throw')) {
                return parseThrow();
            }
            if (w.equals('try')) {
                return parseTry();
            }
            if (!RESERVED.contains(w) && isPAt(1, ':')) {
                throw fail('Labeled statements are not supported');
            }
        }
        Map<String, Object> st = node('ExpressionStatement', t.startPos);
        st.put('expression', parseExpr());
        consumeSemicolon();
        return finish(st);
    }

    private Map<String, Object> parseBlock() {
        pushScope();
        Map<String, Object> b = parseBlockInScope();
        popScope();
        return b;
    }

    /** Reads { ... } in the current scope (so that lambda bodies and catch bodies share the scope of their parameters). */
    private Map<String, Object> parseBlockInScope() {
        Map<String, Object> b = node('BlockStatement', cur().startPos);
        expectP('{');
        b.put('body', parseStatementList(true));
        expectP('}');
        return finish(b);
    }

    private Map<String, Object> parseVariableDeclaration() {
        FjsLexer.Token kw = advance();
        Map<String, Object> decl = node('VariableDeclaration', kw.startPos);
        decl.put('kind', kw.text);
        List<Object> ds = new List<Object>();
        while (true) {
            Map<String, Object> d = node('VariableDeclarator', cur().startPos);
            Map<String, Object> id = parseDeclaredTarget();
            d.put('id', id);
            if (!typeOf(id).equals('Identifier') && !isP('=')) {
                throw fail('A destructuring declaration needs an initial value');
            }
            parseDeclaratorInit(d, kw.text);
            ds.add(finish(d));
            if (isP(',')) {
                advance();
                continue;
            }
            break;
        }
        decl.put('declarations', ds);
        return decl;
    }

    private void parseDeclaratorInit(Map<String, Object> d, String kind) {
        if (isP('=')) {
            advance();
            d.put('init', parseAssignment());
        } else {
            if (kind.equals('const')) {
                throw fail('const needs an initial value');
            }
            d.put('init', null);
        }
    }

    private Map<String, Object> parseBindingIdentifier() {
        FjsLexer.Token t = cur();
        if (t.kind != FjsLexer.NAME) {
            throw fail('Expected a name');
        }
        if (RESERVED.contains(t.text)) {
            throw fail('"' + t.text + '" is a reserved word and cannot be used as a name');
        }
        if (t.text.equals('eval') || t.text.equals('arguments')) {
            throw fail('"' + t.text + '" cannot be used as a name');
        }
        Map<String, Object> id = node('Identifier', t.startPos);
        id.put('name', t.text);
        advance();
        return finish(id);
    }

    private Map<String, Object> parseParenExpression() {
        expectP('(');
        nest++;
        Map<String, Object> e = parseExpr();
        nest--;
        expectP(')');
        return e;
    }

    private Map<String, Object> parseIf() {
        Map<String, Object> st = node('IfStatement', advance().startPos);
        st.put('test', parseParenExpression());
        st.put('consequent', parseStatement(false));
        if (isName('else')) {
            advance();
            st.put('alternate', parseStatement(false));
        } else {
            st.put('alternate', null);
        }
        return finish(st);
    }

    private Map<String, Object> parseLoopBody() {
        loopDepth++;
        Map<String, Object> body = parseStatement(false);
        loopDepth--;
        return body;
    }

    private Map<String, Object> parseWhile() {
        Map<String, Object> st = node('WhileStatement', advance().startPos);
        st.put('test', parseParenExpression());
        st.put('body', parseLoopBody());
        return finish(st);
    }

    /** switch. The case clauses share one block scope, as in ECMAScript. */
    private Map<String, Object> parseSwitch() {
        Map<String, Object> st = node('SwitchStatement', advance().startPos);
        st.put('discriminant', parseParenExpression());
        expectP('{');
        pushScope();
        switchDepth++;
        List<Object> cases = new List<Object>();
        Boolean seenDefault = false;
        while (!isP('}')) {
            if (cur().kind == FjsLexer.EOF) {
                throw fail('Expected "}"');
            }
            Map<String, Object> c = node('SwitchCase', cur().startPos);
            if (isName('case')) {
                advance();
                c.put('test', parseExpr());
            } else if (isName('default')) {
                if (seenDefault) {
                    throw fail('A switch can have only one default clause');
                }
                seenDefault = true;
                advance();
                c.put('test', null);
            } else {
                throw fail('Expected "case" or "default"');
            }
            expectP(':');
            List<Object> consequent = new List<Object>();
            while (!isP('}') && !isName('case') && !isName('default') && cur().kind != FjsLexer.EOF) {
                consequent.add(parseStatement(true));
            }
            c.put('consequent', consequent);
            cases.add(finish(c));
        }
        switchDepth--;
        popScope();
        expectP('}');
        st.put('cases', cases);
        return finish(st);
    }

    private Map<String, Object> parseDoWhile() {
        Map<String, Object> st = node('DoWhileStatement', advance().startPos);
        st.put('body', parseLoopBody());
        if (!isName('while')) {
            throw fail('Expected "while"');
        }
        advance();
        st.put('test', parseParenExpression());
        // As in ECMAScript, the semicolon after do...while can be omitted even on the same line
        if (isP(';')) {
            advance();
        }
        return finish(st);
    }

    private Map<String, Object> parseFor() {
        Integer startPos = advance().startPos;
        if (isName('await')) {
            throw fail('for await is not supported');
        }
        expectP('(');
        nest++;
        pushScope();
        Map<String, Object> result;
        if (isName('let') || isName('const')) {
            FjsLexer.Token kw = advance();
            Map<String, Object> decl = node('VariableDeclaration', kw.startPos);
            decl.put('kind', kw.text);
            Map<String, Object> d = node('VariableDeclarator', cur().startPos);
            Map<String, Object> binding = parseDeclaredTarget();
            d.put('id', binding);
            if (isName('of')) {
                advance();
                d.put('init', null);
                decl.put('declarations', new List<Object>{ finish(d) });
                finish(decl);
                decl.put('end', d.get('end'));
                result = finishForOf(startPos, decl);
            } else if (isName('in')) {
                throw fail('for...in is not supported (use Object.keys or the like)');
            } else {
                if (!typeOf(binding).equals('Identifier')) {
                    throw fail('Destructuring in a for (;;) declaration is not supported');
                }
                List<Object> ds = new List<Object>();
                parseDeclaratorInit(d, kw.text);
                ds.add(finish(d));
                while (isP(',')) {
                    advance();
                    Map<String, Object> d2 = node('VariableDeclarator', cur().startPos);
                    Map<String, Object> id2 = parseBindingIdentifier();
                    declare((String) id2.get('name'), startOf(id2));
                    d2.put('id', id2);
                    parseDeclaratorInit(d2, kw.text);
                    ds.add(finish(d2));
                }
                decl.put('declarations', ds);
                result = finishForClassic(startPos, finish(decl));
            }
        } else if (isP(';')) {
            result = finishForClassic(startPos, null);
        } else {
            Integer initStart = cur().startPos;
            Map<String, Object> init = parseExpr();
            if (isName('of')) {
                advance();
                checkAssignTarget(init, initStart);
                result = finishForOf(startPos, init);
            } else if (isP(')') && typeOf(init).equals('BinaryExpression') && 'in'.equals(init.get('operator'))) {
                throw failAt('for...in is not supported (use Object.keys or the like)', initStart);
            } else {
                result = finishForClassic(startPos, init);
            }
        }
        popScope();
        return result;
    }

    // ---- Destructuring patterns ----

    /** Reads a binding target (a name or a pattern) and declares its names in the current scope. */
    private Map<String, Object> parseDeclaredTarget() {
        List<Map<String, Object>> names = new List<Map<String, Object>>();
        Map<String, Object> target = parseBindingTarget(names);
        for (Map<String, Object> id : names) {
            declare((String) id.get('name'), startOf(id));
        }
        return target;
    }

    /** A name, an array pattern or an object pattern. The names it binds are added to names. */
    private Map<String, Object> parseBindingTarget(List<Map<String, Object>> names) {
        enter();
        Map<String, Object> result;
        if (isP('[')) {
            result = parseArrayPattern(names);
        } else if (isP('{')) {
            result = parseObjectPattern(names);
        } else {
            result = parseBindingIdentifier();
            names.add(result);
        }
        leave();
        return result;
    }

    /** A binding target with an optional default value (target = value). */
    private Map<String, Object> parseBindingElement(List<Map<String, Object>> names) {
        Map<String, Object> target = parseBindingTarget(names);
        if (!isP('=')) {
            return target;
        }
        advance();
        Map<String, Object> a = node('AssignmentPattern', startOf(target));
        a.put('left', target);
        a.put('right', parseAssignment());
        return finish(a);
    }

    private Map<String, Object> parseRestElement(List<Map<String, Object>> names, Boolean nameOnly) {
        Map<String, Object> r = node('RestElement', advance().startPos);
        if (nameOnly) {
            Map<String, Object> id = parseBindingIdentifier();
            names.add(id);
            r.put('argument', id);
        } else {
            r.put('argument', parseBindingTarget(names));
        }
        return finish(r);
    }

    private Map<String, Object> parseArrayPattern(List<Map<String, Object>> names) {
        Map<String, Object> pat = node('ArrayPattern', cur().startPos);
        expectP('[');
        nest++;
        List<Object> elements = new List<Object>();
        while (!isP(']')) {
            if (isP(',')) {
                // A hole skips one element
                advance();
                elements.add(null);
                continue;
            }
            if (isP('...')) {
                elements.add(parseRestElement(names, false));
                if (!isP(']')) {
                    throw fail('A rest element must be last');
                }
                break;
            }
            elements.add(parseBindingElement(names));
            if (isP(',')) {
                advance();
            } else {
                break;
            }
        }
        nest--;
        expectP(']');
        pat.put('elements', elements);
        return finish(pat);
    }

    private Map<String, Object> parseObjectPattern(List<Map<String, Object>> names) {
        Map<String, Object> pat = node('ObjectPattern', cur().startPos);
        expectP('{');
        nest++;
        List<Object> props = new List<Object>();
        while (!isP('}')) {
            if (isP('...')) {
                props.add(parseRestElement(names, true));
                if (!isP('}')) {
                    throw fail('A rest element must be last');
                }
                break;
            }
            FjsLexer.Token kt = cur();
            Map<String, Object> prop = node('Property', kt.startPos);
            Boolean computed = false;
            Map<String, Object> key;
            if (kt.kind == FjsLexer.NAME) {
                key = node('Identifier', kt.startPos);
                key.put('name', kt.text);
                advance();
                finish(key);
            } else if (kt.kind == FjsLexer.STR) {
                key = node('Literal', kt.startPos);
                key.put('value', kt.text);
                advance();
                finish(key);
            } else if (kt.kind == FjsLexer.NUM) {
                key = node('Literal', kt.startPos);
                key.put('value', kt.num);
                key.put('raw', kt.text);
                advance();
                finish(key);
            } else if (isP('[')) {
                advance();
                key = parseAssignment();
                expectP(']');
                computed = true;
            } else {
                throw fail('Expected a property name');
            }
            Boolean shorthand = false;
            Map<String, Object> value;
            if (isP(':')) {
                advance();
                value = parseBindingElement(names);
            } else if (kt.kind == FjsLexer.NAME && !computed) {
                // { name } and { name = default }
                Integer saved = p;
                p = p - 1;
                Map<String, Object> id = parseBindingIdentifier();
                p = saved;
                names.add(id);
                shorthand = true;
                value = id;
                if (isP('=')) {
                    advance();
                    Map<String, Object> a = node('AssignmentPattern', kt.startPos);
                    a.put('left', id);
                    a.put('right', parseAssignment());
                    value = finish(a);
                }
            } else {
                throw fail('Expected ":"');
            }
            prop.put('method', false);
            prop.put('shorthand', shorthand);
            prop.put('computed', computed);
            prop.put('key', key);
            prop.put('value', value);
            prop.put('kind', 'init');
            props.add(finish(prop));
            if (isP(',')) {
                advance();
            } else {
                break;
            }
        }
        nest--;
        expectP('}');
        pat.put('properties', props);
        return finish(pat);
    }

    /** Adds the names bound by a parameter or a pattern to names. */
    private static void collectNames(Map<String, Object> target, List<Map<String, Object>> names) {
        String t = (String) target.get('type');
        if (t.equals('Identifier')) {
            names.add(target);
        } else if (t.equals('AssignmentPattern')) {
            collectNames((Map<String, Object>) target.get('left'), names);
        } else if (t.equals('RestElement')) {
            collectNames((Map<String, Object>) target.get('argument'), names);
        } else if (t.equals('ArrayPattern')) {
            for (Object o : (List<Object>) target.get('elements')) {
                if (o != null) {
                    collectNames((Map<String, Object>) o, names);
                }
            }
        } else if (t.equals('ObjectPattern')) {
            for (Object o : (List<Object>) target.get('properties')) {
                Map<String, Object> prop = (Map<String, Object>) o;
                collectNames((Map<String, Object>) ('RestElement'.equals(prop.get('type')) ? prop : prop.get('value')), names);
            }
        }
    }

    private Map<String, Object> finishForOf(Integer startPos, Map<String, Object> left) {
        Map<String, Object> st = node('ForOfStatement', startPos);
        st.put('await', false);
        st.put('left', left);
        st.put('right', parseAssignment());
        nest--;
        expectP(')');
        st.put('body', parseLoopBody());
        return finish(st);
    }

    private Map<String, Object> finishForClassic(Integer startPos, Map<String, Object> init) {
        Map<String, Object> st = node('ForStatement', startPos);
        st.put('init', init);
        expectP(';');
        st.put('test', isP(';') ? null : parseExpr());
        expectP(';');
        st.put('update', isP(')') ? null : parseExpr());
        nest--;
        expectP(')');
        st.put('body', parseLoopBody());
        return finish(st);
    }

    private Map<String, Object> parseReturn() {
        Map<String, Object> st = node('ReturnStatement', advance().startPos);
        if (isP(';') || isP('}') || cur().kind == FjsLexer.EOF || cur().nlBefore) {
            st.put('argument', null);
        } else {
            st.put('argument', parseExpr());
        }
        consumeSemicolon();
        return finish(st);
    }

    private Map<String, Object> parseBreakContinue(String w) {
        FjsLexer.Token kw = advance();
        Map<String, Object> st = node(w.equals('break') ? 'BreakStatement' : 'ContinueStatement', kw.startPos);
        if (cur().kind == FjsLexer.NAME && !cur().nlBefore) {
            throw fail('Labeled ' + w + ' is not supported');
        }
        if (loopDepth == 0 && (w.equals('continue') || switchDepth == 0)) {
            throw failAt(w.equals('break') ? 'break can only be used inside a loop or a switch' : 'continue can only be used inside a loop', kw.startPos);
        }
        st.put('label', null);
        consumeSemicolon();
        return finish(st);
    }

    private Map<String, Object> parseThrow() {
        FjsLexer.Token kw = advance();
        Map<String, Object> st = node('ThrowStatement', kw.startPos);
        if (cur().nlBefore || cur().kind == FjsLexer.EOF) {
            throw fail('A line break is not allowed right after throw');
        }
        st.put('argument', parseExpr());
        consumeSemicolon();
        return finish(st);
    }

    private Map<String, Object> parseTry() {
        Map<String, Object> st = node('TryStatement', advance().startPos);
        st.put('block', parseBlock());
        Map<String, Object> handler = null;
        if (isName('catch')) {
            handler = node('CatchClause', advance().startPos);
            pushScope();
            if (isP('(')) {
                advance();
                handler.put('param', parseDeclaredTarget());
                expectP(')');
            } else {
                handler.put('param', null);
            }
            handler.put('body', parseBlockInScope());
            popScope();
            finish(handler);
        }
        st.put('handler', handler);
        Map<String, Object> finalizer = null;
        if (isName('finally')) {
            advance();
            finalizer = parseBlock();
        }
        st.put('finalizer', finalizer);
        if (handler == null && finalizer == null) {
            throw fail('try needs catch or finally');
        }
        return finish(st);
    }

    // ---- Expressions ----

    /** An expression without the comma operator (ForceScript does not support the comma operator). */
    private Map<String, Object> parseExpr() {
        Map<String, Object> e = parseAssignment();
        if (isP(',')) {
            throw fail('The comma operator is not supported');
        }
        return e;
    }

    private Boolean isArrowAhead() {
        // p points at (. If the matching ) is followed by => with no line break before it, this is an arrow function
        Integer level = 0;
        for (Integer i = p; i < toks.size(); i++) {
            FjsLexer.Token t = toks[i];
            if (t.kind == FjsLexer.EOF) {
                return false;
            }
            if (t.kind == FjsLexer.PUNCT) {
                if (t.text.equals('(')) {
                    level++;
                } else if (t.text.equals(')')) {
                    level--;
                    if (level == 0) {
                        FjsLexer.Token nx = i + 1 < toks.size() ? toks[i + 1] : t;
                        return nx.kind == FjsLexer.PUNCT && nx.text.equals('=>') && !nx.nlBefore;
                    }
                }
            }
        }
        return false;
    }

    private Map<String, Object> parseAssignment() {
        enter();
        FjsLexer.Token t = cur();
        Map<String, Object> result;
        if (t.kind == FjsLexer.NAME && t.text.equals('async') && !peekAt(1).nlBefore &&
            ((peekAt(1).kind == FjsLexer.NAME && isPAt(2, '=>')) || isPAt(1, '(') && arrowAheadFrom(p + 1))) {
            throw fail('async is not supported');
        }
        if (t.kind == FjsLexer.NAME && isPAt(1, '=>') && !peekAt(1).nlBefore) {
            Map<String, Object> param = parseBindingIdentifier();
            result = parseArrowRest(t.startPos, new List<Object>{ param });
        } else if (isP('(') && isArrowAhead()) {
            result = parseArrowWithParens();
        } else {
            Integer startPos = t.startPos;
            Map<String, Object> left = parseConditional();
            FjsLexer.Token op = cur();
            if (op.kind == FjsLexer.PUNCT && BITWISE_ASSIGN_OPS.contains(op.text)) {
                throw fail('Bitwise operators are not supported');
            }
            if (op.kind == FjsLexer.PUNCT && ASSIGN_OPS.contains(op.text)) {
                if (op.text.equals('=') && !isParen(left) &&
                    (typeOf(left).equals('ArrayExpression') || typeOf(left).equals('ObjectExpression'))) {
                    throw failAt('Destructuring assignment is not supported', startPos);
                }
                checkAssignTarget(left, startPos);
                advance();
                Map<String, Object> a = node('AssignmentExpression', startOf(left));
                a.put('operator', op.text);
                a.put('left', left);
                a.put('right', parseAssignment());
                result = finish(a);
            } else {
                result = left;
            }
        }
        leave();
        return result;
    }

    private Boolean arrowAheadFrom(Integer index) {
        Integer saved = p;
        p = index;
        Boolean r = isArrowAhead();
        p = saved;
        return r;
    }

    private void checkAssignTarget(Map<String, Object> target, Integer offset) {
        String k = typeOf(target);
        if (k.equals('Identifier')) {
            String name = (String) target.get('name');
            if (name.equals('eval') || name.equals('arguments')) {
                throw failAt('Cannot assign to "' + name + '"', offset);
            }
            return;
        }
        if (k.equals('MemberExpression')) {
            return;
        }
        if (k.equals('ChainExpression')) {
            throw failAt('Cannot assign to an optional chain (?.)', offset);
        }
        throw failAt('Invalid assignment target', offset);
    }

    private Map<String, Object> parseArrowWithParens() {
        Integer startPos = cur().startPos;
        List<Object> params = parseParamList();
        return parseArrowRest(startPos, params);
    }

    /** ( params ): names, patterns, default values and a rest parameter. */
    private List<Object> parseParamList() {
        expectP('(');
        List<Object> params = new List<Object>();
        Set<String> seen = new Set<String>();
        nest++;
        while (!isP(')')) {
            List<Map<String, Object>> names = new List<Map<String, Object>>();
            if (isP('...')) {
                params.add(parseRestElement(names, false));
                if (!isP(')')) {
                    throw fail('A rest parameter must be last');
                }
            } else {
                params.add(parseBindingElement(names));
            }
            for (Map<String, Object> id : names) {
                String name = (String) id.get('name');
                if (seen.contains(name)) {
                    throw failAt('Duplicate parameter "' + name + '"', startOf(id));
                }
                seen.add(name);
            }
            if (isP(',')) {
                advance();
            } else {
                break;
            }
        }
        nest--;
        expectP(')');
        return params;
    }

    /**
     * function name(params) { body } as a declaration or an expression. A function has the same meaning as an arrow
     * function: there is no this, no arguments, and it cannot be called with new. A declaration is hoisted to the
     * start of its block.
     */
    private Map<String, Object> parseFunction(Boolean isDeclaration) {
        Integer startPos = advance().startPos;
        if (isP('*')) {
            throw fail('Generators are not supported');
        }
        Map<String, Object> fn = node(isDeclaration ? 'FunctionDeclaration' : 'FunctionExpression', startPos);
        Map<String, Object> id = null;
        if (isDeclaration || cur().kind == FjsLexer.NAME) {
            id = parseBindingIdentifier();
            if (isDeclaration) {
                declare((String) id.get('name'), startOf(id));
            }
        }
        fn.put('id', id);
        return parseFunctionRest(fn);
    }

    /** The parameters and the body of a function or a method. */
    private Map<String, Object> parseFunctionRest(Map<String, Object> fn) {
        fn.put('expression', false);
        fn.put('generator', false);
        fn.put('async', false);
        List<Object> params = parseParamList();
        fn.put('params', params);
        if (!isP('{')) {
            throw fail('Expected "{"');
        }
        pushScope();
        List<Map<String, Object>> names = new List<Map<String, Object>>();
        for (Object o : params) {
            collectNames((Map<String, Object>) o, names);
        }
        for (Map<String, Object> pid : names) {
            declare((String) pid.get('name'), startOf(pid));
        }
        Integer savedLoop = loopDepth;
        Integer savedSwitch = switchDepth;
        Integer savedNest = nest;
        loopDepth = 0;
        switchDepth = 0;
        fn.put('body', parseBlockInScope());
        loopDepth = savedLoop;
        switchDepth = savedSwitch;
        nest = savedNest;
        popScope();
        return finish(fn);
    }

    private Map<String, Object> parseArrowRest(Integer startPos, List<Object> params) {
        expectP('=>');
        Map<String, Object> fn = node('ArrowFunctionExpression', startPos);
        fn.put('id', null);
        fn.put('generator', false);
        fn.put('async', false);
        fn.put('params', params);
        pushScope();
        List<Map<String, Object>> names = new List<Map<String, Object>>();
        for (Object o : params) {
            collectNames((Map<String, Object>) o, names);
        }
        for (Map<String, Object> id : names) {
            declare((String) id.get('name'), startOf(id));
        }
        Integer savedLoop = loopDepth;
        Integer savedSwitch = switchDepth;
        Integer savedNest = nest;
        loopDepth = 0;
        switchDepth = 0;
        if (isP('{')) {
            fn.put('expression', false);
            fn.put('body', parseBlockInScope());
        } else {
            fn.put('expression', true);
            fn.put('body', parseAssignment());
        }
        loopDepth = savedLoop;
        switchDepth = savedSwitch;
        nest = savedNest;
        popScope();
        return finish(fn);
    }

    private Map<String, Object> parseConditional() {
        Map<String, Object> test = parseBinary(0);
        if (!isP('?')) {
            return test;
        }
        advance();
        Map<String, Object> c = node('ConditionalExpression', startOf(test));
        c.put('test', test);
        nest++;
        c.put('consequent', parseAssignment());
        nest--;
        expectP(':');
        c.put('alternate', parseAssignment());
        return finish(c);
    }

    private String binaryOperator() {
        FjsLexer.Token t = cur();
        if (t.kind == FjsLexer.PUNCT) {
            if (BITWISE_OPS.contains(t.text)) {
                throw fail('Bitwise operators are not supported');
            }
            return BIN_PREC.containsKey(t.text) ? t.text : null;
        }
        if (t.kind == FjsLexer.NAME && (t.text.equals('in') || t.text.equals('instanceof'))) {
            return t.text;
        }
        return null;
    }

    private static Boolean isLogical(Map<String, Object> nd, Set<String> ops) {
        return typeOf(nd).equals('LogicalExpression') && !isParen(nd) && ops.contains((String) nd.get('operator'));
    }

    private Map<String, Object> parseBinary(Integer minPrec) {
        Map<String, Object> left = parseUnary();
        while (true) {
            String op = binaryOperator();
            if (op == null) {
                break;
            }
            Integer prec = BIN_PREC.get(op);
            if (prec <= minPrec) {
                break;
            }
            Integer opPos = cur().startPos;
            if (op.equals('**') && typeOf(left).equals('UnaryExpression') && !isParen(left)) {
                throw failAt('** cannot directly follow a unary operator (use parentheses)', opPos);
            }
            if (op.equals('??') && isLogical(left, new Set<String>{ '||', '&&' })) {
                throw failAt('Wrap in parentheses when mixing ?? with || or &&', opPos);
            }
            if ((op.equals('||') || op.equals('&&')) && isLogical(left, new Set<String>{ '??' })) {
                throw failAt('Wrap in parentheses when mixing ?? with || or &&', opPos);
            }
            advance();
            enter();
            Map<String, Object> right = parseBinary(op.equals('**') ? prec - 1 : prec);
            leave();
            if (op.equals('??') && isLogical(right, new Set<String>{ '||', '&&' })) {
                throw failAt('Wrap in parentheses when mixing ?? with || or &&', opPos);
            }
            Boolean logical = op.equals('||') || op.equals('&&') || op.equals('??');
            Map<String, Object> b = node(logical ? 'LogicalExpression' : 'BinaryExpression', startOf(left));
            b.put('left', left);
            b.put('operator', op);
            b.put('right', right);
            left = finish(b);
        }
        return left;
    }

    private Map<String, Object> parseUnary() {
        FjsLexer.Token t = cur();
        if (t.kind == FjsLexer.PUNCT) {
            if (t.text.equals('!') || t.text.equals('-') || t.text.equals('+')) {
                return parseUnaryOperator(t);
            }
            if (t.text.equals('~')) {
                throw fail('Bitwise operators are not supported');
            }
            if (t.text.equals('++') || t.text.equals('--')) {
                advance();
                enter();
                Integer argStart = cur().startPos;
                Map<String, Object> arg = parseUnary();
                leave();
                checkAssignTarget(arg, argStart);
                Map<String, Object> u = node('UpdateExpression', t.startPos);
                u.put('operator', t.text);
                u.put('prefix', true);
                u.put('argument', arg);
                return finish(u);
            }
        } else if (t.kind == FjsLexer.NAME) {
            if (t.text.equals('typeof')) {
                return parseUnaryOperator(t);
            }
            if (t.text.equals('delete')) {
                Map<String, Object> d = parseUnaryOperator(t);
                Map<String, Object> target = (Map<String, Object>) d.get('argument');
                String k = typeOf(target);
                if (k.equals('Identifier')) {
                    throw failAt('A variable cannot be deleted (delete works on a property: obj.key or obj[key])', t.startPos);
                }
                if (k.equals('ChainExpression')) {
                    throw failAt('delete of an optional chain (?.) is not supported', t.startPos);
                }
                if (!k.equals('MemberExpression')) {
                    throw failAt('delete works only on a property (obj.key or obj[key])', t.startPos);
                }
                return d;
            }
            if (t.text.equals('void')) {
                throw fail('void is not supported');
            }
            if (t.text.equals('await')) {
                throw fail('await is not supported');
            }
        }
        return parsePostfix();
    }

    private Map<String, Object> parseUnaryOperator(FjsLexer.Token t) {
        advance();
        enter();
        Map<String, Object> arg = parseUnary();
        leave();
        Map<String, Object> u = node('UnaryExpression', t.startPos);
        u.put('operator', t.text);
        u.put('prefix', true);
        u.put('argument', arg);
        return finish(u);
    }

    private Map<String, Object> parsePostfix() {
        Integer startPos = cur().startPos;
        Map<String, Object> e = parseLeftHandSide();
        if ((isP('++') || isP('--')) && !cur().nlBefore) {
            checkAssignTarget(e, startPos);
            FjsLexer.Token op = advance();
            Map<String, Object> u = node('UpdateExpression', startOf(e));
            u.put('operator', op.text);
            u.put('prefix', false);
            u.put('argument', e);
            return finish(u);
        }
        return e;
    }

    private Map<String, Object> parseLeftHandSide() {
        Integer startPos = cur().startPos;
        Map<String, Object> e = isName('new') ? parseNew() : parsePrimary();
        return parseChain(e, startPos, true);
    }

    private Map<String, Object> parseNew() {
        Integer startPos = advance().startPos;
        if (isP('.')) {
            throw fail('new.target is not supported');
        }
        Integer calleeStart = cur().startPos;
        Map<String, Object> callee = isName('new') ? parseNew() : parsePrimary();
        callee = parseChain(callee, calleeStart, false);
        if (typeOf(callee).equals('ChainExpression')) {
            throw failAt('An optional chain (?.) cannot follow new', calleeStart);
        }
        Map<String, Object> nw = node('NewExpression', startPos);
        nw.put('callee', callee);
        nw.put('arguments', isP('(') ? parseArguments() : new List<Object>());
        return finish(nw);
    }

    private Map<String, Object> parseChain(Map<String, Object> e, Integer startPos, Boolean allowCall) {
        Boolean chained = false;
        while (true) {
            FjsLexer.Token t = cur();
            if (t.kind == FjsLexer.TEMPLATE && t.head) {
                if (t.nlBefore && nest == 0) {
                    throw fail('When a line after a line break starts with a template literal, put a semicolon at the end of the previous line');
                }
                throw fail('Tagged template literals are not supported');
            }
            if (t.kind != FjsLexer.PUNCT) {
                break;
            }
            if (t.text.equals('.')) {
                advance();
                e = member(e, startPos, parsePropertyName(), false, false);
            } else if (t.text.equals('?.')) {
                if (!allowCall) {
                    throw fail('An optional chain (?.) cannot follow new');
                }
                advance();
                chained = true;
                if (isP('(')) {
                    e = call(e, startPos, parseArguments(), true);
                } else if (isP('[')) {
                    advance();
                    nest++;
                    Map<String, Object> prop = parseExpr();
                    nest--;
                    expectP(']');
                    e = member(e, startPos, prop, true, true);
                } else if (cur().kind == FjsLexer.TEMPLATE) {
                    throw fail('Tagged template literals are not supported');
                } else {
                    e = member(e, startPos, parsePropertyName(), false, true);
                }
            } else if (t.text.equals('[')) {
                if (t.nlBefore && nest == 0) {
                    throw fail('When a line after a line break starts with [, put a semicolon at the end of the previous line');
                }
                advance();
                nest++;
                Map<String, Object> prop = parseExpr();
                nest--;
                expectP(']');
                e = member(e, startPos, prop, true, false);
            } else if (t.text.equals('(')) {
                if (!allowCall) {
                    break;
                }
                if (t.nlBefore && nest == 0) {
                    throw fail('When a line after a line break starts with (, put a semicolon at the end of the previous line');
                }
                e = call(e, startPos, parseArguments(), false);
            } else {
                break;
            }
        }
        if (chained) {
            Map<String, Object> ch = node('ChainExpression', startPos);
            ch.put('expression', e);
            e = finish(ch);
        }
        return e;
    }

    private Map<String, Object> member(Map<String, Object> obj, Integer startPos, Map<String, Object> prop, Boolean computed, Boolean optional) {
        Map<String, Object> m = node('MemberExpression', startPos);
        m.put('object', obj);
        m.put('property', prop);
        m.put('computed', computed);
        m.put('optional', optional);
        return finish(m);
    }

    private Map<String, Object> call(Map<String, Object> callee, Integer startPos, List<Object> args, Boolean optional) {
        Map<String, Object> c = node('CallExpression', startPos);
        c.put('callee', callee);
        c.put('arguments', args);
        c.put('optional', optional);
        return finish(c);
    }

    /** A name after a dot (reserved words are allowed). */
    private Map<String, Object> parsePropertyName() {
        FjsLexer.Token t = cur();
        if (t.kind == FjsLexer.PUNCT && t.text.equals('#')) {
            throw fail('Private names (#) are not supported');
        }
        if (t.kind != FjsLexer.NAME) {
            throw fail('Expected a property name');
        }
        Map<String, Object> id = node('Identifier', t.startPos);
        id.put('name', t.text);
        advance();
        return finish(id);
    }

    private List<Object> parseArguments() {
        expectP('(');
        nest++;
        List<Object> args = new List<Object>();
        while (!isP(')')) {
            args.add(parseElement());
            if (isP(',')) {
                advance();
            } else {
                break;
            }
        }
        nest--;
        expectP(')');
        return args;
    }

    /** Array elements and call arguments (including spread). */
    private Map<String, Object> parseElement() {
        if (isP('...')) {
            Map<String, Object> s = node('SpreadElement', advance().startPos);
            s.put('argument', parseAssignment());
            return finish(s);
        }
        return parseAssignment();
    }

    private Map<String, Object> parsePrimary() {
        FjsLexer.Token t = cur();
        if (t.kind == FjsLexer.NAME) {
            String w = t.text;
            if (w.equals('true') || w.equals('false') || w.equals('null')) {
                Map<String, Object> lit = node('Literal', t.startPos);
                lit.put('value', w.equals('null') ? null : (Object) w.equals('true'));
                lit.put('raw', w);
                advance();
                return finish(lit);
            }
            if (w.equals('this')) {
                throw fail('this is not supported');
            }
            if (w.equals('function')) {
                return parseFunction(false);
            }
            if (w.equals('class')) {
                throw fail('class is not supported');
            }
            if (w.equals('super') || w.equals('import')) {
                throw fail(w + ' is not supported');
            }
            if (RESERVED.contains(w)) {
                throw fail('"' + w + '" is a reserved word and is not allowed here');
            }
            Map<String, Object> id = node('Identifier', t.startPos);
            id.put('name', w);
            advance();
            return finish(id);
        }
        if (t.kind == FjsLexer.NUM) {
            Map<String, Object> lit = node('Literal', t.startPos);
            lit.put('value', t.num);
            lit.put('raw', t.text);
            advance();
            return finish(lit);
        }
        if (t.kind == FjsLexer.STR) {
            Map<String, Object> lit = node('Literal', t.startPos);
            lit.put('value', t.text);
            advance();
            return finish(lit);
        }
        if (t.kind == FjsLexer.REGEX) {
            // The pattern is checked here, so that an unsupported pattern is a syntax error with a position
            try {
                FjsRegex.compile(t.text, t.flags);
            } catch (FjsRegex.RegexException e) {
                throw failAt(e.getMessage(), t.startPos);
            }
            Map<String, Object> lit = node('Literal', t.startPos);
            lit.put('value', new Map<String, Object>());
            lit.put('regex', new Map<String, Object>{ 'pattern' => t.text, 'flags' => t.flags });
            advance();
            return finish(lit);
        }
        if (t.kind == FjsLexer.TEMPLATE) {
            if (!t.head) {
                throw fail('Unexpected }');
            }
            return parseTemplate();
        }
        if (t.kind == FjsLexer.PUNCT) {
            String s = t.text;
            if (s.equals('(')) {
                advance();
                nest++;
                Map<String, Object> e = parseExpr();
                nest--;
                expectP(')');
                e.put('__paren', true);
                return e;
            }
            if (s.equals('[')) {
                return parseArray();
            }
            if (s.equals('{')) {
                return parseObject();
            }
            if (s.equals('/') || s.equals('/=')) {
                throw fail('Regular expression literals are not supported');
            }
            if (s.equals('#')) {
                throw fail('Private names (#) are not supported');
            }
            if (s.equals('@')) {
                throw fail('Decorators are not supported');
            }
        }
        if (t.kind == FjsLexer.EOF) {
            throw fail('Expected an expression');
        }
        throw fail('Unexpected "' + t.text + '"');
    }

    private Map<String, Object> parseTemplate() {
        Map<String, Object> tl = node('TemplateLiteral', cur().startPos);
        List<Object> quasis = new List<Object>();
        List<Object> exprs = new List<Object>();
        FjsLexer.Token q = advance();
        quasis.add(templateElement(q));
        while (!q.tail) {
            nest++;
            exprs.add(parseExpr());
            nest--;
            FjsLexer.Token nx = cur();
            if (nx.kind != FjsLexer.TEMPLATE || nx.head) {
                throw fail('Unterminated ${ } in a template literal');
            }
            q = advance();
            quasis.add(templateElement(q));
        }
        tl.put('expressions', exprs);
        tl.put('quasis', quasis);
        return finish(tl);
    }

    private Map<String, Object> templateElement(FjsLexer.Token q) {
        Map<String, Object> el = node('TemplateElement', q.startPos);
        el.put('value', new Map<String, Object>{ 'raw' => q.raw, 'cooked' => q.text });
        el.put('tail', q.tail);
        el.put('end', q.endPos);
        return el;
    }

    private Map<String, Object> parseArray() {
        Map<String, Object> a = node('ArrayExpression', advance().startPos);
        nest++;
        List<Object> elements = new List<Object>();
        while (!isP(']')) {
            if (isP(',')) {
                throw fail('Holes in arrays are not supported');
            }
            elements.add(parseElement());
            if (isP(',')) {
                advance();
            } else {
                break;
            }
        }
        nest--;
        expectP(']');
        a.put('elements', elements);
        return finish(a);
    }

    private Map<String, Object> parseObject() {
        Map<String, Object> o = node('ObjectExpression', advance().startPos);
        nest++;
        List<Object> props = new List<Object>();
        while (!isP('}')) {
            props.add(parseProperty());
            if (isP(',')) {
                advance();
            } else {
                break;
            }
        }
        nest--;
        expectP('}');
        o.put('properties', props);
        return finish(o);
    }

    private Map<String, Object> parseProperty() {
        FjsLexer.Token kt = cur();
        if (isP('...')) {
            Map<String, Object> s = node('SpreadElement', advance().startPos);
            s.put('argument', parseAssignment());
            return finish(s);
        }
        if (isP('*')) {
            throw fail('Generators are not supported');
        }
        Map<String, Object> prop = node('Property', kt.startPos);
        Boolean computed = false;
        Map<String, Object> key;
        if (kt.kind == FjsLexer.NAME) {
            if ((kt.text.equals('get') || kt.text.equals('set') || kt.text.equals('async')) &&
                !isPAt(1, ':') && !isPAt(1, ',') && !isPAt(1, '}') && !isPAt(1, '(') && !isPAt(1, '=')) {
                throw fail('Getters, setters and async methods are not supported');
            }
            key = node('Identifier', kt.startPos);
            key.put('name', kt.text);
            advance();
            finish(key);
        } else if (kt.kind == FjsLexer.STR) {
            key = node('Literal', kt.startPos);
            key.put('value', kt.text);
            advance();
            finish(key);
        } else if (kt.kind == FjsLexer.NUM) {
            key = node('Literal', kt.startPos);
            key.put('value', kt.num);
            key.put('raw', kt.text);
            advance();
            finish(key);
        } else if (isP('[')) {
            advance();
            nest++;
            key = parseAssignment();
            nest--;
            expectP(']');
            computed = true;
        } else {
            throw fail('Expected a property name');
        }
        Boolean shorthand = false;
        Map<String, Object> value;
        if (isP(':')) {
            advance();
            value = parseAssignment();
        } else if (isP('(')) {
            // { name(params) { body } }: a function, as in name: function (params) { body }
            Map<String, Object> m = node('FunctionExpression', cur().startPos);
            m.put('id', null);
            value = parseFunctionRest(m);
            prop.put('method', true);
            prop.put('shorthand', false);
            prop.put('computed', computed);
            prop.put('key', key);
            prop.put('value', value);
            prop.put('kind', 'init');
            return finish(prop);
        } else if (kt.kind == FjsLexer.NAME && !computed && (isP(',') || isP('}'))) {
            if (RESERVED.contains(kt.text)) {
                throw failAt('"' + kt.text + '" is a reserved word and cannot be used as a shorthand property', kt.startPos);
            }
            shorthand = true;
            value = node('Identifier', kt.startPos);
            value.put('name', kt.text);
            value.put('end', kt.endPos);
        } else {
            throw fail('Expected ":"');
        }
        prop.put('method', false);
        prop.put('shorthand', shorthand);
        prop.put('computed', computed);
        prop.put('key', key);
        prop.put('value', value);
        prop.put('kind', 'init');
        return finish(prop);
    }
}
