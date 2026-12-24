#!/usr/bin/env python3
"""Verifies that package.sh ships only an app that passes its checks, without Xcode or the network.

Each case runs the real script in a directory of its own, where xcodegen and xcodebuild are stand-ins. The
stand-in build installs a small program that clang compiled and codesign signed, so the script's own tools
judge a real binary. A case spoils one thing and expects the script to name it and to leave no archive.
Arguments name the cases to run; without any, all of them run.
"""

import os
import pathlib
import plistlib
import shutil
import subprocess
import sys
import tempfile

# No Git variable of the caller is passed on: GIT_DIR or GIT_INDEX_FILE, as a hook exports them, would send what a
# fixture writes to the caller's repository.
GIT_ENVIRONMENT = {**{name: value for name, value in os.environ.items() if not name.startswith("GIT_")},
                   # XDG_CONFIG_HOME holds Git's default ignore and attributes files, which no configuration turns off.
                   "GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_NOSYSTEM": "1", "XDG_CONFIG_HOME": os.devnull}
REPO = pathlib.Path(__file__).resolve().parents[1]
VERSION = "7.8.9"
XCODEGEN = '#!/bin/sh\n[ "$1" = generate ] && echo generate >> calls.txt\n'
# Refuses a derived-data directory that already exists, as a build that must start from nothing would show.
XCODEBUILD = """#!/bin/sh
echo build >> calls.txt
echo "no commit was passed" > commit.txt
for argument; do case "$argument" in CLIPBOARDTTS_COMMIT=*) echo "$argument" > commit.txt;; esac; done
while [ $# -gt 0 ]; do [ "$1" = -derivedDataPath ] && derived="$2"; shift; done
[ -e "$derived" ] && { echo "the build directory was not empty" >&2; exit 70; }
[ -e build-fails ] && exit 65
mkdir -p "$derived/Build/Products/Release" && cp -R product/ClipboardTTS.app "$derived/Build/Products/Release/"
"""


def run(*command, **options):
    return subprocess.run(command, capture_output=True, text=True, timeout=60, **options)


def git(root, *arguments):
    """Runs Git apart from the developer's configuration, such as commit signing or hooks."""
    result = run("git", "-c", "user.name=v", "-c", "user.email=v@v", *arguments, cwd=root, env=GIT_ENVIRONMENT)
    assert result.returncode == 0, result.stderr
    return result.stdout.strip()


