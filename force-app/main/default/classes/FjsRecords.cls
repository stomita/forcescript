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

    // Strict reads (FjsRuntime sets it for each run): reading a field that was not queried, or a name that is neither a
    // field nor a relationship, is a TypeError instead of undefined
    public static Boolean strictReads = false;

    private static Map<Schema.SObjectType, TypeInfo> infoByType = new Map<Schema.SObjectType, TypeInfo>();
    // The exact field names of every type described so far. Used for the fast read path
    private static Set<String> knownFieldNames = new Set<String>();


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
                    if (v instanceof String || v instanceof Integer || v instanceof Boolean || v instanceof Date) {
                        return v;
                    }
                    if (v instanceof Decimal) {
                        return FjsValues.num((Decimal) v);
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
        if (rec instanceof AggregateResult) {
            return aggregateValue((AggregateResult) rec, name);
        }
        TypeInfo ti = info(rec.getSObjectType());
        if (ti.fields.containsKey(name)) {
            if (!rec.isSet(name)) {
                if (strictReads) {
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
                if (strictReads) {
                    throw strictError(ti, name, 'not queried');
                }
                return FjsValues.UNDEFINED;
            }
        }
        if (ti.childRelationships.contains(name)) {
            try {
                List<SObject> children = rec.getSObjects(name);
                if (children == null) {
                    // Queried but empty (the same for newly created records). Returns an immutable empty array
                    return FjsArray.ofChildRecords(new List<SObject>());
                }
                FjsQuota.step(children.size());
                return FjsArray.ofChildRecords(children);
            } catch (SObjectException e) {
                if (strictReads) {
                    throw strictError(ti, name, 'not queried');
                }
                return FjsValues.UNDEFINED;
            }
        }
        if (strictReads) {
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

    // ---- Aggregate SOQL results (AggregateResult) ----
    // There is no field definition (describe), so column names (aliases, expr0 and the like, grouped fields) are read as they are with Apex get.
    // A name that is not a column throws SObjectException, so it becomes undefined, like a field that was not queried

    private static Object aggregateValue(AggregateResult rec, String name) {
        try {
            return fieldValue(null, name, rec.get(name));
        } catch (SObjectException e) {
            if (strictReads) {
                throw FjsError.typeError('The aggregate result has no column "' + name + '" (strict record reads)');
            }
            return FjsValues.UNDEFINED;
        }
    }

    public static Boolean has(SObject rec, String name) {
        if (rec instanceof AggregateResult) {
            try {
                rec.get(name);
                return true;
            } catch (SObjectException e) {
                return false;
            }
        }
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
        if (rec instanceof AggregateResult) {
            // In aggregate results, columns whose value is null are also in getPopulatedFieldsAsMap (every column in the SELECT is listed)
            return new List<String>(rec.getPopulatedFieldsAsMap().keySet());
        }
        TypeInfo ti = info(rec.getSObjectType());
        List<String> out = new List<String>();
        for (String f : ti.fieldOrder) {
            FjsQuota.step(1);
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

    // ---- new SObject.Account(...) ----

    public static SObject construct(FjsSObjectPlugin.SObjectConstructor ctor, List<Object> args) {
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
        if (overrides instanceof FjsObject) {
            applyValues(rec, ((FjsObject) overrides).props);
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

    private static Object dateForField(Integer k, Object v, String where0, String expected) {
        if (FjsDates.kind(v) == k) {
            return v;
        }
        Object r = v instanceof String ? FjsDates.parse(k, (String) v) : null;
        if (r == null) {
            throw FjsError.typeError(where0 + ' must be ' + expected);
        }
        return r;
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
                return dateForField(FjsDates.K_DATE, v, where0, 'a Date or a string like "2026-12-01"');
            }
            when DATETIME {
                return dateForField(FjsDates.K_DATETIME, v, where0, 'a Datetime or a string like "2026-12-01T03:00:00Z"');
            }
            when TIME {
                return dateForField(FjsDates.K_TIME, v, where0, 'a Time or a string like "09:00"');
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
