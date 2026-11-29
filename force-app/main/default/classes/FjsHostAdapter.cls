/**
 * Defines how host objects behave. Once registered in a runtime, property reads, in, Object.keys, spread and
 * JSON.stringify use this adapter for values for which handles returns true.
 * Scripts cannot modify host objects (assignment is a TypeError).
 * The SObject implementation is FjsSObjectAdapter.
 */
public interface FjsHostAdapter {
    /** Whether this adapter handles the value. */
    Boolean handles(Object value);
    /** Reads by name. Returns FjsValues.UNDEFINED for a name that does not exist. */
    Object get(Object value, String name);
    /** The result of 'name' in value. */
    Boolean has(Object value, String name);
    /** The names covered by Object.keys and spread. */
    List<String> keys(Object value);
}
