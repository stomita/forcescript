/**
 * An external function. The host implements it and registers it with FjsRuntime under a name.
 * call receives as many arguments as the signature declares, with the Apex types the signature specifies.
 * Business errors that scripts may see are thrown as FjsBusinessException. Scripts cannot catch any other exception.
 */
public interface FjsFunction {
    FjsSignature signature();
    Object call(List<Object> args, FjsCallInfo info);
}
