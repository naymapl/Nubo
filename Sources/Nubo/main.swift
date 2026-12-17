import Foundation

signal(SIGPIPE, SIG_IGN)

// When ssh runs us as SSH_ASKPASS, relay the prompt to the running app and exit.
let env = ProcessInfo.processInfo.environment
if let socketPath = env["NUBO_ASKPASS_SOCKET"], env["SSH_ASKPASS_REQUIRE"] != nil {
    let prompt = CommandLine.arguments.dropFirst().joined(separator: " ")
    exit(AskpassHelper.run(socketPath: socketPath, prompt: prompt))
}

AppLanguage.applyOverride()
AppInfo.removeStaleSockets()
NuboApp.main()
