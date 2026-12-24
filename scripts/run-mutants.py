#!/usr/bin/env python3
"""Runs mutation evidence for this repository in an isolated scratch copy.

A spec names mutants as exact text replacements. The runner builds one scratch copy of the current
target state, runs an unmutated control, then applies each mutant in turn, runs the selected tests,
restores the copy, and classifies the run from its log by the failing tests it names. Exit codes and
XCTest's summary lines are not verdicts: a mutant that fails to compile also exits non-zero, and an
over-fulfilled expectation aborts the runner with "Executed 0 tests" after an assertion has already
failed.

The runner adds no isolation of its own. README's Isolation section says which mutants must not run
through it. The docstrings and comments of the functions named below give the reason for each rule.

SPEC (JSON)
    {
      "tests": ["ClipboardTTSAppTests/SomeSuite"],
      "untracked": ["tests/NewFile.swift"],
      "mutants": [
        {"name": "revert-guard",
         "edits": [{"path": "Sources/X.swift", "old": "exact text", "new": "replacement"}]}
      ]
    }

    tests       Suites or cases to run. Without it, the whole test bundle runs.
    untracked   Untracked files that belong to the candidate. Each must be a regular, unignored file,
                not a symlink.
    name        Becomes a log file name: letters, digits, '.', '_' and '-', starting with a letter or a
                digit, unique regardless of case, and not "control", which names the unmutated run's log.
    path        Relative, inside the scratch copy, and naming a file of the target state.
    old         Not empty, and matching exactly once where the edit applies. Edits apply in order.

    A malformed spec, an unknown key, and text holding a NUL or invalid Unicode are refused before any
    build, as are a spec that cannot be read and a DIR that cannot be created.

DIR (--out)
    Must lie outside the repository, must not contain it, and must be new, empty, or one this runner
    created. The copy, derived data, logs and results.json are written there, and the copy stays for
    inspection. A second run on a DIR in use is refused before anything in it is deleted, and so is a
    symlink among the children the runner owns. The previous results.json and logs are removed before
    the spec is read (claim_output).

    With --jobs, each job has all of this in DIR/jobs/N instead. DIR holds the merged results.json and an
    untouched copy of the candidate.

WHAT A RUN TESTS
    The copy holds every indexed path as the working tree holds it, whatever HEAD, an export attribute
    or an assume-unchanged flag says, plus the named untracked files. A path beneath a working-tree
    symlink is left out rather than followed. An indexed path that the working tree holds as a
    directory, such as a submodule, is refused (build_copy).

    The control must pass, and every selector must run at least one test that is not skipped. Project
    generation must leave every edit target as the edit left it. That also catches a tracked file that
    is generated, such as Sources/Info.plist, whose generator input is what to mutate (run_tests).

    After each mutant the runner restores the original bytes, generates the project again, and verifies
    the restored files. If that generation fails, the run stops with exit 2 and no verdict for that
    mutant. If writing a mutant's edits fails, as on a read-only file or a full disk, the runner first
    restores whatever it wrote and then stops the same way.

JOBS (--jobs)
    Each job is this runner over its own share of the mutants, with its own copy and its own control. A run
    of one mutant needs no jobs. Every edit is checked before the first job starts. The runner then checks
    that every job tested the candidate of DIR/copy from the same spec, and that together they judged each
    selected mutant exactly once. Otherwise it exits 2 (merge_jobs). An interrupt is passed on to every job, and the runner waits until each has restored its
    copy (run_jobs). More jobs make each test run slower, so choose a number that the machine carries: a test
    that then exceeds one of its own waits reads as a kill.

INTERRUPTS AND DEADLINES
    Once the control begins, SIGINT and SIGTERM, a terminal's Ctrl-C included, stop the running test
    tool and let restoration finish before the runner exits. Before then, either ends the runner by that
    signal, before any mutant is applied. Any other signal, such as SIGHUP, ends the runner at once and
    can leave the copy mutated until the next run rebuilds it (run_shielded, Interrupts).

    A test run, build included, still going at --test-deadline is presumed hung and stopped. It gets
    NO-VERDICT whatever its log holds, with a detail naming the deadline. A stopped control refuses the
    run; otherwise the next mutant runs. The log shows the test that was running. To tell a slow run
    from a hang, rerun that mutant with --only and a longer deadline (TEST_DEADLINE).

    XcodeGen and uname get 60 seconds each. One still going then is killed with every process in its
    session, and the run stops with exit 2, as it does when one fails. If the error adds that not every
    process in its session could be confirmed stopped, check for leftovers.

    xcodebuild's own test timeouts stay off, because they bound a test but not a build, a launch, or
    xcodebuild itself. A scheme or test plan that enables them makes a test past its allowance read as
    KILLED by that test.

VERDICTS (from the log's last standalone terminal marker; classify)
    KILLED          Names every test a failed run reports failing, in an "error: -[...]" line or in the
                    "Failing tests:" summary directly above the final marker. That summary alone names a
                    test that crashed, exited, or exceeded an enabled execution allowance (D23).
    SURVIVED        The run succeeded with at least one test executed and not skipped.
    NO-TESTS        The run succeeded without executing any test, or any for one of the selectors.
    BUILD-FAILED    The build or strict SwiftLint failed.
    FAILED-UNNAMED  A finished failure that names no test, such as a crash in a suite's class-level
                    setUp or tearDown. Its mutant is unjudged.
    NO-VERDICT      No terminal marker, or a run its deadline stopped. Its mutant is unjudged.

    Logs are read as UTF-8, with each byte that is not UTF-8 replaced by U+FFFD (read_log). Output that
    the runner reads as text, such as Git's paths, is decoded as UTF-8 whatever the locale, so a
    repository path outside ASCII is found under any locale. A verdict line escapes the characters that
    the locale's encoding cannot carry; results.json keeps the exact test name.

EXIT CODES
    0   Every mutant received a verdict. This does not mean that every mutant was killed.
    1   A mutant was unjudged or ran no test for some selector, or the runner raised an exception it
        does not expect, which ends it with a traceback.
    2   The runner refused the run, or was interrupted by SIGINT or SIGTERM once the control began. A
        failed tool's own error output follows the refusal.

RESULTS
    results.json records whether the run completed, its exit code and any error, HEAD, the selectors and
    the selected mutants, the deadlines, the control's verdict, and each finished mutant's result, an
    unjudged one included. Its SHA-256 digests cover the spec's bytes and the copied target state before
    generation, so the file alone identifies its evidence. Inspect it together with each mutant's log.

    It is written however the runner ends once the control has begun, except by a signal the runner does
    not handle. A run refused before its control writes none. Each finished mutant names its log. A run
    with jobs adds the exit code, the error, the control and the share of each job, and its results.json is
    written once the jobs have started, even if one of them was refused.

EVIDENCE (--evidence)
    A complete run writes each selected mutant with its verdict to FILE, in the form that a completion
    record holds. The change is a diff of the candidate with line numbers and without context, which gives
    the tested file back exactly. A kill quotes one failing assertion, of the first failed test by name.
    Read each failure before you accept the kill.

    A path of this machine in a message becomes "<path>". One that holds a space is recognized only between
    quotes or as a file URL, so look for the rest of such a path before you publish a record. FILE must not
    exist, and it must lie outside the repository and DIR (check_evidence_path).
"""

