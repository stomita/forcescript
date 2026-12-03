/**
 * A host object that scripts read by name. A host class implements it to let scripts read its instances when they
 * come in as inputs, defined values or the return values of external functions; an instance of a host class that
 * implements neither this nor FjsHostConstructor cannot be passed to a script.
 * Scripts cannot modify host objects (assignment and delete are TypeErrors). The methods only read: anything that
 * touches the outside (queries, DML, callouts) belongs in an external function, where the signature and the quota
 * apply.
 */
public interface FjsHostObject {
    /**
     * obj.name and obj[name]. Returns FjsValues.UNDEFINED for a name that does not exist. Other results are converted
     * like any value from the host (a List becomes an array and a Map a plain object).
     */
    Object get(String name);
    /** The result of 'name' in obj. */
    Boolean has(String name);
    /** The names that Object.keys, spread and JSON.stringify cover, in order. */
    List<String> keys();
}
