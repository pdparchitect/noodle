#!/usr/bin/env python3
"""Choose the test suites a run of "Validate and release versions" needs.

A suite tests some Swift packages or Tuist projects. A change runs every suite whose packages contain
it or depend on a package that does, directly or through others, as the manifests declare. Changes to
CI itself, and anything this cannot place, run every suite, as do releases and manual runs.

A push to main that only lands a pull request whose last run passed CI runs none: that pull request
already ran them. Other pushes run what they change. A release pull request, changing only VERSION and
CHANGELOG.md files, runs none either: the release run on main tests everything before publishing. The
result is the JSON list `suites`: "checks" for the checks job and NAME for each test-NAME job,
and on pull requests the affected compile-NAME jobs.

Compiling Pion takes half an hour, so an update to a pull request reuses a pass from the last day that compiled exactly
the same files. Its job carries their fingerprint, `pion_key`, in its name, where GitHub keeps what passed. Whatever this
cannot prove compiles again, and running a run again compiles too.
"""
import datetime
import fnmatch
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import urllib.parse

ROOT = Path(__file__).resolve().parent.parent

# Suite: (packages or projects it tests, '' being the root package; other files its steps run).
SUITES = {
    "noodle": ([""], ["scripts/coverage-report.py"]),
    "shared": (["Shared/Wallpaper", "Shared/SettingsUI", "Shared/LaunchChecks", "Shared/HubLink", "Shared/Surface",
                "Shared/Brand", "Shared/ExternalTools", "Shared/Patch", "Shared/Document", "Push"], []),
    "noodle-macos27": (["", "Shared/SettingsUI"], ["scripts/build-mlx-metal.sh"]),
    "computer": (["Computer", "Computer/Core", "Computer/Containers", "Computer/LocalMac"], []),
    "applet": (["Applet"], []),
    "applet-rendering": (["Applet"], ["scripts/install-tuist.sh"]),
    # Its runner is the one a Noodle Server release compiles the agent for macOS computers on.
    "bridge": (["Computer/Bridge"], ["Computer/Resources/Agent/NoodleAgent.swift"]),
    "browser": (["Browser", "Browser/BrowserProtocol"], []),
    # The Hub builds on the root package, so whatever can affect the root package builds it too.
    "hub": (["Hub"], []),
    "mobile": (["Mobile"], ["scripts/mobile.sh", "scripts/install-tuist.sh", "scripts/build-priority.sh"]),
    "terminal": (["Terminal"], []),
    "terminal-linux": (["Terminal"], []),
    # Noodle Terminal on Windows, with the Hub link over msquic it tests there too.
    "terminal-windows": (["Terminal", "Shared/HubLink"], ["scripts/test-terminal-windows.ps1", "scripts/install-swift-windows.ps1",
                                                   "scripts/fetch-msquic-windows.ps1", "scripts/windows-common.ps1"]),
    # Noodle Server, on macOS and on Linux with the Hub engine and the wire it builds on there, and on Linux the
    # computer packages ncomputerd shares with Noodle Computer, live views' encoding, and Applet's and Browser's protocols.
    "server": (["Server"], []),
    "server-linux": (["", "Shared/HubLink", "Shared/Surface", "Shared/SurfaceEncoding", "Applet/Protocol", "Browser/BrowserProtocol", "Server", "Computer/Bridge",
                      "Computer/Core", "Computer/Containers", "Server/Computer"],
                     # Its runner is the one a Noodle Server release compiles the agent for Linux computers on.
                     ["Computer/Resources/Agent/NoodleAgent.swift"]),
    # Noodle Server on Windows, with the POSIX calls it makes there and the Hub link over msquic.
    "server-windows": (["", "Shared/HubLink", "Shared/Surface", "Shared/WindowsPOSIX", "Server"],
                       ["scripts/test-server-windows.ps1", "scripts/install-swift-windows.ps1", "scripts/fetch-msquic-windows.ps1",
                        "scripts/windows-common.ps1"]),
    # Noodle for Windows, built and packed as its release is: the app, and the Noodle Server it sets up beside it.
    "windows": (["Windows", "Server"], ["scripts/build-speech-windows.ps1", "scripts/build-winsparkle-windows.ps1",
                                        "scripts/windows-swift-build.py", "scripts/with-release-stamp.py",
                                        "scripts/package-windows-release.ps1", "scripts/test-windows.ps1", "scripts/install-swift-windows.ps1",
                                        "scripts/fetch-msquic-windows.ps1", "scripts/windows-common.ps1"]),
    # The Omarchy plugin: QML and JavaScript no Swift package builds, tested and packed by its own job.
    "omarchy": ([], ["scripts/package-omarchy-release.sh"]),
}
EVERYTHING = ["checks", *SUITES]
PR_APPS = {"rook": "Incubator/Rook", "pion": "Incubator/Pion"}
COMPILE_SCRIPT = "scripts/compile-incubator-app.sh"
# The package versions Pion's workspace builds with. Until they are committed each build may choose others, so none is reused.
PION_PINS = "Incubator/Pion/Pion.xcworkspace/xcshareddata/swiftpm/Package.resolved"
PION_STEPS = ("Compile", "Package versions were the committed ones")
# The runner's image and its Metal compiler change without a commit, so a pass soon counts no more.
REUSE_FOR = datetime.timedelta(days=1)
# Python, for the workflows and the coverage report; nothing compiles it.
NEVER_COMPILED = ("Tests/ReleaseAutomation/", "Tests/CoverageReporting/")
# The same files the workflow's trigger leaves out: they never start a run, so they never widen one.
IGNORED = ["**.md", "docs/**", "website/**", "Scenarios/**", ".github/workflows/website.yml"]
# The workflows, their own tests and the release scripts can break any suite or the release itself.
EVERYWHERE = [".github/", "Tests/ReleaseAutomation/", "Tests/CoverageReporting/", "scripts/"]
# Folders no suite builds, as their own workflows test them (embed.yml for the Embed Worker), so here they need
# only the checks.
SEPARATE = ["Embed/"]
# Folders outside every package that one suite owns whole.
FOLDERS = {"Omarchy/": "omarchy"}
# What the root package owns outside the other packages. Anything else at the top runs every suite.
ROOT_FILES = ["Sources/", "Tests/", "Tools/", "Support/", "Enterprise/", "Package.swift", "Package.resolved", "Project.swift",
              "Tuist.swift", "VERSION"]


