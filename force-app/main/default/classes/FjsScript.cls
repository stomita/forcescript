/**
 * The public entry point. Compiles a source in program mode or expression mode.
 * Compiled results are cached within the transaction (keyed by source and mode).
 */
public with sharing class FjsScript {
    public static final Integer CACHE_LIMIT = 100;
    private static Map<String, FjsProgram> cache = new Map<String, FjsProgram>();

    /** Program mode: the whole source is treated as a function body. */
    public static FjsProgram compile(String source) {
        return compileCached('program', source);
    }

    /** Expression mode: the whole source is treated as a single expression. */
    public static FjsProgram compileExpression(String source) {
        return compileCached('expression', source);
    }

    private static FjsProgram compileCached(String mode, String source) {
        String key = mode + ':' + source;
        FjsProgram p = cache.get(key);
        if (p != null) {
            return p;
        }
        // Compiling a large source takes seconds of CPU time. Without a quota from a runtime, the default one is used
        Boolean ownQuota = !FjsQuota.isActive();
        if (ownQuota) {
            FjsQuota.begin(new FjsLimitsQuota());
        }
        try {
            p = compileSource(mode, source);
        } catch (Exception e) {
            // An unexpected Apex exception while compiling is ForceScript's own failure
            throw FjsException.isOwn(e) ? e : FjsException.internalError(e);
        } finally {
            if (ownQuota) {
                FjsQuota.restore(null);
            }
        }
        if (cache.size() >= CACHE_LIMIT) {
            cache.clear();
        }
        cache.put(key, p);
        return p;
    }

    private static FjsProgram compileSource(String mode, String source) {
        Map<String, Object> root;
        if (mode == 'program') {
            root = FjsParser.parseProgram(source);
        } else {
            Map<String, Object> expr = FjsParser.parseExpression(source);
            root = new Map<String, Object>{ 'type' => 'ExpressionRoot', 'expression' => expr, 'start' => 0 };
        }
        Set<String> freeNames = FjsAnalyzer.analyze(root, source);
        return FjsCompiler.compile(root, source, mode, freeNames);
    }
}
