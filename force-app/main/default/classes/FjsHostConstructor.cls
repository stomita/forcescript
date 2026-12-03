/**
 * A host constructor that can be called with new (SObject.Account and so on). Scripts see it as a function value.
 */
public interface FjsHostConstructor {
    String constructorName();
    /**
     * Called with new. The arguments are converted as an ANY_VALUE argument of an external function is (a plain
     * object becomes a Map<String, Object>, an array a List<Object>, undefined null), except that properties whose
     * value is undefined are left out. It only builds a value in memory: anything that touches the outside belongs in
     * an external function. What it returns is converted like any value from the host.
     */
    Object construct(List<Object> args);
    /** The result of value instanceof this constructor. */
    Boolean isInstance(Object value);
}