import argparse
import contextlib
import difflib
import fcntl
import hashlib
import json
import os
import pathlib
import re
import shutil
import signal
import subprocess
import sys
import time

TERMINAL_MARKERS = ("** TEST SUCCEEDED **", "** TEST FAILED **")
BUILD_FAILURE_MARKERS = ("** BUILD FAILED **", "Testing cancelled because the build failed",
                         "The following build commands failed:")
NAMED_FAILURE = re.compile(r"error: -\[([^\s\]]+) ([^\s\]]+)\]")
# Xcode 27 ends a failed run's log with this heading, one tab-indented "Suite.test()" line per failing test,
# which omits the module, and a blank line above the final marker. It lists a test that crashed, exited, or
# exceeded an enabled execution allowance, which no "error: -[…]" line names.
SUMMARY_HEADING = "Failing tests:"
SUMMARY_ENTRY = re.compile(r"\t(\S+)\.([^.\s]+)\(\)")
# Xcode 27 writes "Executed 3 tests, with 2 tests skipped and 0 failures" when any test skipped; the
# executed count includes the skipped ones.
EXECUTED = re.compile(r"Executed (\d+) tests?, with (?:(\d+) tests? skipped and )?\d+ failures?")
STARTED = re.compile(r"^Test Case '-\[([^.\s\]]+)\.([^\s\]]+) ([^\s\]]+)\]' started\.$", re.MULTILINE)
SKIPPED = re.compile(r"^Test Case '-\[([^.\s\]]+)\.([^\s\]]+) ([^\s\]]+)\]' skipped \(", re.MULTILINE)
SAFE_NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]*")
OWNERSHIP_MARKER = ".run-mutants-owned"
OWNED_CHILDREN = ("copy", "derived-data", "jobs", "logs", "results.json")
# A failing assertion as the log states it: the file and line without their directory, the test, and the message.
FAILURE_LINE = re.compile(r"([^/\s:]+:\d+): error: -\[([^\s\]]+ [^\s\]]+)\] : (.*)")
# The directory of a file that a compiler's message starts with.
MESSAGE_DIRECTORY = re.compile(r"^/.*/(?=[^/:]+:\d+:)")
# A path of this machine inside a message, as a file URL or as an absolute path. A web address starts neither.
# Between quotes it runs to the closing one, so it may hold spaces. Elsewhere a space ends it.
MACHINE_ROOT = r"(?:file://[^/\s]*/|(?<![\w/:.])/(?:Applications|Library|Users|Volumes|opt|private|tmp|usr|var)/)"
QUOTED_MACHINE_PATH = re.compile(r"([\"'`])" + MACHINE_ROOT + r".*?\1")
MACHINE_PATH = re.compile(MACHINE_ROOT + r"[^\s\"'`)\],;]*")
MESSAGE_LIMIT = 300
# A full-bundle test run, build included, took about 50 s from fresh derived data on 2026-09-26 (Xcode
# 27.0), but a mutant that lets the tests' explicit waits expire, about 577 s if every one did, still ends
# in a named kill; a run that outlasts all of that is presumed hung.
TEST_DEADLINE = 1800
# XcodeGen generates this project in about 30 ms, and uname answers at once.
TOOL_DEADLINE = 60
# communicate() waits for a short tool in poll(), whose timeout is a C int of milliseconds, so it raises
# OverflowError past 2**31 - 1 ms, about 24.8 days; whole seconds stay below that however the time left
# rounds. A test run is waited for by wait(), which sleeps in short steps and takes any finite deadline.
TOOL_DEADLINE_LIMIT = (2**31 - 1) // 1000


class RunnerError(Exception):
    """A condition under which no verdict can be trusted."""


def classify(log):
    """Returns (verdict, details) for one xcodebuild test log.

    `KILLED` names every test a failed run reports failing, in an `error: -[…]` line or in Xcode's
    `Failing tests:` summary, which alone names a test that crashed, exited, or exceeded an enabled
    execution allowance. `SURVIVED` requires the run to have finished successfully having executed
    at least one test that was not skipped, `NO-TESTS` is a success that executed none (a selector
    that matched nothing), `BUILD-FAILED` carries the first build errors, `NO-VERDICT` covers a log
    with no terminal marker (still being written, or cut short), and `FAILED-UNNAMED` covers a
    finished failing run that names no test, such as a crash in a suite's class-level setUp or
    tearDown; like `NO-VERDICT`, it leaves a mutant unjudged.
    """
    lines = log.splitlines()
    # Only a standalone marker line counts, and the last one decides: test output can contain the
    # marker's text, and an earlier marker can precede the run's real end.
    markers = [index for index, line in enumerate(lines) if line.strip() in TERMINAL_MARKERS]
    if not markers:
        return "NO-VERDICT", []
    if lines[markers[-1]].strip() == "** TEST SUCCEEDED **":
        # A passing run's output can contain failure-shaped text; only a failed run is read for it.
        # The last summary is the whole run's; per-suite summaries precede it. Skipped tests ran nothing.
        counts = EXECUTED.findall(log)
        ran = int(counts[-1][0]) - int(counts[-1][1] or 0) if counts else 0
        return ("SURVIVED", []) if ran > 0 else ("NO-TESTS", [])
    named = {f"{suite} {test}" for suite, test in NAMED_FAILURE.findall(log)}
    named = sorted(named | summarized_failures(log, lines[:markers[-1]]))
    if named:
        return "KILLED", named
    if any(marker in log for marker in BUILD_FAILURE_MARKERS):
        errors = []
        for line in log.splitlines():
            if ": error:" in line or line.startswith("error:"):
                text = line.strip()
                if text not in errors:
                    errors.append(text)
        return "BUILD-FAILED", errors[:5]
    return "FAILED-UNNAMED", []


