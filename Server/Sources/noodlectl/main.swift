import CommandOutput
import Foundation
import ServerCore

/// noodlectl: the administrator's tool for a running Noodle Server, noodled, as ncomputerctl is for ncomputerd. It asks
/// noodled through its control socket, which only noodled's own account may open, so it runs as that account.

let usage = """
USAGE: noodlectl <command> [--config <path>]

Manages a Noodle Server. Run it as the account noodled runs as.

COMMANDS:
  check                                 Reads the configuration, reports every problem in it, and lists the
                                        logins nobody has signed in to yet.
  harness [list]                        Lists each harness and profile: signed in or not, the plans lending it, and
                                        while noodled runs, how much of each usage window it has used.
  harness login <login>                 Signs the server in to a login, as the list names it: claude-code, codex,
                                        or a profile such as claude-code/Work, with the harness's own sign-in.
  stop                                  Stops the running server, as Ctrl+C or the service manager would, and
                                        returns once it no longer answers.
\(ServerPeopleCommand.usage)
\(ServerBotCommand.usage)
\(ServerNoticeCommand.usage)
\(ServerUsageCommand.usage)
  computer [list]                       Lists the computers Noodle Computer lends the server, and whose each is.
  computer lend <computer> --to <user>  Makes a computer someone's, as one they made is: listed for them, for their
                                        bots. Name it by its name or ID; one added with ncomputerctl is nobody's.
  computer return <computer>            Takes a computer back from whoever has it, and from their bots.

OPTIONS:
  --config <path>  noodled's configuration file, which says where it answers (default: \(ServerConfiguration.defaultFile.path)).
  --json           Prints one JSON document for scripts, with "version": 1; a failure is {"error", "code"} on
                   standard error. Exit status: 0 done, 1 refused or failed, 64 used wrongly, 69 noodled not running.
"""

/// Says what went wrong, as the error object with --json, and ends with its status.
func fail(_ message: String, code: CommandOutput.Code) -> Never {
    exit(AdminCommandLine.fail(message, code: code))
}

func fail(_ error: Error) -> Never { exit(AdminCommandLine.fail(error)) }

var arguments = Array(CommandLine.arguments.dropFirst())
AdminCommandLine.json = CommandOutput.json(&arguments)
var file = ServerConfiguration.defaultFile
if let index = arguments.firstIndex(of: "--config") {
    guard index + 1 < arguments.count else { fail("--config needs the path to a configuration file.", code: .invalid) }
    file = URL(fileURLWithPath: arguments[index + 1])
    arguments.removeSubrange(index...index + 1)
}
guard let command = arguments.first, !["help", "--help", "-h"].contains(command) else { print(usage); exit(0) }

// These read the file alone, whether or not noodled is running.
switch (command, arguments.dropFirst().first) {
case ("check", _): exit(ServerAdminCommands.check(file))
case ("harness", nil), ("harness", "list"?):
    Task { @MainActor in exit(await ServerAdminCommands.harnesses(file)) }
    dispatchMain()
case ("harness", "login"?):
    Task { @MainActor in exit(await ServerAdminCommands.login(Array(arguments.dropFirst(2)), file: file)) }
    dispatchMain()
case ("harness", _): fail("Use noodlectl harness, harness list or harness login.", code: .invalid)
default: break
}

let socket: URL
do { socket = try ServerConfiguration(contentsOf: file).socket } catch { fail("\(file.path): \(error.localizedDescription)", code: .invalid) }

switch (command, arguments.dropFirst().first) {
case ("stop", nil):
    do {
        _ = try ServerControl.stopServer(socket: socket)
        // Gone once it no longer answers, which it stops doing after its port has closed.
        let deadline = Date().addingTimeInterval(10)
        while ServerControl.answers(at: socket), Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
        guard !ServerControl.answers(at: socket) else { fail("noodled said it was stopping but still answers.", code: .refused) }
        AdminCommandLine.answer("noodled stopped.", document: ["message": "noodled stopped."])
    } catch { fail(error) }
case ("stop", _):
    fail("Use noodlectl stop.", code: .invalid)
case ("user", _):
    exit(ServerPeopleCommand.run(Array(arguments.dropFirst()), socket: socket))
case ("bot", _):
    exit(ServerBotCommand.run(Array(arguments.dropFirst()), socket: socket))
case ("notify", _):
    exit(ServerNoticeCommand.run(Array(arguments.dropFirst()), socket: socket))
case ("usage", _):
    exit(ServerUsageCommand.run(Array(arguments.dropFirst()), socket: socket))
case ("computer", nil), ("computer", "list"?):
    do {
        let computers = try ServerControl.computers(socket: socket)
        AdminCommandLine.answer(computers.isEmpty ? "Noodle Computer lends this server no computers yet." : computers.map {
            "\($0.name)\t\($0.kind)\t\($0.state)\t\($0.owner.map { "\($0)'s" } ?? "nobody's")\t\($0.id.uuidString)"
        }.joined(separator: "\n"), document: ["computers": computers])
    } catch { fail(error) }
case ("computer", "lend"?):
    var rest = Array(arguments.dropFirst(2))
    guard let index = rest.firstIndex(of: "--to"), index + 1 < rest.count else { fail("Use noodlectl computer lend <computer> --to <user>.", code: .invalid) }
    let user = rest[index + 1]
    rest.removeSubrange(index...index + 1)
    guard rest.count == 1 else { fail("Use noodlectl computer lend <computer> --to <user>.", code: .invalid) }
    do {
        let said = try ServerControl.lend(rest[0], to: user, socket: socket)
        AdminCommandLine.answer(said, document: ["message": said])
    } catch { fail(error) }
case ("computer", "return"?):
    guard arguments.count == 3 else { fail("Use noodlectl computer return <computer>.", code: .invalid) }
    do {
        let said = try ServerControl.takeBack(arguments[2], socket: socket)
        AdminCommandLine.answer(said, document: ["message": said])
    } catch { fail(error) }
case ("computer", _):
    fail("Use noodlectl computer, computer list, lend or return.", code: .invalid)
default:
    fail("noodlectl has no command \(command).\n\n\(usage)", code: .invalid)
}
