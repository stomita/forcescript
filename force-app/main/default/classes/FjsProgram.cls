/**
 * A compiled program. Holds the instruction list of each function, the constant table, and the map from instruction
 * positions to source positions.
 * It depends only on the source, not on the runtime (FjsRuntime).
 */
public with sharing class FjsProgram {
    // Instruction numbers. Each instruction is followed by a fixed number of integer arguments
    public static final Integer NOP = 0;
    public static final Integer PUSH_CONST = 1; // k
    public static final Integer UNDEF = 2;
    public static final Integer POP = 3;
    public static final Integer DUP = 4;
    public static final Integer DUP2 = 5;
    public static final Integer POP_UNDER = 6; // n
    public static final Integer LOAD_LOCAL = 7; // slot
    public static final Integer LOAD_LOCAL_TDZ = 8; // slot, nameK
    public static final Integer STORE_LOCAL = 9; // slot
    public static final Integer STORE_LOCAL_TDZ = 10; // slot, nameK
    public static final Integer TDZ_LOCAL = 11; // slot
    public static final Integer LOAD_ENV = 12; // hops, index, nameK
    public static final Integer STORE_ENV = 13; // hops, index
    public static final Integer STORE_ENV_TDZ = 14; // hops, index, nameK
    public static final Integer LOAD_GLOBAL = 15; // nameK
    public static final Integer TYPEOF_GLOBAL = 16; // nameK
    public static final Integer PUSH_ENV = 17; // size
    public static final Integer POP_ENV = 18;
    public static final Integer COPY_ENV = 19;
    public static final Integer ADD = 20;
    public static final Integer SUB = 21;
    public static final Integer MUL = 22;
    public static final Integer DIV = 23;
    public static final Integer MOD = 24;
    public static final Integer POW = 25;
    public static final Integer NEG = 26;
    public static final Integer PLUS = 27;
    public static final Integer LOGICAL_NOT = 28;
    public static final Integer TYPEOF = 29;
    public static final Integer LT = 30;
    public static final Integer GT = 31;
    public static final Integer LE = 32;
    public static final Integer GE = 33;
    public static final Integer SEQ = 34;
    public static final Integer SNE = 35;
    public static final Integer EQ = 36;
    public static final Integer NE = 37;
    public static final Integer HAS_PROP = 38;
    public static final Integer INSTANCE_OF = 39;
    public static final Integer INC = 40;
    public static final Integer DEC = 41;
    public static final Integer TO_NUMERIC = 42;
    public static final Integer JUMP = 43; // target
    public static final Integer JUMP_IF_FALSE = 44; // target
    public static final Integer JUMP_IF_TRUE = 45; // target
    public static final Integer JUMP_IF_FALSE_KEEP = 46; // target
    public static final Integer JUMP_IF_TRUE_KEEP = 47; // target
    public static final Integer JUMP_IF_NOT_NULLISH_KEEP = 48; // target
    public static final Integer OPT_CHAIN = 49; // target
    public static final Integer OPT_CHAIN_METHOD = 50; // target
    public static final Integer NEW_ARRAY = 51;
    public static final Integer ARRAY_PUSH = 52;
    public static final Integer ARRAY_SPREAD = 53;
    public static final Integer NEW_OBJECT = 54;
    public static final Integer OBJ_SET = 55;
    public static final Integer OBJ_SPREAD = 56;
    public static final Integer GET_PROP_K = 57; // nameK
    public static final Integer GET_PROP = 58;
    public static final Integer SET_PROP_K = 59; // nameK
    public static final Integer SET_PROP = 60;
    public static final Integer CALL = 61; // argc
    public static final Integer CALL_METHOD = 62; // argc
    public static final Integer CALL_SPREAD = 63;
    public static final Integer CALL_METHOD_SPREAD = 64;
    public static final Integer NEW_CALL = 65; // argc
    public static final Integer NEW_SPREAD = 66;
    public static final Integer CLOSURE = 67; // fnIndex
    public static final Integer RETURN_VALUE = 68;
    public static final Integer RETURN_UNDEF = 69;
    public static final Integer THROW_VALUE = 70;
    public static final Integer TRY_BEGIN = 71; // target
    public static final Integer TRY_END = 72;
    public static final Integer ITER_INIT = 73;
    public static final Integer ITER_NEXT = 74; // target
    public static final Integer TEMPLATE = 75; // n
    // A try for finally: on entering the handler, pushes the exception itself (with its stack trace) rather than the exception value
    public static final Integer TRY_BEGIN_FINALLY = 76; // target
    // Rethrows the exception pushed by TRY_BEGIN_FINALLY with its original stack trace
    public static final Integer RETHROW = 77;
    // Destructuring: throws a TypeError if the value on top is null or undefined (the value stays)
    public static final Integer DESTRUCTURE_CHECK = 78;
    // Destructuring: replaces the iterable on top with a list of its values
    public static final Integer ITER_TO_LIST = 79;
    // Destructuring: replaces the list on top with a new list of its elements from the index on
    public static final Integer LIST_REST = 80; // index
    // Destructuring: pops a list of keys and the object under it, and pushes a plain object with the other properties
    public static final Integer OBJ_REST = 81;
    // delete obj[key]: pops the key and the object, and pushes true
    public static final Integer DELETE_PROP = 82;
    // Pushes a new regular expression value made from the compiled one in the constant (each evaluation of a
    // literal is a different object)
    public static final Integer NEW_REGEX = 83; // k

    public class FnProto {
        public List<Integer> code = new List<Integer>();
        public List<Object> consts = new List<Object>();
        // Same length as code. The source position (counted from 0) each instruction came from
        public List<Integer> pos = new List<Integer>();
        public Integer numSlots = 0;
        public Integer paramCount = 0;
        // The slot that receives the remaining arguments as an array (...args), or -1
        public Integer restSlot = -1;
        public String name;
    }

    public String source;
    public String mode;
    public List<FnProto> fns = new List<FnProto>();
    // Names supplied by the host (names that are neither builtins nor declared in the script)
    public Set<String> freeNames = new Set<String>();

    /** Runs. Inputs are name and value pairs. The result is returned with undefined turned into null. */
    public Object run(FjsRuntime rt, Map<String, Object> inputs) {
        if (rt == null) {
            rt = new FjsRuntime();
        }
        return rt.execute(this, inputs);
    }

    /** Runs with the inputs and the result declared (see FjsRuntime.run). */
    public Object run(FjsRuntime rt, Map<String, Object> inputs, FjsSignature io) {
        if (rt == null) {
            rt = new FjsRuntime();
        }
        return rt.execute(this, inputs, io);
    }

    public List<Integer> lineCol(Integer offset) {
        Integer line = 1;
        Integer col = 1;
        if (offset == null) {
            return new List<Integer>{ 0, 0 };
        }
        for (Integer i = 0; i < offset && i < source.length(); i++) {
            if (source.charAt(i) == 10) {
                line++;
                col = 1;
            } else {
                col++;
            }
        }
        return new List<Integer>{ line, col };
    }
}