def git(*args, root=ROOT):
    return subprocess.check_output(["git", *args], cwd=root, text=True).strip()


def normalize(base, relative):
    parts = []
    for part in (base + "/" + relative).split("/"):
        if part == "..":
            if parts:
                parts.pop()
        elif part not in ("", "."):
            parts.append(part)
    return "/".join(parts)


def graph(root=ROOT):
    """Each package or project directory: (the packages it uses, other paths outside it that it builds)."""
    manifests = {}
    for manifest in git("ls-files", "--", "Package.swift", "*/Package.swift", "Project.swift", "*/Project.swift",
                        root=root).splitlines():
        text = (root / manifest).read_text()
        # A source file may share a manifest's name, as Applet's AppletCore/Package.swift does.
        if re.search(r"^import (PackageDescription|ProjectDescription)$", text, re.M):
            parent = str(Path(manifest).parent)
            manifests.setdefault("" if parent == "." else parent, []).append(text)
    nodes = {}
    for base, texts in manifests.items():
        packages, paths = nodes.setdefault(base, (set(), set()))
        for text in texts:
            # A package may be named first, as Noodle Server names the root package.
            for path in re.findall(r'\.(?:package|local)\((?:name:\s*"[^"]*",\s*)?path:\s*"([^"]+)"', text):
                packages.add(normalize(base, path))
            # Files a project takes from outside its folder, such as the phone app's voice previews.
            for path in re.findall(r"\.\./[\w./-]+", text):
                path = normalize(base, path)
                if path not in manifests:
                    paths.add(path)
    return nodes