def summarized_failures(log, preceding):
    """Names each test listed by the `Failing tests:` summary that ends preceding, as an `error: -[…]` line would.

    preceding holds the log's lines above its final marker. Only a summary that ends them, blank
    lines aside, is the run's own: test output can print the same text, but only while tests run,
    and Xcode's own closing lines follow it. The summary omits the module, so each test takes the
    module of its own start line; a test that no start line names keeps the summary's `Suite test`.
    """
    index = len(preceding)
    while index and not preceding[index - 1].strip():
        index -= 1
    entries = []
    while index and (entry := SUMMARY_ENTRY.fullmatch(preceding[index - 1].rstrip())):
        entries.append(entry.groups())
        index -= 1
    if not index or preceding[index - 1].rstrip() != SUMMARY_HEADING:
        return set()
    modules = {}
    for module, suite, test in STARTED.findall(log):
        modules.setdefault((suite, test), set()).add(module)
    names = set()
    for suite, test in entries:
        names |= {f"{module}.{suite} {test}" for module in modules.get((suite, test), ())} or {f"{suite} {test}"}
    return names


def selectors_without_tests(log, tests):
    """Returns the selectors that no test case the log reports running, rather than skipping, belongs to.

    The run's total count cannot say this: one selector that matches tests makes it positive while
    a misspelled one beside it runs nothing. `Bundle` matches any case in the bundle, `Bundle/Suite`
    any case in that suite, and `Bundle/Suite/test` (or `test()`) that test alone.
    """
    started = set(STARTED.findall(log)) - set(SKIPPED.findall(log))

    def matches(selector, case):
        parts = selector.split("/")
        return (parts[0] == case[0] and (len(parts) < 2 or parts[1] == case[1])
                and (len(parts) < 3 or parts[2].removesuffix("()") == case[2]))

    return [selector for selector in tests if not any(matches(selector, case) for case in started)]


def read_log(path):
    """Reads a test log as UTF-8, as xcodebuild writes it, whatever the locale; a byte that is not UTF-8 reads as U+FFFD.

    The locale's encoding would misread a test's name that is not ASCII: under ISO 8859-1 every byte
    decodes, so a garbled name would be reported and would match no selector.
    """
    return pathlib.Path(path).read_text(encoding="utf-8", errors="replace")


def positive_seconds(text):
    """Parses a deadline in seconds, refusing one that could never be met or never expire."""
    value = float(text)
    if not 0 < value < float("inf"):
        raise argparse.ArgumentTypeError(f"{text!r} is not a positive number of seconds")
    return value


def positive_count(text):
    """Parses a number of jobs."""
    value = int(text)
    if value < 1:
        raise argparse.ArgumentTypeError(f"{text!r} is not a positive number")
    return value


def tool_seconds(text):
    """Parses a short tool's deadline, refusing one longer than communicate() can wait for."""
    value = positive_seconds(text)
    if value > TOOL_DEADLINE_LIMIT:
        raise argparse.ArgumentTypeError(f"{text!r} is longer than the {TOOL_DEADLINE_LIMIT} seconds a short tool "
                                         "can be waited for")
    return value


def relative_path(value, what):
    """Accepts only a relative path that stays below the directory it is joined to."""
    path = pathlib.PurePosixPath(value) if isinstance(value, str) and value else None
    if path is None or path.is_absolute() or ".." in path.parts:
        raise RunnerError(f"{what} must be a relative path without '..', got {value!r}")
    return value


def require_representable(value, what):
    """Refuses text no file or process argument can carry: a NUL, or a lone surrogate JSON can encode."""
    try:
        value.encode("utf-8")
    except UnicodeEncodeError:
        raise RunnerError(f"{what} cannot be represented: it is not valid Unicode text") from None
    if "\0" in value:
        raise RunnerError(f"{what} cannot be represented: it contains a NUL character")


def reject_unknown_keys(document, allowed, what):
    """A misspelled key would otherwise be ignored and silently change what runs."""
    unknown = set(document) - allowed
    if unknown:
        raise RunnerError(f"{what} has unknown keys: {', '.join(sorted(unknown))}")


