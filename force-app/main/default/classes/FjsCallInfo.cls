/**
 * Information about a call to an external function. Records, for each position, whether the argument was omitted.
 */
public with sharing class FjsCallInfo {
    public String functionName;
    public List<Boolean> omitted;

    public FjsCallInfo(String functionName, List<Boolean> omitted) {
        this.functionName = functionName;
        this.omitted = omitted;
    }

    public Boolean isOmitted(Integer index) {
        return index < omitted.size() && omitted[index];
    }
}