def closure(roots, nodes):
    seen, pending = set(), list(roots)
    while pending:
        node = pending.pop()
        if node not in seen:
            seen.add(node)
            pending.extend(nodes.get(node, (set(), set()))[0])
    return seen


def inside(path, directory):
    return directory == "" or path == directory or path.startswith(directory + "/")


def owner(path, nodes):
    # The innermost package owns a file: Server/Computer, for example, is independent of Server.
    return max((node for node in nodes if node and inside(path, node)), key=len, default="")


def pr_compiles(paths, nodes):
    """The apps a PR needs to compile, without widening the release or push suites."""
    # These apps link libraries from local packages, but only compile selected files from the
    # executable targets. Project.swift lists those sources individually or with a directory glob.
    executables = ("Sources/Noodle/", "Computer/Sources/NoodleComputer/", "Applet/Sources/NoodleApplet/",
                   "Browser/Sources/NoodleBrowser/")

    def needs_build(path, project, packages):
        if path in (".github/workflows/release.yml", "scripts/ci-scope.py", "scripts/install-tuist.sh",
                    COMPILE_SCRIPT):
            return True
        if any(fnmatch.fnmatchcase(path, pattern) for pattern in IGNORED):
            return False
        direct = nodes.get(project, (set(), set()))[1]
        if path.endswith((".swift", ".metal", ".plist")) and any(inside(path, source) for source in direct):
            return True
        if path.startswith(executables):
            return False
        package = owner(path, nodes)
        if package not in packages:
            return False
        relative = path.removeprefix(package + "/")
        if relative in ("Package.swift", "Package.resolved"):
            return True
        if package == project and (relative.startswith("Tests/") or relative in ("Project.swift", "Tuist.swift") or
                                   relative.endswith((".plist", ".entitlements", ".resolved"))):
            return True
        return "Sources" in Path(relative).parts and "Tests" not in Path(relative).parts

    builds = []
    for name, project in PR_APPS.items():
        packages = closure([project], nodes)
        if any(needs_build(path, project, packages) for path in paths):
            builds.append(name)
    return builds


def affected(paths, nodes=None):
    """The suites a set of changed paths needs, in workflow order."""
    nodes = graph() if nodes is None else nodes
    selected = {"checks"}
    for path in paths:
        if any(fnmatch.fnmatchcase(path, pattern) for pattern in IGNORED):
            continue
        # Only the PR builds use these files. They need no unrelated test runners.
        if path == COMPILE_SCRIPT or path.startswith("Incubator/Shared/"):
            continue
        # The stamp also selects ARM64 packaging, but remains shared by all release platforms.
        if path == "scripts/with-release-stamp.py":
            return list(EVERYTHING)
        extra = {suite for suite, (_, files) in SUITES.items() if path in files}
        if extra:
            selected |= extra
            continue
        folder = next((suite for prefix, suite in FOLDERS.items() if path.startswith(prefix)), None)
        if folder:
            selected.add(folder)
            continue
        if any(path.startswith(prefix) for prefix in EVERYWHERE):
            return list(EVERYTHING)
        if any(path.startswith(prefix) for prefix in SEPARATE):
            continue
        package = owner(path, nodes)
        if not package and not any(path.startswith(prefix) for prefix in ROOT_FILES):
            return list(EVERYTHING)
        owners = {package}
        owners |= {node for node, (_, built) in nodes.items() if any(inside(path, other) for other in built)}
        selected |= {suite for suite, (roots, _) in SUITES.items() if owners & closure(roots, nodes)}
    return [suite for suite in EVERYTHING if suite in selected]


