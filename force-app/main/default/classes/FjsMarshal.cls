/**
 * Checks and conversion at the boundary with external functions.
 * Inside scripts, plain arrays are List<Object> and plain objects are Map<String, Object>. Records keep the same
 * reference.
 */
public with sharing class FjsMarshal {
    public static final Integer MAX_DEPTH = 50;

    /** The script value of a registered external function. */
    public class HostFn {
        public String name;
        public FjsFunction impl;
        public FjsSignature sig;
        // The function itself, if it declares what it uses of the limits
        public FjsUsage usage;
        public HostFn(String name, FjsFunction impl, FjsSignature sig) {
            this.name = name;
            this.impl = impl;
            this.sig = sig;
            this.usage = impl instanceof FjsUsage ? (FjsUsage) impl : null;
        }
    }

    // ---- Values coming from the host ----

    /**
     * Whether a host value is a single record. A list of records such as List<Contact> is also instanceof SObject in
     * Apex, so lists are excluded (script values never hold a bare list, but host values can).
     */
    private static Boolean isHostRecord(Object v) {
        return v instanceof SObject && !(v instanceof List<Object>);
    }

    /**
     * Converts a value the host defines for every run of a runtime (FjsRuntime.define): as toScript, but every array,
     * plain object and Set in it is read-only, so that no run can change what a later run sees.
     */
    public static Object toScriptReadOnly(Object v) {
        Object out = toScript(v, 0);
        markReadOnly(out);
        return out;
    }

    // The value was just made by toScript, so it is a tree no deeper than MAX_DEPTH
    private static void markReadOnly(Object v) {
        if (v instanceof FjsArray) {
            FjsArray a = (FjsArray) v;
            a.readOnly = true;
            for (Object item : a.items) {
                markReadOnly(item);
            }
        } else if (v instanceof FjsObject) {
            FjsObject o = (FjsObject) v;
            o.readOnly = true;
            for (Object item : o.props.values()) {
                markReadOnly(item);
            }
        } else if (v instanceof FjsCollections.Base) {
            ((FjsCollections.Base) v).readOnly = true;
        }
    }

    /**
     * Converts a host value into a script value: List<Object> becomes an array and Map<String, Object> a plain object
     * (new containers), Apex sets become Sets, and records and primitives are kept as they are.
     */
    public static Object toScript(Object v, Integer level) {
        if (level > MAX_DEPTH) {
            throw new FjsException('The input is nested too deeply (possibly a circular reference)');
        }
        FjsQuota.step(1);
        if (v == null || v instanceof String || v instanceof Boolean || isHostRecord(v) || v instanceof Integer) {
            return v;
        }
        if (v instanceof Decimal) {
            String s = String.valueOf(v);
            if (s.equals('NaN')) {
                return FjsValues.NAN;
            }
            if (s.equals('Infinity')) {
                return FjsValues.INFINITY;
            }
            if (s.equals('-Infinity')) {
                return FjsValues.NEG_INFINITY;
            }
            return FjsValues.num(Decimal.valueOf(s));
        }
        if (v instanceof List<Object>) {
            List<Object> out = new List<Object>();
            for (Object item : (List<Object>) v) {
                out.add(toScript(item, level + 1));
            }
            return new FjsArray(out);
        }
        if (v instanceof Map<String, Object>) {
            Map<String, Object> m = (Map<String, Object>) v;
            Map<String, Object> out = new Map<String, Object>();
            for (String k : m.keySet()) {
                out.put(k, toScript(m.get(k), level + 1));
            }
            return new FjsObject(out);
        }
        if (v instanceof Set<Id>) {
            List<Object> items = new List<Object>();
            for (Id i : (Set<Id>) v) {
                items.add(i == null ? null : String.valueOf(i));
            }
            return FjsCollections.fromApexSet(items);
        }
        if (v instanceof Set<String>) {
            List<Object> items = new List<Object>();
            for (String item : (Set<String>) v) {
                items.add(item);
            }
            return FjsCollections.fromApexSet(items);
        }
        if (v instanceof Set<Integer>) {
            List<Object> items = new List<Object>();
            for (Integer i : (Set<Integer>) v) {
                items.add(i);
            }
            return FjsCollections.fromApexSet(items);
        }
        if (v instanceof Set<Decimal>) {
            List<Object> items = new List<Object>();
            for (Decimal d : (Set<Decimal>) v) {
                items.add(d == null ? null : toScript(d, level + 1));
            }
            return FjsCollections.fromApexSet(items);
        }
        if (v instanceof Date || v instanceof Datetime || v instanceof Time) {
            return v;
        }
        if (v instanceof FjsHostObject || v instanceof FjsHostConstructor) {
            // Host objects and host constructors are passed as they are
            return v;
        }
        throw new FjsException('A value of a type ForceScript cannot handle was passed (' + describe(v) + ')');
    }

    private static String describe(Object v) {
        String s = String.valueOf(v);
        return s.length() > 60 ? s.left(60) + '…' : s;
    }

    // ---- Calling external functions ----

    public static Object callHost(HostFn fn, List<Object> args) {
        FjsQuota.check();
        List<FjsSignature.Param> params = fn.sig.params;
        List<Object> converted = new List<Object>();
        List<Boolean> omitted = new List<Boolean>();
        for (Integer i = 0; i < params.size(); i++) {
            FjsSignature.Param prm = params[i];
            Object v = i < args.size() ? args[i] : FjsValues.UNDEFINED;
            String where0 = 'argument ' + (i + 1) + ' (' + prm.name + ') of ' + fn.name;
            if (FjsValues.isUndefined(v)) {
                if (!prm.optional) {
                    throw FjsError.typeError(where0 + ' cannot be omitted');
                }
                converted.add(null);
                omitted.add(true);
                continue;
            }
            omitted.add(false);
            if (v == null) {
                if (!prm.nullable) {
                    throw FjsError.typeError('Cannot pass null to ' + where0);
                }
                converted.add(null);
                continue;
            }
            converted.add(toHostArg(prm.type, prm.sobjectType, v, where0));
        }
        FjsCallInfo info = new FjsCallInfo(fn.name, omitted);
        Map<String, Integer> needs = fn.usage == null ? null : needs(fn, converted, info);
        // In program mode, a savepoint set before the run's first external function makes the run's DML undoable.
        // An active savepoint makes callouts fail, so it is released (or not set) before a function that declares
        // callouts, as long as no function that may do DML has been called since it was set. A function may do DML
        // unless it declares its usage without DML
        Boolean undoesDml = FjsQuota.undoesDml;
        Boolean declaresCallouts = needs != null && positive(needs, FjsLimitsQuota.CALLOUTS);
        Boolean mayDoDml = needs == null || positive(needs, FjsLimitsQuota.DML_STATEMENTS) || positive(needs, FjsLimitsQuota.DML_ROWS);
        Boolean savepoint = undoesDml && !declaresCallouts;
        if (savepoint) {
            needs = needs == null ? new Map<String, Integer>() : new Map<String, Integer>(needs);
            needs.put(FjsLimitsQuota.DML_STATEMENTS, nonNull(needs.get(FjsLimitsQuota.DML_STATEMENTS)) + FjsQuota.savepointStatementsNeeded());
        }
        if (needs != null) {
            FjsQuota.checkResources(fn.name, needs);
        }
        if (undoesDml && declaresCallouts) {
            FjsQuota.releaseUnusedSavepoint();
        }
        if (savepoint) {
            FjsQuota.ensureSavepoint();
        }
        if (undoesDml && mayDoDml) {
            FjsQuota.noteMayDoDml();
        }
        FjsQuota.externalCalled = true;
        FjsQuota.currentExternal = fn.name;
        Object ret;
        try {
            ret = fn.impl.call(converted, info);
        } catch (FjsBusinessException be) {
            FjsError err = new FjsError(be.errorName, be.getMessage());
            for (String k : be.details.keySet()) {
                Object d = be.details.get(k);
                if (!(d == null || d instanceof String || d instanceof Boolean || d instanceof Decimal)) {
                    throw contractViolation('The value of "' + k + '" in a business error thrown by ' + fn.name + ' must be a primitive');
                }
                err.props.put(k, d instanceof Decimal ? toScript(d, 0) : d);
            }
            throw FjsError.raise(err);
        } catch (Exception e) {
            if (FjsException.isOwn(e)) {
                throw e;
            }
            throw FjsException.externalError('External function ' + fn.name, e);
        } finally {
            FjsQuota.currentExternal = null;
        }
        FjsQuota.check();
        return fromHostReturn(fn, ret);
    }

    private static Boolean positive(Map<String, Integer> needs, String resource) {
        Integer amount = needs.get(resource);
        return amount != null && amount > 0;
    }

    private static Integer nonNull(Integer n) {
        return n == null ? 0 : n;
    }

    private static Map<String, Integer> needs(HostFn fn, List<Object> converted, FjsCallInfo info) {
        Map<String, Integer> needs;
        try {
            needs = fn.usage.estimate(converted, info);
        } catch (Exception e) {
            if (FjsException.isOwn(e)) {
                throw e;
            }
            throw FjsException.externalError('The usage estimate of external function ' + fn.name, e);
        }
        if (needs == null) {
            return null;
        }
        for (String resource : needs.keySet()) {
            Integer amount = needs.get(resource);
            if (amount == null || amount < 0) {
                throw contractViolation(fn.name + ' says it uses ' + amount + ' of ' + resource + ' (it must be zero or more)');
            }
        }
        return needs;
    }

    private static Integer dateKind(FjsType type) {
        return type == FjsType.DATE_VALUE ? FjsDates.K_DATE : (type == FjsType.DATETIME_VALUE ? FjsDates.K_DATETIME : FjsDates.K_TIME);
    }

    public static FjsException contractViolation(String message) {
        FjsException e = new FjsException(message);
        e.name = 'HostContractViolation';
        e.externalCalled = true;
        return e;
    }

    private static Object toHostArg(FjsType type, String sobjectType, Object v, String where0) {
        switch on type {
            when STRING_VALUE {
                if (v instanceof String) {
                    return v;
                }
            }
            when ID_VALUE {
                if (v instanceof String) {
                    try {
                        return Id.valueOf((String) v);
                    } catch (Exception e) {
                        throw FjsError.typeError('"' + v + '" passed as ' + where0 + ' is not a valid Id');
                    }
                }
            }
            when DECIMAL_VALUE {
                if (v instanceof Decimal) {
                    return (Decimal) v;
                }
                if (v instanceof FjsValues.NonFinite) {
                    throw FjsError.typeError('Cannot pass Infinity or NaN to ' + where0);
                }
            }
            when BOOLEAN_VALUE {
                if (v instanceof Boolean) {
                    return v;
                }
            }
            when DATE_VALUE, DATETIME_VALUE, TIME_VALUE {
                if (FjsDates.kind(v) == dateKind(type)) {
                    return v;
                }
            }
            when SOBJECT_VALUE {
                if (FjsValues.isRecord(v)) {
                    checkRecordType((SObject) v, sobjectType, where0);
                    return v;
                }
            }
            when SOBJECT_LIST {
                if (v instanceof FjsArray) {
                    List<SObject> out = newRecordList(sobjectType);
                    List<Object> items = ((FjsArray) v).items;
                    for (Integer i = 0; i < items.size(); i++) {
                        Object item = items[i];
                        String at = 'element ' + (i + 1) + ' of ' + where0;
                        if (!(FjsValues.isRecord(item))) {
                            throw FjsError.typeError(at + ' is not a record');
                        }
                        checkRecordType((SObject) item, sobjectType, at);
                        out.add((SObject) item);
                    }
                    return out;
                }
            }
            when OBJECT_MAP {
                if (v instanceof FjsObject || v instanceof FjsCollections.ScriptMap) {
                    return toHostDeep(v, where0, 0);
                }
            }
            when OBJECT_LIST {
                if (v instanceof FjsArray || v instanceof FjsCollections.ScriptSet) {
                    return toHostDeep(v, where0, 0);
                }
            }
            when STRING_LIST, STRING_SET {
                List<Object> items = elementsOf(v);
                if (items != null) {
                    List<String> out = new List<String>();
                    for (Object item : items) {
                        if (!(item == null || item instanceof String || FjsValues.isUndefined(item))) {
                            throw FjsError.typeError('The elements of ' + where0 + ' must be strings');
                        }
                        out.add(FjsValues.isUndefined(item) ? null : (String) item);
                    }
                    return type == FjsType.STRING_LIST ? (Object) out : (Object) new Set<String>(out);
                }
            }
            when ID_SET {
                List<Object> items = elementsOf(v);
                if (items != null) {
                    Set<Id> out = new Set<Id>();
                    for (Object item : items) {
                        if (FjsValues.isNullish(item)) {
                            out.add(null);
                            continue;
                        }
                        try {
                            out.add(Id.valueOf((String) item));
                        } catch (Exception e) {
                            throw FjsError.typeError('The element "' + FjsValues.toStr(item) + '" of ' + where0 + ' is not a valid Id');
                        }
                    }
                    return out;
                }
            }
            when DECIMAL_LIST, DECIMAL_SET {
                List<Object> items = elementsOf(v);
                if (items != null) {
                    List<Decimal> out = new List<Decimal>();
                    for (Object item : items) {
                        if (FjsValues.isNullish(item)) {
                            out.add(null);
                            continue;
                        }
                        if (!(item instanceof Decimal)) {
                            throw FjsError.typeError('The elements of ' + where0 + ' must be finite numbers');
                        }
                        out.add((Decimal) item);
                    }
                    if (type == FjsType.DECIMAL_LIST) {
                        return out;
                    }
                    // Merges Integer 1 and Decimal 1.0 and the like into one
                    Set<Decimal> uniq = new Set<Decimal>();
                    for (Decimal d : out) {
                        uniq.add(d == null ? null : d.stripTrailingZeros());
                    }
                    return uniq;
                }
            }
            when ANY_VALUE {
                return toHostDeep(v, where0, 0);
            }
        }
        throw FjsError.typeError(where0 + ' must be ' + type + ' (got ' + FjsValues.typeOf(v) + ')');
    }

    /** The elements of an array or a Set, or null for other values. */
    private static List<Object> elementsOf(Object v) {
        if (v instanceof FjsArray) {
            return ((FjsArray) v).items;
        }
        if (v instanceof FjsCollections.ScriptSet) {
            return FjsCollections.setValues((FjsCollections.ScriptSet) v);
        }
        return null;
    }

    private static void checkRecordType(SObject rec, String sobjectType, String where0) {
        if (sobjectType != null && !FjsRecords.info(rec.getSObjectType()).name.equals(sobjectType)) {
            throw FjsError.typeError(where0 + ' must be a ' + sobjectType + ' record (got ' + FjsRecords.info(rec.getSObjectType()).name + ')');
        }
    }

    private static List<SObject> newRecordList(String sobjectType) {
        if (sobjectType == null) {
            return new List<SObject>();
        }
        return (List<SObject>) Type.forName('List<' + sobjectType + '>').newInstance();
    }

    /**
     * Deeply converts a script value into a form that can be passed to Apex. undefined becomes null, except that a key
     * whose value is undefined is left out of a plain object or a Map (as JSON.stringify does).
     */
    public static Object toHostDeep(Object v, String where0, Integer level) {
        if (level > MAX_DEPTH) {
            throw FjsError.typeError(where0 + ' is nested too deeply (possibly a circular reference)');
        }
        FjsQuota.step(1);
        if (v == null || FjsValues.isUndefined(v)) {
            return null;
        }
        if (v instanceof String || v instanceof Boolean || v instanceof Decimal || FjsValues.isRecord(v) ||
            v instanceof Date || v instanceof Datetime || v instanceof Time) {
            return v;
        }
        if (v instanceof FjsValues.NonFinite) {
            throw FjsError.typeError('Cannot pass Infinity or NaN to ' + where0);
        }
        List<Object> items = elementsOf(v);
        if (items != null) {
            List<Object> out = new List<Object>();
            for (Object item : items) {
                out.add(toHostDeep(item, where0, level + 1));
            }
            return out;
        }
        Map<String, Object> m = v instanceof FjsObject ? ((FjsObject) v).props
            : (v instanceof FjsCollections.ScriptMap ? FjsCollections.toStringKeyedMap((FjsCollections.ScriptMap) v, where0) : null);
        if (m != null) {
            Map<String, Object> out = new Map<String, Object>();
            for (String k : m.keySet()) {
                Object item = m.get(k);
                if (!FjsValues.isUndefined(item)) {
                    out.put(k, toHostDeep(item, where0, level + 1));
                }
            }
            return out;
        }
        if (v instanceof FjsHostObject) {
            return v;
        }
        throw FjsError.typeError('Cannot pass a ' + FjsValues.typeOf(v) + ' value (a function, an error value, a builtin object and so on) to ' + where0);
    }

    /** The arguments of new on a host constructor, converted as an ANY_VALUE argument of an external function is. */
    public static List<Object> constructorArgs(FjsHostConstructor ctor, List<Object> args) {
        List<Object> out = new List<Object>();
        for (Integer i = 0; i < args.size(); i++) {
            out.add(toHostDeep(args[i], 'argument ' + (i + 1) + ' of new ' + ctor.constructorName(), 0));
        }
        return out;
    }

    // ---- Return values of external functions ----

    private static Object fromHostReturn(HostFn fn, Object ret) {
        FjsSignature sig = fn.sig;
        if (sig.returnType == FjsType.NONE) {
            return FjsValues.UNDEFINED;
        }
        if (ret == null) {
            if (!sig.returnNullable) {
                throw contractViolation(fn.name + ' returned null (its signature does not return null)');
            }
            return null;
        }
        return fromHost(sig.returnType, sig.returnSObjectType, ret, 'the return value of ' + fn.name, true);
    }

    /**
     * An input of a script whose inputs the host declares: checked and converted as the return value of an external
     * function is. A value that does not match is the host's error.
     */
    public static Object inputToScript(FjsSignature.Param prm, Object v) {
        if (v == null) {
            if (!prm.nullable) {
                throw hostError('The input ' + prm.name + ' is null (its declaration does not accept null)', false);
            }
            return null;
        }
        return fromHost(prm.type, prm.sobjectType, v, 'the input ' + prm.name, false);
    }

    /**
     * The result of a script. With a declaration (sig), it is checked and converted as an argument of an external
     * function is; without one (sig is null), it is converted as an ANY_VALUE argument is. A value that cannot be
     * passed is an error of the script that nobody can catch (the script has ended).
     */
    public static Object resultToHost(FjsSignature sig, Object v) {
        if (sig == null) {
            // No declaration: converted by the kind of each value, as an ANY_VALUE argument is
            try {
                return toHostDeep(v, 'the result', 0);
            } catch (FjsError.ThrowException e) {
                throw resultError(FjsValues.toStr(((FjsError) e.value).message).capitalize());
            }
        }
        if (sig.returnType == FjsType.NONE) {
            return null;
        }
        if (v == null || FjsValues.isUndefined(v)) {
            if (!sig.returnNullable) {
                throw resultError('The result is ' + (v == null ? 'null' : 'undefined') + ' (its declaration does not accept null)');
            }
            return null;
        }
        try {
            return toHostArg(sig.returnType, sig.returnSObjectType, v, 'the result');
        } catch (FjsError.ThrowException e) {
            throw resultError(FjsValues.toStr(((FjsError) e.value).message).capitalize());
        }
    }

    private static FjsException resultError(String message) {
        FjsException e = new FjsException(message);
        e.name = 'ResultError';
        e.externalCalled = FjsQuota.externalCalled;
        return e;
    }

    private static FjsException hostError(String message, Boolean external) {
        if (external) {
            return contractViolation(message.capitalize());
        }
        FjsException e = new FjsException(message.capitalize());
        e.name = 'HostContractViolation';
        return e;
    }

    private static Object fromHost(FjsType type, String sobjectType, Object ret, String where0, Boolean external) {
        switch on type {
            when STRING_VALUE {
                if (ret instanceof String) {
                    return ret;
                }
            }
            when ID_VALUE {
                // An Id is also a String in Apex; a String must be a valid Id. Scripts get the 18-character form
                if (ret instanceof String) {
                    Id idValue;
                    try {
                        idValue = Id.valueOf((String) ret);
                    } catch (Exception e) {
                        throw hostError(where0 + ' is not a valid Id: ' + describe(ret), external);
                    }
                    return String.valueOf(idValue);
                }
            }
            when DECIMAL_VALUE {
                if (ret instanceof Decimal) {
                    return toScript(ret, 0);
                }
            }
            when BOOLEAN_VALUE {
                if (ret instanceof Boolean) {
                    return ret;
                }
            }
            when DATE_VALUE, DATETIME_VALUE, TIME_VALUE {
                if (FjsDates.kind(ret) == dateKind(type)) {
                    return ret;
                }
            }
            when SOBJECT_VALUE {
                if (isHostRecord(ret)) {
                    checkHostRecordType((SObject) ret, sobjectType, where0, external);
                    return ret;
                }
            }
            when SOBJECT_LIST {
                if (ret instanceof List<SObject>) {
                    List<Object> out = new List<Object>();
                    for (SObject rec : (List<SObject>) ret) {
                        if (rec == null) {
                            throw hostError(where0 + ' contains a null element', external);
                        }
                        checkHostRecordType(rec, sobjectType, where0, external);
                        out.add(rec);
                    }
                    return new FjsArray(out);
                }
            }
            when OBJECT_MAP {
                if (ret instanceof Map<String, Object>) {
                    return toScript(ret, 0);
                }
            }
            when OBJECT_LIST, STRING_LIST, DECIMAL_LIST {
                if (ret instanceof List<Object>) {
                    return toScript(ret, 0);
                }
            }
            when STRING_SET, ID_SET, DECIMAL_SET {
                if (ret instanceof Set<String> || ret instanceof Set<Id> || ret instanceof Set<Decimal> || ret instanceof Set<Integer>) {
                    return toScript(ret, 0);
                }
            }
            when ANY_VALUE {
                return toScript(ret, 0);
            }
        }
        throw hostError(where0 + ' does not match ' + (external ? 'the signature' : 'its declaration') + ' (' + type + '): ' + describe(ret), external);
    }

    private static void checkHostRecordType(SObject rec, String sobjectType, String where0, Boolean external) {
        String actual = FjsRecords.info(rec.getSObjectType()).name;
        if (sobjectType != null && !actual.equals(sobjectType)) {
            throw hostError(where0 + ' contains a ' + actual + ' record (' + (external ? 'the signature says ' : 'declared as ') + sobjectType + ')', external);
        }
    }
}
