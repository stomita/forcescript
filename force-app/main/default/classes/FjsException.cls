/**
 * A ForceScript error. Holds the kind (SyntaxError, TypeError, QuotaExceeded and so on), the source position
 * (line and column) and the script stack trace.
 */
public with sharing class FjsException extends Exception {
    public String errorKind;
    public Integer line;
    public Integer col;
    public List<String> stackTrace = new List<String>();
    // The value the script threw that ended uncaught
    public Object thrownValue;
    // Whether this run has passed control to an external function at least once. If true, side effects of external functions may already have happened
    public Boolean externalCalled = false;

    public static FjsException syntaxError(String message, Integer line, Integer col) {
        FjsException e = new FjsException(message + ' (' + line + ':' + col + ')');
        e.errorKind = 'SyntaxError';
        e.line = line;
        e.col = col;
        return e;
    }

    /**
     * An unexpected Apex exception inside ForceScript itself. The run ends (the script cannot catch it, since the state
     * of the run may be inconsistent) and the original exception is the cause.
     */
    public static FjsException internalError(Exception cause) {
        FjsException e = new FjsException('Internal error: ' + cause.getTypeName() + ': ' + cause.getMessage(), cause);
        e.errorKind = 'InternalError';
        e.externalCalled = FjsQuota.externalCalled;
        return e;
    }

    /**
     * An exception thrown by host code (an external function, a host object, a host constructor or a quota policy) that
     * is not a business error. The run ends, the script cannot catch it or see its message, and the original exception
     * is the cause. what names the host code, as in 'External function save'.
     */
    public static FjsException externalError(String what, Exception cause) {
        FjsException e = new FjsException(what + ' threw ' + cause.getTypeName() + ': ' + cause.getMessage(), cause);
        e.errorKind = 'ExternalError';
        e.externalCalled = FjsQuota.externalCalled;
        return e;
    }

    /** Whether the exception is one ForceScript raises itself, which passes through unchanged. */
    public static Boolean isOwn(Exception e) {
        return e instanceof FjsException || e instanceof FjsError.ThrowException;
    }

    /** Adds the source position (and the script stack) to an error raised without one. */
    public void addPosition(FjsProgram program, Integer offset, List<String> trace) {
        if (line != null) {
            return;
        }
        List<Integer> lc = program.lineCol(offset);
        line = lc[0];
        col = lc[1];
        setMessage(getMessage() + ' (' + line + ':' + col + ')');
        if (trace != null && stackTrace.isEmpty()) {
            stackTrace = trace;
        }
    }

    /** Turns a throw the script did not catch into the error returned to the host. */
    public static FjsException uncaught(FjsError.ThrowException ex, FjsProgram program) {
        Object v = ex.value;
        List<Integer> lc = program.lineCol(ex.offset);
        String text = v instanceof FjsError ? v.toString() : FjsValues.toStr(v);
        if (text.length() > 1000) {
            text = text.left(1000) + '…';
        }
        FjsException e = new FjsException(text + ' (' + lc[0] + ':' + lc[1] + ')');
        e.errorKind = v instanceof FjsError ? ((FjsError) v).name : 'Error';
        e.line = lc[0];
        e.col = lc[1];
        e.thrownValue = v;
        e.externalCalled = FjsQuota.externalCalled;
        if (ex.trace != null) {
            e.stackTrace = ex.trace;
        }
        return e;
    }

    public String formatStack() {
        return getMessage() + (stackTrace.isEmpty() ? '' : '\n    ' + String.join(stackTrace, '\n    '));
    }
}