def fingerprint(project, nodes, root=ROOT):
    """What a build of `project` can depend on: every file, but for documents and packages it does not use."""
    packages, built = closure([project], nodes), nodes.get(project, (set(), set()))[1]

    def counts(path):
        if any(inside(path, source) for source in built):
            return True
        if path.startswith(NEVER_COMPILED) or any(fnmatch.fnmatchcase(path, pattern) for pattern in IGNORED):
            return False
        return owner(path, nodes) in packages

    # Each line is a file's mode, its content's hash and its path.
    lines = [line for line in git("ls-tree", "-r", "-z", "HEAD", root=root).split("\0")
             if line and counts(line.split("\t", 1)[1])]
    return hashlib.sha256("\0".join(lines).encode()).hexdigest()[:16]


def compiled_pion(key, environment, now=None):
    """The earlier job on this branch that compiled exactly this, as its page, or None to compile."""
    now = now or datetime.datetime.now(datetime.timezone.utc)
    repository, branch = environment.get("GITHUB_REPOSITORY", ""), environment.get("GITHUB_HEAD_REF", "")
    if environment.get("GITHUB_RUN_ATTEMPT") != "1" or not repository or not branch:
        return None
    try:
        since = (now - REUSE_FOR).strftime("%Y-%m-%dT%H:%M:%SZ")
        runs = gh(f"repos/{repository}/actions/workflows/release.yml/runs?" + urllib.parse.urlencode(
            {"event": "pull_request", "branch": branch, "created": ">=" + since, "per_page": 20}))["workflow_runs"]
        for run in runs:
            # A fork's branch may have the same name.
            if run["event"] != "pull_request" or run["head_branch"] != branch or str(run["id"]) == environment.get("GITHUB_RUN_ID") \
                    or (run.get("head_repository") or {}).get("full_name") != repository:
                continue
            for job in gh(f"repos/{repository}/actions/runs/{run['id']}/jobs?filter=all&per_page=100")["jobs"]:
                if job["name"] != f"Compile Pion ({key})" or job["status"] != "completed" or job["conclusion"] != "success":
                    continue
                passed = {step["name"] for step in job["steps"] if step["conclusion"] == "success"}
                ended = datetime.datetime.fromisoformat(job["completed_at"].replace("Z", "+00:00"))
                if passed.issuperset(PION_STEPS) and now - REUSE_FOR <= ended <= now:
                    return job["html_url"]
    except (subprocess.CalledProcessError, OSError, ValueError, KeyError, TypeError, AttributeError):
        pass
    return None


def reuse_pion(suites, environment, root=ROOT):
    """The suites without Pion when an earlier pass stands for it, its fingerprint, and why it is left out."""
    if "pion" not in suites or not resolves("HEAD^2", root) or not git("ls-files", "--", PION_PINS, root=root):
        return suites, "", ""
    key = fingerprint(PR_APPS["pion"], graph(root), root)
    page = compiled_pion(key, environment)
    if not page:
        return suites, key, ""
    return [suite for suite in suites if suite != "pion"], key, f"Pion compiled from the same files: {page}"


def changed(base, head="HEAD", root=ROOT):
    # Without rename pairing, a moved file counts where it left as well as where it arrived.
    return git("diff", "--name-only", "--no-renames", base, head, root=root).splitlines()