def load_spec(data):
    """Parses the spec's bytes, refusing any shape it does not document rather than failing inside the run."""
    spec = json.loads(data.decode("utf-8"))
    if not isinstance(spec, dict):
        raise RunnerError("the spec must be a JSON object")
    reject_unknown_keys(spec, {"tests", "untracked", "mutants"}, "the spec")
    for key in ("tests", "untracked"):
        value = spec.get(key, [])
        if not isinstance(value, list) or not all(isinstance(item, str) and item for item in value):
            raise RunnerError(f"'{key}' must be a list of non-empty strings")
    for item in spec.get("tests", []):
        require_representable(item, "a test selector")
    for item in spec.get("untracked", []):
        require_representable(item, "an untracked path")
        relative_path(item, "an untracked path")
    mutants = spec.get("mutants")
    if not isinstance(mutants, list) or not mutants:
        raise RunnerError("the spec names no mutants")
    if not all(isinstance(m, dict) for m in mutants):
        raise RunnerError("every mutant must be a JSON object")
    for mutant in mutants:
        reject_unknown_keys(mutant, {"name", "edits"}, "a mutant")
    names = [m.get("name") for m in mutants]
    # Names become log file names, and macOS volumes usually ignore case, so neither uniqueness nor
    # the reserved control name may depend on it.
    if (any(not isinstance(n, str) or not SAFE_NAME.fullmatch(n) or n.casefold() == "control" for n in names)
            or len({n.casefold() for n in names}) != len(names)):
        raise RunnerError("every mutant needs a unique name of letters, digits, '.', '_', or '-', other than "
                          "'control', regardless of case")
    for mutant in mutants:
        edits = mutant.get("edits")
        if not isinstance(edits, list) or not edits or not all(isinstance(e, dict) for e in edits):
            raise RunnerError(f"mutant {mutant['name']} needs a list of edit objects")
        for edit in edits:
            reject_unknown_keys(edit, {"path", "old", "new"}, f"mutant {mutant['name']}'s edit")
            if (not all(isinstance(edit.get(k), str) for k in ("path", "old", "new")) or not edit["old"]
                    or edit["old"] == edit["new"]):
                raise RunnerError(f"mutant {mutant['name']} has an edit without a distinct path, old, and new text")
            for key in ("path", "old", "new"):
                require_representable(edit[key], f"mutant {mutant['name']}'s edit {key}")
            relative_path(edit["path"], f"mutant {mutant['name']}'s edit path")
    return spec


def git(repo, *args, **kwargs):
    return subprocess.run(["git", "-C", str(repo), *args], check=True, capture_output=True, **kwargs)


def run_shielded(command, deadline, **kwargs):
    """Runs a short tool to completion in its own session, so a terminal's signals cannot cut it short.

    A terminal's Ctrl-C signals its whole foreground process group. Inside that group the tool would
    die with the signal and could leave a regeneration half done; outside it the tool finishes, and
    only the runner hears the signal, records it, and stops once the copy is restored. The test tool
    is not started this way: it stays in the runner's group, so a terminal's signals, a hangup
    included, still end it.

    Since no terminal's signal reaches the tool, the deadline is what stops one that hangs: its whole
    session is killed, and the run stops as it does for a tool that failed.
    """
    with subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE, start_new_session=True,
                          **kwargs) as process:
        try:
            stdout, stderr = process.communicate(timeout=deadline)
        except subprocess.TimeoutExpired:
            emptied = kill_session(process.pid, deadline)
            process.wait()
            unconfirmed = "" if emptied else "; not every process in its session could be confirmed stopped"
            raise RunnerError(f"{' '.join(command)} did not finish within {deadline:g} seconds and was stopped"
                              f"{unconfirmed}") from None
    if process.returncode:
        raise subprocess.CalledProcessError(process.returncode, command, stdout, stderr)
    return subprocess.CompletedProcess(command, process.returncode, stdout, stderr)


def kill_session(session, deadline):
    """SIGKILLs every live process in the session whose leader's id is session, returning whether none is left.

    The leader's process group dies first, so the leader can be reaped even if no listing succeeds.
    That is not enough on its own, because a member can move to a group of its own and stay in the
    session, and one can fork while the processes are listed, so listing and killing repeat until a
    listing finds none. Every listing shares the deadline, so a listing that hangs or fails, or members
    that keep appearing, end the attempt unconfirmed rather than blocking the run. The caller has not
    reaped the leader, so no other session can have taken its id; a zombie belongs to no session that
    getsid reports.
    """
    try:
        os.killpg(session, signal.SIGKILL)
    except OSError:
        pass  # nothing live is left in the leader's group
    end = time.monotonic() + deadline
    while True:
        try:
            listing = subprocess.run(["ps", "-A", "-o", "pid="], check=True, capture_output=True,
                                     timeout=max(end - time.monotonic(), 0)).stdout
        except (subprocess.SubprocessError, OSError):
            return False
        members = []
        for pid in map(int, listing.split()):
            try:
                if os.getsid(pid) == session:
                    members.append(pid)
            except OSError:
                pass  # gone since the listing, a zombie, or not this user's to inspect
        if not members:
            return True
        for pid in members:
            try:
                os.kill(pid, signal.SIGKILL)
            except OSError:
                pass  # gone since it was found
        time.sleep(0.05)


def build_copy(repo, copy, untracked):
    """Copies every indexed path as the working tree holds it and the named untracked files, never ignored content.

    Nothing is generated here: edits are planned against this target state alone. Before testing,
    run_tests also checks that regeneration preserved the edit targets, including tracked outputs.
    """
    if copy.exists():
        shutil.rmtree(copy)
    copy.mkdir(parents=True)
    # One walk of the index copies clean and changed paths alike from the working tree, so neither HEAD,
    # Git's view of what changed, nor an export attribute decides what the tests see. A path no longer
    # in the index is deleted in the target state even if a file remains on disk, possibly ignored; it
    # comes back only through the named untracked files. An unmerged path is listed once per stage.
    indexed = dict.fromkeys(filter(None, git(repo, "ls-files", "--cached", "-z").stdout.decode().split("\0")))
    for path in indexed:
        # Beneath a working-tree symlink Git sees a tracked path as deleted, and following the link
        # would bring in whatever it points at instead.
        if not under_symlink(repo, path):
            mirror(repo / path, copy / path, path)
    listed = set(git(repo, "ls-files", "--others", "--exclude-standard", "-z").stdout.decode().split("\0")) - {""}
    for path in untracked:
        if path not in listed:
            raise RunnerError(f"{path} is not an untracked, unignored file in the repository")
        source = repo / path
        # Copying follows a symlink, which would bring in whatever it points at, ignored or not.
        if source.is_symlink() or not source.is_file():
            raise RunnerError(f"{path} must be a regular file, not a symlink or special file")
        (copy / path).parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(source, copy / path)


