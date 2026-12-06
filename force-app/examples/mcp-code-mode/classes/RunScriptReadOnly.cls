/**
 * A sample MCP tool that runs a ForceScript script like RunScript but can only read data: the script gets query()
 * and describe(), not update(). An MCP client can call a read-only tool without asking the user first.
 */
@RestResource(urlMapping='/run-script-read-only')
global with sharing class RunScriptReadOnly {
    @HttpPost
    global static void run() {
        RunScript.respond(false);
    }
}