def resolves(revision, root=ROOT):
    try:
        return subprocess.run(["git", "rev-parse", "--verify", "--quiet", revision + "^{commit}"], cwd=root,
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0
    except OSError:
        return False


def gh(path):
    return json.loads(subprocess.check_output(["gh", "api", path], text=True))


def tested_merge(repository, sha, before, root=ROOT):
    """Whether this push only lands one pull request, merged or squashed, whose last CI run passed."""
    try:
        # Exactly one new commit on main, so nothing else rides along with the pull request.
        if not resolves(before, root) or not resolves("HEAD^1", root) or git("rev-parse", "HEAD^1", root=root) != git(
                "rev-parse", before + "^{commit}", root=root) or git("rev-parse", "HEAD", root=root) != sha:
            return False
        def landing(pulls):
            return [pull for pull in pulls if pull.get("merged_at") and pull.get("merge_commit_sha") == sha
                    and pull["base"]["ref"] == "main"]
        # GitHub links a commit to its pull request some time after the merge, or never, as it never did
        # for #142's: then the pull requests most recently closed on main show which one made this commit.
        pulls = landing(gh(f"repos/{repository}/commits/{sha}/pulls")) or landing(
            gh(f"repos/{repository}/pulls?state=closed&base=main&sort=updated&direction=desc&per_page=100"))
        if len(pulls) != 1:
            return False
        head = pulls[0]["head"]["sha"]
        runs = gh(f"repos/{repository}/commits/{head}/check-runs?check_name=CI%20passed&filter=latest")["check_runs"]
        runs = [run for run in runs if run.get("app", {}).get("slug") == "github-actions"]
        latest = max(runs, key=lambda run: run.get("started_at") or "", default=None)
        return bool(latest) and latest.get("status") == "completed" and latest.get("conclusion") == "success"
    except (subprocess.CalledProcessError, OSError, ValueError, KeyError, TypeError):
        return False


def release_only(paths):
    """Whether a change only sets versions and their release notes, as a release pull request does."""
    return bool(paths) and all(path.rsplit("/", 1)[-1] in ("VERSION", "CHANGELOG.md") for path in paths)


def scope(environment, root=ROOT):
    event = environment.get("GITHUB_EVENT_NAME", "")
    merged = event == "pull_request" and resolves("HEAD^2", root)
    # A release pull request: the versions job has checked its notes, and the release run on main
    # tests everything before anything is published.
    if event == "pull_request":
        if not merged:
            return [*EVERYTHING, *PR_APPS], "the pull request's merge commit is missing: every suite runs"
        paths = changed("HEAD^1", root=root)
        if release_only(paths):
            return [], "a release pull request: the release run on main tests every suite before publishing"
        nodes = graph(root)
        suites = EVERYTHING if environment.get("RELEASE") == "true" else affected(paths, nodes)
        return [*suites, *pr_compiles(paths, nodes)], "the pull request's changes"
    if environment.get("RELEASE") == "true":
        return list(EVERYTHING), "a release is being validated: every suite runs"
    if event == "push":
        before = environment.get("BEFORE", "")
        if not before.strip("0") or not resolves(before, root):
            return list(EVERYTHING), "the previous commit is unknown: every suite runs"
        if tested_merge(environment.get("GITHUB_REPOSITORY", ""), environment.get("GITHUB_SHA", ""), before, root):
            return [], "this merges a pull request that passed CI: no suite runs again"
        return affected(changed(before, root=root), graph(root)), "the pushed changes"
    return list(EVERYTHING), f"{event or 'this'} runs: every suite runs"


def windows_matrix(environment, root=ROOT):
    # A release already packages both architectures in windows-release.yml.
    jobs = [{"configuration": config, "runner": "windows-2025"} for config in ("debug", "release")]
    if environment.get("GITHUB_EVENT_NAME") == "pull_request":
        scripts = SUITES["windows"][1]
        if not resolves("HEAD^2", root) or any(path.startswith("Windows/") or path in scripts
                                               for path in changed("HEAD^1", root=root)):
            jobs.append({"configuration": "release", "runner": "windows-11-arm"})
    return {"include": jobs}


def main():
    suites, reason = scope(os.environ)
    suites, key, reused = reuse_pion(suites, os.environ)
    if reused:
        reason += f". {reused}"
    output = f"suites={json.dumps(suites)}\n"
    output += f"pion_key={key}\n"
    output += f"windows_matrix={json.dumps(windows_matrix(os.environ))}\n"
    print(output + reason)
    if os.environ.get("GITHUB_OUTPUT"):
        with open(os.environ["GITHUB_OUTPUT"], "a") as file:
            file.write(output)
    if os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as file:
            file.write(f"Test suites: {', '.join(suites) or 'none'} ({reason}).\n")


if __name__ == "__main__":
    main()