def under_symlink(root, path):
    """Whether any directory between root and path is a symlink."""
    current = root
    for part in pathlib.PurePosixPath(path).parts[:-1]:
        current = current / part
        if current.is_symlink():
            return True
    return False


def mirror(source, destination, path):
    """Gives the new destination what the working tree holds at source: a file, a symlink, or nothing."""
    if source.is_symlink():
        destination.parent.mkdir(parents=True, exist_ok=True)
        os.symlink(os.readlink(source), destination)
    elif source.is_file():
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(source, destination)
    elif source.exists():
        raise RunnerError(f"{path} is in the index but is neither a file nor a symlink, such as a submodule")


def describe(error):
    """A failed tool's own message says why; CalledProcessError's text names only the exit status."""
    stderr = getattr(error, "stderr", None)
    if isinstance(stderr, bytes):
        stderr = stderr.decode(errors="replace")
    return f"{error}\n{stderr.strip()}" if stderr and stderr.strip() else str(error)


def tree_digest(root):
    """Identifies the files and symlinks below root by relative path, executable bit, and content or target."""
    total = hashlib.sha256()

    def visit(directory, prefix):
        for entry in sorted(os.scandir(directory), key=lambda entry: entry.name):
            path = os.fsencode(prefix + entry.name)
            if entry.is_symlink():
                total.update(b"L\0" + path + b"\0" + os.fsencode(os.readlink(entry.path)) + b"\0")
            elif entry.is_dir():
                visit(entry.path, prefix + entry.name + "/")
            else:
                executable = b"x" if entry.stat(follow_symlinks=False).st_mode & 0o111 else b"-"
                content = hashlib.sha256(pathlib.Path(entry.path).read_bytes()).hexdigest().encode()
                total.update(b"F\0" + path + b"\0" + executable + content + b"\0")

    visit(root, "")
    return total.hexdigest()


def digest(paths):
    return {p: hashlib.sha256(p.read_bytes()).hexdigest() for p in paths}


def confined(copy, relative):
    """Resolves a spec path inside the copy, refusing one that a symlink leads out of it."""
    root = copy.resolve()
    target = (copy / relative).resolve()
    if root not in target.parents:
        raise RunnerError(f"{relative} resolves outside the scratch copy")
    return target


def plan_edits(copy, mutants):
    """Returns each mutant's final file texts, refusing the whole run before any build if one is ambiguous.

    Edits are replayed in order, so each must match exactly once in the text as the earlier edits
    of the same mutant left it; the planned texts are what the run writes, so the tested mutant is
    the one the spec describes.
    """
    plans = {}
    # macOS volumes usually ignore case, so two spellings can name one file. Every target is keyed by
    # its file identity, so aliases share one planned text and one restore.
    canonical = {}
    for mutant in mutants:
        texts = {}
        for edit in mutant["edits"]:
            target = confined(copy, edit["path"])
            if not target.is_file():
                raise RunnerError(f"mutant {mutant['name']}: {edit['path']} does not exist")
            stat = target.stat()
            target = canonical.setdefault((stat.st_dev, stat.st_ino), target)
            if target not in texts:
                texts[target] = target.read_bytes().decode("utf-8")
            # Every starting offset counts, overlapping ones included: "aa" occurs twice in "aaa".
            count = len(re.findall(f"(?={re.escape(edit['old'])})", texts[target]))
            if count != 1:
                raise RunnerError(f"mutant {mutant['name']}: old text occurs {count} times in {edit['path']} "
                                  "where this edit applies")
            texts[target] = texts[target].replace(edit["old"], edit["new"], 1)
        plans[mutant["name"]] = texts
    return plans


def run_tests(copy, derived_data, tests, log_path, xcodebuild, xcodegen, interrupts, expected, deadlines):
    """Generates the project, refusing to test if generation changed an intended edit target.

    deadlines holds the test run's and each short tool's, in seconds. A test run, build included,
    that has not finished by its deadline is presumed hung: it is stopped as an interrupt stops it,
    killed if it has not exited within the short tools' deadline, and left without a verdict whatever
    its log holds, because the deadline, not the tests, ended it.
    """
    test_deadline, tool_deadline = deadlines
    run_shielded([xcodegen, "generate"], tool_deadline, cwd=copy)
    # Tracked files can also be generated (Sources/Info.plist is one). Planning before generation
    # alone cannot prevent the generator from erasing a mutant before the tests observe it.
    changed = [os.path.relpath(path, copy) for path, sha in digest(expected).items() if sha != expected[path]]
    if changed:
        raise RunnerError(f"project generation changed {', '.join(changed)} before {pathlib.Path(log_path).stem} "
                          "was tested; mutate its generator input instead")
    arch = run_shielded(["uname", "-m"], tool_deadline).stdout.decode().strip()
    command = [xcodebuild, "-project", "ClipboardTTSApp.xcodeproj", "-scheme", "ClipboardTTSApp",
               "-destination", f"platform=macOS,arch={arch}", "-derivedDataPath", str(derived_data), "test"]
    command += [f"-only-testing:{t}" for t in tests]
    with open(log_path, "w") as log:
        process = subprocess.Popen(command, cwd=copy, stdout=log, stderr=subprocess.STDOUT)
        interrupts.process = process
        if interrupts.received:
            process.terminate()
        try:
            process.wait(timeout=test_deadline)
        except subprocess.TimeoutExpired:
            # SIGTERM lets xcodebuild end the test host, which launchd started outside this process tree,
            # and its own build service; SIGKILL is left for an xcodebuild that ignores it.
            process.terminate()
            try:
                process.wait(timeout=tool_deadline)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()
            return "NO-VERDICT", [f"the test run did not finish within {test_deadline:g} seconds and was stopped"]
        finally:
            interrupts.process = None
    return classify(read_log(log_path))


def apply_plan(plan, originals):
    """Writes UTF-8 edits without newline conversion, saving original bytes for exact restoration."""
    for target, text in plan.items():
        originals.setdefault(target, target.read_bytes())
        target.write_bytes(text.encode("utf-8"))


