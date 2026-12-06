/**
 * A runtime. Holds the settings, the quota policy, the external functions and the defined values, and runs programs.
 * It holds no state of an individual run. The settings and the quota policy are fixed when it is created.
 */
public with sharing class FjsRuntime {
    // The quota policy given to the constructor, or the default FjsLimitsQuota
    private FjsQuotaPolicy quotaPolicy;
    private Map<String, FjsMarshal.HostFn> functions = new Map<String, FjsMarshal.HostFn>();
    private Map<String, Object> definitions = new Map<String, Object>();
    // Settings given to the constructor (see the keys below)
    private Boolean strictRecordReads = false;
    // Reused across runs: the table of registered functions and defined values (rebuilt when registrations change), and the VM
    private Map<String, Object> hostNames;
    private FjsVm vm;

    // ---- Settings (the keys of the config map) ----

    /**
     * true: reading a field of a record that was not queried, or a name that is neither a field nor a relationship,
     * is a TypeError. false (the default): such a read gives undefined.
     */
    public static final String STRICT_RECORD_READS = 'strictRecordReads';

    /** A runtime with the default settings, the default quota policy and the default plugin (FjsSObjectPlugin). */
    public FjsRuntime() {
        this(null, null, null);
    }

    /** A runtime with the given settings (keys such as STRICT_RECORD_READS) and the defaults for the rest. */
    public FjsRuntime(Map<String, Object> config) {
        this(config, null, null);
    }

    /** A runtime with the given quota policy (such as an FjsLimitsQuota with a budget) and the defaults for the rest. */
    public FjsRuntime(FjsQuotaPolicy quota) {
        this(null, quota, null);
    }

    /** A runtime with the given plugins only (an empty list applies none) and the defaults for the rest. */
    public FjsRuntime(List<FjsPlugin> plugins) {
        this(null, null, plugins);
    }

    /**
     * A runtime with the given settings, quota policy and plugins. null means the default for that argument: no
     * settings changed, the default FjsLimitsQuota, and the default plugin. A key that is not a setting, or a value
     * of the wrong type, is an FjsException.
     */
    public FjsRuntime(Map<String, Object> config, FjsQuotaPolicy quota, List<FjsPlugin> plugins) {
        applyConfig(config == null ? new Map<String, Object>() : config);
        quotaPolicy = quota == null ? new FjsLimitsQuota() : quota;
        for (FjsPlugin p : plugins == null ? defaultPlugins() : plugins) {
            p.apply(this);
        }
    }

    private static List<FjsPlugin> defaultPlugins() {
        return new List<FjsPlugin>{ new FjsSObjectPlugin() };
    }

    private void applyConfig(Map<String, Object> config) {
        for (String key : config.keySet()) {
            Object value = config.get(key);
            if (STRICT_RECORD_READS.equals(key)) {
                if (!(value instanceof Boolean)) {
                    throw new FjsException('The setting ' + key + ' must be true or false (got ' + value + ')');
                }
                strictRecordReads = (Boolean) value;
            } else {
                throw new FjsException('Unknown setting: ' + key);
            }
        }
    }

    /**
     * Defines a value that scripts see by name (a host name whose value is not a function). The value is converted
     * once and shared by every run of this runtime, so the arrays, plain objects and Sets in it are read-only.
     */
    public FjsRuntime define(String name, Object value) {
        checkName(name);
        definitions.put(name, value);
        hostNames = null;
        return this;
    }

    private static void checkName(String name) {
        if (name == null || !Pattern.matches('[A-Za-z_$][A-Za-z0-9_$]*', name)) {
            throw new FjsException('Invalid name: ' + name);
        }
        if (FjsBuiltins.globals().containsKey(name)) {
            throw new FjsException('The name "' + name + '" clashes with a builtin name');
        }
    }

    /** Registers an external function under a name that scripts can call. */
    public FjsRuntime register(String name, FjsFunction fn) {
        checkName(name);
        FjsSignature sig = fn.signature();
        if (sig == null) {
            throw new FjsException('The external function "' + name + '" has no signature');
        }
        functions.put(name, new FjsMarshal.HostFn(name, fn, sig));
        hostNames = null;
        return this;
    }

    /**
     * Compiles in program mode (using the cache) and runs. Compiling and running count against one quota: the policy's
     * begin is called once, before compiling.
     */
    public Object run(String source, Map<String, Object> inputs) {
        return run(source, inputs, null);
    }

    /**
     * Runs with the inputs and the result declared, as the parameters and the return value of a signature
     * (FjsSignature), seen from the script: each input is checked and converted as the return value of an external
     * function, and the result as an argument of one (so SOBJECT_LIST gives a typed list such as List<Account>).
     */
    public Object run(String source, Map<String, Object> inputs, FjsSignature io) {
        return compileAndRun('program', source, inputs, io);
    }

    /** Compiles in expression mode (using the cache) and evaluates, with compiling and running in one quota (see run). */
    public Object evaluate(String expression, Map<String, Object> inputs) {
        return evaluate(expression, inputs, null);
    }

    /** Evaluates with the inputs and the result declared (see run). */
    public Object evaluate(String expression, Map<String, Object> inputs, FjsSignature io) {
        return compileAndRun('expression', expression, inputs, io);
    }

    /**
     * Compiles in program mode (the whole source is a function body), using the cache, under this runtime's quota
     * policy. The program can be run any number of times with execute or FjsProgram.run.
     */
    public FjsProgram compile(String source) {
        return compileWithinQuota('program', source);
    }

    /** Compiles in expression mode (the whole source is a single expression); see compile. */
    public FjsProgram compileExpression(String expression) {
        return compileWithinQuota('expression', expression);
    }

    private FjsProgram compileWithinQuota(String mode, String source) {
        FjsQuota.State previousQuota = FjsQuota.begin(quotaPolicy);
        FjsProgram program;
        try {
            program = compileCached(mode, source);
        } catch (Exception e) {
            FjsQuota.endAfterFailure(previousQuota);
            throw e;
        }
        FjsQuota.end(previousQuota);
        return program;
    }

    // Compiled programs, kept for the transaction and shared by every runtime, keyed by mode and source
    public static final Integer CACHE_LIMIT = 100;
    private static Map<String, FjsProgram> programCache = new Map<String, FjsProgram>();

    // Compiles under the quota state the caller has begun
    private static FjsProgram compileCached(String mode, String source) {
        String key = mode + ':' + source;
        FjsProgram p = programCache.get(key);
        if (p != null) {
            return p;
        }
        try {
            Map<String, Object> root;
            if (mode == 'program') {
                root = FjsParser.parseProgram(source);
            } else {
                Map<String, Object> expr = FjsParser.parseExpression(source);
                root = new Map<String, Object>{ 'type' => 'ExpressionRoot', 'expression' => expr, 'start' => 0 };
            }
            Set<String> freeNames = FjsAnalyzer.analyze(root, source);
            p = FjsCompiler.compile(root, source, mode, freeNames);
        } catch (Exception e) {
            // An unexpected Apex exception while compiling is ForceScript's own failure
            throw FjsException.isOwn(e) ? e : FjsException.internalError(e);
        }
        if (programCache.size() >= CACHE_LIMIT) {
            programCache.clear();
        }
        programCache.put(key, p);
        return p;
    }

    private Object compileAndRun(String mode, String source, Map<String, Object> inputs, FjsSignature io) {
        FjsQuota.State previousQuota = FjsQuota.begin(quotaPolicy);
        Object out;
        try {
            FjsProgram program = compileCached(mode, source);
            out = runWithinQuota(program, inputs, io);
        } catch (Exception e) {
            FjsQuota.endAfterFailure(previousQuota);
            throw e;
        }
        FjsQuota.end(previousQuota);
        return out;
    }

    public Object execute(FjsProgram program, Map<String, Object> inputs) {
        return execute(program, inputs, null);
    }

    public Object execute(FjsProgram program, Map<String, Object> inputs, FjsSignature io) {
        FjsQuota.State previousQuota = FjsQuota.begin(quotaPolicy);
        Object out;
        try {
            out = runWithinQuota(program, inputs, io);
        } catch (Exception e) {
            FjsQuota.endAfterFailure(previousQuota);
            throw e;
        }
        FjsQuota.end(previousQuota);
        return out;
    }

    // Runs a compiled program under the quota state the caller has begun
    private Object runWithinQuota(FjsProgram program, Map<String, Object> inputs, FjsSignature io) {
        Boolean previousStrictReads = FjsRecords.strictReads;
        FjsRecords.strictReads = strictRecordReads;
        FjsQuota.undoesDml = program.mode == 'program';
        try {
            if (hostNames == null) {
                hostNames = new Map<String, Object>();
                for (String name : definitions.keySet()) {
                    hostNames.put(name, FjsMarshal.toScriptReadOnly(definitions.get(name)));
                }
                for (String fnName : functions.keySet()) {
                    hostNames.put(fnName, functions.get(fnName));
                }
            }
            Map<String, Object> inputNames = null;
            if (io != null) {
                inputNames = declaredInputs(io, inputs == null ? new Map<String, Object>() : inputs);
            } else if (inputs != null && !inputs.isEmpty()) {
                inputNames = new Map<String, Object>();
                for (String name : inputs.keySet()) {
                    if (hostNames.containsKey(name)) {
                        throw new FjsException('The input name "' + name + '" clashes with a registered external function or a defined name');
                    }
                    inputNames.put(name, FjsMarshal.toScript(inputs.get(name), 0));
                }
            }
            // Reuses the VM. Creates a separate one only when run is called on the same runtime from inside an external function (the reused VM is in the middle of a run)
            FjsVm machine;
            if (vm == null || vm.busy) {
                machine = new FjsVm(program, hostNames);
                machine.reset(program, hostNames, inputNames);
                if (vm == null) {
                    vm = machine;
                }
            } else {
                machine = vm;
                machine.reset(program, hostNames, inputNames);
            }
            machine.busy = true;
            try {
                Object result = machine.runMain();
                Object out = FjsMarshal.resultToHost(io, result);
                machine.checkQuotaNow();
                return out;
            } finally {
                FjsQuota.recordInstructions(machine.instructions());
                machine.busy = false;
            }
        } catch (FjsError.ThrowException ex) {
            throw FjsException.uncaught(ex, program);
        } catch (Exception e) {
            // Outside the VM (converting the inputs and the result): an unexpected Apex exception is an internal error
            throw FjsException.isOwn(e) ? e : FjsException.internalError(e);
        } finally {
            FjsRecords.strictReads = previousStrictReads;
        }
    }

    private Map<String, Object> declaredInputs(FjsSignature io, Map<String, Object> inputs) {
        Map<String, Object> out = new Map<String, Object>();
        Set<String> declared = new Set<String>();
        for (FjsSignature.Param prm : io.params) {
            declared.add(prm.name);
            if (hostNames.containsKey(prm.name)) {
                throw new FjsException('The input name "' + prm.name + '" clashes with a registered external function or a defined name');
            }
            if (!inputs.containsKey(prm.name)) {
                if (!prm.optional) {
                    FjsException e = new FjsException('The input ' + prm.name + ' is missing (its declaration is not optional)');
                    e.name = 'HostContractViolation';
                    throw e;
                }
                out.put(prm.name, FjsValues.UNDEFINED);
                continue;
            }
            out.put(prm.name, FjsMarshal.inputToScript(prm, inputs.get(prm.name)));
        }
        for (String name : inputs.keySet()) {
            if (!declared.contains(name)) {
                FjsException e = new FjsException('The input ' + name + ' is not declared');
                e.name = 'HostContractViolation';
                throw e;
            }
        }
        return out;
    }
}
