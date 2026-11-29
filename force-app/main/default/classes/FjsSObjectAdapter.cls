/**
 * Treats SObjects (records) as host objects.
 * With strict reads, reading a field that was not queried, or a name that is neither a field nor a relationship,
 * is a TypeError.
 */
public with sharing class FjsSObjectAdapter implements FjsHostAdapter {
    public Boolean strictRead = false;

    public FjsSObjectAdapter() {
    }

    public FjsSObjectAdapter(Boolean strictRead) {
        this.strictRead = strictRead;
    }

    public Boolean handles(Object value) {
        if (value instanceof SObject) {
            return !(value instanceof List<Object>);
        }
        return value instanceof FjsSalesforce.SObjectNamespace;
    }

    public Object get(Object value, String name) {
        if (value instanceof FjsSalesforce.SObjectNamespace) {
            return FjsSalesforce.constructorFor(name);
        }
        return FjsRecords.get((SObject) value, name, strictRead);
    }

    public Boolean has(Object value, String name) {
        if (value instanceof FjsSalesforce.SObjectNamespace) {
            return !FjsValues.isUndefined(FjsSalesforce.constructorFor(name));
        }
        return FjsRecords.has((SObject) value, name);
    }

    public List<String> keys(Object value) {
        if (value instanceof FjsSalesforce.SObjectNamespace) {
            return new List<String>();
        }
        return FjsRecords.keys((SObject) value);
    }
}