def make_app(product, program, version, commit):
    """Installs program as a signed ClipboardTTS.app that states version and commit, each unless it is None."""
    app = product / "ClipboardTTS.app"
    (app / "Contents/MacOS").mkdir(parents=True)
    (app / "Contents/Resources").mkdir()
    (app / "Contents/Resources/LICENSE").write_text("license\n")
    shutil.copy(program, app / "Contents/MacOS/ClipboardTTS")
    info = {"CFBundleExecutable": "ClipboardTTS", "CFBundleIdentifier": "test.package", "CFBundlePackageType": "APPL"}
    if version:
        info["CFBundleShortVersionString"] = version
    if commit is not None:
        info["ClipboardTTSCommit"] = commit
    (app / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
    signed = run("codesign", "--force", "--sign", "-", str(app))
    assert signed.returncode == 0, signed.stderr
    return app


class Case:
    """One checkout of the script, and what running it left behind."""

    def __init__(self, root, program, version=VERSION, project_versions=(VERSION,), in_git=True, commit="{head}"):
        """commit is what the app states, where {head} stands for the commit of the checkout."""
        self.root = root
        (root / "scripts").mkdir()
        shutil.copy(REPO / "scripts/package.sh", root / "scripts/package.sh")
        (root / "project.yml").write_text(
            "info:\n  properties:\n" + "".join(f'    CFBundleShortVersionString: "{v}"\n' for v in project_versions))
        tools = root / "tools"
        tools.mkdir()
        for name, text in (("xcodegen", XCODEGEN), ("xcodebuild", XCODEBUILD)):
            (tools / name).write_text(text)
            (tools / name).chmod(0o755)
        (root / ".gitignore").write_text("build/\ncalls.txt\ncommit.txt\nproduct/\ntools/\n")
        self.head = ""
        if in_git:
            git(root, "init", "-q")
            git(root, "add", ".")
            git(root, "commit", "-qm", "checkout")
            self.head = git(root, "rev-parse", "HEAD")[:12]
        self.app = make_app(root / "product", program, version, commit and commit.format(head=self.head))
        self.output = root / "build/package"
        self.archive = self.output / "ClipboardTTS.zip"

    def package(self, **variables):
        environment = {**GIT_ENVIRONMENT, **variables, "PATH": f"{self.root / 'tools'}:/usr/bin:/bin"}
        self.result = run(str(self.root / "scripts/package.sh"), cwd=self.root, env=environment)
        calls = self.root / "calls.txt"
        self.calls = calls.read_text().split() if calls.exists() else []
        return self

    def refuses(self, reason):
        self.package()
        assert self.result.returncode != 0, f"the script succeeded: {self.result.stdout}"
        assert reason in self.result.stderr, f"expected {reason!r} in: {self.result.stderr}"
        assert "Share the following" not in self.result.stdout, "a refused app must not be offered to users"
        assert not self.archive.exists(), "a refused run must leave no archive"


def a_sound_app_is_archived_whole(root, plain, _instrumented):
    case = Case(root, plain).package()
    assert case.result.returncode == 0, case.result.stderr
    assert case.calls == ["generate", "build"], case.calls
    assert f"Built and checked: ClipboardTTS {VERSION}" in case.result.stdout, case.result.stdout
    assert str(case.archive) in case.result.stdout, case.result.stdout
    assert f"Commit:  {case.head}\n" in case.result.stdout, case.result.stdout
    assert (root / "commit.txt").read_text() == f"CLIPBOARDTTS_COMMIT={case.head}\n", "the build was given another commit"
    assert run("ditto", "-x", "-k", str(case.archive), str(root / "user")).returncode == 0
    assert run("codesign", "--verify", "--strict", str(root / "user/ClipboardTTS.app")).returncode == 0
    assert sorted(p.name for p in case.output.iterdir()) == ["Build", "ClipboardTTS.zip"], "scratch files were left"


def an_app_with_another_version_is_refused(root, plain, _instrumented):
    Case(root, plain, version="7.8.8").refuses(f"says version 7.8.8, and project.yml says {VERSION}")


def an_app_without_a_version_is_refused(root, plain, _instrumented):
    Case(root, plain, version=None).refuses("states no version")


def an_app_that_names_another_commit_is_refused(root, plain, _instrumented):
    for index, commit in enumerate(("0123456789ab", "", "{head}-modified")):
        (root / str(index)).mkdir()
        case = Case(root / str(index), plain, commit=commit)
        case.refuses(f"names commit '{commit.format(head=case.head)}', and the checkout is at '{case.head}'")
    (root / "none").mkdir()
    Case(root / "none", plain, commit=None).refuses("has no place for its commit")


def a_checkout_with_changes_is_named_as_modified(root, plain, _instrumented):
    for change in ("tracked", "staged", "untracked", "ignored"):
        (root / change).mkdir()
        case = Case(root / change, plain, commit="{head}-modified")
        (case.root / "Sources").mkdir()
        # The untracked file lies outside Sources, where only Git's status can find it, and the ignored one inside.
        changed = {"untracked": "notes.txt", "ignored": "Sources/Extra.swift"}.get(change, "project.yml")
        with open(case.root / changed, "a") as file:
            file.write("# changed\n")
        if change == "staged":
            git(case.root, "add", "project.yml")
        if change == "untracked":  # an ordinary setting, which hides such a file from Git's own status
            git(case.root, "config", "status.showUntrackedFiles", "no")
        if change == "ignored":  # as a global ignore file does; the build takes the file all the same
            (case.root / ".git/info/exclude").write_text("Extra.swift\n")
        case.package()
        assert case.result.returncode == 0, (change, case.result.stderr)
        assert f"Commit:  {case.head}-modified\n" in case.result.stdout, (change, case.result.stdout)


def files_that_the_build_leaves_out_are_no_change(root, plain, _instrumented):
    case = Case(root, plain)
    (root / "Sources").mkdir()
    (root / "Sources/.DS_Store").touch()  # Finder's, which XcodeGen leaves out
    (root / ".git/info/exclude").write_text(".DS_Store\nnotes.txt\n")
    (root / "notes.txt").touch()
    assert case.package().result.returncode == 0 and f"Commit:  {case.head}\n" in case.result.stdout, case.result.stderr


def other_repository(root):
    """A repository of this test that stands for a caller's, and the variables with which a hook would point at it."""
    root.mkdir()
    (root / "work.txt").write_text("work\n")
    git(root, "init", "-q")
    git(root, "add", ".")
    git(root, "commit", "-qm", "work")
    (root / "staged.txt").write_text("staged\n")
    git(root, "add", ".")
    return {"GIT_DIR": str(root / ".git"), "GIT_WORK_TREE": str(root), "GIT_INDEX_FILE": str(root / ".git/index")}


def the_commit_is_the_checkout_s_whatever_repository_a_caller_names(root, plain, _instrumented):
    variables = other_repository(root / "caller")
    (root / "checkout").mkdir()
    case = Case(root / "checkout", plain).package(**variables)
    assert case.result.returncode == 0 and f"Commit:  {case.head}\n" in case.result.stdout, case.result.stderr


def this_verifier_neither_writes_nor_reads_a_caller_s_git_state(root, _plain, _instrumented):
    # This caller's home directory signs every commit with a program that fails, and ignores the project file, so a
    # fixture that read either would fail. Git finds the ignore file there with or without XDG_CONFIG_HOME.
    home = root / "home"
    (home / ".config/git").mkdir(parents=True)
    (home / ".config/git/ignore").write_text("project.yml\n")
    (home / ".gitconfig").write_text("[commit]\n\tgpgsign = true\n[gpg]\n\tprogram = /usr/bin/false\n")
    variables = {**other_repository(root / "caller"), "HOME": str(home)}

    def state():
        return git(root / "caller", "rev-parse", "HEAD"), (root / "caller/.git/index").read_bytes()

    before = state()
    for settings in ("", str(home / ".config")):
        result = run(sys.executable, __file__, "a_sound_app_is_archived_whole",
                     env={**os.environ, **variables, "XDG_CONFIG_HOME": settings})
        assert state() == before, "a fixture was written to the caller's repository"
        assert (result.returncode, result.stdout) == (0, "1/1 packaging cases passed\n"), result.stdout + result.stderr


def sources_outside_their_own_checkout_name_no_commit(root, plain, _instrumented):
    # A downloaded copy still builds. One that lies inside another repository must not take the commit of that one.
    (root / "copy").mkdir()
    case = Case(root / "copy", plain, in_git=False).package()
    assert case.result.returncode == 0 and "Commit:  none, because" in case.result.stdout, case.result.stderr
    git(root, "init", "-q")
    git(root, "commit", "-q", "--allow-empty", "-m", "another project")
    (root / "nested").mkdir()
    case = Case(root / "nested", plain, in_git=False).package()
    assert case.result.returncode == 0 and "Commit:  none, because" in case.result.stdout, case.result.stderr
    assert (root / "nested/commit.txt").read_text() == "CLIPBOARDTTS_COMMIT=\n"


def an_instrumented_program_is_refused(root, _plain, instrumented):
    Case(root, instrumented).refuses("holds coverage instrumentation")


def an_app_changed_after_signing_is_refused(root, plain, _instrumented):
    case = Case(root, plain)
    (case.app / "Contents/Resources/LICENSE").write_text("changed\n")
    case.refuses("signature of the built app is not valid")


def an_app_that_its_archive_spoils_is_refused(root, plain, _instrumented):
    # The app in the build directory stays sound, so only a check of the unpacked one can see this.
    case = Case(root, plain)
    (root / "tools/ditto").write_text('#!/bin/sh\n/usr/bin/ditto "$@" || exit\n[ "$1" = -x ] || exit 0\n'
                                      'for last; do :; done; echo spoiled > "$last/ClipboardTTS.app/Contents/Resources/LICENSE"\n')
    (root / "tools/ditto").chmod(0o755)
    case.refuses("signature of the built app is not valid")


def an_app_without_a_program_is_refused(root, plain, _instrumented):
    case = Case(root, plain)
    (case.app / "Contents/MacOS/ClipboardTTS").unlink()
    case.refuses("the built program cannot be read")


def a_project_without_one_version_is_refused_before_a_build(root, plain, _instrumented):
    for index, versions in enumerate(((), (VERSION, "7.9.0"), ("next",))):
        (root / str(index)).mkdir()
        case = Case(root / str(index), plain, project_versions=versions)
        case.output.mkdir(parents=True)
        case.archive.write_text("the archive of an earlier release")
        case.refuses("must set CFBundleShortVersionString to one version")
        assert case.calls == [], case.calls


def nothing_of_an_earlier_run_survives(root, plain, _instrumented):
    # The stand-in build refuses a directory that exists, and the failed run must not leave the old archive to ship.
    case = Case(root, plain)
    case.output.mkdir(parents=True)
    case.archive.write_text("the archive of an earlier release")
    assert case.package().result.returncode == 0, case.result.stderr
    (root / "build-fails").touch()
    case.refuses("")


CASES = [a_sound_app_is_archived_whole, an_app_with_another_version_is_refused, an_app_without_a_version_is_refused,
         an_app_that_names_another_commit_is_refused, a_checkout_with_changes_is_named_as_modified,
         files_that_the_build_leaves_out_are_no_change, the_commit_is_the_checkout_s_whatever_repository_a_caller_names,
         this_verifier_neither_writes_nor_reads_a_caller_s_git_state, sources_outside_their_own_checkout_name_no_commit, an_instrumented_program_is_refused, an_app_changed_after_signing_is_refused,
         an_app_that_its_archive_spoils_is_refused, an_app_without_a_program_is_refused,
         a_project_without_one_version_is_refused_before_a_build, nothing_of_an_earlier_run_survives]


def main():
    if sys.flags.optimize:
        sys.exit("error: Python's optimization removes the assertions that every case checks with")
    unknown = set(sys.argv[1:]) - {case.__name__ for case in CASES}
    if unknown:
        sys.exit(f"error: unknown cases: {', '.join(sorted(unknown))}")
    selected = [case for case in CASES if not sys.argv[1:] or case.__name__ in sys.argv[1:]]
    failures = []
    with tempfile.TemporaryDirectory() as directory:
        base = pathlib.Path(directory).resolve()
        (base / "main.c").write_text("int main(void) { return 0; }\n")
        for name, flags in (("plain", []), ("instrumented", ["-fprofile-instr-generate", "-fcoverage-mapping"])):
            built = run("xcrun", "clang", *flags, "-o", str(base / name), str(base / "main.c"))
            if built.returncode:
                sys.exit(f"error: clang could not build the {name} program: {built.stderr}")
        for case in selected:
            root = base / case.__name__
            root.mkdir()
            try:
                case(root, base / "plain", base / "instrumented")
            except Exception as error:  # a crash is this case's failure, and the rest still run
                failures.append(f"{case.__name__}: {type(error).__name__}: {error}")
    for failure in failures:
        print(f"FAIL {failure}")
    print(f"{len(selected) - len(failures)}/{len(selected)} packaging cases passed")
    sys.exit(1 if failures else 0)


if __name__ == "__main__":
    main()
