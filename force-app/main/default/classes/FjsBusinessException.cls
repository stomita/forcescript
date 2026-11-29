/**
 * A business error thrown by an external function that scripts may see. Scripts can catch it as an Error value.
 * errorName becomes e.name, the message becomes e.message, and each entry of details becomes a property such as e.code.
 * Values in details must be a string, number, boolean or null.
 */
public with sharing class FjsBusinessException extends Exception {
    public String errorName = 'Error';
    public Map<String, Object> details = new Map<String, Object>();

    public static FjsBusinessException create(String errorName, String message) {
        FjsBusinessException e = new FjsBusinessException(message);
        e.errorName = errorName;
        return e;
    }

    public FjsBusinessException detail(String key, Object value) {
        details.put(key, value);
        return this;
    }
}
