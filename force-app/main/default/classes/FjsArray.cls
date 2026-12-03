/**
 * A script array. The elements are held in items, a List<Object> the VM owns, except for the arrays of child
 * relationships of a record, which hold the record's own list. Read-only arrays (those child relationship arrays,
 * and the arrays in values the host defined) cannot be modified.
 *
 * Script arrays and plain objects are wrapped in classes of their own rather than held as a bare List or Map: an Apex
 * instanceof (or a failing cast) on a bare collection can walk its contents, and on a value nested a few thousand
 * levels deep that stops the transaction with an uncatchable LimitException. The VM only ever checks the wrapper.
 */
public with sharing class FjsArray {
    public List<Object> items;
    public Boolean readOnly = false;

    public FjsArray() {
        items = new List<Object>();
    }

    public FjsArray(List<Object> items) {
        this.items = items;
    }

    /** The child relationship records of a record, as they are (not copied). */
    public static FjsArray ofChildRecords(List<SObject> records) {
        FjsArray a = new FjsArray(records);
        a.readOnly = true;
        return a;
    }
}
