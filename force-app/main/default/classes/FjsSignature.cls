/**
 * The types of a list of values: the type of each parameter, whether it can be omitted, whether it accepts null, the
 * type of the return value, and whether the return value can be null. Used for the arguments and the return value of an
 * external function, and for the inputs and the result of a script.
 *
 *   new FjsSignature()
 *       .param('ids', FjsType.ID_SET)
 *       .param('limit', FjsType.DECIMAL_VALUE).optional()
 *       .returns(FjsType.SOBJECT_LIST, 'Account');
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
    public FjsType returnType = FjsType.NONE;
    public String returnSObjectType;
    public Boolean returnNullable = false;

    public FjsSignature param(String name, FjsType type) {
        return param(name, type, null);
    }

    /** SOBJECT_VALUE and SOBJECT_LIST can carry an SObject type name. */
    public FjsSignature param(String name, FjsType type, String sobjectType) {
        if (type == FjsType.NONE) {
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
        returnType = type;
        returnSObjectType = sobjectType;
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