def lies_within(path, root):
    """Whether path is root or lies below it, judged by file identity over its existing ancestors.

    Comparing spellings is not enough: a case-insensitive volume lets a differently cased path name
    a directory inside the repository.
    """
    if not root.exists():
        return False  # nothing lies within a directory that does not exist yet
    return any(candidate.exists() and os.path.samefile(candidate, root) for candidate in (path, *path.parents))


@contextlib.contextmanager
def claim_output(out):
    """Owns --out for the duration of the with block, taking it before anything in it is deleted or written.

    The runner deletes and rewrites fixed children of --out, so it accepts only a directory that is
    new, empty, or already marked as its own and not in use by another run, and refuses a child that
    is a symlink, which would carry those deletions and writes somewhere else. The lock is released
    however the block ends, and on a refusal made after it was taken, so one process can claim the
    same directory again.
    """
    marker = out / OWNERSHIP_MARKER
    if out.exists():
        if not out.is_dir():
            raise RunnerError(f"--out {out} is not a directory")
        owned = marker.is_file() and not marker.is_symlink()
        if not owned and any(out.iterdir()):
            raise RunnerError(f"--out {out} is not empty and was not created by this runner; use a new or empty directory")
    else:
        out.mkdir(parents=True)
    # The block holds this lock, so a second run cannot rebuild the copy, logs, or results beneath it.
    # A symlinked marker never gets here: it is not ownership, and it makes --out non-empty. Closing
    # the only descriptor releases the lock; no child inherits it.
    lock = os.open(marker, os.O_RDWR | os.O_CREAT, 0o644)
    try:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise RunnerError(f"--out {out} is in use by another run") from None
        # The earlier results go first, so no later refusal can leave them looking like this run's.
        results = out / "results.json"
        if results.is_symlink():
            raise RunnerError(f"{results} is a symlink; refusing to delete or write through it")
        results.unlink(missing_ok=True)
        for name in OWNED_CHILDREN:
            if (out / name).is_symlink():
                raise RunnerError(f"{out / name} is a symlink; refusing to delete or write through it")
        yield
    finally:
        os.close(lock)


def without_machine_paths(message):
    """Returns message fit for a record that is read on other machines: without their paths, and not too long."""
    message = QUOTED_MACHINE_PATH.sub(r"\1<path>\1", MESSAGE_DIRECTORY.sub("", message))
    message = MACHINE_PATH.sub("<path>", message)
    return message if len(message) <= MESSAGE_LIMIT else message[:MESSAGE_LIMIT] + "…"


def quoted_failure(log, tests):
    """Returns the first failing assertion of the first of the failed tests that has one.

    The tests run in random order, so the first assertion of the log would differ between two runs of one mutant.
    A crash, which only Xcode's summary names, has no assertion.
    """
    assertions = {}
    for line in log.splitlines():
        if failure := FAILURE_LINE.search(line):
            place, test, message = failure.groups()
            assertions.setdefault(test, f"{test} ({place}): {without_machine_paths(message)}")
    quoted = next((assertions[test] for test in tests if test in assertions), None)
    return quoted or f"{tests[0]}: no assertion failed; Xcode's summary names the test"


def file_diff(old, new):
    """Returns the lines of a unified diff of two file texts without context, which with old give back new exactly.

    The line numbers belong to it: the same replacement of two equal lines makes two mutants. Lines end at a line
    feed alone, so a carriage return stays part of its line, and a last line without a line feed is marked as Git
    marks it.
    """
    def lines(text):
        parts = text.split("\n")
        return [part + "\n" for part in parts[:-1]] + ([parts[-1]] if parts[-1] else [])

    shown = []
    for line in list(difflib.unified_diff(lines(old), lines(new), n=0))[2:]:
        shown += [line[:-1]] if line.endswith("\n") else [line, "\\ No newline at end of file"]
    return shown


def evidence_text(report, plans, copy, out):
    """Returns the evidence of a complete run in the form a completion record holds.

    Every selected mutant is there with its exact change of the candidate, whatever its verdict. plans holds the
    text that was tested, and copy the restored candidate. A kill quotes one failing assertion; one that only
    Xcode's summary names, such as a crash, says so. Messages lose the paths of this machine, because records
    are read elsewhere.
    """
    lines = [f"Mutation evidence of candidate {report['head']}", f"target digest: {report['target_sha256']}",
             f"tests: {', '.join(report['tests'])}", f"control: {report['control']['verdict']}"]
    for result in report["mutants"]:
        lines += ["", f"mutant: {result['name']}"]
        for target, text in plans[result["name"]].items():
            lines.append(f"in {target.relative_to(copy.resolve())}")
            lines += file_diff(target.read_bytes().decode("utf-8"), text)
        if result["verdict"] == "KILLED":
            detail = quoted_failure(read_log(out / result["log"]), result["details"])
        else:
            detail = "; ".join(map(without_machine_paths, result["details"]))
        lines.append(f"{result['verdict']}: {detail}" if detail else result["verdict"])
    return "\n".join(lines) + "\n"


def check_evidence_path(path, repo, out):
    """Refuses a path where the evidence would replace a file, or that this runner or the repository uses.

    Nothing there is ever deleted: an earlier run's evidence may hold notes by now, and it cannot read as this
    run's, because this run does not start beside it.
    """
    if not path.parent.is_dir():
        raise RunnerError(f"the directory of --evidence {path} does not exist")
    for place, name in ((repo, "the repository"), (out, "--out")):
        if lies_within(path.parent, place):
            raise RunnerError(f"--evidence must lie outside {name}")
    if os.path.lexists(path):
        raise RunnerError(f"--evidence {path} already exists; name a new file")


def job_commands(args, out, names):
    """Returns the command of each job: this script over its own share of names, in a directory of its own."""
    count = min(args.jobs, len(names))
    return [[sys.executable, str(pathlib.Path(__file__).resolve()), args.spec, "--out", str(out / "jobs" / str(job + 1)),
             "--test-deadline", repr(args.test_deadline), "--tool-deadline", repr(args.tool_deadline),
             "--xcodebuild", args.xcodebuild, "--xcodegen", args.xcodegen, "--only", *names[job::count]]
            for job in range(count)]


