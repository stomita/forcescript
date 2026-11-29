/**
 * The signature of an external function: the kind of each parameter, whether it can be omitted, whether it accepts
 * null, and the kind of the return value.
 *
 *   new FjsSignature()
 *       .param('ids', FjsKind.SET_ID)
 *       .param('limit', FjsKind.NUMERIC).optional()
 *       .returns(FjsKind.RECORDS, 'Account');
 */
public with sharing class FjsSignature {
    public class Param {
        public String name;
        public FjsKind kind;
        public String sobjectType;
        public Boolean optional = false;
        public Boolean nullable = false;
    }

    public List<Param> params = new List<Param>();
    public FjsKind returnKind = FjsKind.NONE;
    public String returnType;
    public Boolean returnNullable = false;

    public FjsSignature param(String name, FjsKind kind) {
        return param(name, kind, null);
    }

    /** RECORD and RECORDS can carry an SObject type name. */
    public FjsSignature param(String name, FjsKind kind, String sobjectType) {
        if (kind == FjsKind.NONE || kind == FjsKind.LAMBDA) {
            throw new FjsException(kind + ' cannot be used as a parameter kind');
        }
        Param prm = new Param();
        prm.name = name;
        prm.kind = kind;
        prm.sobjectType = sobjectType;
        params.add(prm);
        return this;
    }

    /** Makes the preceding parameter optional. */
    public FjsSignature optional() {
        lastParam().optional = true;
        return this;
    }

    /** Allows null for the preceding parameter. */
    public FjsSignature nullable() {
        lastParam().nullable = true;
        return this;
    }

    public FjsSignature returns(FjsKind kind) {
        return returns(kind, null);
    }

    public FjsSignature returns(FjsKind kind, String sobjectType) {
        if (kind == FjsKind.LAMBDA || kind == FjsKind.SET_STRING || kind == FjsKind.SET_ID || kind == FjsKind.SET_DECIMAL) {
            throw new FjsException(kind + ' cannot be used as a return kind yet');
        }
        returnKind = kind;
        returnType = sobjectType;
        return this;
    }

    /** Allows the return value to be null. */
    public FjsSignature returnsNullable() {
        returnNullable = true;
        return this;
    }

    private Param lastParam() {
        if (params.isEmpty()) {
            throw new FjsException('optional() and nullable() must follow param(...)');
        }
        return params[params.size() - 1];
    }
}
