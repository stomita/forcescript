/**
 * The signature of an external function: the type of each parameter, whether it can be omitted, whether it accepts
 * null, the type of the return value, and what the function uses of the limits when called.
 *
 *   new FjsSignature()
 *       .param('ids', FjsType.ID_SET)
 *       .param('limit', FjsType.DECIMAL_VALUE).optional()
 *       .returns(FjsType.SOBJECT_LIST, 'Account')
 *       .uses(FjsLimitsQuota.QUERIES, 1);
 *
 * Before each call, the quota policy checks that what the function declares to use is left. If not, the run stops
 * as when it runs out of quota, before the function is called. The names of the resources are the quota policy's
 * (FjsLimitsQuota for the default one). What depends on the arguments is computed by an FjsUsage given to
 * uses(FjsUsage); it is added to the fixed amounts.
 */
public with sharing class FjsSignature {
    public class Param {
        public String name;
        public FjsType type;
        public String sobjectType;
        public Boolean optional = false;
        public Boolean nullable = false;
    }

    public List<Param> params = new List<Param>();
    // What one call uses of each resource, whatever the arguments
    public Map<String, Integer> fixedUses = new Map<String, Integer>();
    // Computes what one call uses from its arguments, or null
    public FjsUsage usage;
    public FjsType returnType = FjsType.NONE;
    public String returnSObjectType;
    public Boolean returnNullable = false;

    public FjsSignature param(String name, FjsType type) {
        return param(name, type, null);
    }

    /** SOBJECT_VALUE and SOBJECT_LIST can carry an SObject type name. */
    public FjsSignature param(String name, FjsType type, String sobjectType) {
        if (type == FjsType.NONE || type == FjsType.LAMBDA) {
            throw new FjsException(type + ' cannot be used as a parameter type');
        }
        Param prm = new Param();
        prm.name = name;
        prm.type = type;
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

    public FjsSignature returns(FjsType type) {
        return returns(type, null);
    }

    public FjsSignature returns(FjsType type, String sobjectType) {
        if (type == FjsType.LAMBDA) {
            throw new FjsException(type + ' cannot be used as a return type');
        }
        returnType = type;
        returnSObjectType = sobjectType;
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