def run_jobs(commands, interrupts):
    """Runs every command to its end, and returns their exit codes.

    A job stops its own test tool and restores its own copy, so an interrupt is passed on to each job and all of
    them are waited for. A job that cannot be started stops the others the same way before the error is raised.
    """
    try:
        for command in commands:
            if interrupts.received:
                break
            interrupts.processes.append(subprocess.Popen(command))
            if interrupts.received:  # it arrived while this job was not yet listed
                interrupts.stop()
    except OSError:
        interrupts.stop()
        raise
    finally:
        for process in interrupts.processes:
            process.wait()
    return [process.returncode for process in interrupts.processes]


def merge_jobs(report, out, codes, count):
    """Adds the jobs' results to report, which describes the whole run, and returns it.

    The run is complete only if every job was, each tested the same candidate from the same spec, and together they
    judged every selected mutant exactly once. Anything else is an error, whatever the mutants' verdicts are.
    """
    problems, results = [], []
    for job in range(1, count + 1):
        path = out / "jobs" / str(job) / "results.json"
        code = codes[job - 1] if job <= len(codes) else None
        if not path.is_file():
            problems.append(f"job {job} left no results" + (f" and exited {code}" if code is not None else ""))
            continue
        part = json.loads(path.read_text())
        report["jobs"].append({key: part[key] for key in ("exit", "error", "control", "selected")})
        if not part["complete"] or code != part["exit"]:
            problems.append(f"job {job} did not finish: {part['error'] or f'it exited {code}'}")
        changed = [key for key in ("head", "spec_sha256", "target_sha256", "tests", "deadlines") if part[key] != report[key]]
        if changed:
            problems.append(f"job {job} tested another candidate: {', '.join(changed)} differs")
        report["control"] = report["control"] or part["control"]
        results += [{**result, "log": f"jobs/{job}/{result['log']}"} for result in part["mutants"]]
    order = {name: index for index, name in enumerate(report["selected"])}
    report["mutants"] = sorted(results, key=lambda result: order.get(result["name"], len(order)))
    if not problems and [result["name"] for result in report["mutants"]] != report["selected"]:
        problems.append("the jobs did not judge every selected mutant exactly once")
    if problems:
        report.update(exit=2, error="; ".join(problems))
    else:
        report.update(complete=True, exit=1 if any(is_unjudged(r) for r in results) else 0, error=None)
    return report


def is_unjudged(result):
    return result["verdict"] in ("NO-VERDICT", "NO-TESTS", "FAILED-UNNAMED")


class JobInterrupts:
    """Records SIGINT and SIGTERM and passes a stop on to every running job, without raising anywhere."""

    def __init__(self):
        self.received = []
        self.processes = []

    def __call__(self, signum, _frame):
        self.received.append(signum)
        self.stop()

    def stop(self):
        for process in self.processes:
            if process.poll() is None:
                process.terminate()


class Interrupts:
    """Records SIGINT and SIGTERM and stops the running test tool, without raising anywhere.

    A handler that raised could land between a mutant's test run and its restore and skip the
    restore; recording the signal leaves the runner to finish restoring before it stops.
    """

    def __init__(self):
        self.received = []
        self.process = None

    def __call__(self, signum, _frame):
        self.received.append(signum)
        if self.process is not None and self.process.poll() is None:
            self.process.terminate()


