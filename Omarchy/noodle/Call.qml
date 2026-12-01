import QtQuick
import Quickshell.Io

// One noodlectl call. It reports only once the process has both exited and
// finished writing, since either can come first. The command runs through sh,
// which exits 127 when it isn't installed, so a missing CLI still answers.
Item {
  id: root

  property var command: []
  readonly property bool busy: pending

  property bool pending: false
  property bool exited: false
  property bool outputDone: false
  property bool errorsDone: false
  property int exitCode: 0
  property string output: ""
  property string errors: ""

  signal finished(int exitCode, string output, string errors)

  function run() {
    if (pending) return
    exited = false
    outputDone = false
    errorsDone = false
    output = ""
    errors = ""
    pending = true
    process.command = ["sh", "-c", "command -v \"$1\" >/dev/null || exit 127; exec \"$@\"", "sh"].concat(command)
    process.running = true
  }

  function settle() {
    if (!pending || !exited || !outputDone || !errorsDone) return
    pending = false
    finished(exitCode, output, errors)
  }

  Process {
    id: process
    stdout: StdioCollector {
      onStreamFinished: { root.output = text; root.outputDone = true; root.settle() }
    }
    stderr: StdioCollector {
      onStreamFinished: { root.errors = text; root.errorsDone = true; root.settle() }
    }
    onExited: function(code) { root.exitCode = code; root.exited = true; root.settle() }
  }
}
