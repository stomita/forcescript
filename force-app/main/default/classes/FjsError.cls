/**
 * Error values inside scripts (Error, TypeError, RangeError, ReferenceError, SyntaxError), and the Apex exception
 * that carries a script throw through the VM.
 */
public with sharing class FjsError {
    public String name;
    public Object message;
    // Extra information added by external functions and the like
    public Map<String, Object> props = new Map<String, Object>();

    public FjsError(String name, Object message) {
        this.name = name;
        this.message = message;
    }

    public Object get(String key) {
        if (key.equals('name')) {
            return name;
        }
        if (key.equals('message')) {
            return message;
        }
        if (props.containsKey(key)) {
            return props.get(key);
        }
        return FjsValues.UNDEFINED;
    }

    public void put(String key, Object value) {
        if (key.equals('name')) {
            name = FjsValues.toStr(value);
        } else if (key.equals('message')) {
            message = value;
        } else {
            props.put(key, value);
        }
    }

    public Boolean isKindOf(String kind) {
        return kind.equals('Error') || kind.equals(name);
    }

    public override String toString() {
        String msg = message == null || message == FjsValues.UNDEFINED ? '' : FjsValues.toStr(message);
        if (String.isEmpty(msg)) {
            return name;
        }
        if (String.isEmpty(name)) {
            return msg;
        }
        return name + ': ' + msg;
    }

    /** A script throw. value is the thrown value itself. */
    public class ThrowException extends Exception {
        public Object value;
        // The stack trace at the point of the throw (the source position and function name of each frame)
        public List<String> trace;
        public Integer offset;
    }

    public static ThrowException raise(Object value) {
        ThrowException e = new ThrowException(value instanceof FjsError ? value.toString() : 'throw');
        e.value = value;
        return e;
    }

    public static ThrowException typeError(String message) {
        return raise(new FjsError('TypeError', message));
    }

    public static ThrowException rangeError(String message) {
        return raise(new FjsError('RangeError', message));
    }

    public static ThrowException referenceError(String message) {
        return raise(new FjsError('ReferenceError', message));
    }

    public static ThrowException syntaxError(String message) {
        return raise(new FjsError('SyntaxError', message));
    }
}
