/**
 * Name resolution, reading and construction for records (SObjects).
 * Names are matched case-sensitively. The set of names for each type is built from describe and cached for the
 * transaction.
 */
public with sharing class FjsRecords {
    public class TypeInfo {
        public Schema.SObjectType sobjectType;
        public String name;
        // Exact field name → field type
        public Map<String, Schema.DisplayType> fields = new Map<String, Schema.DisplayType>();
        public List<String> fieldOrder = new List<String>();
        public Set<String> parentRelationships = new Set<String>();
        public Set<String> childRelationships = new Set<String>();
    }

    private static Map<Schema.SObjectType, TypeInfo> infoByType = new Map<Schema.SObjectType, TypeInfo>();
    private static Map<String, Object> typeByName = new Map<String, Object>();
    // The exact field names of every type described so far. Used for the fast read path
    private static Set<String> knownFieldNames = new Set<String>();

    // How scripts read records directly (the host decides for each run)
    public static Boolean strictRead = false;

    public static TypeInfo info(Schema.SObjectType t) {
        TypeInfo ti = infoByType.get(t);
        if (ti != null) {
            return ti;
        }
        ti = new TypeInfo();
        ti.sobjectType = t;
        Schema.DescribeSObjectResult d = t.getDescribe();
        ti.name = d.getName();
        for (Schema.SObjectField f : d.fields.getMap().values()) {
            Schema.DescribeFieldResult fd = f.getDescribe();
            ti.fields.put(fd.getName(), fd.getType());
            knownFieldNames.add(fd.getName());
            ti.fieldOrder.add(fd.getName());
            if (fd.getType() == Schema.DisplayType.REFERENCE && fd.getRelationshipName() != null) {
                ti.parentRelationships.add(fd.getRelationshipName());
            }
        }
        for (Schema.ChildRelationship cr : d.getChildRelationships()) {
            if (cr.getRelationshipName() != null) {
                ti.childRelationships.add(cr.getRelationshipName());
            }
        }
        infoByType.put(t, ti);
        return ti;
    }

    /** The constructor for an SObject type in the org (SObject.Account and so on). undefined for names not in the org. */
    public static Object constructorFor(String name) {
        if (typeByName.containsKey(name)) {
            return typeByName.get(name);
        }
        Object result = FjsValues.UNDEFINED;
        if (Pattern.matches('[A-Za-z][A-Za-z0-9_]*', name)) {
            try {
                List<Schema.DescribeSObjectResult> ds = Schema.describeSObjects(new List<String>{ name });
                if (!ds.isEmpty() && ds[0].getName().equals(name)) {
                    FjsBuiltins.Fn ctor = new FjsBuiltins.Fn(name, FjsBuiltins.F_SOBJECT);
                    ctor.isConstructorLike = true;
                    ctor.sobjectType = ds[0].getSObjectType();
                    result = ctor;
                }
            } catch (Exception e) {
                result = FjsValues.UNDEFINED;
            }
        }
        typeByName.put(name, result);
        return result;
    }

    private static FjsError.ThrowException strictError(TypeInfo ti, String name, String why) {
        return FjsError.typeError(ti.name + '.' + name + ' is ' + why + ' (strict record reads)');
    }

    public static Object get(SObject rec, String name) {
        // Fast path: if the name is an exact field name of some type, read it without looking up the type (getSObjectType and isSet each take about 5µs per call).
        // Only when the value is null, isSet tells "queried and empty" from "not queried". A name that is not a field of this type throws, so it goes to the regular path
        if (knownFieldNames.contains(name)) {
            try {
                Object v = rec.get(name);
                if (v != null) {
                    if (v instanceof String || v instanceof Integer) {
                        return v;
                    }
                    return fieldValue(null, name, v);
                }
                if (rec.isSet(name)) {
                    return null;
                }
            } catch (SObjectException e) {
                // Decided by the regular path
            }
        }
        return getSlow(rec, name);
    }

    private static Object getSlow(SObject rec, String name) {
        TypeInfo ti = info(rec.getSObjectType());
        if (ti.fields.containsKey(name)) {
            if (!rec.isSet(name)) {
                if (strictRead) {
                    throw strictError(ti, name, 'not queried');
                }
                return FjsValues.UNDEFINED;
            }
            return fieldValue(ti, name, rec.get(name));
        }
        if (ti.parentRelationships.contains(name)) {
            try {
                return rec.getSObject(name);
            } catch (SObjectException e) {
                if (strictRead) {
                    throw strictError(ti, name, 'not queried');
                }
                return FjsValues.UNDEFINED;
            }
        }
        if (ti.childRelationships.contains(name)) {
            try {
                List<SObject> children = rec.getSObjects(name);
                FjsBudget.step(children == null ? 1 : children.size());
                return children;
            } catch (SObjectException e) {
                if (strictRead) {
                    throw strictError(ti, name, 'not queried');
                }
                return FjsValues.UNDEFINED;
            }
        }
        if (strictRead) {
            throw strictError(ti, name, 'neither a field nor a relationship');
        }
        return FjsValues.UNDEFINED;
    }

    private static Object fieldValue(TypeInfo ti, String name, Object v) {
        if (v == null) {
            return null;
        }
        if (v instanceof Id) {
            return String.valueOf(v);
        }
        if (v instanceof Blob) {
            throw FjsError.typeError((ti == null ? '' : ti.name + '.') + name + ' is a field of a type ForceScript does not support');
        }
        if (v instanceof Decimal && !(v instanceof Integer)) {
            return FjsValues.num((Decimal) v);
        }
        return v;
    }

    public static Boolean has(SObject rec, String name) {
        TypeInfo ti = info(rec.getSObjectType());
        if (ti.fields.containsKey(name)) {
            return rec.isSet(name);
        }
        if (ti.parentRelationships.contains(name)) {
            try {
                rec.getSObject(name);
                return true;
            } catch (SObjectException e) {
                return false;
            }
        }
        if (ti.childRelationships.contains(name)) {
            try {
                rec.getSObjects(name);
                return true;
            } catch (SObjectException e) {
                return false;
            }
        }
        return false;
    }

    /** What Object.keys and spread cover: fields that have been set, and parent relationships that have a value. */
    public static List<String> keys(SObject rec) {
        TypeInfo ti = info(rec.getSObjectType());
        List<String> out = new List<String>();
        for (String f : ti.fieldOrder) {
            FjsBudget.step(1);
            if (rec.isSet(f)) {
                out.add(f);
            }
        }
        for (String k : rec.getPopulatedFieldsAsMap().keySet()) {
            if (ti.parentRelationships.contains(k)) {
                out.add(k);
            }
        }
        return out;
    }

    /** The plain object produced by spreading. */
    public static Map<String, Object> toPlain(SObject rec) {
        Map<String, Object> out = new Map<String, Object>();
        for (String k : keys(rec)) {
            out.put(k, get(rec, k));
        }
        return out;
    }

    // ---- new SObject.Account(...) ----

    public static SObject construct(FjsBuiltins.Fn ctor, List<Object> args) {
        Object first = args.isEmpty() ? FjsValues.UNDEFINED : args[0];
        SObject rec;
        Object overrides = args.size() > 1 ? args[1] : FjsValues.UNDEFINED;
        if (FjsValues.isRecord(first)) {
            SObject src = (SObject) first;
            if (src.getSObjectType() != ctor.sobjectType) {
                throw FjsError.typeError('Cannot pass a ' + info(src.getSObjectType()).name + ' record to the ' + ctor.name + ' constructor');
            }
            rec = src.clone(true, false, false, false);
        } else {
            rec = ctor.sobjectType.newSObject();
            overrides = first;
        }
        if (overrides instanceof Map<String, Object>) {
            applyValues(rec, (Map<String, Object>) overrides);
        } else if (!FjsValues.isNullish(overrides)) {
            throw FjsError.typeError('The argument of the ' + ctor.name + ' constructor must be a plain object or a record');
        }
        return rec;
    }

    private static void applyValues(SObject rec, Map<String, Object> values) {
        TypeInfo ti = info(rec.getSObjectType());
        for (String k : values.keySet()) {
            Object v = values.get(k);
            if (ti.parentRelationships.contains(k) || ti.childRelationships.contains(k)) {
                continue;
            }
            if (!ti.fields.containsKey(k)) {
                throw FjsError.typeError(ti.name + ' has no field "' + k + '"');
            }
            if (FjsValues.isUndefined(v)) {
                continue;
            }
            Object converted = v == null ? null : convertForField(ti, k, v);
            try {
                rec.put(k, converted);
            } catch (SObjectException e) {
                // Skips fields whose values cannot be set in memory, such as formulas, auto numbers and system fields
                if (!e.getMessage().containsIgnoreCase('not writeable') && !e.getMessage().containsIgnoreCase('not editable')) {
                    throw FjsError.typeError('Cannot set ' + ti.name + '.' + k + ': ' + e.getMessage());
                }
            }
        }
    }

    private static Object convertForField(TypeInfo ti, String name, Object v) {
        Schema.DisplayType t = ti.fields.get(name);
        String where0 = ti.name + '.' + name;
        switch on t {
            when DOUBLE, CURRENCY, PERCENT {
                if (!(v instanceof Decimal) || v instanceof FjsValues.NonFinite) {
                    throw FjsError.typeError(where0 + ' must be a number');
                }
                return (Decimal) v;
            }
            when INTEGER {
                if (!(v instanceof Decimal) || (Decimal) v != ((Decimal) v).round(System.RoundingMode.DOWN)) {
                    throw FjsError.typeError(where0 + ' must be an integer');
                }
                return ((Decimal) v).intValue();
            }
            when LONG {
                if (!(v instanceof Decimal)) {
                    throw FjsError.typeError(where0 + ' must be an integer');
                }
                return ((Decimal) v).longValue();
            }
            when BOOLEAN {
                if (!(v instanceof Boolean)) {
                    throw FjsError.typeError(where0 + ' must be a boolean');
                }
                return v;
            }
            when DATE {
                if (v instanceof Date) {
                    return v;
                }
                if (v instanceof String) {
                    try {
                        return Date.valueOf((String) v);
                    } catch (Exception e) {
                        throw FjsError.typeError(where0 + ' must be a date like "2026-12-01"');
                    }
                }
                throw FjsError.typeError(where0 + ' must be a date');
            }
            when DATETIME {
                if (v instanceof Datetime) {
                    return v;
                }
                if (v instanceof String) {
                    try {
                        return (Datetime) JSON.deserialize('"' + (String) v + '"', Datetime.class);
                    } catch (Exception e) {
                        throw FjsError.typeError(where0 + ' must be an ISO 8601 datetime');
                    }
                }
                throw FjsError.typeError(where0 + ' must be a datetime');
            }
            when ID, REFERENCE {
                if (!(v instanceof String)) {
                    throw FjsError.typeError(where0 + ' must be an Id string');
                }
                try {
                    return Id.valueOf((String) v);
                } catch (Exception e) {
                    throw FjsError.typeError('"' + v + '" passed to ' + where0 + ' is not a valid Id');
                }
            }
            when else {
                if (!(v instanceof String)) {
                    throw FjsError.typeError(where0 + ' must be a string');
                }
                return v;
            }
        }
    }
}
