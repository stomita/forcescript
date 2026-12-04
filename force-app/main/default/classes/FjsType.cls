/**
 * The types of parameters and return values used in external function signatures.
 */
public enum FjsType {
    STRING_VALUE,
    // One Id: a string for scripts, an Id for the host
    ID_VALUE,
    DECIMAL_VALUE,
    BOOLEAN_VALUE,
    SOBJECT_VALUE,
    SOBJECT_LIST,
    OBJECT_MAP,
    OBJECT_LIST,
    STRING_LIST,
    DECIMAL_LIST,
    STRING_SET,
    ID_SET,
    DECIMAL_SET,
    DATE_VALUE,
    DATETIME_VALUE,
    TIME_VALUE,
    ANY_VALUE,
    // No return value (the script gets undefined)
    NONE
}
