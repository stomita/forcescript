/**
 * The kinds of parameters and return values used in external function signatures.
 */
public enum FjsKind {
    TEXT,
    NUMERIC,
    BOOL,
    RECORD,
    RECORDS,
    PLAIN_OBJECT,
    LIST_OBJECT,
    LIST_STRING,
    LIST_DECIMAL,
    SET_STRING,
    SET_ID,
    SET_DECIMAL,
    DATE_VALUE,
    DATETIME_VALUE,
    TIME_VALUE,
    ANY_VALUE,
    LAMBDA,
    // No return value (the script gets undefined)
    NONE
}
