/**
 * A script plain object. The properties are held in props, in insertion order. See FjsArray for why it is not a bare
 * Map.
 */
public with sharing class FjsObject {
    public Map<String, Object> props;
    // A read-only object (a value the host defined): assignment and delete are TypeErrors
    public Boolean readOnly = false;

    public FjsObject() {
        props = new Map<String, Object>();
    }

    public FjsObject(Map<String, Object> props) {
        this.props = props;
    }
}