def main(argv=None):
    summary, details = __doc__.split("\n\n", 1)
    parser = argparse.ArgumentParser(description=summary, epilog=details,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("spec", help="the JSON file that names the mutants")
    parser.add_argument("--out", required=True, metavar="DIR", help="the directory for the copy, the logs and the results")
    parser.add_argument("--only", nargs="+", default=None, metavar="NAME", help="run only these mutants")
    parser.add_argument("--jobs", type=positive_count, default=1, metavar="N",
                        help="run the mutants over up to this many copies at the same time (default %(default)d)")
    parser.add_argument("--evidence", type=pathlib.Path, default=None, metavar="FILE",
                        help="write the replacements and failures of a complete run to this file")
    parser.add_argument("--test-deadline", type=positive_seconds, default=TEST_DEADLINE, metavar="SECONDS",
                        help="stop a test run, build included, still going after this long (default %(default)g)")
    parser.add_argument("--xcodebuild", default="xcodebuild", help=argparse.SUPPRESS)
    parser.add_argument("--xcodegen", default="xcodegen", help=argparse.SUPPRESS)
    parser.add_argument("--tool-deadline", type=tool_seconds, default=TOOL_DEADLINE, help=argparse.SUPPRESS)
    args = parser.parse_args(argv)

    here = pathlib.Path(__file__).resolve().parent
    out = pathlib.Path(args.out).resolve()
    # --out is owned from its claim, before anything in it is deleted, until results.json is written:
    # leaving this block by any path, a refusal, a return, or an exception, releases it.
    with contextlib.ExitStack() as ownership:
        try:
            # Read as bytes, like every other git output here: decoded in the locale's encoding, a path outside ASCII
            # names another directory, and a failure's stderr would no longer reach describe as bytes.
            repo = pathlib.Path(git(here, "rev-parse", "--show-toplevel").stdout.decode().strip()).resolve()
            if lies_within(out, repo):
                raise RunnerError("--out must lie outside the repository")
            # The reverse matters too: rebuilding the copy deletes what lies inside --out.
            if lies_within(repo, out):
                raise RunnerError("--out must not contain the repository")
            # Artifacts from an earlier invocation must never read as this one's evidence.
            ownership.enter_context(claim_output(out))
            for earlier in ("logs", "jobs"):
                if (out / earlier).exists():
                    shutil.rmtree(out / earlier)
            evidence = args.evidence and args.evidence.parent.resolve() / args.evidence.name
            if evidence:
                check_evidence_path(evidence, repo, out)
            spec_bytes = pathlib.Path(args.spec).read_bytes()
            spec = load_spec(spec_bytes)
            mutants = spec["mutants"]
            if args.only is not None:
                unknown = set(args.only) - {m["name"] for m in mutants}
                if unknown:
                    raise RunnerError(f"unknown mutants: {', '.join(sorted(unknown))}")
                mutants = [m for m in mutants if m["name"] in args.only]
            tests = spec.get("tests") or ["ClipboardTTSAppTests"]
            copy, derived_data, logs = out / "copy", out / "derived-data", out / "logs"
            report = {"complete": False, "exit": 1, "error": "the runner raised an unexpected exception",
                      "head": git(repo, "rev-parse", "HEAD").stdout.decode().strip(),
                      "spec_sha256": hashlib.sha256(spec_bytes).hexdigest(),
                      "tests": tests, "selected": [m["name"] for m in mutants],
                      "deadlines": {"test_run": args.test_deadline, "short_tool": args.tool_deadline},
                      "control": None, "mutants": []}
            # With jobs, no test runs in this copy. It refuses a bad edit before any job builds, identifies the
            # candidate that every job must have tested, and is what the evidence compares the mutants with.
            build_copy(repo, copy, spec.get("untracked", []))
            # The target state is identified before generation adds files or any mutant is written.
            report["target_sha256"] = tree_digest(copy)
            plans = plan_edits(copy, mutants)
        except (RunnerError, subprocess.CalledProcessError, ValueError, OSError) as error:
            print(f"error: {describe(error)}", file=sys.stderr)
            return 2

        def finish():
            """Writes what the run left, and returns its exit code. Only a complete run leaves evidence."""
            if evidence and report["complete"]:
                try:
                    with open(evidence, "x", encoding="utf-8", newline="") as file:
                        file.write(evidence_text(report, plans, copy, out))
                except OSError as error:
                    report.update(complete=False, exit=2, error=f"the evidence could not be written: {error}")
                    print(f"error: {report['error']}", file=sys.stderr)
            (out / "results.json").write_text(json.dumps(report, indent=2) + "\n")
            return report["exit"]

        if args.jobs > 1 and len(mutants) > 1:
            job_interrupts = JobInterrupts()
            signal.signal(signal.SIGINT, job_interrupts)
            signal.signal(signal.SIGTERM, job_interrupts)
            report["jobs"] = []
            commands = job_commands(args, out, report["selected"])
            try:
                merge_jobs(report, out, run_jobs(commands, job_interrupts), len(commands))
            except OSError as error:
                report.update(exit=2, error=describe(error))
            if job_interrupts.received:
                report.update(complete=False, exit=2, error=f"interrupted by signal {job_interrupts.received[0]}")
            if report["error"]:
                print(f"error: {report['error']}", file=sys.stderr)
            return finish()

        logs.mkdir()
        interrupts = Interrupts()
        signal.signal(signal.SIGINT, interrupts)
        signal.signal(signal.SIGTERM, interrupts)
        touched = sorted({target for plan in plans.values() for target in plan})
        deadlines = (args.test_deadline, args.tool_deadline)
        pristine = digest(touched)
        try:
            verdict, details = run_tests(copy, derived_data, tests, logs / "control.log", args.xcodebuild, args.xcodegen,
                                         interrupts, pristine, deadlines)
            report["control"] = {"verdict": verdict, "details": details}
            print(f"control: {verdict} {'; '.join(details)}".rstrip(), flush=True)
            if interrupts.received:
                raise RunnerError(f"interrupted by signal {interrupts.received[0]}")
            if verdict != "SURVIVED":
                raise RunnerError("the unmutated control did not pass, so no mutant verdict can be trusted")
            unmatched = selectors_without_tests(read_log(logs / "control.log"), tests)
            if unmatched:
                raise RunnerError(f"the control ran no test for {', '.join(unmatched)}")
            for mutant in mutants:
                originals = {}
                try:
                    apply_plan(plans[mutant["name"]], originals)
                    verdict, details = run_tests(copy, derived_data, tests, logs / f"{mutant['name']}.log",
                                                 args.xcodebuild, args.xcodegen, interrupts, digest(touched), deadlines)
                finally:
                    for target, original in originals.items():
                        target.write_bytes(original)
                    # A mutant of a generator input leaves generated files behind unless they are rebuilt, and
                    # a regeneration that fails for any reason leaves them unknown, so its failure stops the run.
                    run_shielded([args.xcodegen, "generate"], args.tool_deadline, cwd=copy)
                    if digest(touched) != pristine:
                        raise RunnerError(f"the copy was not restored after {mutant['name']}")
                if interrupts.received:
                    raise RunnerError(f"interrupted by signal {interrupts.received[0]}; the copy was restored")
                if verdict == "SURVIVED":
                    # As for the control: a selector none of whose tests ran says nothing about this mutant.
                    unmatched = selectors_without_tests(read_log(logs / f"{mutant['name']}.log"), tests)
                    if unmatched:
                        verdict, details = "NO-TESTS", [f"no test ran for {selector}" for selector in unmatched]
                report["mutants"].append({"name": mutant["name"], "verdict": verdict, "details": details,
                                          "log": f"logs/{mutant['name']}.log"})
                print(f"{mutant['name']}: {verdict} {'; '.join(details)}".rstrip(), flush=True)
            report.update(complete=True, exit=1 if any(is_unjudged(r) for r in report["mutants"]) else 0, error=None)
        except (RunnerError, subprocess.CalledProcessError, OSError) as error:
            report.update(exit=2, error=describe(error))
            print(f"error: {report['error']}", file=sys.stderr)
        finally:
            # Written however the runner ends once the control began, except by a signal it does not handle.
            finish()
        return report["exit"]

if __name__ == "__main__":
    # A verdict line prints a test's name as its log spells it, which the locale's encoding may not carry: under
    # ISO 8859-1, a name outside Latin-1 or the U+FFFD read_log substitutes. Such a character is escaped, as Python
    # already does on stderr, rather than raising; under UTF-8 every name prints unchanged, and results.json, written
    # as ASCII JSON, keeps the exact name.
    sys.stdout.reconfigure(errors="backslashreplace")
    sys.exit(main())
