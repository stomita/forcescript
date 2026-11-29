/**
 * A ForceScript error. Holds the kind (SyntaxError, TypeError, BudgetExceeded and so on), the source position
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
        e.externalCalled = FjsBudget.externalCalled;
        if (ex.trace != null) {
            e.stackTrace = ex.trace;
        }
        return e;
    }

    public String formatStack() {
        return getMessage() + (stackTrace.isEmpty() ? '' : '\n    ' + String.join(stackTrace, '\n    '));
    }
}
