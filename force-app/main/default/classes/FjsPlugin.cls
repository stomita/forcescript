/**
 * A set of names that a runtime gives scripts, applied to the runtime when it is created
 * (new FjsRuntime(config, plugins)). A plugin only calls the runtime's define and register, so it can add nothing a
 * host could not add itself: external functions, and values such as host objects (FjsHostObject) and host
 * constructors (FjsHostConstructor). FjsSObjectPlugin is the plugin a runtime applies by default.
 */
public interface FjsPlugin {
    void apply(FjsRuntime runtime);
}
