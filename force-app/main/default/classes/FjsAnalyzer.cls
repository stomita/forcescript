/**
 * Resolves scopes in a syntax tree.
 * - For each name reference, decides which declaration (Binding) it refers to. Names not found are builtins or
 *   names supplied by the host.
 * - Finds variables referenced from inner lambdas (captured variables). Captured variables live in environments;
 *   the others live in frame slots.
 * - Makes reassigning a const, and assigning to an undeclared name, compile errors.
 * The results are written to the syntax tree nodes as '__scope', '__binding' and '__fn'.
 */
public with sharing class FjsAnalyzer {
    public class FnInfo {
        public FnInfo parent;
        public Integer slots = 0;
        public List<Binding> params = new List<Binding>();
        public String name;
        public Boolean paramsAssigned = false;
    }

    public class Scope {
        public Scope parent;
        public FnInfo fn;
        public Map<String, Binding> names = new Map<String, Binding>();
        public List<Binding> ordered = new List<Binding>();
        public Integer envSize = 0;
        public Boolean isFunction = false;
        public Boolean hasEnv() {
            return envSize > 0;
        }
    }

    public class Binding {
        public String name;
        // 'let', 'const', 'param', 'catch'
        public String kind;
        public Scope scope;
        public Boolean captured = false;
        public Integer slot = -1;
        public Integer envIndex = -1;
        // The source position where the declaration (initialization) ends. A read after this point from the same function cannot see the uninitialized state
        public Integer declEnd = 2147483647;
        public Boolean needsTdz() {
            return kind.equals('let') || kind.equals('const');
        }
    }

    private String source;
    private List<Scope> allScopes = new List<Scope>();
    private Scope current;
    // The list of names supplied by the host (names that are neither builtins nor declared in the script)
    public Set<String> freeNames = new Set<String>();

    private FjsAnalyzer(String source) {
        this.source = source;
    }

    /** Analyzes a syntax tree and returns the list of names supplied by the host. */
    public static Set<String> analyze(Map<String, Object> root, String source) {
        FjsAnalyzer a = new FjsAnalyzer(source);
        a.visitFunctionRoot(root);
        a.assignStorage();
        return a.freeNames;
    }

    private FjsException compileError(String message, Map<String, Object> nd) {
        Integer offset = (Integer) nd.get('start');
        Integer line = 1;
        Integer col = 1;
        for (Integer i = 0; i < offset && i < source.length(); i++) {
            if (source.charAt(i) == 10) {
                line++;
                col = 1;
            } else {
                col++;
            }
        }
        FjsException e = FjsException.syntaxError(message, line, col);
        return e;
    }

    // ---- Scopes ----

    private Scope pushScope(Map<String, Object> owner, Boolean isFunction, FnInfo fn) {
        Scope s = new Scope();
        s.parent = current;
        s.fn = fn;
        s.isFunction = isFunction;
        current = s;
        allScopes.add(s);
        owner.put('__scope', s);
        return s;
    }

    private void popScope() {
        current = current.parent;
    }

    private Binding declare(Map<String, Object> id, String kind) {
        String name = (String) id.get('name');
        Binding b = new Binding();
        b.name = name;
        b.kind = kind;
        b.scope = current;
        current.names.put(name, b);
        current.ordered.add(b);
        id.put('__binding', b);
        return b;
    }

    private Binding resolve(String name) {
        Scope s = current;
        while (s != null) {
            Binding b = s.names.get(name);
            if (b != null) {
                if (b.scope.fn !== current.fn) {
                    b.captured = true;
                }
                return b;
            }
            s = s.parent;
        }
        return null;
    }

    /** Declares the let and const of a block at its start (so that references before the declaration point to the same variable). */
    private void hoist(List<Object> statements) {
        for (Object o : statements) {
            Map<String, Object> st = (Map<String, Object>) o;
            if ('VariableDeclaration'.equals(st.get('type'))) {
                String kind = (String) st.get('kind');
                for (Object d : (List<Object>) st.get('declarations')) {
                    Binding b = declare((Map<String, Object>) ((Map<String, Object>) d).get('id'), kind);
                    b.declEnd = (Integer) ((Map<String, Object>) d).get('end');
                }
            }
        }
    }

    // ---- Functions ----

    private void visitFunctionRoot(Map<String, Object> root) {
        FnInfo fn = new FnInfo();
        fn.name = null;
        root.put('__fn', fn);
        pushScope(root, true, fn);
        if ('Program'.equals(root.get('type'))) {
            List<Object> body = (List<Object>) root.get('body');
            hoist(body);
            visitStatements(body);
        } else {
            visitExpr((Map<String, Object>) root.get('expression'));
        }
        popScope();
    }

    private void visitArrow(Map<String, Object> nd) {
        FnInfo fn = new FnInfo();
        fn.parent = current.fn;
        fn.name = (String) nd.get('__name');
        nd.put('__fn', fn);
        pushScope(nd, true, fn);
        for (Object p : (List<Object>) nd.get('params')) {
            fn.params.add(declare((Map<String, Object>) p, 'param'));
        }
        Map<String, Object> body = (Map<String, Object>) nd.get('body');
        if (nd.get('expression') == true) {
            visitExpr(body);
        } else {
            List<Object> stmts = (List<Object>) body.get('body');
            hoist(stmts);
            visitStatements(stmts);
        }
        popScope();
    }

    // ---- Statements ----

    private void visitStatements(List<Object> statements) {
        for (Object o : statements) {
            visitStatement((Map<String, Object>) o);
        }
    }

    private void visitBlock(Map<String, Object> block) {
        pushScope(block, false, current.fn);
        List<Object> body = (List<Object>) block.get('body');
        hoist(body);
        visitStatements(body);
        popScope();
    }

    private void visitStatement(Map<String, Object> st) {
        String t = (String) st.get('type');
        if (t.equals('ExpressionStatement')) {
            visitExpr((Map<String, Object>) st.get('expression'));
        } else if (t.equals('VariableDeclaration')) {
            for (Object d : (List<Object>) st.get('declarations')) {
                Map<String, Object> decl = (Map<String, Object>) d;
                Map<String, Object> init = (Map<String, Object>) decl.get('init');
                if (init != null) {
                    nameFunction(init, (String) ((Map<String, Object>) decl.get('id')).get('name'));
                    visitExpr(init);
                }
            }
        } else if (t.equals('BlockStatement')) {
            visitBlock(st);
        } else if (t.equals('IfStatement')) {
            visitExpr((Map<String, Object>) st.get('test'));
            visitStatement((Map<String, Object>) st.get('consequent'));
            if (st.get('alternate') != null) {
                visitStatement((Map<String, Object>) st.get('alternate'));
            }
        } else if (t.equals('WhileStatement')) {
            visitExpr((Map<String, Object>) st.get('test'));
            visitStatement((Map<String, Object>) st.get('body'));
        } else if (t.equals('ForStatement')) {
            pushScope(st, false, current.fn);
            Map<String, Object> init = (Map<String, Object>) st.get('init');
            if (init != null) {
                if ('VariableDeclaration'.equals(init.get('type'))) {
                    hoist(new List<Object>{ init });
                    visitStatement(init);
                } else {
                    visitExpr(init);
                }
            }
            if (st.get('test') != null) {
                visitExpr((Map<String, Object>) st.get('test'));
            }
            if (st.get('update') != null) {
                visitExpr((Map<String, Object>) st.get('update'));
            }
            visitStatement((Map<String, Object>) st.get('body'));
            popScope();
        } else if (t.equals('ForOfStatement')) {
            Map<String, Object> left = (Map<String, Object>) st.get('left');
            // While the right side is evaluated, the loop variable name is visible in its uninitialized state
            Map<String, Object> tdzOwner = new Map<String, Object>();
            st.put('__tdzOwner', tdzOwner);
            pushScope(tdzOwner, false, current.fn);
            if ('VariableDeclaration'.equals(left.get('type'))) {
                Map<String, Object> d0 = (Map<String, Object>) ((List<Object>) left.get('declarations'))[0];
                Map<String, Object> id0 = (Map<String, Object>) d0.get('id');
                List<Object> ids = 'ArrayPattern'.equals(id0.get('type')) ? (List<Object>) id0.get('elements') : new List<Object>{ id0 };
                for (Object o : ids) {
                    declare(new Map<String, Object>{ 'name' => ((Map<String, Object>) o).get('name') }, 'let');
                }
            }
            visitExpr((Map<String, Object>) st.get('right'));
            popScope();
            pushScope(st, false, current.fn);
            if ('VariableDeclaration'.equals(left.get('type'))) {
                String kind = (String) left.get('kind');
                Map<String, Object> decl = (Map<String, Object>) ((List<Object>) left.get('declarations'))[0];
                Map<String, Object> id = (Map<String, Object>) decl.get('id');
                Integer leftEnd = (Integer) left.get('end');
                if ('ArrayPattern'.equals(id.get('type'))) {
                    for (Object el : (List<Object>) id.get('elements')) {
                        declare((Map<String, Object>) el, kind).declEnd = leftEnd;
                    }
                } else {
                    declare(id, kind).declEnd = leftEnd;
                }
            } else {
                visitAssignTarget(left);
            }
            visitStatement((Map<String, Object>) st.get('body'));
            popScope();
        } else if (t.equals('SwitchStatement')) {
            visitExpr((Map<String, Object>) st.get('discriminant'));
            // The case clauses share one block scope
            pushScope(st, false, current.fn);
            List<Object> all = new List<Object>();
            for (Object o : (List<Object>) st.get('cases')) {
                all.addAll((List<Object>) ((Map<String, Object>) o).get('consequent'));
            }
            hoist(all);
            // A jump to a later case can skip a declaration, so a position after the declaration does not prove
            // that the variable is initialized
            for (Binding b : current.ordered) {
                b.declEnd = 2147483647;
            }
            for (Object o : (List<Object>) st.get('cases')) {
                Map<String, Object> c = (Map<String, Object>) o;
                if (c.get('test') != null) {
                    visitExpr((Map<String, Object>) c.get('test'));
                }
                visitStatements((List<Object>) c.get('consequent'));
            }
            popScope();
        } else if (t.equals('ReturnStatement') || t.equals('ThrowStatement')) {
            if (st.get('argument') != null) {
                visitExpr((Map<String, Object>) st.get('argument'));
            }
        } else if (t.equals('TryStatement')) {
            visitBlock((Map<String, Object>) st.get('block'));
            Map<String, Object> handler = (Map<String, Object>) st.get('handler');
            if (handler != null) {
                pushScope(handler, false, current.fn);
                if (handler.get('param') != null) {
                    declare((Map<String, Object>) handler.get('param'), 'catch');
                }
                List<Object> body = (List<Object>) ((Map<String, Object>) handler.get('body')).get('body');
                hoist(body);
                visitStatements(body);
                popScope();
            }
            if (st.get('finalizer') != null) {
                visitBlock((Map<String, Object>) st.get('finalizer'));
            }
        }
        // EmptyStatement, BreakStatement and ContinueStatement do nothing
    }

    // ---- Expressions ----

    private void nameFunction(Map<String, Object> value, String name) {
        if (value != null && 'ArrowFunctionExpression'.equals(value.get('type')) && value.get('__name') == null) {
            value.put('__name', name);
        }
    }

    private void visitAssignTarget(Map<String, Object> target) {
        if ('Identifier'.equals(target.get('type'))) {
            String name = (String) target.get('name');
            Binding b = resolve(name);
            if (b == null) {
                throw compileError('Cannot assign to undeclared name "' + name + '" (declare it with let)', target);
            }
            if (b.kind.equals('const')) {
                throw compileError('Cannot assign to const "' + name + '"', target);
            }
            target.put('__binding', b);
            markSafe(target, b);
        } else {
            visitExpr(target);
        }
    }

    private void visitExpr(Map<String, Object> e) {
        String t = (String) e.get('type');
        if (t.equals('Identifier')) {
            String name = (String) e.get('name');
            Binding b = resolve(name);
            if (b == null) {
                if (!FjsBuiltins.globals().containsKey(name)) {
                    freeNames.add(name);
                }
            } else {
                e.put('__binding', b);
                markSafe(e, b);
            }
        } else if (t.equals('Literal')) {
            return;
        } else if (t.equals('TemplateLiteral')) {
            visitList((List<Object>) e.get('expressions'));
        } else if (t.equals('ArrayExpression')) {
            visitList((List<Object>) e.get('elements'));
        } else if (t.equals('ObjectExpression')) {
            for (Object o : (List<Object>) e.get('properties')) {
                Map<String, Object> p = (Map<String, Object>) o;
                if ('SpreadElement'.equals(p.get('type'))) {
                    visitExpr((Map<String, Object>) p.get('argument'));
                    continue;
                }
                Map<String, Object> key = (Map<String, Object>) p.get('key');
                if (p.get('computed') == true) {
                    visitExpr(key);
                } else if ('Identifier'.equals(key.get('type'))) {
                    nameFunction((Map<String, Object>) p.get('value'), (String) key.get('name'));
                }
                visitExpr((Map<String, Object>) p.get('value'));
            }
        } else if (t.equals('SpreadElement')) {
            visitExpr((Map<String, Object>) e.get('argument'));
        } else if (t.equals('UnaryExpression')) {
            visitExpr((Map<String, Object>) e.get('argument'));
        } else if (t.equals('UpdateExpression')) {
            visitAssignTarget((Map<String, Object>) e.get('argument'));
        } else if (t.equals('BinaryExpression') || t.equals('LogicalExpression')) {
            visitExpr((Map<String, Object>) e.get('left'));
            visitExpr((Map<String, Object>) e.get('right'));
        } else if (t.equals('AssignmentExpression')) {
            Map<String, Object> left = (Map<String, Object>) e.get('left');
            visitAssignTarget(left);
            if ('Identifier'.equals(left.get('type'))) {
                nameFunction((Map<String, Object>) e.get('right'), (String) left.get('name'));
            }
            visitExpr((Map<String, Object>) e.get('right'));
        } else if (t.equals('ConditionalExpression')) {
            visitExpr((Map<String, Object>) e.get('test'));
            visitExpr((Map<String, Object>) e.get('consequent'));
            visitExpr((Map<String, Object>) e.get('alternate'));
        } else if (t.equals('MemberExpression')) {
            visitExpr((Map<String, Object>) e.get('object'));
            if (e.get('computed') == true) {
                visitExpr((Map<String, Object>) e.get('property'));
            }
        } else if (t.equals('CallExpression') || t.equals('NewExpression')) {
            visitExpr((Map<String, Object>) e.get('callee'));
            visitList((List<Object>) e.get('arguments'));
        } else if (t.equals('ChainExpression')) {
            visitExpr((Map<String, Object>) e.get('expression'));
        } else if (t.equals('ArrowFunctionExpression')) {
            visitArrow(e);
        }
    }

    /** For a variable that is not captured, reads and writes after the declaration do not need to check for the uninitialized state. */
    private void markSafe(Map<String, Object> id, Binding b) {
        if (b.needsTdz() && !b.captured && b.scope.fn === current.fn && (Integer) id.get('start') >= b.declEnd) {
            id.put('__noTdz', true);
        }
    }

    private void visitList(List<Object> items) {
        for (Object o : items) {
            visitExpr((Map<String, Object>) o);
        }
    }

    // ---- Storage allocation ----

    private void assignStorage() {
        // For each function, parameters go in the first slots (the VM puts the arguments there on a call)
        for (Scope s : allScopes) {
            if (s.isFunction && !s.fn.paramsAssigned) {
                s.fn.paramsAssigned = true;
                for (Binding p : s.fn.params) {
                    p.slot = s.fn.slots++;
                }
            }
        }
        for (Scope s : allScopes) {
            for (Binding b : s.ordered) {
                if (b.captured) {
                    b.envIndex = s.envSize++;
                } else if (b.slot < 0) {
                    b.slot = s.fn.slots++;
                }
            }
        }
    }
}
