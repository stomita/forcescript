/**
 * A ForceScript error. Holds the kind (SyntaxError and so on) and the source position (line and column).
 */
public with sharing class FjsException extends Exception {
    public String errorKind;
    public Integer line;
    public Integer col;

    public static FjsException syntaxError(String message, Integer line, Integer col) {
        FjsException e = new FjsException(message + ' (' + line + ':' + col + ')');
        e.errorKind = 'SyntaxError';
        e.line = line;
        e.col = col;
        return e;
    }
}
