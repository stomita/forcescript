/**
 * A host constructor that can be called with new (SObject.Account and so on). Scripts see it as a function value.
 */
public interface FjsHostConstructor {
    String constructorName();
    /** Called with new. Arguments are passed as script values. */
    Object construct(List<Object> args);
    /** The result of value instanceof this constructor. */
    Boolean isInstance(Object value);
}
