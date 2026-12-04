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
        // Iterating a Map or Set (advances by position without a snapshot, so that additions and deletions during iteration are reflected)
        public FjsCollections.Base coll;
        public Integer i = 0;
    }

    // Iteration state for map, filter and the like. Held by the dedicated iteration frame
    private class IterState {
        Integer kind;
        // The array the method was called on (passed to the callback), and its elements
        FjsArray arr;
        List<Object> items;
        Integer len;
        Integer i = 0;
        Closure cb;
        List<Object> out;
        Object acc;
        Object cur;
        String name;
        // The callback frame. Reused during one map call and the like (safe to reuse, because captured variables live in environments, not frames)
        Frame cbFrame;
        // State of the merge sort for sort. Merges items into buf and swaps them after each pass
        List<Object> target;
        List<Object> buf;
        Integer undefCount;
        Integer width;
        Integer lo;
        Integer mid;
        Integer hi;
        Integer j;
        Integer k;
    }

    private class Frame {
        // Set only for dedicated iteration frames (fn is null)
        IterState iter;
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
    // Names supplied by the host: registered functions and defined values (held by the runtime, the same table across runs), and the inputs of the run
    private Map<String, Object> hostNames;
    private Map<String, Object> inputNames;
    // Whether a run is in progress (when run is called on the same runtime from inside an external function, this VM is not used)
    public Boolean busy = false;
    private Map<String, Object> builtins;
    private List<Object> stack = new List<Object>();
    private Integer sp = 0;
    private List<Frame> frames = new List<Frame>();
    private List<Handler> handlers = new List<Handler>();
    private Integer steps = 0;
    // If the first registered adapter is the standard record adapter, record reads go straight to it (the precedence by registration order is unchanged)
    // The number of elements advanced by dedicated iteration frames. Passed to FjsQuota in batches
    private Integer iterWork = 0;
    private static final Integer ITER_WORK_BATCH = 64;
    private Integer nextCheck = CHECK_INTERVAL;
    // The maximum depth of function calls (exceeding it is a RangeError scripts can catch)
    public static final Integer MAX_DEPTH = 200;

    public FjsVm(FjsProgram program, Map<String, Object> hostNames) {
        this.builtins = FjsBuiltins.globals();
        reset(program, hostNames, null);
    }

    /** Resets to the initial state for the next run (the stack and frame arrays keep their allocated storage). */
    public void reset(FjsProgram program, Map<String, Object> hostNames, Map<String, Object> inputNames) {
        this.program = program;
        this.hostNames = hostNames;
        this.inputNames = inputNames;
        sp = 0;
        frames.clear();
        handlers.clear();
        steps = 0;
        nextCheck = CHECK_INTERVAL;
        iterWork = 0;
    }

    private void countIterWork() {
        iterWork++;
        if (iterWork >= ITER_WORK_BATCH) {
            FjsQuota.step(iterWork);
            iterWork = 0;
        }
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
        if (frames.size() >= MAX_DEPTH) {
            throw FjsError.rangeError('Function calls are nested too deeply (the limit is ' + MAX_DEPTH + ')');
        }
        Frame fr = new Frame();
        fr.fn = c.fn;
        fr.locals = new Object[c.fn.numSlots];
        Integer pc = c.fn.paramCount;
        for (Integer i = 0; i < pc; i++) {
            fr.locals[i] = i < args.size() ? args[i] : FjsValues.UNDEFINED;
        }
        if (c.fn.restSlot >= 0) {
            List<Object> rest = new List<Object>();
            for (Integer i = pc; i < args.size(); i++) {
                rest.add(args[i]);
            }
            fr.locals[c.fn.restSlot] = new FjsArray(rest);
        }
        fr.env = c.env;
        fr.base = sp;
        fr.handlerBase = handlers.size();
        frames.add(fr);
        return fr;
    }

    private Frame pushCallbackFrame(Closure c, Object a0, Object a1, Object a2, Object a3, Integer argc) {
        if (frames.size() >= MAX_DEPTH) {
            throw FjsError.rangeError('Function calls are nested too deeply (the limit is ' + MAX_DEPTH + ')');
        }
        Frame fr = new Frame();
        fr.fn = c.fn;
        Object[] locals = new Object[c.fn.numSlots];
        Integer pcount = c.fn.paramCount;
        for (Integer i = 0; i < pcount; i++) {
            Object v = i >= argc ? FjsValues.UNDEFINED : (i == 0 ? a0 : (i == 1 ? a1 : (i == 2 ? a2 : a3)));
            locals[i] = v;
        }
        if (c.fn.restSlot >= 0) {
            locals[c.fn.restSlot] = restArgs(pcount, a0, a1, a2, a3, argc);
        }
        fr.locals = locals;
        fr.env = c.env;
        fr.base = sp;
        fr.handlerBase = handlers.size();
        frames.add(fr);
        return fr;
    }

    // The arguments beyond the parameters, for a callback with a rest parameter
    private static FjsArray restArgs(Integer pcount, Object a0, Object a1, Object a2, Object a3, Integer argc) {
        List<Object> rest = new List<Object>();
        for (Integer i = pcount; i < argc; i++) {
            rest.add(i == 0 ? a0 : (i == 1 ? a1 : (i == 2 ? a2 : a3)));
        }
        return new FjsArray(rest);
    }

    /** Whether the array method can start in a dedicated iteration frame. If so, starts it and returns the next frame to run; otherwise null. */
    private Frame tryStartIteration(FjsBuiltins.Fn fnValue, Object receiver, List<Object> args) {
        Boolean sorting = fnValue.id == FjsBuiltins.A_SORT || fnValue.id == FjsBuiltins.A_TOSORTED;
        if (!(sorting || FjsBuiltins.isIterationMethod(fnValue.id)) || !(receiver instanceof FjsArray) || args.isEmpty() || !(args[0] instanceof Closure)) {
            return null;
        }
        FjsArray arr = (FjsArray) receiver;
        if (fnValue.id == FjsBuiltins.A_SORT) {
            return startSort(arr, (Closure) args[0]);
        }
        if (fnValue.id == FjsBuiltins.A_TOSORTED) {
            // Sorts a copy, so the array itself may be read-only
            return startSort(new FjsArray(new List<Object>(arr.items)), (Closure) args[0]);
        }
        // Other callbacks with a rest parameter take the general path, which passes the arguments as a list
        if (((Closure) args[0]).fn.restSlot >= 0) {
            return null;
        }
        List<Object> items = arr.items;
        IterState s = new IterState();
        s.kind = fnValue.id;
        s.name = fnValue.name;
        s.arr = arr;
        s.items = items;
        s.len = items.size();
        s.cb = (Closure) args[0];
        s.out = new List<Object>();
        if (s.kind == FjsBuiltins.A_REDUCE) {
            if (args.size() >= 2) {
                s.acc = args[1];
            } else {
                if (s.len == 0) {
                    throw FjsError.typeError('reduce of an empty array needs an initial value');
                }
                s.acc = items[0];
                s.i = 1;
            }
        }
        Frame itf = new Frame();
        itf.iter = s;
        itf.base = sp;
        itf.handlerBase = handlers.size();
        frames.add(itf);
        return advanceIteration(itf, null, false);
    }

    // ---- sort and toSorted with a script function as the comparator (a stable bottom-up merge sort; each comparison
    // enters the comparator frame and continues when it returns). FjsBuiltins.sortItems merges in the same order ----

    private Frame startSort(FjsArray arr, Closure cb) {
        if (arr.readOnly) {
            // An immutable array. The builtins raise the error
            return null;
        }
        List<Object> target = arr.items;
        IterState s = new IterState();
        s.kind = FjsBuiltins.A_SORT;
        s.name = 'sort';
        s.cb = cb;
        s.arr = arr;
        s.target = target;
        s.items = new List<Object>();
        s.undefCount = 0;
        // As in ECMAScript, undefined is not compared and goes to the end
        for (Object v : target) {
            if (v instanceof FjsValues.Undefined) {
                s.undefCount++;
            } else {
                s.items.add(v);
            }
        }
        s.len = s.items.size();
        s.buf = new List<Object>(s.items);
        s.width = 1;
        s.lo = 0;
        setupRun(s);
        Frame itf = new Frame();
        itf.iter = s;
        itf.base = sp;
        itf.handlerBase = handlers.size();
        frames.add(itf);
        return advanceSort(itf, null, false);
    }

    private void setupRun(IterState s) {
        s.mid = Math.min(s.lo + s.width, s.len);
        s.hi = Math.min(s.lo + 2 * s.width, s.len);
        s.i = s.lo;
        s.j = s.mid;
        s.k = s.lo;
    }

    private Frame advanceSort(Frame itf, Object result, Boolean hasResult) {
        IterState s = itf.iter;
        List<Object> items = s.items;
        List<Object> buf = s.buf;
        if (hasResult) {
            Boolean takeRight;
            if (result instanceof Integer) {
                takeRight = (Integer) result > 0;
            } else {
                Object n = FjsBuiltins.toNumber(result);
                takeRight = n instanceof FjsValues.NonFinite ? ((FjsValues.NonFinite) n).sign > 0 : (Decimal) n > 0;
            }
            if (takeRight) {
                buf[s.k++] = items[s.j++];
            } else {
                buf[s.k++] = items[s.i++];
            }
        }
        while (s.width < s.len) {
            if (s.i < s.mid && s.j < s.hi) {
                countIterWork();
                return enterCallback(s, items[s.i], items[s.j]);
            }
            while (s.i < s.mid) {
                buf[s.k++] = items[s.i++];
            }
            while (s.j < s.hi) {
                buf[s.k++] = items[s.j++];
            }
            s.lo += 2 * s.width;
            if (s.lo >= s.len) {
                s.items = buf;
                s.buf = items;
                items = s.items;
                buf = s.buf;
                s.width *= 2;
                s.lo = 0;
            }
            setupRun(s);
        }
        List<Object> target = s.target;
        for (Integer x = 0; x < s.len; x++) {
            target[x] = items[x];
        }
        for (Integer x = s.len; x < s.len + s.undefCount && x < target.size(); x++) {
            target[x] = FjsValues.UNDEFINED;
        }
        return finishIteration(itf, s.arr);
    }

    /** Enters the comparator frame (two arguments; the frame is reused). */
    private Frame enterCallback(IterState s, Object a0, Object a1) {
        Frame fr = s.cbFrame;
        if (fr == null) {
            fr = pushCallbackFrame(s.cb, a0, a1, null, null, 2);
            s.cbFrame = fr;
            return fr;
        }
        fr.pc = 0;
        fr.env = s.cb.env;
        fr.base = sp;
        fr.handlerBase = handlers.size();
        Object[] lv = fr.locals;
        Integer pcount = s.cb.fn.paramCount;
        if (pcount > 0) { lv[0] = a0; }
        if (pcount > 1) { lv[1] = a1; }
        for (Integer pi = 2; pi < pcount; pi++) {
            lv[pi] = FjsValues.UNDEFINED;
        }
        if (s.cb.fn.restSlot >= 0) {
            lv[s.cb.fn.restSlot] = restArgs(pcount, a0, a1, null, null, 2);
        }
        frames.add(fr);
        return fr;
    }

    /** Advances the iteration by one step. Returns the callback frame if a callback is to be called, or the caller's frame when done. */
    private Frame advanceIteration(Frame itf, Object result, Boolean hasResult) {
        IterState s = itf.iter;
        Integer k = s.kind;
        if (k == FjsBuiltins.A_SORT) {
            return advanceSort(itf, result, hasResult);
        }
        if (hasResult) {
            if (k == FjsBuiltins.A_MAP) {
                s.out.add(result);
            } else if (k == FjsBuiltins.A_FILTER) {
                if (FjsValues.toBoolean(result)) {
                    s.out.add(s.cur);
                }
            } else if (k == FjsBuiltins.A_REDUCE) {
                s.acc = result;
            } else if (k == FjsBuiltins.A_FIND) {
                if (FjsValues.toBoolean(result)) {
                    return finishIteration(itf, s.cur);
                }
            } else if (k == FjsBuiltins.A_FINDINDEX) {
                if (FjsValues.toBoolean(result)) {
                    return finishIteration(itf, s.i - 1);
                }
            } else if (k == FjsBuiltins.A_SOME) {
                if (FjsValues.toBoolean(result)) {
                    return finishIteration(itf, true);
                }
            } else if (k == FjsBuiltins.A_EVERY) {
                if (!FjsValues.toBoolean(result)) {
                    return finishIteration(itf, false);
                }
            } else if (k == FjsBuiltins.A_FLATMAP) {
                if (result instanceof FjsArray) {
                    s.out.addAll(((FjsArray) result).items);
                } else {
                    s.out.add(result);
                }
            }
        }
        while (s.i < s.len) {
            Integer idx = s.i;
            s.i++;
            countIterWork();
            if (idx >= s.items.size()) {
                // The array shrank midway. find and findIndex read the missing positions as undefined; the others skip them
                if (k == FjsBuiltins.A_MAP) {
                    s.out.add(FjsValues.UNDEFINED);
                    continue;
                }
                if (k != FjsBuiltins.A_FIND && k != FjsBuiltins.A_FINDINDEX) {
                    continue;
                }
                s.cur = FjsValues.UNDEFINED;
            } else {
                s.cur = s.items[idx];
            }
            Frame fr = s.cbFrame;
            if (fr == null) {
                if (k == FjsBuiltins.A_REDUCE) {
                    fr = pushCallbackFrame(s.cb, s.acc, s.cur, idx, s.arr, 4);
                } else {
                    fr = pushCallbackFrame(s.cb, s.cur, idx, s.arr, null, 3);
                }
                s.cbFrame = fr;
                return fr;
            }
            fr.pc = 0;
            fr.env = s.cb.env;
            fr.base = sp;
            fr.handlerBase = handlers.size();
            setCallbackArgs(s, fr.locals, idx);
            frames.add(fr);
            return fr;
        }
        Object done;
        if (k == FjsBuiltins.A_MAP || k == FjsBuiltins.A_FILTER || k == FjsBuiltins.A_FLATMAP) {
            done = new FjsArray(s.out);
        } else if (k == FjsBuiltins.A_REDUCE) {
            done = s.acc;
        } else if (k == FjsBuiltins.A_FINDINDEX) {
            done = -1;
        } else if (k == FjsBuiltins.A_SOME) {
            done = false;
        } else if (k == FjsBuiltins.A_EVERY) {
            done = true;
        } else {
            done = FjsValues.UNDEFINED;
        }
        return finishIteration(itf, done);
    }

    /** Puts the arguments for the next element into the reused callback frame (parameters that are not passed are reset to undefined). */
    private static void setCallbackArgs(IterState s, Object[] lv, Integer idx) {
        Integer pcount = s.cb.fn.paramCount;
        Integer argc;
        if (s.kind == FjsBuiltins.A_REDUCE) {
            if (pcount > 0) { lv[0] = s.acc; }
            if (pcount > 1) { lv[1] = s.cur; }
            if (pcount > 2) { lv[2] = idx; }
            if (pcount > 3) { lv[3] = s.arr; }
            argc = 4;
        } else {
            if (pcount > 0) { lv[0] = s.cur; }
            if (pcount > 1) { lv[1] = idx; }
            if (pcount > 2) { lv[2] = s.arr; }
            argc = 3;
        }
        for (Integer pi = argc; pi < pcount; pi++) {
            lv[pi] = FjsValues.UNDEFINED;
        }
    }

    private Frame finishIteration(Frame itf, Object value) {
        frames.remove(frames.size() - 1);
        sp = itf.base;
        push(value);
        return frames[frames.size() - 1];
    }

    private void checkQuota(Frame f, Integer pc) {
        nextCheck = steps + CHECK_INTERVAL;
        try {
            FjsQuota.checkInstructions(steps);
        } catch (FjsException e) {
            if (e.errorKind != 'QuotaExceeded') {
                // A quota policy that failed (ExternalError) ends the run with its own kind
                throw e;
            }
            throw quotaError(e.getMessage(), f, pc);
        }
    }

    /** Checks the quota, for example just before finishing normally. */
    /** The number of instructions executed since the last reset (exact). */
    public Integer instructions() {
        return steps;
    }

    public void checkQuotaNow() {
        FjsQuota.checkInstructions(steps);
    }

    private FjsException quotaError(String message, Frame f, Integer pc) {
        Integer offset = pc < f.fn.pos.size() ? f.fn.pos[pc] : null;
        List<Integer> lc = program.lineCol(offset);
        FjsException e = new FjsException(message + ' (' + lc[0] + ':' + lc[1] + ')');
        e.errorKind = 'QuotaExceeded';
        e.externalCalled = FjsQuota.externalCalled;
        e.line = lc[0];
        e.col = lc[1];
        return e;
    }

    private List<String> captureTrace(Integer topPc) {
        List<String> trace = new List<String>();
        for (Integer i = frames.size() - 1; i >= 0; i--) {
            Frame fr = frames[i];
            if (fr.iter != null) {
                trace.add('at ' + fr.iter.name + ' (builtin)');
                continue;
            }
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
                        checkQuota(f, pc);
                    }
                    Integer op = code[pc++];
                    // Frequently used instructions come first (Apex switch compares from the top, so later instructions are slower)
                    switch on op {
                        when 7 {
                            Object v = locals[code[pc++]];
                            if (sp < stack.size()) {
                                stack[sp] = v;
                            } else {
                                stack.add(v);
                            }
                            sp++;
                        }
                        when 1 {
                            Object v = consts[code[pc++]];
                            if (sp < stack.size()) {
                                stack[sp] = v;
                            } else {
                                stack.add(v);
                            }
                            sp++;
                        }
                        when 57 {
                            String key = (String) consts[code[pc++]];
                            Object o = stack[sp - 1];
                            if (o instanceof FjsObject) {
                                Map<String, Object> m = ((FjsObject) o).props;
                                Object v = m.get(key);
                                if (v == null && !m.containsKey(key)) {
                                    v = FjsValues.UNDEFINED;
                                }
                                stack[sp - 1] = v;
                            } else if (o instanceof String && !key.isNumeric()) {
                                // String methods and length (indexes are read by the generic path below)
                                stack[sp - 1] = key.equals('length') ? (Object) ((String) o).length() : FjsBuiltins.stringMethod(key);
                            } else if (o instanceof FjsCollections.Base) {
                                stack[sp - 1] = key.equals('size') ? (Object) ((FjsCollections.Base) o).size : FjsCollections.method((FjsCollections.Base) o, key);
                            } else if (o instanceof SObject) {
                                // Records match none of the builtin values, so the result is the same as the generic path
                                stack[sp - 1] = FjsRecords.get((SObject) o, key);
                            } else if (o instanceof Date) {
                                stack[sp - 1] = FjsDates.getProp(o, key);
                            } else {
                                stack[sp - 1] = FjsValues.getProp(o, key);
                            }
                        }
                        when 8 {
                            Object v = locals[code[pc++]];
                            Integer k = code[pc++];
                            if (v === FjsValues.TDZ) {
                                throw FjsError.referenceError('Read "' + consts[k] + '" before initialization');
                            }
                            if (sp < stack.size()) {
                                stack[sp] = v;
                            } else {
                                stack.add(v);
                            }
                            sp++;
                        }
                        when 68, 69 {
                            Object result;
                            if (op == 68) {
                                sp--;
                                result = stack[sp];
                            } else {
                                result = FjsValues.UNDEFINED;
                            }
                            Integer fsz = frames.size();
                            IterState its = fsz - 2 >= stopDepth ? frames[fsz - 2].iter : null;
                            if (its != null && its.cbFrame === f && its.kind != FjsBuiltins.A_SORT && its.kind <= FjsBuiltins.A_FOREACH) {
                                // Returned from a map, filter, reduce or forEach callback. Applies the result and, if there is a next element,
                                // reruns from the start with the frame still pushed and the arguments replaced (skipping the frame push, pop and reload)
                                Integer ik = its.kind;
                                if (ik == FjsBuiltins.A_MAP) {
                                    its.out.add(result);
                                } else if (ik == FjsBuiltins.A_FILTER) {
                                    if (result instanceof Boolean ? (Boolean) result : FjsValues.toBoolean(result)) {
                                        its.out.add(its.cur);
                                    }
                                } else if (ik == FjsBuiltins.A_REDUCE) {
                                    its.acc = result;
                                }
                                Integer idx = its.i;
                                sp = f.base;
                                while (handlers.size() > f.handlerBase) {
                                    handlers.remove(handlers.size() - 1);
                                }
                                if (idx < its.len && idx < its.items.size()) {
                                    its.i++;
                                    countIterWork();
                                    its.cur = its.items[idx];
                                    f.env = its.cb.env;
                                    setCallbackArgs(its, locals, idx);
                                    pc = 0;
                                    continue;
                                }
                                // Finished (or the array shrank midway). The result has been applied, so the rest is left to the normal path
                                frames.remove(fsz - 1);
                                f = advanceIteration(frames[fsz - 2], null, false);
                                code = f.fn.code;
                                consts = f.fn.consts;
                                locals = f.locals;
                                pc = f.pc;
                                continue;
                            }
                            Frame done = frames.remove(frames.size() - 1);
                            sp = done.base;
                            while (handlers.size() > done.handlerBase) {
                                handlers.remove(handlers.size() - 1);
                            }
                            if (frames.size() == stopDepth) {
                                return result;
                            }
                            f = frames[frames.size() - 1];
                            if (f.iter != null) {
                                f = advanceIteration(f, result, true);
                                code = f.fn.code;
                                consts = f.fn.consts;
                                locals = f.locals;
                                pc = f.pc;
                            } else {
                                code = f.fn.code;
                                consts = f.fn.consts;
                                locals = f.locals;
                                pc = f.pc;
                                push(result);
                            }
                        }
                        when 61, 62, 63, 64 {
                            if (op == 62) {
                                // Frequently used builtin methods with a fixed argument count take their arguments directly from the stack, without building an argument list
                                Integer argc = code[pc];
                                Object callee = stack[sp - 1 - argc];
                                if (callee instanceof FjsBuiltins.Fn) {
                                    Integer fid = ((FjsBuiltins.Fn) callee).id;
                                    Object recv = stack[sp - 2 - argc];
                                    Boolean hit = true;
                                    Object res;
                                    if (fid == FjsCollections.C_GET && argc == 1 && recv instanceof FjsCollections.Base) {
                                        res = ((FjsCollections.Base) recv).getValue(stack[sp - 1]);
                                    } else if (fid == FjsCollections.C_SET && argc == 2 && recv instanceof FjsCollections.Base) {
                                        ((FjsCollections.Base) recv).put(stack[sp - 2], stack[sp - 1]);
                                        res = recv;
                                    } else if (fid == FjsBuiltins.S_SLICE && argc == 2 && recv instanceof String && stack[sp - 2] instanceof Integer && stack[sp - 1] instanceof Integer) {
                                        String str = (String) recv;
                                        Integer len = str.length();
                                        Integer st = (Integer) stack[sp - 2];
                                        Integer en = (Integer) stack[sp - 1];
                                        st = st < 0 ? Math.max(len + st, 0) : Math.min(st, len);
                                        en = en < 0 ? Math.max(len + en, 0) : Math.min(en, len);
                                        res = st < en ? str.substring(st, en) : '';
                                    } else {
                                        hit = false;
                                        res = null;
                                    }
                                    if (hit) {
                                        sp -= argc + 2;
                                        stack[sp] = res;
                                        sp++;
                                        pc++;
                                        continue;
                                    }
                                }
                            } else if (op == 61 && code[pc] == 1) {
                                Object callee = stack[sp - 2];
                                if (callee instanceof FjsBuiltins.Fn && ((FjsBuiltins.Fn) callee).id == FjsBuiltins.F_STRING) {
                                    sp--;
                                    stack[sp - 1] = FjsValues.toStr(stack[sp]);
                                    pc++;
                                    continue;
                                }
                            }
                            List<Object> args;
                            if (op == 61 || op == 62) {
                                args = popArgs(code[pc++]);
                            } else {
                                args = ((FjsArray) pop()).items;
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
                                Integer fid = ((FjsBuiltins.Fn) callee).id;
                                // Only array methods with ids from A_MAP to A_SORT, and toSorted, can run in a dedicated iteration frame
                                Frame next = (fid >= FjsBuiltins.A_MAP && fid <= FjsBuiltins.A_SORT) || fid == FjsBuiltins.A_TOSORTED ? tryStartIteration((FjsBuiltins.Fn) callee, receiver, args) : null;
                                if (next != null) {
                                    f = next;
                                    code = f.fn.code;
                                    consts = f.fn.consts;
                                    locals = f.locals;
                                    pc = f.pc;
                                } else {
                                    push(FjsBuiltins.invoke(this, (FjsBuiltins.Fn) callee, receiver, args));
                                }
                            } else if (callee instanceof FjsMarshal.HostFn) {
                                push(FjsMarshal.callHost((FjsMarshal.HostFn) callee, args));
                            } else if (callee instanceof FjsHostConstructor) {
                                throw FjsError.typeError(((FjsHostConstructor) callee).constructorName() + ' must be called with new');
                            } else {
                                throw FjsError.typeError('Called a value that is not a function (' + FjsValues.typeOf(callee) + ')');
                            }
                        }
                        when 34, 35 {
                            sp--;
                            Object b = stack[sp];
                            Object a = stack[sp - 1];
                            Boolean r;
                            if (a instanceof String && b instanceof String) {
                                r = ((String) a).equals((String) b);
                            } else if (a instanceof Integer && b instanceof Integer) {
                                r = (Integer) a == (Integer) b;
                            } else {
                                r = FjsValues.strictEquals(a, b);
                            }
                            stack[sp - 1] = op == 34 ? r : !r;
                        }
                        when 20 {
                            sp--;
                            Object b = stack[sp];
                            Object a = stack[sp - 1];
                            if (a instanceof Integer && b instanceof Integer) {
                                Long r = (Integer) a;
                                r = r + (Integer) b;
                                stack[sp - 1] = (r >= -2147483647L - 1 && r <= 2147483647L) ? (Object) r.intValue() : (Object) Decimal.valueOf(r);
                            } else {
                                stack[sp - 1] = FjsValues.add(a, b);
                            }
                        }
                        when 21, 22, 23, 24, 25 {
                            sp--;
                            Object b = stack[sp];
                            Object a = stack[sp - 1];
                            if (a instanceof Integer && b instanceof Integer) {
                                Long x = (Integer) a;
                                Long y = (Integer) b;
                                Long r = null;
                                if (op == 21) {
                                    r = x - y;
                                } else if (op == 22) {
                                    r = x * y;
                                } else if (op == 23 && y != 0 && Math.mod(x, y) == 0) {
                                    r = x / y;
                                } else if (op == 24 && y != 0) {
                                    r = Math.mod(x, y);
                                }
                                if (r != null && r >= -2147483647L - 1 && r <= 2147483647L) {
                                    stack[sp - 1] = r.intValue();
                                    continue;
                                }
                            }
                            String o = op == 21 ? '-' : (op == 22 ? '*' : (op == 23 ? '/' : (op == 24 ? '%' : '**')));
                            stack[sp - 1] = FjsValues.arith(o, a, b);
                        }
                        when 44 {
                            Integer t = code[pc++];
                            sp--;
                            Object v = stack[sp];
                            if (v instanceof Boolean ? !(Boolean) v : !FjsValues.toBoolean(v)) {
                                pc = t;
                            }
                        }
                        when 9 {
                            sp--;
                            locals[code[pc++]] = stack[sp];
                        }
                        when 3 {
                            sp--;
                        }
                        when 4 {
                            Object v = stack[sp - 1];
                            if (sp < stack.size()) {
                                stack[sp] = v;
                            } else {
                                stack.add(v);
                            }
                            sp++;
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
                        when 15, 16 {
                            String name = (String) consts[code[pc++]];
                            if (builtins.containsKey(name)) {
                                Object v = builtins.get(name);
                                push(op == 15 ? v : FjsValues.typeOf(v));
                            } else if (inputNames != null && inputNames.containsKey(name)) {
                                Object v = inputNames.get(name);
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
                        when 43 {
                            pc = code[pc];
                        }
                        when 45 {
                            Integer t = code[pc++];
                            if (FjsValues.toBoolean(pop())) {
                                pc = t;
                            }
                        }
                        when 30, 31, 32, 33 {
                            sp--;
                            Object b = stack[sp];
                            Object a = stack[sp - 1];
                            Integer c;
                            if (a instanceof Integer && b instanceof Integer) {
                                Integer x = (Integer) a;
                                Integer y = (Integer) b;
                                c = x < y ? -1 : (x > y ? 1 : 0);
                            } else if (a instanceof Date && b instanceof Date) {
                                // In Apex a Date is also instanceof Datetime, but a Datetime is not instanceof Date
                                Date x = (Date) a;
                                Date y = (Date) b;
                                c = x < y ? -1 : (x > y ? 1 : 0);
                            } else {
                                String o = op == 30 ? '<' : (op == 31 ? '>' : (op == 32 ? '<=' : '>='));
                                c = FjsValues.compare(a, b, o);
                            }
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
                            stack[sp - 1] = r;
                        }
                        when 46, 47, 48 {
                            Integer t = code[pc++];
                            Object v = stack[sp - 1];
                            Boolean jump;
                            if (op == 48) {
                                jump = !FjsValues.isNullish(v);
                            } else {
                                Boolean truthy = v instanceof Boolean ? (Boolean) v : FjsValues.toBoolean(v);
                                jump = op == 46 ? !truthy : truthy;
                            }
                            if (jump) {
                                pc = t;
                            } else {
                                sp--;
                            }
                        }
                        when 58 {
                            Object key = pop();
                            stack[sp - 1] = FjsValues.getProp(stack[sp - 1], key);
                        }
                        when 74 {
                            Integer t = code[pc++];
                            Iter it = (Iter) stack[sp - 1];
                            if (it.coll != null) {
                                FjsCollections.Base c = it.coll;
                                while (it.i < c.keys.size() && !c.alive(it.i)) {
                                    it.i++;
                                }
                                if (it.i < c.keys.size()) {
                                    Object k = c.keys[it.i];
                                    push(c.isMap ? (Object) new FjsArray(new List<Object>{ k, c.vals[it.i] }) : k);
                                    it.i++;
                                } else {
                                    sp--;
                                    pc = t;
                                }
                            } else if (it.i < it.items.size()) {
                                push(it.items[it.i]);
                                it.i++;
                            } else {
                                sp--;
                                pc = t;
                            }
                        }
                        when 52 {
                            Object v = pop();
                            ((FjsArray) stack[sp - 1]).items.add(v);
                        }
                        when 55 {
                            Object v = pop();
                            Object key = pop();
                            ((FjsObject) stack[sp - 1]).props.put(FjsValues.toKey(key), v);
                        }
                        when 2 {
                            push(FjsValues.UNDEFINED);
                        }
                        when 10 {
                            Integer slot = code[pc++];
                            Integer k = code[pc++];
                            if (locals[slot] === FjsValues.TDZ) {
                                throw FjsError.referenceError('Assigned to "' + consts[k] + '" before initialization');
                            }
                            sp--;
                            locals[slot] = stack[sp];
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
                        when 36, 37 {
                            Object b = pop();
                            Object a = pop();
                            Boolean r = FjsValues.looseEquals(a, b);
                            push(op == 36 ? r : !r);
                        }
                        when 28 {
                            push(!FjsValues.toBoolean(pop()));
                        }
                        when 26 {
                            push(FjsValues.negate(pop()));
                        }
                        when 40 {
                            Object v = stack[sp - 1];
                            if (v instanceof Integer && (Integer) v < 2147483647) {
                                stack[sp - 1] = (Integer) v + 1;
                            } else {
                                stack[sp - 1] = FjsValues.increment(v, 1);
                            }
                        }
                        when 42 {
                            Object v = stack[sp - 1];
                            if (!FjsValues.isNumber(v)) {
                                throw FjsError.typeError('++ and -- can only be used on numbers (got ' + FjsValues.typeOf(v) + ')');
                            }
                        }
                        when 49 {
                            Integer t = code[pc++];
                            if (FjsValues.isNullish(stack[sp - 1])) {
                                stack[sp - 1] = FjsValues.UNDEFINED;
                                pc = t;
                            }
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
                        when 51 {
                            push(new FjsArray());
                        }
                        when 54 {
                            push(new FjsObject());
                        }
                        when 67 {
                            push(new Closure(program.fns[code[pc++]], f.env));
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
                        when 70 {
                            Object v = pop();
                            throw FjsError.raise(v);
                        }
                        when 77 {
                            Object v = pop();
                            if (v instanceof FjsError.ThrowException) {
                                throw (FjsError.ThrowException) v;
                            }
                            throw FjsError.raise(v);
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
                        when 11 {
                            locals[code[pc++]] = FjsValues.TDZ;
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
                        when 27 {
                            push(FjsValues.plus(pop()));
                        }
                        when 29 {
                            push(FjsValues.typeOf(pop()));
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
                        when 41 {
                            Object v = stack[sp - 1];
                            if (v instanceof Integer && (Integer) v > -2147483647) {
                                stack[sp - 1] = (Integer) v - 1;
                            } else {
                                stack[sp - 1] = FjsValues.increment(v, -1);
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
                        when 53 {
                            Object v = pop();
                            List<Object> items = FjsBuiltins.iterate(v, 'spread');
                            FjsQuota.step(items.size());
                            ((FjsArray) stack[sp - 1]).items.addAll(items);
                        }
                        when 56 {
                            Object src = pop();
                            spreadInto(((FjsObject) stack[sp - 1]).props, src);
                        }
                        when 65, 66 {
                            List<Object> args = op == 65 ? popArgs(code[pc++]) : ((FjsArray) pop()).items;
                            Object callee = pop();
                            f.pc = pc;
                            push(FjsBuiltins.construct(callee, args));
                        }
                        when 73 {
                            Iter it = new Iter();
                            Object src = pop();
                            if (src instanceof FjsCollections.Base) {
                                it.coll = (FjsCollections.Base) src;
                            } else {
                                it.items = FjsBuiltins.iterate(src, 'for...of');
                            }
                            push(it);
                        }
                        when 78 {
                            Object v = stack[sp - 1];
                            if (FjsValues.isNullish(v)) {
                                throw FjsError.typeError('Cannot destructure ' + (v == null ? 'null' : 'undefined'));
                            }
                        }
                        when 79 {
                            Object v = stack[sp - 1];
                            if (FjsValues.isNullish(v)) {
                                throw FjsError.typeError('Cannot destructure ' + (v == null ? 'null' : 'undefined'));
                            }
                            stack[sp - 1] = v instanceof FjsArray ? v : new FjsArray(FjsBuiltins.iterate(v, 'destructuring'));
                        }
                        when 80 {
                            Integer startIdx = code[pc++];
                            List<Object> src = ((FjsArray) stack[sp - 1]).items;
                            List<Object> rest = new List<Object>();
                            Integer work = 0;
                            for (Integer i = startIdx; i < src.size(); i++) {
                                rest.add(src[i]);
                                if (++work == FjsQuota.INTERVAL) {
                                    FjsQuota.step(work);
                                    work = 0;
                                }
                            }
                            FjsQuota.step(work);
                            stack[sp - 1] = new FjsArray(rest);
                        }
                        when 83 {
                            push(((FjsRegex) consts[code[pc++]]).copy());
                        }
                        when 82 {
                            Object key = pop();
                            Object obj = pop();
                            FjsValues.deleteProp(obj, key);
                            push(true);
                        }
                        when 81 {
                            List<Object> taken = ((FjsArray) pop()).items;
                            Object src = pop();
                            Map<String, Object> rest = new Map<String, Object>();
                            spreadInto(rest, src);
                            for (Object k : taken) {
                                rest.remove(FjsValues.toKey(k));
                            }
                            push(new FjsObject(rest));
                        }
                        when else {
                            throw new FjsException('Internal error: unknown instruction ' + op);
                        }
                    }
                }
            } catch (Exception caught) {
                FjsError.ThrowException ex;
                if (caught instanceof FjsError.ThrowException) {
                    ex = (FjsError.ThrowException) caught;
                } else if (caught instanceof StringException && String.valueOf(caught.getMessage()).startsWith('String length exceeds maximum')) {
                    // Apex refuses strings over 10,000,000 characters; scripts see it as JavaScript does
                    ex = FjsError.rangeError('Invalid string length');
                } else {
                    // Ends the run: errors of host code arrive as ExternalError, any other Apex exception as InternalError.
                    // The script cannot catch either, and its finally blocks do not run
                    FjsException fe = caught instanceof FjsException ? (FjsException) caught : FjsException.internalError(caught);
                    if (fe.errorKind == 'ExternalError' || fe.errorKind == 'InternalError') {
                        fe.addPosition(program, opPc < f.fn.pos.size() ? f.fn.pos[opPc] : null, captureTrace(opPc));
                    }
                    throw fe;
                }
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

    /** Copies the properties of src into target, as in { ...src }. */
    public static void spreadInto(Map<String, Object> target, Object src) {
        if (FjsValues.isNullish(src)) {
            return;
        }
        if (src instanceof FjsObject) {
            Map<String, Object> props = ((FjsObject) src).props;
            // One native call: counted before it, so that a run near its limit stops first
            FjsQuota.step(props.size());
            target.putAll(props);
        } else if (src instanceof FjsArray) {
            List<Object> l = ((FjsArray) src).items;
            Integer work = 0;
            for (Integer i = 0; i < l.size(); i++) {
                target.put(String.valueOf(i), l[i]);
                if (++work == FjsQuota.INTERVAL) {
                    FjsQuota.step(work);
                    work = 0;
                }
            }
            FjsQuota.step(work);
        } else if (src instanceof String) {
            String s = (String) src;
            Integer work = 0;
            for (Integer i = 0; i < s.length(); i++) {
                target.put(String.valueOf(i), s.substring(i, i + 1));
                if (++work == FjsQuota.INTERVAL) {
                    FjsQuota.step(work);
                    work = 0;
                }
            }
            FjsQuota.step(work);
        } else if (src instanceof FjsError) {
            target.putAll(((FjsError) src).props);
        } else {
            if (FjsValues.isHostObject(src)) {
                target.putAll(FjsValues.hostEntries(src));
            }
        }
    }
}
