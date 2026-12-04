/**
 * Compiles an analyzed syntax tree into a VM instruction list (FjsProgram).
 * When break, continue or return crosses a finally, the finally body is copied in place and run there.
 */
public with sharing class FjsCompiler {
    private class Label {
        Integer pos = -1;
        List<Integer> patches = new List<Integer>();
    }

    // Things that need cleanup when control is transferred
    private class Ctx {
        String kind; // 'fn', 'env', 'loop', 'switch', 'iter', 'try'
        FjsAnalyzer.Scope scope;
        Label breakL;
        Label continueL;
        Integer continueDepth;
        Map<String, Object> finalizer;
        Boolean hasHandler = false;
    }

    private FjsProgram prog;
    private FjsProgram.FnProto fn;
    private Integer curPos = 0;
    private List<Ctx> ctxs = new List<Ctx>();

    public static FjsProgram compile(Map<String, Object> root, String source, String mode, Set<String> freeNames) {
        FjsCompiler c = new FjsCompiler();
        c.prog = new FjsProgram();
        c.prog.source = source;
        c.prog.mode = mode;
        c.prog.freeNames = freeNames;
        c.compileFunction(root);
        return c.prog;
    }

    // ---- Output ----

    private void emit(Integer op) {
        fn.code.add(op);
        fn.pos.add(curPos);
    }

    private void emit(Integer op, Integer a) {
        emit(op);
        emit(a);
    }

    private void emit(Integer op, Integer a, Integer b) {
        emit(op);
        emit(a);
        emit(b);
    }

    private void emit(Integer op, Integer a, Integer b, Integer c) {
        emit(op);
        emit(a);
        emit(b);
        emit(c);
    }

    private Integer constant(Object v) {
        fn.consts.add(v);
        return fn.consts.size() - 1;
    }

    private void emitJump(Integer op, Label l) {
        emit(op);
        if (l.pos >= 0) {
            emit(l.pos);
        } else {
            l.patches.add(fn.code.size());
            emit(-1);
        }
    }

    private void place(Label l) {
        l.pos = fn.code.size();
        for (Integer p : l.patches) {
            fn.code[p] = l.pos;
        }
    }

    private Integer allocTemp() {
        return fn.numSlots++;
    }

    private void at(Map<String, Object> nd) {
        Object s = nd.get('start');
        if (s != null) {
            curPos = (Integer) s;
        }
    }

    // ---- Functions ----

    private Integer compileFunction(Map<String, Object> node) {
        FjsProgram.FnProto saved = fn;
        Integer savedPos = curPos;
        FjsProgram.FnProto proto = new FjsProgram.FnProto();
        Integer index = prog.fns.size();
        prog.fns.add(proto);
        fn = proto;
        FjsAnalyzer.FnInfo info = (FjsAnalyzer.FnInfo) node.get('__fn');
        FjsAnalyzer.Scope scope = (FjsAnalyzer.Scope) node.get('__scope');
        proto.numSlots = info.slots;
        proto.paramCount = info.params.size();
        proto.restSlot = info.rest == null ? -1 : info.rest.slot;
        proto.name = info.name;
        Ctx boundary = new Ctx();
        boundary.kind = 'fn';
        ctxs.add(boundary);
        Integer depth = ctxs.size();
        at(node);
        enterScope(scope);
        List<FjsAnalyzer.Binding> slots = new List<FjsAnalyzer.Binding>(info.params);
        if (info.rest != null) {
            slots.add(info.rest);
        }
        for (FjsAnalyzer.Binding p : slots) {
            if (p.captured) {
                emit(FjsProgram.LOAD_LOCAL, p.slot);
                emit(FjsProgram.STORE_ENV, 0, p.envIndex);
            }
        }
        // Parameters written as patterns or with default values
        for (FjsAnalyzer.ParamPattern pp : info.patterns) {
            emit(FjsProgram.LOAD_LOCAL, pp.slot.slot);
            bindPattern(pp.pattern);
        }
        String t = (String) node.get('type');
        if (t.equals('Program')) {
            compileStatements((List<Object>) node.get('body'));
            emit(FjsProgram.RETURN_UNDEF);
        } else if (t.equals('ExpressionRoot')) {
            compileExpr((Map<String, Object>) node.get('expression'));
            emit(FjsProgram.RETURN_VALUE);
        } else {
            Map<String, Object> body = (Map<String, Object>) node.get('body');
            if (node.get('expression') == true) {
                compileExpr(body);
                emit(FjsProgram.RETURN_VALUE);
            } else {
                compileStatements((List<Object>) body.get('body'));
                emit(FjsProgram.RETURN_UNDEF);
            }
        }
        // Removes the contexts above the function boundary
        while (ctxs.size() >= depth) {
            ctxs.remove(ctxs.size() - 1);
        }
        fn = saved;
        curPos = savedPos;
        return index;
    }

    // ---- Scopes ----

    private void enterScope(FjsAnalyzer.Scope scope) {
        if (scope == null) {
            return;
        }
        if (scope.hasEnv()) {
            emit(FjsProgram.PUSH_ENV, scope.envSize);
            Ctx c = new Ctx();
            c.kind = 'env';
            c.scope = scope;
            ctxs.add(c);
        }
        for (FjsAnalyzer.Binding b : scope.ordered) {
            if (!b.captured && b.needsTdz()) {
                emit(FjsProgram.TDZ_LOCAL, b.slot);
            }
        }
    }

    private void leaveScope(FjsAnalyzer.Scope scope) {
        if (scope != null && scope.hasEnv()) {
            emit(FjsProgram.POP_ENV);
            ctxs.remove(ctxs.size() - 1);
        }
    }

    private Integer hops(FjsAnalyzer.Scope target) {
        Integer count = 0;
        for (Integer i = ctxs.size() - 1; i >= 0; i--) {
            Ctx c = ctxs[i];
            if (c.kind.equals('env')) {
                if (c.scope === target) {
                    return count;
                }
                count++;
            }
        }
        throw new FjsException('Internal error: variable environment not found');
    }

    private void loadBinding(FjsAnalyzer.Binding b) {
        loadBinding(b, false);
    }

    private void loadBinding(FjsAnalyzer.Binding b, Boolean noTdz) {
        if (!b.captured && noTdz) {
            emit(FjsProgram.LOAD_LOCAL, b.slot);
            return;
        }
        if (b.captured) {
            emit(FjsProgram.LOAD_ENV, hops(b.scope), b.envIndex, constant(b.name));
        } else if (b.needsTdz()) {
            emit(FjsProgram.LOAD_LOCAL_TDZ, b.slot, constant(b.name));
        } else {
            emit(FjsProgram.LOAD_LOCAL, b.slot);
        }
    }

    /** Initialization at a declaration (ends the state before the declaration). Pops the value from the stack. */
    private void initBinding(FjsAnalyzer.Binding b) {
        if (b.captured) {
            emit(FjsProgram.STORE_ENV, hops(b.scope), b.envIndex);
        } else {
            emit(FjsProgram.STORE_LOCAL, b.slot);
        }
    }

    /** Assignment. Pops the value from the stack. */
    private void assignBinding(FjsAnalyzer.Binding b) {
        assignBinding(b, false);
    }

    private void assignBinding(FjsAnalyzer.Binding b, Boolean noTdz) {
        if (!b.captured && noTdz) {
            emit(FjsProgram.STORE_LOCAL, b.slot);
            return;
        }
        if (b.captured) {
            emit(FjsProgram.STORE_ENV_TDZ, hops(b.scope), b.envIndex, constant(b.name));
        } else if (b.needsTdz()) {
            emit(FjsProgram.STORE_LOCAL_TDZ, b.slot, constant(b.name));
        } else {
            emit(FjsProgram.STORE_LOCAL, b.slot);
        }
    }

    private static FjsAnalyzer.Binding bindingOf(Map<String, Object> id) {
        return (FjsAnalyzer.Binding) id.get('__binding');
    }

    // ---- Control transfer ----

    private Integer fnBoundary() {
        for (Integer i = ctxs.size() - 1; i >= 0; i--) {
            if (ctxs[i].kind.equals('fn')) {
                return i;
            }
        }
        return 0;
    }

    /** Cleans up the contexts above targetIndex in ctxs, from the top down. */
    private void emitExits(Integer targetIndex) {
        for (Integer i = ctxs.size() - 1; i > targetIndex; i--) {
            Ctx c = ctxs[i];
            if (c.kind.equals('env')) {
                emit(FjsProgram.POP_ENV);
            } else if (c.kind.equals('iter')) {
                emit(FjsProgram.POP);
            } else if (c.kind.equals('try')) {
                if (c.hasHandler) {
                    emit(FjsProgram.TRY_END);
                }
                if (c.finalizer != null) {
                    List<Ctx> saved = ctxs;
                    ctxs = new List<Ctx>();
                    for (Integer j = 0; j < i; j++) {
                        ctxs.add(saved[j]);
                    }
                    compileBlock(c.finalizer);
                    ctxs = saved;
                }
            }
        }
    }

    private Boolean hasFinallyAbove(Integer index) {
        for (Integer i = ctxs.size() - 1; i > index; i--) {
            if (ctxs[i].kind.equals('try') && ctxs[i].finalizer != null) {
                return true;
            }
        }
        return false;
    }

    // ---- Statements ----

    private void compileStatements(List<Object> statements) {
        compileFunctionDeclarations(statements);
        compileStatementsOnly(statements);
    }

    private void compileStatementsOnly(List<Object> statements) {
        for (Object o : statements) {
            compileStatement((Map<String, Object>) o);
        }
    }

    /** Creates the functions declared in a statement list, before any of its statements runs (hoisting). */
    private void compileFunctionDeclarations(List<Object> statements) {
        for (Object o : statements) {
            Map<String, Object> st = (Map<String, Object>) o;
            if ('FunctionDeclaration'.equals(st.get('type'))) {
                Integer index = compileFunction(st);
                at(st);
                emit(FjsProgram.CLOSURE, index);
                initBinding(bindingOf((Map<String, Object>) st.get('id')));
            }
        }
    }

    private void compileBlock(Map<String, Object> block) {
        FjsAnalyzer.Scope scope = (FjsAnalyzer.Scope) block.get('__scope');
        enterScope(scope);
        compileStatements((List<Object>) block.get('body'));
        leaveScope(scope);
    }

    private void compileStatement(Map<String, Object> st) {
        FjsQuota.step(1);
        at(st);
        String t = (String) st.get('type');
        if (t.equals('ExpressionStatement')) {
            compileExprVoid((Map<String, Object>) st.get('expression'));
        } else if (t.equals('VariableDeclaration')) {
            compileDeclaration(st);
        } else if (t.equals('BlockStatement')) {
            compileBlock(st);
        } else if (t.equals('EmptyStatement') || t.equals('FunctionDeclaration')) {
            // A function declaration was created when its block was entered
            return;
        } else if (t.equals('IfStatement')) {
            Label elseL = new Label();
            Label endL = new Label();
            compileExpr((Map<String, Object>) st.get('test'));
            emitJump(FjsProgram.JUMP_IF_FALSE, elseL);
            compileStatement((Map<String, Object>) st.get('consequent'));
            if (st.get('alternate') != null) {
                emitJump(FjsProgram.JUMP, endL);
                place(elseL);
                compileStatement((Map<String, Object>) st.get('alternate'));
                place(endL);
            } else {
                place(elseL);
            }
        } else if (t.equals('WhileStatement')) {
            Label top = new Label();
            Label endL = new Label();
            place(top);
            compileExpr((Map<String, Object>) st.get('test'));
            emitJump(FjsProgram.JUMP_IF_FALSE, endL);
            Ctx loopCtx = pushLoop(endL, top);
            compileStatement((Map<String, Object>) st.get('body'));
            ctxs.remove(ctxs.size() - 1);
            emitJump(FjsProgram.JUMP, top);
            place(endL);
        } else if (t.equals('DoWhileStatement')) {
            Label top = new Label();
            Label testL = new Label();
            Label endL = new Label();
            place(top);
            pushLoop(endL, testL);
            compileStatement((Map<String, Object>) st.get('body'));
            ctxs.remove(ctxs.size() - 1);
            place(testL);
            compileExpr((Map<String, Object>) st.get('test'));
            emitJump(FjsProgram.JUMP_IF_TRUE, top);
            place(endL);
        } else if (t.equals('ForStatement')) {
            compileFor(st);
        } else if (t.equals('ForOfStatement')) {
            compileForOf(st);
        } else if (t.equals('SwitchStatement')) {
            compileSwitch(st);
        } else if (t.equals('BreakStatement') || t.equals('ContinueStatement')) {
            Boolean isBreak = t.equals('BreakStatement');
            for (Integer i = ctxs.size() - 1; i >= 0; i--) {
                Ctx c = ctxs[i];
                if (isBreak && c.kind.equals('switch')) {
                    emitExits(i);
                    emitJump(FjsProgram.JUMP, c.breakL);
                    return;
                }
                if (c.kind.equals('loop')) {
                    emitExits(isBreak ? i : c.continueDepth);
                    emitJump(FjsProgram.JUMP, isBreak ? c.breakL : c.continueL);
                    return;
                }
                if (c.kind.equals('fn')) {
                    break;
                }
            }
            throw new FjsException('Internal error: break or continue outside a loop');
        } else if (t.equals('ReturnStatement')) {
            Map<String, Object> arg = (Map<String, Object>) st.get('argument');
            if (arg != null) {
                compileExpr(arg);
            } else {
                emit(FjsProgram.UNDEF);
            }
            Integer boundary = fnBoundary();
            if (hasFinallyAbove(boundary)) {
                Integer temp = allocTemp();
                emit(FjsProgram.STORE_LOCAL, temp);
                emitExits(boundary);
                emit(FjsProgram.LOAD_LOCAL, temp);
            }
            emit(FjsProgram.RETURN_VALUE);
        } else if (t.equals('ThrowStatement')) {
            compileExpr((Map<String, Object>) st.get('argument'));
            at(st);
            emit(FjsProgram.THROW_VALUE);
        } else if (t.equals('TryStatement')) {
            compileTry(st);
        } else {
            throw new FjsException('Internal error: unsupported statement ' + t);
        }
    }

    /**
     * switch: compares the discriminant with each case test in order using ===, jumps to the first match
     * (or to default), and lays out the case bodies in order so that control falls through without break.
     */
    private void compileSwitch(Map<String, Object> st) {
        compileExpr((Map<String, Object>) st.get('discriminant'));
        Integer temp = allocTemp();
        emit(FjsProgram.STORE_LOCAL, temp);
        FjsAnalyzer.Scope scope = (FjsAnalyzer.Scope) st.get('__scope');
        enterScope(scope);
        List<Object> cases = (List<Object>) st.get('cases');
        for (Object o : cases) {
            compileFunctionDeclarations((List<Object>) ((Map<String, Object>) o).get('consequent'));
        }
        List<Label> bodies = new List<Label>();
        Label endL = new Label();
        Integer defaultIndex = -1;
        for (Integer i = 0; i < cases.size(); i++) {
            Map<String, Object> c = (Map<String, Object>) cases[i];
            bodies.add(new Label());
            Map<String, Object> test = (Map<String, Object>) c.get('test');
            if (test == null) {
                defaultIndex = i;
                continue;
            }
            at(c);
            emit(FjsProgram.LOAD_LOCAL, temp);
            compileExpr(test);
            emit(FjsProgram.SEQ);
            emitJump(FjsProgram.JUMP_IF_TRUE, bodies[i]);
        }
        emitJump(FjsProgram.JUMP, defaultIndex >= 0 ? bodies[defaultIndex] : endL);
        Ctx sw = new Ctx();
        sw.kind = 'switch';
        sw.breakL = endL;
        ctxs.add(sw);
        for (Integer i = 0; i < cases.size(); i++) {
            place(bodies[i]);
            compileStatementsOnly((List<Object>) ((Map<String, Object>) cases[i]).get('consequent'));
        }
        ctxs.remove(ctxs.size() - 1);
        place(endL);
        leaveScope(scope);
    }

    private Ctx pushLoop(Label breakL, Label continueL) {
        Ctx c = new Ctx();
        c.kind = 'loop';
        c.breakL = breakL;
        c.continueL = continueL;
        ctxs.add(c);
        c.continueDepth = ctxs.size() - 1;
        return c;
    }

    private void compileDeclaration(Map<String, Object> st) {
        for (Object o : (List<Object>) st.get('declarations')) {
            Map<String, Object> d = (Map<String, Object>) o;
            Map<String, Object> init = (Map<String, Object>) d.get('init');
            if (init != null) {
                compileExpr(init);
            } else {
                emit(FjsProgram.UNDEF);
            }
            bindPattern((Map<String, Object>) d.get('id'));
        }
    }

    private void compileFor(Map<String, Object> st) {
        FjsAnalyzer.Scope scope = (FjsAnalyzer.Scope) st.get('__scope');
        enterScope(scope);
        Map<String, Object> init = (Map<String, Object>) st.get('init');
        if (init != null) {
            if ('VariableDeclaration'.equals(init.get('type'))) {
                compileDeclaration(init);
            } else {
                compileExpr(init);
                emit(FjsProgram.POP);
            }
        }
        Label top = new Label();
        Label contL = new Label();
        Label endL = new Label();
        place(top);
        if (st.get('test') != null) {
            compileExpr((Map<String, Object>) st.get('test'));
            emitJump(FjsProgram.JUMP_IF_FALSE, endL);
        }
        pushLoop(endL, contL);
        compileStatement((Map<String, Object>) st.get('body'));
        ctxs.remove(ctxs.size() - 1);
        place(contL);
        if (scope != null && scope.hasEnv()) {
            // A new variable for each iteration (so that lambdas created in the loop capture that iteration's value)
            emit(FjsProgram.COPY_ENV);
        }
        if (st.get('update') != null) {
            compileExprVoid((Map<String, Object>) st.get('update'));
        }
        emitJump(FjsProgram.JUMP, top);
        place(endL);
        leaveScope(scope);
    }

    private void compileForOf(Map<String, Object> st) {
        FjsAnalyzer.Scope scope = (FjsAnalyzer.Scope) st.get('__scope');
        // The right side is evaluated in a scope where the loop variable is uninitialized (as in ECMAScript)
        FjsAnalyzer.Scope tdz = (FjsAnalyzer.Scope) ((Map<String, Object>) st.get('__tdzOwner')).get('__scope');
        enterScope(tdz);
        compileExpr((Map<String, Object>) st.get('right'));
        leaveScope(tdz);
        at(st);
        emit(FjsProgram.ITER_INIT);
        Label top = new Label();
        Label endL = new Label();
        Label breakL = new Label();
        Ctx loopCtx = new Ctx();
        loopCtx.kind = 'loop';
        loopCtx.breakL = breakL;
        loopCtx.continueL = top;
        ctxs.add(loopCtx);
        Ctx iter = new Ctx();
        iter.kind = 'iter';
        ctxs.add(iter);
        loopCtx.continueDepth = ctxs.size() - 1;
        place(top);
        emitJump(FjsProgram.ITER_NEXT, endL);
        Map<String, Object> left = (Map<String, Object>) st.get('left');
        enterScope(scope);
        if ('VariableDeclaration'.equals(left.get('type'))) {
            Map<String, Object> decl = (Map<String, Object>) ((List<Object>) left.get('declarations'))[0];
            bindPattern((Map<String, Object>) decl.get('id'));
        } else {
            storeTo(left);
        }
        compileStatement((Map<String, Object>) st.get('body'));
        leaveScope(scope);
        emitJump(FjsProgram.JUMP, top);
        ctxs.remove(ctxs.size() - 1);
        ctxs.remove(ctxs.size() - 1);
        // break arrives here after removing the iteration state. When the loop runs to the end, ITER_NEXT removes it and jumps to endL
        place(breakL);
        place(endL);
    }

    // ---- Destructuring ----

    /**
     * Pops the value on top of the stack and binds it to a declaration target: a name, or an array or object
     * pattern with default values, holes and rest elements, nested in any way.
     */
    private void bindPattern(Map<String, Object> target) {
        String t = (String) target.get('type');
        if (t.equals('Identifier')) {
            initBinding(bindingOf(target));
            return;
        }
        if (t.equals('AssignmentPattern')) {
            // The default value is used only when the value is undefined
            Label keep = new Label();
            emit(FjsProgram.DUP);
            emit(FjsProgram.UNDEF);
            emit(FjsProgram.SEQ);
            emitJump(FjsProgram.JUMP_IF_FALSE, keep);
            emit(FjsProgram.POP);
            compileExpr((Map<String, Object>) target.get('right'));
            place(keep);
            bindPattern((Map<String, Object>) target.get('left'));
            return;
        }
        at(target);
        if (t.equals('ArrayPattern')) {
            emit(FjsProgram.ITER_TO_LIST);
            List<Object> elements = (List<Object>) target.get('elements');
            for (Integer i = 0; i < elements.size(); i++) {
                Map<String, Object> el = (Map<String, Object>) elements[i];
                if (el == null) {
                    continue;
                }
                emit(FjsProgram.DUP);
                if ('RestElement'.equals(el.get('type'))) {
                    emit(FjsProgram.LIST_REST, i);
                    bindPattern((Map<String, Object>) el.get('argument'));
                } else {
                    emit(FjsProgram.PUSH_CONST, constant(i));
                    emit(FjsProgram.GET_PROP);
                    bindPattern(el);
                }
            }
            emit(FjsProgram.POP);
            return;
        }
        // ObjectPattern
        emit(FjsProgram.DESTRUCTURE_CHECK);
        List<Object> props = (List<Object>) target.get('properties');
        // Keys already taken, for a rest element: constant keys, and temporary slots holding computed keys
        List<Object> takenKeys = new List<Object>();
        for (Object o : props) {
            Map<String, Object> prop = (Map<String, Object>) o;
            if ('RestElement'.equals(prop.get('type'))) {
                emit(FjsProgram.DUP);
                emit(FjsProgram.NEW_ARRAY);
                for (Object k : takenKeys) {
                    if (k instanceof Integer) {
                        emit(FjsProgram.LOAD_LOCAL, (Integer) k);
                    } else {
                        emit(FjsProgram.PUSH_CONST, constant(k));
                    }
                    emit(FjsProgram.ARRAY_PUSH);
                }
                emit(FjsProgram.OBJ_REST);
                bindPattern((Map<String, Object>) prop.get('argument'));
                continue;
            }
            emit(FjsProgram.DUP);
            if (prop.get('computed') == true) {
                compileExpr((Map<String, Object>) prop.get('key'));
                Integer temp = allocTemp();
                emit(FjsProgram.DUP);
                emit(FjsProgram.STORE_LOCAL, temp);
                takenKeys.add(temp);
                emit(FjsProgram.GET_PROP);
            } else {
                String name = keyName((Map<String, Object>) prop.get('key'));
                takenKeys.add(name);
                emit(FjsProgram.GET_PROP_K, constant(name));
            }
            bindPattern((Map<String, Object>) prop.get('value'));
        }
        emit(FjsProgram.POP);
    }

    /** The property name of a non-computed key (a name, a string or a number). */
    private static String keyName(Map<String, Object> key) {
        if ('Identifier'.equals(key.get('type'))) {
            return (String) key.get('name');
        }
        return FjsValues.toKey(key.get('value'));
    }

    /** Pops the top of the stack and stores it into the assignment target (the left side of for...of). */
    private void storeTo(Map<String, Object> target) {
        String t = (String) target.get('type');
        if (t.equals('Identifier')) {
            assignBinding(bindingOf(target));
            return;
        }
        // Keeps the value in a temporary slot to form obj.prop = value
        Integer temp = allocTemp();
        emit(FjsProgram.STORE_LOCAL, temp);
        compileExpr((Map<String, Object>) target.get('object'));
        if (target.get('computed') == true) {
            compileExpr((Map<String, Object>) target.get('property'));
            emit(FjsProgram.LOAD_LOCAL, temp);
            emit(FjsProgram.SET_PROP);
        } else {
            emit(FjsProgram.LOAD_LOCAL, temp);
            emit(FjsProgram.SET_PROP_K, constant(propName(target)));
        }
        emit(FjsProgram.POP);
    }

    private void compileTry(Map<String, Object> st) {
        Map<String, Object> handler = (Map<String, Object>) st.get('handler');
        Map<String, Object> finalizer = (Map<String, Object>) st.get('finalizer');
        Label catchL = new Label();
        Label finExcL = new Label();
        Label afterCatch = new Label();
        Label endL = new Label();

        if (handler != null) {
            emitJump(FjsProgram.TRY_BEGIN, catchL);
        } else {
            emitJump(FjsProgram.TRY_BEGIN_FINALLY, finExcL);
        }
        Ctx tryCtx = new Ctx();
        tryCtx.kind = 'try';
        tryCtx.hasHandler = true;
        tryCtx.finalizer = finalizer;
        ctxs.add(tryCtx);
        compileBlock((Map<String, Object>) st.get('block'));
        ctxs.remove(ctxs.size() - 1);
        emit(FjsProgram.TRY_END);
        emitJump(FjsProgram.JUMP, afterCatch);

        if (handler != null) {
            // Arrives here with the exception value pushed on the stack
            place(catchL);
            Ctx catchCtx = null;
            if (finalizer != null) {
                emitJump(FjsProgram.TRY_BEGIN_FINALLY, finExcL);
                catchCtx = new Ctx();
                catchCtx.kind = 'try';
                catchCtx.hasHandler = true;
                catchCtx.finalizer = finalizer;
                ctxs.add(catchCtx);
            }
            FjsAnalyzer.Scope scope = (FjsAnalyzer.Scope) handler.get('__scope');
            enterScope(scope);
            Map<String, Object> param = (Map<String, Object>) handler.get('param');
            if (param != null) {
                bindPattern(param);
            } else {
                emit(FjsProgram.POP);
            }
            compileStatements((List<Object>) ((Map<String, Object>) handler.get('body')).get('body'));
            leaveScope(scope);
            if (finalizer != null) {
                ctxs.remove(ctxs.size() - 1);
                emit(FjsProgram.TRY_END);
            }
        }
        place(afterCatch);
        if (finalizer != null) {
            compileBlock(finalizer);
            emitJump(FjsProgram.JUMP, endL);
            // Arriving at finally because of an exception: holds the exception, runs finally, and rethrows it with its original stack trace
            place(finExcL);
            Integer temp = allocTemp();
            emit(FjsProgram.STORE_LOCAL, temp);
            compileBlock(finalizer);
            emit(FjsProgram.LOAD_LOCAL, temp);
            emit(FjsProgram.RETHROW);
        }
        place(endL);
    }

    // ---- Expressions ----

    private static String propName(Map<String, Object> member) {
        return (String) ((Map<String, Object>) member.get('property')).get('name');
    }

    private static String typeOf(Map<String, Object> nd) {
        return (String) nd.get('type');
    }

    private void compileExpr(Map<String, Object> e) {
        compileExprIn(e, null);
    }

    /** An expression whose value is not used (an expression statement, the update of a for). Assignments to variables, ++ and -- are compiled so that they leave no value on the stack. */
    private void compileExprVoid(Map<String, Object> e) {
        at(e);
        String t = typeOf(e);
        if (t.equals('UpdateExpression') && typeOf((Map<String, Object>) e.get('argument')).equals('Identifier')) {
            Map<String, Object> arg = (Map<String, Object>) e.get('argument');
            FjsAnalyzer.Binding b = bindingOf(arg);
            Boolean noTdz = arg.get('__noTdz') == true;
            loadBinding(b, noTdz);
            emit('++'.equals(e.get('operator')) ? FjsProgram.INC : FjsProgram.DEC);
            assignBinding(b, noTdz);
            return;
        }
        if (t.equals('AssignmentExpression') && typeOf((Map<String, Object>) e.get('left')).equals('Identifier')) {
            String op = (String) e.get('operator');
            if (!op.equals('||=') && !op.equals('&&=') && !op.equals('??=')) {
                Map<String, Object> left = (Map<String, Object>) e.get('left');
                FjsAnalyzer.Binding b = bindingOf(left);
                Boolean noTdz = left.get('__noTdz') == true;
                if (!op.equals('=')) {
                    loadBinding(b, noTdz);
                }
                compileExpr((Map<String, Object>) e.get('right'));
                at(e);
                if (!op.equals('=')) {
                    emit(binaryOp(op.substring(0, op.length() - 1)));
                }
                assignBinding(b, noTdz);
                return;
            }
        }
        compileExpr(e);
        emit(FjsProgram.POP);
    }

    /** chainEnd is the jump target when an optional chain hits null or undefined. */
    private void compileExprIn(Map<String, Object> e, Label chainEnd) {
        FjsQuota.step(1);
        at(e);
        String t = typeOf(e);
        if (t.equals('Literal')) {
            Map<String, Object> regex = (Map<String, Object>) e.get('regex');
            if (regex != null) {
                emit(FjsProgram.NEW_REGEX, constant(FjsRegex.compile((String) regex.get('pattern'), (String) regex.get('flags'))));
            } else {
                emit(FjsProgram.PUSH_CONST, constant(e.get('value')));
            }
        } else if (t.equals('Identifier')) {
            FjsAnalyzer.Binding b = bindingOf(e);
            if (b != null) {
                loadBinding(b, e.get('__noTdz') == true);
            } else {
                emit(FjsProgram.LOAD_GLOBAL, constant(e.get('name')));
            }
        } else if (t.equals('TemplateLiteral')) {
            List<Object> quasis = (List<Object>) e.get('quasis');
            List<Object> exprs = (List<Object>) e.get('expressions');
            Integer parts = 0;
            for (Integer i = 0; i < quasis.size(); i++) {
                Map<String, Object> q = (Map<String, Object>) quasis[i];
                emit(FjsProgram.PUSH_CONST, constant(((Map<String, Object>) q.get('value')).get('cooked')));
                parts++;
                if (i < exprs.size()) {
                    compileExpr((Map<String, Object>) exprs[i]);
                    parts++;
                }
            }
            emit(FjsProgram.TEMPLATE, parts);
        } else if (t.equals('ArrayExpression')) {
            emit(FjsProgram.NEW_ARRAY);
            compileElementsInto((List<Object>) e.get('elements'));
        } else if (t.equals('ObjectExpression')) {
            emit(FjsProgram.NEW_OBJECT);
            for (Object o : (List<Object>) e.get('properties')) {
                Map<String, Object> p = (Map<String, Object>) o;
                at(p);
                if (typeOf(p).equals('SpreadElement')) {
                    compileExpr((Map<String, Object>) p.get('argument'));
                    emit(FjsProgram.OBJ_SPREAD);
                    continue;
                }
                Map<String, Object> key = (Map<String, Object>) p.get('key');
                if (p.get('computed') == true) {
                    compileExpr(key);
                } else if (typeOf(key).equals('Identifier')) {
                    emit(FjsProgram.PUSH_CONST, constant(key.get('name')));
                } else {
                    emit(FjsProgram.PUSH_CONST, constant(FjsValues.toKey(key.get('value'))));
                }
                compileExpr((Map<String, Object>) p.get('value'));
                emit(FjsProgram.OBJ_SET);
            }
        } else if (t.equals('UnaryExpression')) {
            compileUnary(e);
        } else if (t.equals('UpdateExpression')) {
            compileUpdate(e);
        } else if (t.equals('BinaryExpression') || t.equals('LogicalExpression')) {
            compileOperatorChain(e);
        } else if (t.equals('ConditionalExpression')) {
            Label elseL = new Label();
            Label endL = new Label();
            compileExpr((Map<String, Object>) e.get('test'));
            emitJump(FjsProgram.JUMP_IF_FALSE, elseL);
            compileExpr((Map<String, Object>) e.get('consequent'));
            emitJump(FjsProgram.JUMP, endL);
            place(elseL);
            compileExpr((Map<String, Object>) e.get('alternate'));
            place(endL);
        } else if (t.equals('AssignmentExpression')) {
            compileAssignment(e);
        } else if (t.equals('MemberExpression') || t.equals('CallExpression')) {
            compileAccessChain(e, chainEnd);
        } else if (t.equals('ChainExpression')) {
            Label endL = new Label();
            compileExprIn((Map<String, Object>) e.get('expression'), endL);
            place(endL);
        } else if (t.equals('NewExpression')) {
            compileExpr((Map<String, Object>) e.get('callee'));
            List<Object> args = (List<Object>) e.get('arguments');
            at(e);
            if (hasSpread(args)) {
                emit(FjsProgram.NEW_ARRAY);
                compileElementsInto(args);
                at(e);
                emit(FjsProgram.NEW_SPREAD);
            } else {
                compileList(args);
                at(e);
                emit(FjsProgram.NEW_CALL, args.size());
            }
        } else if (t.equals('ArrowFunctionExpression')) {
            Integer index = compileFunction(e);
            at(e);
            emit(FjsProgram.CLOSURE, index);
        } else if (t.equals('FunctionExpression')) {
            Map<String, Object> owner = (Map<String, Object>) e.get('__nameOwner');
            if (owner == null) {
                Integer index = compileFunction(e);
                at(e);
                emit(FjsProgram.CLOSURE, index);
            } else {
                // A named function expression: the function sees its own name in an environment around it.
                // The environment is entered first so that the function body can find it
                FjsAnalyzer.Scope nameScope = (FjsAnalyzer.Scope) owner.get('__scope');
                at(e);
                enterScope(nameScope);
                Integer index = compileFunction(e);
                at(e);
                emit(FjsProgram.CLOSURE, index);
                emit(FjsProgram.DUP);
                initBinding(bindingOf((Map<String, Object>) e.get('id')));
                leaveScope(nameScope);
            }
        } else {
            throw new FjsException('Internal error: unsupported expression ' + t);
        }
    }

    private void emitGet(Map<String, Object> member) {
        if (member.get('computed') == true) {
            compileExpr((Map<String, Object>) member.get('property'));
            at(member);
            emit(FjsProgram.GET_PROP);
        } else {
            emit(FjsProgram.GET_PROP_K, constant(propName(member)));
        }
    }

    private static Boolean hasSpread(List<Object> items) {
        for (Object o : items) {
            if ('SpreadElement'.equals(((Map<String, Object>) o).get('type'))) {
                return true;
            }
        }
        return false;
    }

    private void compileList(List<Object> items) {
        for (Object o : items) {
            compileExpr((Map<String, Object>) o);
        }
    }

    /** Appends elements to the array on top of the stack. */
    private void compileElementsInto(List<Object> items) {
        for (Object o : items) {
            Map<String, Object> el = (Map<String, Object>) o;
            if (typeOf(el).equals('SpreadElement')) {
                compileExpr((Map<String, Object>) el.get('argument'));
                at(el);
                emit(FjsProgram.ARRAY_SPREAD);
            } else {
                compileExpr(el);
                emit(FjsProgram.ARRAY_PUSH);
            }
        }
    }

    /**
     * Compiles a chain of binary and logical operators such as a + b + c along its left side with a loop, emitting the
     * same code as compiling each operator recursively, so that a long chain does not make the Apex call stack deeper.
     */
    private void compileOperatorChain(Map<String, Object> e) {
        List<Map<String, Object>> links = new List<Map<String, Object>>{ e };
        Map<String, Object> base = (Map<String, Object>) e.get('left');
        while (typeOf(base).equals('BinaryExpression') || typeOf(base).equals('LogicalExpression')) {
            FjsQuota.step(1);
            links.add(base);
            base = (Map<String, Object>) base.get('left');
        }
        compileExpr(base);
        for (Integer i = links.size() - 1; i >= 0; i--) {
            Map<String, Object> link = links[i];
            String op = (String) link.get('operator');
            if (typeOf(link).equals('LogicalExpression')) {
                Label endL = new Label();
                emitJump(op.equals('&&') ? FjsProgram.JUMP_IF_FALSE_KEEP
                    : (op.equals('||') ? FjsProgram.JUMP_IF_TRUE_KEEP : FjsProgram.JUMP_IF_NOT_NULLISH_KEEP), endL);
                compileExpr((Map<String, Object>) link.get('right'));
                place(endL);
            } else {
                compileExpr((Map<String, Object>) link.get('right'));
                at(link);
                emit(binaryOp(op));
            }
        }
    }

    /**
     * Compiles a chain of property accesses and calls such as a.b().c along its left side with a loop, emitting the
     * same code as compiling each link recursively. chainEnd is the jump target when an optional link hits null or
     * undefined.
     */
    private void compileAccessChain(Map<String, Object> e, Label chainEnd) {
        List<Map<String, Object>> links = new List<Map<String, Object>>();
        Map<String, Object> base = e;
        while (true) {
            String t = typeOf(base);
            if (t.equals('MemberExpression')) {
                links.add(base);
                base = (Map<String, Object>) base.get('object');
            } else if (t.equals('CallExpression')) {
                links.add(base);
                Map<String, Object> callee = (Map<String, Object>) base.get('callee');
                // A method call takes its receiver from the object of the callee
                base = typeOf(callee).equals('MemberExpression') ? (Map<String, Object>) callee.get('object') : callee;
            } else {
                break;
            }
            FjsQuota.step(1);
        }
        compileExprIn(base, chainEnd);
        for (Integer i = links.size() - 1; i >= 0; i--) {
            Map<String, Object> link = links[i];
            if (typeOf(link).equals('MemberExpression')) {
                if (link.get('optional') == true) {
                    emitJump(FjsProgram.OPT_CHAIN, chainEnd);
                }
                at(link);
                emitGet(link);
            } else {
                compileCallRest(link, chainEnd);
            }
        }
    }

    /** The rest of a call once its callee (or, for a method call, the receiver) is on the stack. */
    private void compileCallRest(Map<String, Object> e, Label chainEnd) {
        Map<String, Object> callee = (Map<String, Object>) e.get('callee');
        List<Object> args = (List<Object>) e.get('arguments');
        Boolean isMethod = typeOf(callee).equals('MemberExpression');
        if (isMethod) {
            if (callee.get('optional') == true) {
                emitJump(FjsProgram.OPT_CHAIN, chainEnd);
            }
            emit(FjsProgram.DUP);
            at(callee);
            emitGet(callee);
            if (e.get('optional') == true) {
                emitJump(FjsProgram.OPT_CHAIN_METHOD, chainEnd);
            }
        } else if (e.get('optional') == true) {
            emitJump(FjsProgram.OPT_CHAIN, chainEnd);
        }
        if (hasSpread(args)) {
            emit(FjsProgram.NEW_ARRAY);
            compileElementsInto(args);
            at(e);
            emit(isMethod ? FjsProgram.CALL_METHOD_SPREAD : FjsProgram.CALL_SPREAD);
        } else {
            compileList(args);
            at(e);
            emit(isMethod ? FjsProgram.CALL_METHOD : FjsProgram.CALL, args.size());
        }
    }

    private void compileUnary(Map<String, Object> e) {
        String op = (String) e.get('operator');
        Map<String, Object> arg = (Map<String, Object>) e.get('argument');
        if (op.equals('delete')) {
            compileExpr((Map<String, Object>) arg.get('object'));
            if (arg.get('computed') == true) {
                compileExpr((Map<String, Object>) arg.get('property'));
            } else {
                emit(FjsProgram.PUSH_CONST, constant(propName(arg)));
            }
            at(e);
            emit(FjsProgram.DELETE_PROP);
            return;
        }
        if (op.equals('typeof') && typeOf(arg).equals('Identifier') && bindingOf(arg) == null) {
            emit(FjsProgram.TYPEOF_GLOBAL, constant(arg.get('name')));
            return;
        }
        compileExpr(arg);
        at(e);
        if (op.equals('-')) {
            emit(FjsProgram.NEG);
        } else if (op.equals('+')) {
            emit(FjsProgram.PLUS);
        } else if (op.equals('!')) {
            emit(FjsProgram.LOGICAL_NOT);
        } else {
            emit(FjsProgram.TYPEOF);
        }
    }

    private static Integer binaryOp(String op) {
        switch on op {
            when '+' {
                return FjsProgram.ADD;
            }
            when '-' {
                return FjsProgram.SUB;
            }
            when '*' {
                return FjsProgram.MUL;
            }
            when '/' {
                return FjsProgram.DIV;
            }
            when '%' {
                return FjsProgram.MOD;
            }
            when '**' {
                return FjsProgram.POW;
            }
            when '<' {
                return FjsProgram.LT;
            }
            when '>' {
                return FjsProgram.GT;
            }
            when '<=' {
                return FjsProgram.LE;
            }
            when '>=' {
                return FjsProgram.GE;
            }
            when '===' {
                return FjsProgram.SEQ;
            }
            when '!==' {
                return FjsProgram.SNE;
            }
            when '==' {
                return FjsProgram.EQ;
            }
            when '!=' {
                return FjsProgram.NE;
            }
            when 'in' {
                return FjsProgram.HAS_PROP;
            }
            when 'instanceof' {
                return FjsProgram.INSTANCE_OF;
            }
        }
        throw new FjsException('Internal error: unsupported operator ' + op);
    }

    private void compileAssignment(Map<String, Object> e) {
        String op = (String) e.get('operator');
        Map<String, Object> left = (Map<String, Object>) e.get('left');
        Map<String, Object> right = (Map<String, Object>) e.get('right');
        Boolean logical = op.equals('||=') || op.equals('&&=') || op.equals('??=');
        Integer keepJump = op.equals('||=') ? FjsProgram.JUMP_IF_TRUE_KEEP
            : (op.equals('&&=') ? FjsProgram.JUMP_IF_FALSE_KEEP : FjsProgram.JUMP_IF_NOT_NULLISH_KEEP);
        Integer arith = op.equals('=') || logical ? null : binaryOp(op.substring(0, op.length() - 1));
        if (typeOf(left).equals('Identifier')) {
            FjsAnalyzer.Binding b = bindingOf(left);
            if (op.equals('=')) {
                compileExpr(right);
            } else if (logical) {
                Label endL = new Label();
                loadBinding(b);
                emitJump(keepJump, endL);
                compileExpr(right);
                emit(FjsProgram.DUP);
                at(e);
                assignBinding(b);
                place(endL);
                return;
            } else {
                loadBinding(b);
                compileExpr(right);
                at(e);
                emit(arith);
            }
            emit(FjsProgram.DUP);
            at(e);
            assignBinding(b);
            return;
        }
        // obj.prop or obj[key]
        Boolean computed = left.get('computed') == true;
        compileExpr((Map<String, Object>) left.get('object'));
        if (computed) {
            compileExpr((Map<String, Object>) left.get('property'));
        }
        Integer nameK = computed ? null : constant(propName(left));
        if (op.equals('=')) {
            compileExpr(right);
            at(e);
            emitSet(computed, nameK);
            return;
        }
        emit(computed ? FjsProgram.DUP2 : FjsProgram.DUP);
        at(left);
        if (computed) {
            emit(FjsProgram.GET_PROP);
        } else {
            emit(FjsProgram.GET_PROP_K, nameK);
        }
        if (logical) {
            Label keepL = new Label();
            Label endL = new Label();
            emitJump(keepJump, keepL);
            compileExpr(right);
            at(e);
            emitSet(computed, nameK);
            emitJump(FjsProgram.JUMP, endL);
            place(keepL);
            emit(FjsProgram.POP_UNDER, computed ? 2 : 1);
            place(endL);
            return;
        }
        compileExpr(right);
        at(e);
        emit(arith);
        emitSet(computed, nameK);
    }

    private void emitSet(Boolean computed, Integer nameK) {
        if (computed) {
            emit(FjsProgram.SET_PROP);
        } else {
            emit(FjsProgram.SET_PROP_K, nameK);
        }
    }

    private void compileUpdate(Map<String, Object> e) {
        Boolean prefix = e.get('prefix') == true;
        Integer op = '++'.equals(e.get('operator')) ? FjsProgram.INC : FjsProgram.DEC;
        Map<String, Object> arg = (Map<String, Object>) e.get('argument');
        if (typeOf(arg).equals('Identifier')) {
            FjsAnalyzer.Binding b = bindingOf(arg);
            loadBinding(b);
            at(e);
            if (prefix) {
                emit(op);
                emit(FjsProgram.DUP);
            } else {
                emit(FjsProgram.TO_NUMERIC);
                emit(FjsProgram.DUP);
                emit(op);
            }
            assignBinding(b);
            return;
        }
        Boolean computed = arg.get('computed') == true;
        compileExpr((Map<String, Object>) arg.get('object'));
        if (computed) {
            compileExpr((Map<String, Object>) arg.get('property'));
        }
        Integer nameK = computed ? null : constant(propName(arg));
        emit(computed ? FjsProgram.DUP2 : FjsProgram.DUP);
        at(e);
        if (computed) {
            emit(FjsProgram.GET_PROP);
        } else {
            emit(FjsProgram.GET_PROP_K, nameK);
        }
        if (prefix) {
            emit(op);
            emitSet(computed, nameK);
            return;
        }
        Integer temp = allocTemp();
        emit(FjsProgram.TO_NUMERIC);
        emit(FjsProgram.STORE_LOCAL, temp);
        emit(FjsProgram.LOAD_LOCAL, temp);
        emit(op);
        emitSet(computed, nameK);
        emit(FjsProgram.POP);
        emit(FjsProgram.LOAD_LOCAL, temp);
    }
}
