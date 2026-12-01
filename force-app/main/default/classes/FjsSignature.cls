/**
 * The signature of an external function: the kind of each parameter, whether it can be omitted, whether it accepts
 * null, the kind of the return value, and what the function uses of the limits when called.
 *
 *   new FjsSignature()
 *       .param('ids', FjsKind.SET_ID)
 *       .param('limit', FjsKind.NUMERIC).optional()
 *       .returns(FjsKind.RECORDS, 'Account')
 *       .uses(FjsLimitsBudget.QUERIES, 1);
 *
 * Before each call, the budget policy checks that what the function declares to use is left. If not, the run stops
 * as when it runs out of budget, before the function is called. The names of the resources are the budget policy's
 * (FjsLimitsBudget for the default one). What depends on the arguments is computed by an FjsUsage given to
 * uses(FjsUsage); it is added to the fixed amounts.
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
    // What one call uses of each resource, whatever the arguments
    public Map<String, Integer> fixedUses = new Map<String, Integer>();
    // Computes what one call uses from its arguments, or null
    public FjsUsage usage;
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
        if (kind == FjsKind.LAMBDA) {
            throw new FjsException(kind + ' cannot be used as a return kind');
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

    /** Declares that one call uses this amount of a resource, whatever the arguments. */
    public FjsSignature uses(String resource, Integer amount) {
        if (amount == null || amount < 0) {
            throw new FjsException('The amount of ' + resource + ' must be zero or more');
        }
        fixedUses.put(resource, amount);
        return this;
    }

    /** Declares that what one call uses is computed from its arguments by usage (added to the fixed amounts). */
    public FjsSignature uses(FjsUsage usage) {
        this.usage = usage;
        return this;
    }

    private Param lastParam() {
        if (params.isEmpty()) {
            throw new FjsException('optional() and nullable() must follow param(...)');
        }
        return params[params.size() - 1];
    }
}
