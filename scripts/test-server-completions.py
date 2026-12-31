#!/usr/bin/env python3
# Copyright 2026 Petko D. Petkov (pdp)
# SPDX-License-Identifier: FSL-1.1-ALv2
"""Exercise both built CLIs on PATH and their packaged completions, without a running service."""

import json
from pathlib import Path
import shutil
import socket
import subprocess
import tempfile
import threading
import time
import uuid


def run(*args):
    result = subprocess.run(args, capture_output=True, text=True, check=True, timeout=5, stdin=subprocess.DEVNULL)
    assert not result.stderr, result.stderr
    return result.stdout.splitlines()


def complete(program, *words):
    return run(program, "__complete", "fish", str(len(words)), *words)


def exercise(program, share):
    nested = program == "noodlectl"
    args = ["tool", "list", "--per"] if nested else ["set", "--net"]
    expected = "--person" if nested else "--network"
    assert complete(program, *args[:-1])[0] == "words"
    assert expected in run(program, "__complete", "bash", str(len(args) - 1), *args)
    options = complete(program, "tool", "list") if nested else complete(program, "set", "Box")
    assert expected in options and "--password" not in options and "--auth" not in options
    assert complete(program, "--config") == ["files"]
    if nested:
        assert set(complete(program, "tool", "create", "--auth")[1:]) == {"oauth", "none", "token", "client"}
        assert complete(program, "export") == ["folders"]
        assert complete(program, "tool", "credentials", "--client-id") == ["words"]
        assert "--follow" not in complete(program, "bot", "log", "Agent", "--json")
    else:
        assert complete(program, "set", "--network") == ["words", "off", "on"]
        assert "--password" not in complete(program, "add", "User", "user@host", "--key", "path")

    # Call the registered functions. Fish has its own built-in completion test.
    bash = share / "bash-completion/completions" / program
    zsh = share / "zsh/site-functions" / ("_" + program)
    fish = share / "fish/vendor_completions.d" / (program + ".fish")
    line = " ".join([program] + args)
    assert run("bash", "--norc", "-c", f'''
        source "{bash}"
        COMP_WORDS=({line})
        COMP_CWORD={len(args)}
        _{program}
        printf '%s\\n' "${{COMPREPLY[@]}}"
    ''') == [expected]
    assert run("zsh", "-f", "-c", f'''
        fpath=("{zsh.parent}" $fpath)
        autoload -Uz _{program}
        compadd() {{ shift; print -l -- "$@" }}
        words=({line})
        CURRENT={len(args) + 1}
        _{program}
    ''') == [expected]
    assert run("fish", "--no-config", "-c", f'source "{fish}"; complete -C "{line}"') == [expected]


def computer(root):
    path = root / "test.sock"
    configuration = root / "our config.yaml"
    configuration.write_text(f"data: {root}\nsocket: {path}\n")
    words = ["--config", str(configuration), "set"]
    assert complete("ncomputerctl", *words) == ["words"]
    assert complete("noodlectl", "--config", str(configuration), "tool", "list", "--person") == ["words"]
    # A listening socket which never replies must not leave Tab waiting.
    with socket.socket(socket.AF_UNIX) as service:
        service.bind(str(path))
        service.listen()
        start = time.monotonic()
        assert complete("ncomputerctl", *words) == []
        assert time.monotonic() - start < 1
        service.accept()[0].close()
        name = "Ada's box $HOME; *"
        requests = []

        def answer():
            with service.accept()[0] as client:
                incoming = client.makefile("rb")
                length = int.from_bytes(incoming.read(4), "big")
                requests.append(json.loads(incoming.read(length)))
                item = dict(id=str(uuid.uuid4()), name=name, kind="Shell", state="Stopped", symbol="terminal", colour=0)
                data = json.dumps(dict(version=1, computers=[item])).encode()
                client.sendall(len(data).to_bytes(4, "big") + data)

        def query(*args):
            thread = threading.Thread(target=answer, daemon=True)
            thread.start()
            result = run(*args)
            thread.join(1)
            assert not thread.is_alive()
            return result

        assert query("ncomputerctl", "__complete", "fish", str(len(words)), *words) == ["words", name]
        bash = root / "share/bash-completion/completions/ncomputerctl"
        for prefix, expected in [("Ad", r"Ada\'s\ box\ \$HOME\;\ \*"), ('"Ad', r"Ada's box \$HOME; *")]:
            assert query("bash", "--norc", "-c", """
                source "$1"
                COMP_WORDS=(ncomputerctl --config "$2" set "$3")
                COMP_CWORD=4
                _ncomputerctl
                printf '%s\\n' "${COMPREPLY[@]}"
            """, "test", str(bash), str(configuration), prefix) == [expected]
        assert [request["operation"] for request in requests] == ["list"] * 3
        assert not (root / "Transfers").exists()


if __name__ == "__main__":
    script = Path(__file__).with_name("package-server-completions.sh")
    with tempfile.TemporaryDirectory(dir="/tmp") as directory:
        root = Path(directory)
        for name in ["noodlectl", "ncomputerctl"]:
            program = root / name
            program.symlink_to(shutil.which(name))
            run("bash", str(script), str(program))
            exercise(name, root / "share")
        computer(root)
    print("Both completion scripts passed in Bash, Zsh and Fish.")
