/**
 * The names for records that a runtime gives scripts by default:
 * - SObject: a constructor for each SObject type in the org (new SObject.Account({...}), new SObject[t]({...}))
 * - isRecord(x), sobjectType(x)
 * Reading records is part of the language core and does not depend on this plugin.
 */
public with sharing class FjsSObjectPlugin implements FjsPlugin {
    public void apply(FjsRuntime rt) {
        rt.define('SObject', new SObjectNamespace());
        rt.register('isRecord', new IsRecordFn());
        rt.register('sobjectType', new SObjectTypeFn());
    }

    /** The SObject value in scripts. Reading a property returns the constructor for the type of that name. */
    public class SObjectNamespace implements FjsHostObject {
        public Object get(String name) {
            return constructorFor(name);
        }

        public Boolean has(String name) {
            return !FjsValues.isUndefined(constructorFor(name));
        }

        public List<String> keys() {
            return new List<String>();
        }
    }

    /** Constructors such as SObject.Account. */
    public class SObjectConstructor implements FjsHostConstructor {
        public Schema.SObjectType sobjectType;
        public String name;

        public String constructorName() {
            return name;
        }

        public Object construct(List<Object> args) {
            return FjsRecords.construct(this, args);
        }

        public Boolean isInstance(Object value) {
            return FjsValues.isRecord(value) && ((SObject) value).getSObjectType() == sobjectType;
        }
    }

    private static Map<String, Object> constructorsByName = new Map<String, Object>();

    /** The constructor for an SObject type in the org. undefined for names not in the org (including names that differ only in case). */
    public static Object constructorFor(String name) {
        if (constructorsByName.containsKey(name)) {
            return constructorsByName.get(name);
        }
        Object result = FjsValues.UNDEFINED;
        if (Pattern.matches('[A-Za-z][A-Za-z0-9_]*', name)) {
            try {
                List<Schema.DescribeSObjectResult> ds = Schema.describeSObjects(new List<String>{ name });
                if (!ds.isEmpty() && ds[0].getName().equals(name)) {
                    SObjectConstructor ctor = new SObjectConstructor();
                    ctor.sobjectType = ds[0].getSObjectType();
                    ctor.name = name;
                    result = ctor;
                }
            } catch (Exception e) {
                result = FjsValues.UNDEFINED;
            }
        }
        constructorsByName.put(name, result);
        return result;
    }

    private class IsRecordFn implements FjsFunction {
        public FjsSignature signature() {
            return new FjsSignature().param('value', FjsType.ANY_VALUE).optional().nullable().returns(FjsType.BOOLEAN_VALUE);
        }
        public Object call(List<Object> args, FjsCallInfo info) {
            return FjsValues.isRecord(args[0]);
        }
    }

    private class SObjectTypeFn implements FjsFunction {
        public FjsSignature signature() {
            return new FjsSignature().param('value', FjsType.ANY_VALUE).optional().nullable().returns(FjsType.STRING_VALUE).returnsNullable();
        }
        public Object call(List<Object> args, FjsCallInfo info) {
            Object v = args[0];
            return FjsValues.isRecord(v) ? FjsRecords.info(((SObject) v).getSObjectType()).name : null;
        }
    }
}
