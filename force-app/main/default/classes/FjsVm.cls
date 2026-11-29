/**
 * A stack-based virtual machine. It keeps its own value stack and its own stack of function frames.
 * Calling a lambda only pushes a frame; it does not call Apex methods recursively.
 * When a builtin calls back into a lambda (map and so on), the VM runs nested.
 */
public with sharing class FjsVm {
    public class Closure {
        public FjsProgram.FnProto fn;
        public Env env;
        public Closure(FjsProgram.FnProto fn, Env env) {
            this.fn = fn;
            this.env = env;
        }
    }

    public class Env {
        public Object[] vars;
        public Env parent;
        public Env(Integer size, Env parent) {
            vars = new Object[size];
            for (Integer i = 0; i < size; i++) {
                vars[i] = FjsValues.TDZ;
            }
            this.parent = parent;
        }
    }

    public class Iter {
        public List<Object> items;
        public Integer i = 0;
    }

    private class Frame {
        FjsProgram.FnProto fn;
        Integer pc = 0;
        Object[] locals;
        Env env;
        Integer base;
        Integer handlerBase;
    }

    private class Handler {
        Boolean pushException = false;
        Integer frameDepth;
        Integer target;
        Integer sp;
        Env env;
    }

    public static final Integer CHECK_INTERVAL = 1024;

    private FjsProgram program;
    private Map<String, Object> hostNames;
    private Map<String, Object> builtins;
    private List<Object> stack = new List<Object>();
    private Integer sp = 0;
    private List<Frame> frames = new List<Frame>();
    private List<Handler> handlers = new List<Handler>();
    private Integer steps = 0;
    private Integer nextCheck = CHECK_INTERVAL;
    private Integer maxSteps;
    private Integer maxDepth;

    public FjsVm(FjsProgram program, Map<String, Object> hostNames, Integer maxSteps, Integer maxDepth) {
        this.program = program;
        this.hostNames = hostNames;
        this.builtins = FjsBuiltins.globals();
        this.maxSteps = maxSteps;
        this.maxDepth = maxDepth;
    }

    /** Runs the program to the end and returns the top-level result. */
    public Object runMain() {
        pushFrame(new Closure(program.fns[0], null), new List<Object>());
        return execute(0);
    }

    /** Calls a function value from a builtin. */
    public Object callFunction(Object fnValue, Object thisArg, List<Object> args) {
        if (fnValue instanceof FjsBuiltins.Fn) {
            return FjsBuiltins.invoke(this, (FjsBuiltins.Fn) fnValue, thisArg, args);
        }
        if (fnValue instanceof FjsMarshal.HostFn) {
            return FjsMarshal.callHost((FjsMarshal.HostFn) fnValue, args);
        }
        if (fnValue instanceof Closure) {
            Integer depth = frames.size();
            pushFrame((Closure) fnValue, args);
            return execute(depth);
        }
        throw FjsError.typeError('Called a value that is not a function');
    }

    private void push(Object v) {
        if (sp < stack.size()) {
            stack[sp] = v;
        } else {
            stack.add(v);
        }
        sp++;
    }

    private Object pop() {
        sp--;
        return stack[sp];
    }

    private List<Object> popArgs(Integer argc) {
        List<Object> args = new List<Object>();
        Integer fromIdx = sp - argc;
        for (Integer i = fromIdx; i < sp; i++) {
            args.add(stack[i]);
        }
        sp = fromIdx;
        return args;
    }

    private Frame pushFrame(Closure c, List<Object> args) {
        if (frames.size() >= maxDepth) {
            throw FjsError.rangeError('Function calls are nested too deeply (the limit is ' + maxDepth + ')');
        }
        Frame fr = new Frame();
        fr.fn = c.fn;
        fr.locals = new Object[c.fn.numSlots];
        Integer pc = c.fn.paramCount;
        for (Integer i = 0; i < pc; i++) {
            fr.locals[i] = i < args.size() ? args[i] : FjsValues.UNDEFINED;
        }
        fr.env = c.env;
        fr.base = sp;
        fr.handlerBase = handlers.size();
        frames.add(fr);
        return fr;
    }

    private void checkBudget(Frame f, Integer pc) {
        nextCheck = steps + CHECK_INTERVAL;
        if (steps > maxSteps) {
            throw budgetError('Exceeded the instruction limit (' + maxSteps + ')', f, pc);
        }
        try {
            FjsBudget.check();
        } catch (FjsException e) {
            throw budgetError(e.getMessage(), f, pc);
        }
    }

    /** Checks the budget, for example just before finishing normally. */
    public void checkBudgetNow() {
        if (steps > maxSteps) {
            throw FjsBudget.exceeded('Exceeded the instruction limit (' + maxSteps + ')');
        }
        FjsBudget.check();
    }

    private FjsException budgetError(String message, Frame f, Integer pc) {
        Integer offset = pc < f.fn.pos.size() ? f.fn.pos[pc] : null;
        List<Integer> lc = program.lineCol(offset);
        FjsException e = new FjsException(message + ' (' + lc[0] + ':' + lc[1] + ')');
        e.errorKind = 'BudgetExceeded';
        e.externalCalled = FjsBudget.externalCalled;
        e.line = lc[0];
        e.col = lc[1];
        return e;
    }

    private List<String> captureTrace(Integer topPc) {
        List<String> trace = new List<String>();
        for (Integer i = frames.size() - 1; i >= 0; i--) {
            Frame fr = frames[i];
            Integer pc = i == frames.size() - 1 ? topPc : fr.pc - 1;
            Integer offset = pc >= 0 && pc < fr.fn.pos.size() ? fr.fn.pos[pc] : null;
            List<Integer> lc = program.lineCol(offset);
            String location = 'script:' + lc[0] + ':' + lc[1];
            if (i == 0) {
                trace.add('at ' + location);
            } else {
                trace.add('at ' + (fr.fn.name == null ? '<anonymous>' : fr.fn.name) + ' (' + location + ')');
            }
            if (trace.size() >= 20) {
                break;
            }
        }
        return trace;
    }

    private Object execute(Integer stopDepth) {
        Frame f = frames[frames.size() - 1];
        List<Integer> code = f.fn.code;
        List<Object> consts = f.fn.consts;
        Object[] locals = f.locals;
        Integer pc = f.pc;
        Integer opPc = pc;
        while (true) {
            try {
                while (true) {
                    opPc = pc;
                    steps++;
                    if (steps >= nextCheck) {
                        checkBudget(f, pc);
                    }
                    Integer op = code[pc++];
                    switch on op {
                        when 1 {
                            push(consts[code[pc++]]);
                        }
                        when 2 {
                            push(FjsValues.UNDEFINED);
                        }
                        when 3 {
                            sp--;
                        }
                        when 4 {
                            push(stack[sp - 1]);
                        }
                        when 5 {
                            push(stack[sp - 2]);
                            push(stack[sp - 2]);
                        }
                        when 6 {
                            Integer n = code[pc++];
                            Object v = pop();
                            sp -= n;
                            push(v);
                        }
                        when 7 {
                            push(locals[code[pc++]]);
                        }
                        when 8 {
                            Object v = locals[code[pc++]];
                            Integer k = code[pc++];
                            if (v === FjsValues.TDZ) {
                                throw FjsError.referenceError('Read "' + consts[k] + '" before initialization');
                            }
                            push(v);
                        }
                        when 9 {
                            locals[code[pc++]] = pop();
                        }
                        when 10 {
                            Integer s = code[pc++];
                            Integer k = code[pc++];
                            if (locals[s] === FjsValues.TDZ) {
                                throw FjsError.referenceError('Assigned to "' + consts[k] + '" before initialization');
                            }
                            locals[s] = pop();
                        }
                        when 11 {
                            locals[code[pc++]] = FjsValues.TDZ;
                        }
                        when 12 {
                            Integer h = code[pc++];
                            Integer idx = code[pc++];
                            Integer k = code[pc++];
                            Env e = f.env;
                            for (Integer i = 0; i < h; i++) {
                                e = e.parent;
                            }
                            Object v = e.vars[idx];
                            if (v === FjsValues.TDZ) {
                                throw FjsError.referenceError('Read "' + consts[k] + '" before initialization');
                            }
                            push(v);
                        }
                        when 13, 14 {
                            Integer h = code[pc++];
                            Integer idx = code[pc++];
                            Env e = f.env;
                            for (Integer i = 0; i < h; i++) {
                                e = e.parent;
                            }
                            if (op == 14) {
                                Integer k = code[pc++];
                                if (e.vars[idx] === FjsValues.TDZ) {
                                    throw FjsError.referenceError('Assigned to "' + consts[k] + '" before initialization');
                                }
                            }
                            e.vars[idx] = pop();
                        }
                        when 15, 16 {
                            String name = (String) consts[code[pc++]];
                            if (builtins.containsKey(name)) {
                                Object v = builtins.get(name);
                                push(op == 15 ? v : FjsValues.typeOf(v));
                            } else if (hostNames.containsKey(name)) {
                                Object v = hostNames.get(name);
                                push(op == 15 ? v : FjsValues.typeOf(v));
                            } else if (op == 16) {
                                push('undefined');
                            } else {
                                throw FjsError.referenceError('"' + name + '" is not defined');
                            }
                        }
                        when 17 {
                            f.env = new Env(code[pc++], f.env);
                        }
                        when 18 {
                            f.env = f.env.parent;
                        }
                        when 19 {
                            Env copy = new Env(0, f.env.parent);
                            copy.vars = f.env.vars.clone();
                            f.env = copy;
                        }
                        when 20 {
                            Object b = pop();
                            Object a = pop();
                            push(FjsValues.add(a, b));
                        }
                        when 21, 22, 23, 24, 25 {
                            Object b = pop();
                            Object a = pop();
                            String o = op == 21 ? '-' : (op == 22 ? '*' : (op == 23 ? '/' : (op == 24 ? '%' : '**')));
                            push(FjsValues.arith(o, a, b));
                        }
                        when 26 {
                            push(FjsValues.negate(pop()));
                        }
                        when 27 {
                            push(FjsValues.plus(pop()));
                        }
                        when 28 {
                            push(!FjsValues.toBoolean(pop()));
                        }
                        when 29 {
                            push(FjsValues.typeOf(pop()));
                        }
                        when 30, 31, 32, 33 {
                            Object b = pop();
                            Object a = pop();
                            String o = op == 30 ? '<' : (op == 31 ? '>' : (op == 32 ? '<=' : '>='));
                            Integer c = FjsValues.compare(a, b, o);
                            Boolean r;
                            if (c == 2) {
                                r = false;
                            } else if (op == 30) {
                                r = c < 0;
                            } else if (op == 31) {
                                r = c > 0;
                            } else if (op == 32) {
                                r = c <= 0;
                            } else {
                                r = c >= 0;
                            }
                            push(r);
                        }
                        when 34, 35 {
                            Object b = pop();
                            Object a = pop();
                            Boolean r = FjsValues.strictEquals(a, b);
                            push(op == 34 ? r : !r);
                        }
                        when 36, 37 {
                            Object b = pop();
                            Object a = pop();
                            Boolean r = FjsValues.looseEquals(a, b);
                            push(op == 36 ? r : !r);
                        }
                        when 38 {
                            Object obj = pop();
                            Object key = pop();
                            push(FjsValues.hasProperty(obj, key));
                        }
                        when 39 {
                            Object ctor = pop();
                            Object v = pop();
                            push(FjsValues.isInstanceOf(v, ctor));
                        }
                        when 40 {
                            push(FjsValues.increment(pop(), 1));
                        }
                        when 41 {
                            push(FjsValues.increment(pop(), -1));
                        }
                        when 42 {
                            Object v = stack[sp - 1];
                            if (!FjsValues.isNumber(v)) {
                                throw FjsError.typeError('++ and -- can only be used on numbers (got ' + FjsValues.typeOf(v) + ')');
                            }
                        }
                        when 43 {
                            pc = code[pc];
                        }
                        when 44 {
                            Integer t = code[pc++];
                            if (!FjsValues.toBoolean(pop())) {
                                pc = t;
                            }
                        }
                        when 45 {
                            Integer t = code[pc++];
                            if (FjsValues.toBoolean(pop())) {
                                pc = t;
                            }
                        }
                        when 46, 47, 48 {
                            Integer t = code[pc++];
                            Object v = stack[sp - 1];
                            Boolean jump = op == 46 ? !FjsValues.toBoolean(v)
                                : (op == 47 ? FjsValues.toBoolean(v) : !FjsValues.isNullish(v));
                            if (jump) {
                                pc = t;
                            } else {
                                sp--;
                            }
                        }
                        when 49 {
                            Integer t = code[pc++];
                            if (FjsValues.isNullish(stack[sp - 1])) {
                                stack[sp - 1] = FjsValues.UNDEFINED;
                                pc = t;
                            }
                        }
                        when 50 {
                            Integer t = code[pc++];
                            if (FjsValues.isNullish(stack[sp - 1])) {
                                sp -= 2;
                                push(FjsValues.UNDEFINED);
                                pc = t;
                            }
                        }
                        when 51 {
                            push(new List<Object>());
                        }
                        when 52 {
                            Object v = pop();
                            ((List<Object>) stack[sp - 1]).add(v);
                        }
                        when 53 {
                            Object v = pop();
                            List<Object> items = FjsBuiltins.iterate(v, 'spread');
                            FjsBudget.step(items.size());
                            ((List<Object>) stack[sp - 1]).addAll(items);
                        }
                        when 54 {
                            push(new Map<String, Object>());
                        }
                        when 55 {
                            Object v = pop();
                            Object key = pop();
                            ((Map<String, Object>) stack[sp - 1]).put(FjsValues.toKey(key), v);
                        }
                        when 56 {
                            Object src = pop();
                            spreadInto((Map<String, Object>) stack[sp - 1], src);
                        }
                        when 57 {
                            String key = (String) consts[code[pc++]];
                            stack[sp - 1] = FjsValues.getProp(stack[sp - 1], key);
                        }
                        when 58 {
                            Object key = pop();
                            stack[sp - 1] = FjsValues.getProp(stack[sp - 1], key);
                        }
                        when 59 {
                            String key = (String) consts[code[pc++]];
                            Object v = pop();
                            Object obj = pop();
                            push(FjsValues.setProp(obj, key, v));
                        }
                        when 60 {
                            Object v = pop();
                            Object key = pop();
                            Object obj = pop();
                            push(FjsValues.setProp(obj, key, v));
                        }
                        when 61, 62, 63, 64 {
                            List<Object> args;
                            if (op == 61 || op == 62) {
                                args = popArgs(code[pc++]);
                            } else {
                                args = (List<Object>) pop();
                            }
                            Object callee = pop();
                            Object receiver = (op == 62 || op == 64) ? pop() : FjsValues.UNDEFINED;
                            f.pc = pc;
                            if (callee instanceof Closure) {
                                f = pushFrame((Closure) callee, args);
                                code = f.fn.code;
                                consts = f.fn.consts;
                                locals = f.locals;
                                pc = 0;
                            } else if (callee instanceof FjsBuiltins.Fn) {
                                push(FjsBuiltins.invoke(this, (FjsBuiltins.Fn) callee, receiver, args));
                            } else if (callee instanceof FjsMarshal.HostFn) {
                                push(FjsMarshal.callHost((FjsMarshal.HostFn) callee, args));
                            } else {
                                throw FjsError.typeError('Called a value that is not a function (' + FjsValues.typeOf(callee) + ')');
                            }
                        }
                        when 65, 66 {
                            List<Object> args = op == 65 ? popArgs(code[pc++]) : (List<Object>) pop();
                            Object callee = pop();
                            f.pc = pc;
                            push(FjsBuiltins.construct(callee, args));
                        }
                        when 67 {
                            push(new Closure(program.fns[code[pc++]], f.env));
                        }
                        when 68, 69 {
                            Object result = op == 68 ? pop() : FjsValues.UNDEFINED;
                            Frame done = frames.remove(frames.size() - 1);
                            sp = done.base;
                            while (handlers.size() > done.handlerBase) {
                                handlers.remove(handlers.size() - 1);
                            }
                            if (frames.size() == stopDepth) {
                                return result;
                            }
                            f = frames[frames.size() - 1];
                            code = f.fn.code;
                            consts = f.fn.consts;
                            locals = f.locals;
                            pc = f.pc;
                            push(result);
                        }
                        when 70 {
                            Object v = pop();
                            throw FjsError.raise(v);
                        }
                        when 71, 76 {
                            Handler h = new Handler();
                            h.pushException = op == 76;
                            h.frameDepth = frames.size();
                            h.target = code[pc++];
                            h.sp = sp;
                            h.env = f.env;
                            handlers.add(h);
                        }
                        when 72 {
                            handlers.remove(handlers.size() - 1);
                        }
                        when 73 {
                            Iter it = new Iter();
                            it.items = FjsBuiltins.iterate(pop(), 'for...of');
                            push(it);
                        }
                        when 74 {
                            Integer t = code[pc++];
                            Iter it = (Iter) stack[sp - 1];
                            if (it.i < it.items.size()) {
                                push(it.items[it.i]);
                                it.i++;
                            } else {
                                sp--;
                                pc = t;
                            }
                        }
                        when 77 {
                            Object v = pop();
                            if (v instanceof FjsError.ThrowException) {
                                throw (FjsError.ThrowException) v;
                            }
                            throw FjsError.raise(v);
                        }
                        when 75 {
                            Integer n = code[pc++];
                            List<String> parts = new List<String>();
                            for (Integer i = sp - n; i < sp; i++) {
                                parts.add(FjsValues.toStr(stack[i]));
                            }
                            sp -= n;
                            push(String.join(parts, ''));
                        }
                        when else {
                            throw new FjsException('Internal error: unknown instruction ' + op);
                        }
                    }
                }
            } catch (FjsError.ThrowException ex) {
                f.pc = opPc;
                if (ex.trace == null) {
                    ex.trace = captureTrace(opPc);
                    ex.offset = opPc < f.fn.pos.size() ? f.fn.pos[opPc] : null;
                }
                Handler h = null;
                if (!handlers.isEmpty() && handlers[handlers.size() - 1].frameDepth > stopDepth) {
                    h = handlers.remove(handlers.size() - 1);
                }
                if (h == null) {
                    // Cannot be caught inside this nested run. Cleans up the frames and propagates outward
                    while (frames.size() > stopDepth) {
                        Frame done = frames.remove(frames.size() - 1);
                        sp = done.base;
                    }
                    throw ex;
                }
                while (frames.size() > h.frameDepth) {
                    frames.remove(frames.size() - 1);
                }
                f = frames[frames.size() - 1];
                code = f.fn.code;
                consts = f.fn.consts;
                locals = f.locals;
                sp = h.sp;
                f.env = h.env;
                push(h.pushException ? (Object) ex : ex.value);
                pc = h.target;
            }
        }
        return null;
    }

    private void spreadInto(Map<String, Object> target, Object src) {
        if (FjsValues.isNullish(src)) {
            return;
        }
        if (src instanceof Map<String, Object>) {
            target.putAll((Map<String, Object>) src);
        } else if (FjsValues.isRecord(src)) {
            target.putAll(FjsRecords.toPlain((SObject) src));
        } else if (src instanceof List<Object>) {
            List<Object> l = (List<Object>) src;
            for (Integer i = 0; i < l.size(); i++) {
                target.put(String.valueOf(i), l[i]);
            }
        } else if (src instanceof String) {
            String s = (String) src;
            for (Integer i = 0; i < s.length(); i++) {
                target.put(String.valueOf(i), s.substring(i, i + 1));
            }
        } else if (src instanceof FjsError) {
            target.putAll(((FjsError) src).props);
        }
    }
}
