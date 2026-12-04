/**
 * Resolves scopes in a syntax tree.
 * - For each name reference, decides which declaration (Binding) it refers to. Names not found are builtins or
 *   names supplied by the host.
 * - Finds variables referenced from inner lambdas (captured variables). Captured variables live in environments;
 *   the others live in frame slots.
 * - Makes reassigning a const, and assigning to an undeclared name, compile errors.
 * - Limits how deeply statements and expressions nest. The parser limits its own recursion, but builds chains such
 *   as a + b + c, a.b.c and f()() in loops, so a deep tree can pass it. The analyzer and the compiler walk the tree
 *   recursively, and Apex stops a transaction whose call stack grows too deep with an error nobody can catch.
 * The results are written to the syntax tree nodes as '__scope', '__binding' and '__fn'.
 */
public with sharing class FjsAnalyzer {

    public class FnInfo {
        public FnInfo parent;
        public Integer slots = 0;
        public List<Binding> params = new List<Binding>();
        public String name;
        public Boolean paramsAssigned = false;
        // The rest parameter (...args), or null. Its slot comes right after the parameters
        public Binding rest;
        // Parameters written as patterns or with default values: the slot that receives the argument, and the
        // pattern to destructure it into at the start of the function
        public List<ParamPattern> patterns = new List<ParamPattern>();
    }

    public class ParamPattern {
        public Binding slot;
        public Map<String, Object> pattern;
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
            if ('FunctionDeclaration'.equals(st.get('type'))) {
                // Initialized when the block is entered, so there is no uninitialized state
                declare((Map<String, Object>) st.get('id'), 'function');
            } else if ('VariableDeclaration'.equals(st.get('type'))) {
                String kind = (String) st.get('kind');
                for (Object d : (List<Object>) st.get('declarations')) {
                    Integer declEnd = (Integer) ((Map<String, Object>) d).get('end');
                    for (Map<String, Object> id : boundNames((Map<String, Object>) ((Map<String, Object>) d).get('id'))) {
                        declare(id, kind).declEnd = declEnd;
                    }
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
        Map<String, Object> body = (Map<String, Object>) nd.get('body');
        // Names bound by parameter patterns behave like let declarations that end where the body starts
        Integer paramsEnd = (Integer) body.get('start');
        List<Object> params = (List<Object>) nd.get('params');
        for (Integer i = 0; i < params.size(); i++) {
            Map<String, Object> p = (Map<String, Object>) params[i];
            Boolean isRest = 'RestElement'.equals(p.get('type'));
            Map<String, Object> target = isRest ? (Map<String, Object>) p.get('argument') : p;
            Binding slot;
            if ('Identifier'.equals(target.get('type'))) {
                slot = declare(target, 'param');
            } else {
                slot = declare(new Map<String, Object>{ 'name' => '%param' + i }, 'param');
                for (Map<String, Object> id : boundNames(target)) {
                    declare(id, 'let').declEnd = paramsEnd;
                }
                ParamPattern pp = new ParamPattern();
                pp.slot = slot;
                pp.pattern = target;
                fn.patterns.add(pp);
            }
            if (isRest) {
                fn.rest = slot;
            } else {
                fn.params.add(slot);
            }
        }
        for (ParamPattern pp : fn.patterns) {
            visitPattern(pp.pattern);
        }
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
        FjsQuota.step(1);
        visitStatementNode(st);
    }

    private void visitStatementNode(Map<String, Object> st) {
        String t = (String) st.get('type');
        if (t.equals('ExpressionStatement')) {
            visitExpr((Map<String, Object>) st.get('expression'));
        } else if (t.equals('VariableDeclaration')) {
            for (Object d : (List<Object>) st.get('declarations')) {
                Map<String, Object> decl = (Map<String, Object>) d;
                Map<String, Object> init = (Map<String, Object>) decl.get('init');
                Map<String, Object> id = (Map<String, Object>) decl.get('id');
                if (init != null) {
                    nameFunction(init, (String) id.get('name'));
                    visitExpr(init);
                }
                visitPattern(id);
            }
        } else if (t.equals('BlockStatement')) {
            visitBlock(st);
        } else if (t.equals('FunctionDeclaration')) {
            st.put('__name', ((Map<String, Object>) st.get('id')).get('name'));
            visitArrow(st);
        } else if (t.equals('IfStatement')) {
            visitExpr((Map<String, Object>) st.get('test'));
            visitStatement((Map<String, Object>) st.get('consequent'));
            if (st.get('alternate') != null) {
                visitStatement((Map<String, Object>) st.get('alternate'));
            }
        } else if (t.equals('WhileStatement')) {
            visitExpr((Map<String, Object>) st.get('test'));
            visitStatement((Map<String, Object>) st.get('body'));
        } else if (t.equals('DoWhileStatement')) {
            visitStatement((Map<String, Object>) st.get('body'));
            visitExpr((Map<String, Object>) st.get('test'));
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
                for (Map<String, Object> id0 : boundNames((Map<String, Object>) d0.get('id'))) {
                    declare(new Map<String, Object>{ 'name' => id0.get('name') }, 'let');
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
                for (Map<String, Object> el : boundNames(id)) {
                    declare(el, kind).declEnd = leftEnd;
                }
                visitPattern(id);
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
                    Map<String, Object> param = (Map<String, Object>) handler.get('param');
                    for (Map<String, Object> id : boundNames(param)) {
                        declare(id, 'catch');
                    }
                    visitPattern(param);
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
        if (value != null && ('ArrowFunctionExpression'.equals(value.get('type')) || 'FunctionExpression'.equals(value.get('type'))) && value.get('__name') == null) {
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
        FjsQuota.step(1);
        visitExprNode(e);
    }

    // Binary and logical operators, property accesses and calls, whose left side (object, callee) can be a long chain
    private static Boolean isChainLink(Map<String, Object> e) {
        String t = (String) e.get('type');
        return t.equals('BinaryExpression') || t.equals('LogicalExpression') || t.equals('MemberExpression') || t.equals('CallExpression');
    }

    private static Map<String, Object> chainInner(Map<String, Object> e) {
        String t = (String) e.get('type');
        if (t.equals('MemberExpression')) {
            return (Map<String, Object>) e.get('object');
        }
        if (t.equals('CallExpression')) {
            return (Map<String, Object>) e.get('callee');
        }
        return (Map<String, Object>) e.get('left');
    }

    /**
     * Visits a chain such as a + b + c or a.b().c along its left side with a loop, in the same order as visiting each
     * link recursively, so that a long chain does not make the Apex call stack deeper.
     */
    private void visitChain(Map<String, Object> e) {
        List<Map<String, Object>> links = new List<Map<String, Object>>{ e };
        Map<String, Object> base = chainInner(e);
        while (isChainLink(base)) {
            FjsQuota.step(1);
            links.add(base);
            base = chainInner(base);
        }
        visitExpr(base);
        for (Integer i = links.size() - 1; i >= 0; i--) {
            Map<String, Object> link = links[i];
            String t = (String) link.get('type');
            if (t.equals('MemberExpression')) {
                if (link.get('computed') == true) {
                    visitExpr((Map<String, Object>) link.get('property'));
                }
            } else if (t.equals('CallExpression')) {
                visitList((List<Object>) link.get('arguments'));
            } else {
                visitExpr((Map<String, Object>) link.get('right'));
            }
        }
    }

    private void visitExprNode(Map<String, Object> e) {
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
        } else if (t.equals('BinaryExpression') || t.equals('LogicalExpression') || t.equals('MemberExpression') || t.equals('CallExpression')) {
            visitChain(e);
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
        } else if (t.equals('NewExpression')) {
            visitExpr((Map<String, Object>) e.get('callee'));
            visitList((List<Object>) e.get('arguments'));
        } else if (t.equals('ChainExpression')) {
            visitExpr((Map<String, Object>) e.get('expression'));
        } else if (t.equals('ArrowFunctionExpression')) {
            visitArrow(e);
        } else if (t.equals('FunctionExpression')) {
            Map<String, Object> id = (Map<String, Object>) e.get('id');
            if (id == null) {
                visitArrow(e);
            } else {
                // The name of a function expression is visible only inside the function
                Map<String, Object> owner = new Map<String, Object>();
                e.put('__nameOwner', owner);
                e.put('__name', id.get('name'));
                pushScope(owner, false, current.fn);
                declare(id, 'const');
                visitArrow(e);
                popScope();
            }
        }
    }

    // ---- Destructuring patterns ----

    /** The identifiers a binding target (a name or a pattern) binds, in source order. */
    public static List<Map<String, Object>> boundNames(Map<String, Object> target) {
        List<Map<String, Object>> out = new List<Map<String, Object>>();
        addBoundNames(target, out);
        return out;
    }

    private static void addBoundNames(Map<String, Object> target, List<Map<String, Object>> out) {
        String t = (String) target.get('type');
        if (t.equals('Identifier')) {
            out.add(target);
        } else if (t.equals('AssignmentPattern')) {
            addBoundNames((Map<String, Object>) target.get('left'), out);
        } else if (t.equals('RestElement')) {
            addBoundNames((Map<String, Object>) target.get('argument'), out);
        } else if (t.equals('ArrayPattern')) {
            for (Object o : (List<Object>) target.get('elements')) {
                if (o != null) {
                    addBoundNames((Map<String, Object>) o, out);
                }
            }
        } else if (t.equals('ObjectPattern')) {
            for (Object o : (List<Object>) target.get('properties')) {
                Map<String, Object> prop = (Map<String, Object>) o;
                addBoundNames((Map<String, Object>) ('RestElement'.equals(prop.get('type')) ? prop : prop.get('value')), out);
            }
        }
    }

    /** Visits the expressions inside a pattern (default values and computed keys). */
    private void visitPattern(Map<String, Object> target) {
        String t = (String) target.get('type');
        if (t.equals('AssignmentPattern')) {
            Map<String, Object> left = (Map<String, Object>) target.get('left');
            Map<String, Object> right = (Map<String, Object>) target.get('right');
            if ('Identifier'.equals(left.get('type'))) {
                nameFunction(right, (String) left.get('name'));
            }
            visitExpr(right);
            visitPattern(left);
        } else if (t.equals('RestElement')) {
            visitPattern((Map<String, Object>) target.get('argument'));
        } else if (t.equals('ArrayPattern')) {
            for (Object o : (List<Object>) target.get('elements')) {
                if (o != null) {
                    visitPattern((Map<String, Object>) o);
                }
            }
        } else if (t.equals('ObjectPattern')) {
            for (Object o : (List<Object>) target.get('properties')) {
                Map<String, Object> prop = (Map<String, Object>) o;
                if ('RestElement'.equals(prop.get('type'))) {
                    visitPattern((Map<String, Object>) prop.get('argument'));
                } else {
                    if (prop.get('computed') == true) {
                        visitExpr((Map<String, Object>) prop.get('key'));
                    }
                    visitPattern((Map<String, Object>) prop.get('value'));
                }
            }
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
                if (s.fn.rest != null) {
                    s.fn.rest.slot = s.fn.slots++;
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
