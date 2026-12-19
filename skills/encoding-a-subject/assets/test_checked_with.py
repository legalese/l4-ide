#!/usr/bin/env python3
"""Tests for the `checked_with` step of check.sh.  Run:  python3 -I skills/encoding-a-subject/assets/test_checked_with.py

Every fixture is built in a temporary directory inside the test, and every l4 is a shell shim that prints a
version line and answers `run`, so no real build is needed and nothing is fetched (L4_MAIN is always set).
Nothing outside the temporary directory is read or written.
"""
import datetime
import hashlib
import json
import os
import re
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile
import unittest

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
CHECK = os.path.join(HERE, "check.sh")

UNSTABLE = "unstable-20261211-6831db5 (unstable, 6831db5, 2026-12-11)"
MAIN98 = "1.6.98 (main, 7689b0d, 2026-10-19)"
MAIN113 = "1.6.113 (main, 96cbcca, 2026-12-03)"

# Not pretty on purpose: no final newline, a \u escape and a raw non-ASCII character, an inline array, a nested
# object, an empty array. A tool that parsed and re-printed the file would change several of these.
BASE = """{
  "id": "x",
  "display_name": "Pensions — Act caf\\u00e9",
  "modules": ["a.l4", "b.l4"],
  "scope": "s — t",
  "forks": {
    "F1": "one"
  },
  "projections": []
}"""

SHIM_RUN = {
    "ok": 'echo "Checking succeeded."',
    # an #ASSERT whose expression refuses: a Warning, on the line after `Message:`
    # a crash, and output that is not l4's: an exit status check.sh does not look at, and no count that moves
    "crash": 'echo "l4: out of memory" >&2; exit 139',
    "empty": "exit 0",
    # a large output (1.6 MB) whose first line is the one produced_output looks for
    "big": 'echo "Checking succeeded."; awk \'BEGIN { for (i = 0; i < 40000; i++) print "padding line padding line padding line" }\'',
    # a module changed while the checks ran: edited, added, or made readable again after it could not be read
    "edit": 'echo "Checking succeeded."; echo "-- edited during the run" >> "$2"',
    "add": 'echo "Checking succeeded."; echo "-- added during the run" > "$(dirname "$2")/late.l4"',
    "unlock": 'echo "Checking succeeded."; chmod 644 "$2"',
    "parse": 'echo "Parse error at 1:1"; exit 1',
    "refuse": 'printf "File: a.l4\\n  Range: 1:1-1:2\\n  Severity: DiagnosticSeverity_Warning\\n  Message:\\n    assertion refused: boom\\n"',
}


def shim(path, version, mode="ok", version_rc=0):
    """An `l4` that answers --version with `version` (printing nothing when it is None) and `run` as `mode` says."""
    say = "exit %d" % version_rc if version is None else "echo %s; exit %d" % (shlex.quote(version), version_rc)
    with open(path, "w", encoding="utf-8") as f:
        f.write("#!/bin/sh\ncase \"$1\" in\n  --version) %s ;;\n  run|check) %s ;;\nesac\n" % (say, SHIM_RUN[mode]))
    os.chmod(path, 0o755)
    return path


class CheckedWith(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.tmp = os.path.realpath(self._tmp.name)
        self.n = 0

    def folder(self, encoding=BASE):
        """A new encoding folder with one module, and an encoding.json holding `encoding` unless that is None."""
        self.n += 1
        d = os.path.join(self.tmp, "enc%d" % self.n)
        os.mkdir(d)
        with open(os.path.join(d, "a.l4"), "w", encoding="utf-8") as f:
            f.write("-- not read by the shim\n")
        if encoding is not None:
            with open(os.path.join(d, "encoding.json"), "wb") as f:
                f.write(encoding.encode("utf-8"))
        return d

    def l4(self, version, mode="ok", version_rc=0):
        self.n += 1
        return shim(os.path.join(self.tmp, "l4-%d" % self.n), version, mode, version_rc)

    def run_check(self, d, l4, main=None, target=None, ignore_sigpipe=False):
        """Run check.sh over d. With `main` the target is main and L4_MAIN is that shim; otherwise the target is unstable."""
        env = {"PATH": os.environ["PATH"], "HOME": self.tmp, "TMPDIR": self.tmp, "L4": l4}
        if main is not None:
            env["L4_TARGET"] = target or "main"
            env["L4_MAIN"] = main
        else:
            env["L4_TARGET"] = "unstable"
        before = datetime.datetime.now(datetime.timezone.utc).date()
        # with SIGPIPE ignored (as under some harnesses) a writer into a closed pipe says "Broken pipe" instead of dying quietly
        pre = (lambda: signal.signal(signal.SIGPIPE, signal.SIG_IGN)) if ignore_sigpipe else None
        r = subprocess.run(["bash", CHECK, d], env=env, capture_output=True, text=True, timeout=120, preexec_fn=pre)
        after = datetime.datetime.now(datetime.timezone.utc).date()
        r.days = {before.isoformat(), after.isoformat()}  # the UTC date at either end of the run
        return r

    def read(self, d):
        with open(os.path.join(d, "encoding.json"), "rb") as f:
            return f.read().decode("utf-8")

    def rows(self, d):
        return json.loads(self.read(d))["checked_with"]

    def lines(self, r, stream="stdout"):
        return [l for l in getattr(r, stream).splitlines() if l.startswith("checked_with:")]

    # ---- a row is written -------------------------------------------------------------------------------------

    def test_writer_row_is_written_with_every_field(self):
        d = self.folder()
        r = self.run_check(d, self.l4(UNSTABLE))
        self.assertEqual(r.returncode, 0, r.stderr)
        rows = self.rows(d)
        self.assertEqual(len(rows), 1)
        row = rows[0]
        self.assertEqual(
            list(row),
            ["build", "commit", "role", "target", "checked_at", "basis", "clean", "modules_sha256"],
        )
        self.assertEqual(row["build"], UNSTABLE)
        self.assertEqual(row["commit"], "6831db5")
        self.assertEqual(row["role"], "writer")
        self.assertEqual(row["target"], "unstable")
        self.assertIn(row["checked_at"], r.days)
        self.assertRegex(row["checked_at"], r"^\d{4}-\d\d-\d\d$")
        self.assertEqual(row["basis"], "measured")
        self.assertIs(row["clean"], True)
        self.assertEqual(len(self.lines(r)), 1, r.stdout)
        self.assertIn(UNSTABLE, self.lines(r)[0])

    def test_the_only_change_to_stdout_and_the_exit_status_is_the_summary_line(self):
        with_json = self.folder()
        without = self.folder(encoding=None)
        l4 = self.l4(UNSTABLE)
        a = self.run_check(with_json, l4)
        b = self.run_check(without, l4)
        self.assertEqual(a.returncode, b.returncode)
        self.assertEqual([l for l in a.stdout.splitlines() if not l.startswith("checked_with:")], b.stdout.splitlines())
        self.assertEqual(self.lines(b), [])

    def test_exit_status_is_the_same_when_the_run_is_red(self):
        d = self.folder()
        r = self.run_check(d, self.l4(UNSTABLE, mode="refuse"))
        plain = self.run_check(self.folder(encoding=None), self.l4(UNSTABLE, mode="refuse"))
        self.assertEqual(r.returncode, 1)
        self.assertEqual(plain.returncode, 1)
        self.assertIs(self.rows(d)[0]["clean"], False)

    def test_commit_is_null_when_the_line_names_none(self):
        d = self.folder()
        self.run_check(d, self.l4("1.6.98 (main, 2026-10-19)"))
        self.assertIsNone(self.rows(d)[0]["commit"])

    def test_main_target_writes_the_main_check_row_as_well(self):
        d = self.folder()
        r = self.run_check(d, self.l4(UNSTABLE), main=self.l4(MAIN98))
        self.assertEqual(r.returncode, 0, r.stderr)
        w, m = self.rows(d)
        self.assertEqual((w["role"], w["build"], w["target"], w["clean"]), ("writer", UNSTABLE, "main", True))
        self.assertEqual((m["role"], m["build"], m["commit"], m["target"], m["clean"]), ("main-check", MAIN98, "7689b0d", "main", True))
        self.assertEqual(m["basis"], "measured")
        self.assertIn(m["checked_at"], r.days)
        self.assertEqual(len(self.lines(r)), 1)
        self.assertIn(MAIN98, self.lines(r)[0])

    def test_unstable_target_writes_no_main_check_row(self):
        d = self.folder()
        self.run_check(d, self.l4(UNSTABLE))
        self.assertEqual([x["role"] for x in self.rows(d)], ["writer"])

    # ---- reruns replace, other rows stay ----------------------------------------------------------------------

    def test_a_rerun_replaces_the_row_and_does_not_duplicate_it(self):
        d = self.folder()
        l4 = self.l4(UNSTABLE)
        self.run_check(d, l4)
        first = self.read(d)
        self.run_check(d, l4)
        self.assertEqual(len(self.rows(d)), 1)
        self.assertEqual(self.read(d), first)  # same build, same day, same counts: the same bytes
        # the same build, now unclean: the row is replaced in place and says so
        self.run_check(d, self.l4(UNSTABLE, mode="refuse"))
        self.assertEqual([x["clean"] for x in self.rows(d)], [False])

    def test_rows_for_other_builds_are_kept_and_a_rerun_keeps_their_order(self):
        d = self.folder()
        a, b = self.l4(UNSTABLE), self.l4("unstable-20261201-aaaaaaa (unstable, aaaaaaa, 2026-12-01)")
        self.run_check(d, a)
        self.run_check(d, b)
        self.assertEqual([x["commit"] for x in self.rows(d)], ["6831db5", "aaaaaaa"])
        self.run_check(d, self.l4(UNSTABLE, mode="refuse"))
        self.assertEqual([(x["commit"], x["clean"]) for x in self.rows(d)], [("6831db5", False), ("aaaaaaa", True)])

    def test_one_build_in_both_roles_gives_two_rows_and_a_rerun_keeps_two(self):
        d = self.folder()
        same = self.l4(MAIN98)
        self.run_check(d, same, main=same)
        self.assertEqual([(x["role"], x["build"]) for x in self.rows(d)], [("writer", MAIN98), ("main-check", MAIN98)])
        self.run_check(d, same, main=same)
        self.assertEqual(len(self.rows(d)), 2)

    def test_an_existing_list_is_replaced_where_it_stands_and_foreign_rows_stay(self):
        enc = (
            '{\n  "id": "x",\n  "checked_with": [\n    "a note somebody typed",\n'
            '    {\n      "build": "old-build (main)",\n      "role": "writer"\n    }\n  ],\n  "scope": "after"\n}\n'
        )
        d = self.folder(enc)
        self.run_check(d, self.l4(UNSTABLE))
        doc = json.loads(self.read(d))
        self.assertEqual(list(doc), ["id", "checked_with", "scope"])
        self.assertEqual(doc["scope"], "after")
        self.assertEqual(doc["checked_with"][0], "a note somebody typed")
        self.assertEqual(doc["checked_with"][1], {"build": "old-build (main)", "role": "writer"})
        self.assertEqual(doc["checked_with"][2]["build"], UNSTABLE)
        text = self.read(d)
        self.assertTrue(text.startswith('{\n  "id": "x",\n  "checked_with": [\n'))
        self.assertTrue(text.endswith('  ],\n  "scope": "after"\n}\n'), text)

    # ---- the rest of the file is not touched ------------------------------------------------------------------

    def test_every_other_byte_of_encoding_json_is_kept(self):
        for tail in ("", "\n"):  # with and without a final newline: 572 of 1373 Commons files have none
            d = self.folder(BASE + tail)
            self.run_check(d, self.l4(UNSTABLE))
            new = self.read(d)
            body = BASE[: -len("\n}")]  # everything up to the end of the last member
            self.assertTrue(new.startswith(body + ',\n  "checked_with": [\n    {\n      "build": '), new)
            self.assertTrue(new.endswith("    }\n  ]\n}" + tail), repr(new[-30:]))
            self.assertIn("caf\\u00e9", new)  # the escape was not turned into a character
            self.assertIn("—", new)  # and the raw character was not turned into an escape
            self.assertIn('["a.l4", "b.l4"]', new)  # the inline array was not exploded
            self.assertEqual(
                list(json.loads(new)),
                ["id", "display_name", "modules", "scope", "forks", "projections", "checked_with"],
            )

    def test_the_file_mode_survives(self):
        d = self.folder()
        os.chmod(os.path.join(d, "encoding.json"), 0o640)
        self.run_check(d, self.l4(UNSTABLE))
        self.assertEqual(os.stat(os.path.join(d, "encoding.json")).st_mode & 0o777, 0o640)
        self.assertEqual(sorted(os.listdir(d)), ["a.l4", "encoding.json"])  # no temporary file left behind

    # ---- a build that names nothing gets no row ---------------------------------------------------------------

    def test_dev_writes_no_row_and_says_so(self):
        d = self.folder()
        before = self.read(d)
        r = self.run_check(d, self.l4("dev"))
        self.assertEqual(self.read(d), before)
        self.assertIn(
            "checked_with: no row written for writer: l4 --version says dev; point L4 at a prerelease or main build to record one",
            r.stderr,
        )
        self.assertEqual(self.lines(r), [])
        self.assertEqual(r.returncode, 0)

    def test_a_version_that_fails_or_is_not_a_build_line_writes_no_row(self):
        for version, rc, why in (
            (None, 1, "fails or prints nothing"),
            ("dev", 1, "fails or prints nothing"),
            ("Usage: l4 [COMMAND]", 0, "not a build line"),
        ):
            d = self.folder()
            before = self.read(d)
            r = self.run_check(d, self.l4(version, version_rc=rc))
            self.assertEqual(self.read(d), before, version)
            self.assertIn("checked_with: no row written for writer: l4 --version " + ("fails" if "fails" in why else "prints"), r.stderr)
            self.assertIn(why, r.stderr)
            self.assertEqual(self.lines(r), [])

    def test_a_dev_writer_still_records_the_main_build(self):
        d = self.folder()
        r = self.run_check(d, self.l4("dev"), main=self.l4(MAIN98))
        self.assertEqual([x["role"] for x in self.rows(d)], ["main-check"])
        self.assertIn("no row written for writer: l4 --version says dev", r.stderr)

    def test_a_main_build_that_says_nothing_gets_no_row(self):
        d = self.folder()
        r = self.run_check(d, self.l4(UNSTABLE), main=self.l4(None))
        self.assertEqual([x["role"] for x in self.rows(d)], ["writer"])
        self.assertIn("no row written for main-check: l4 --version fails or prints nothing; point L4_MAIN at", r.stderr)

    # ---- clean --------------------------------------------------------------------------------------------------

    def test_a_refused_assertion_on_either_build_makes_that_row_unclean(self):
        d = self.folder()
        r = self.run_check(d, self.l4(UNSTABLE), main=self.l4(MAIN98, mode="refuse"))
        self.assertEqual(r.returncode, 1)
        self.assertEqual([(x["role"], x["clean"]) for x in self.rows(d)], [("writer", True), ("main-check", False)])
        d = self.folder()
        r = self.run_check(d, self.l4(UNSTABLE, mode="refuse"), main=self.l4(MAIN98, mode="refuse"))
        self.assertEqual(r.returncode, 1)
        self.assertEqual([(x["role"], x["clean"]) for x in self.rows(d)], [("writer", False), ("main-check", False)])

    def test_a_module_that_reads_differently_on_main_makes_the_main_row_unclean(self):
        d = self.folder()
        r = self.run_check(d, self.l4(UNSTABLE, mode="refuse"), main=self.l4(MAIN98))
        self.assertIn("reads differently on main", r.stdout)
        self.assertEqual([(x["role"], x["clean"]) for x in self.rows(d)], [("writer", False), ("main-check", False)])

    # ---- when nothing can be written ----------------------------------------------------------------------------

    def test_no_encoding_json_is_a_notice_and_creates_nothing(self):
        d = self.folder(encoding=None)
        r = self.run_check(d, self.l4(UNSTABLE))
        self.assertEqual(r.returncode, 0)
        self.assertEqual(len(re.findall(r"^checked_with: nothing recorded", r.stderr, re.M)), 1, r.stderr)
        self.assertEqual(os.listdir(d), ["a.l4"])

    def test_a_checked_with_that_is_not_a_list_is_left_alone(self):
        enc = '{\n  "id": "x",\n  "checked_with": {\n    "l4": "by hand"\n  }\n}\n'
        d = self.folder(enc)
        r = self.run_check(d, self.l4(UNSTABLE))
        self.assertEqual(self.read(d), enc)
        self.assertIn("checked_with: no row written: checked_with in encoding.json is an object, not a list", r.stderr)
        self.assertEqual(r.returncode, 0)

    def test_a_checked_with_of_any_other_json_type_gets_the_plain_not_a_list_line(self):
        for literal, name in (("null", "null"), ("3", "a number"), ("2.5", "a number"), ("true", "a boolean"), ('"x"', "a string")):
            enc = '{\n  "id": "x",\n  "checked_with": %s\n}\n' % literal
            d = self.folder(enc)
            r = self.run_check(d, self.l4(UNSTABLE))
            self.assertEqual(self.read(d), enc, literal)
            self.assertIn("checked_with: no row written: checked_with in encoding.json is %s, not a list" % name, r.stderr, literal)
            self.assertNotIn("Error", r.stderr, literal)  # not a Python TypeError
            self.assertEqual(r.returncode, 0)

    # ---- the row is tied to the modules it checked ------------------------------------------------------------

    @staticmethod
    def digest(files):
        h = hashlib.sha256()
        for name, data in sorted(files.items(), key=lambda kv: kv[0].encode("utf-8")):  # byte order, as LC_ALL=C sort
            h.update(name.encode("utf-8") + b"\0" + data + b"\0")
        return h.hexdigest()

    def test_modules_sha256_covers_the_checked_l4_files_by_sorted_basename(self):
        d = self.folder()
        files = {"a.l4": b"-- not read by the shim\n", "b.l4": b"two\n", "_x.l4": b"under\n", "Z-upper.l4": "caf\u00e9 \u2014 \x00\xff bytes\n".encode("latin-1", "replace")}
        for name, data in files.items():
            with open(os.path.join(d, name), "wb") as f:
                f.write(data)
        with open(os.path.join(d, ".hidden.l4"), "wb") as f:  # the glob in check.sh does not run a dotfile
            f.write(b"x")
        with open(os.path.join(d, "notes.txt"), "wb") as f:
            f.write(b"x")
        self.run_check(d, self.l4(UNSTABLE))
        want = self.digest(files)
        self.assertEqual(sorted(files, key=lambda n: n.encode("utf-8")), ["Z-upper.l4", "_x.l4", "a.l4", "b.l4"])
        self.assertRegex(want, r"^[0-9a-f]{64}$")
        self.assertEqual(self.rows(d)[0]["modules_sha256"], want)
        # a module that changes after the run changes the digest of the next run's row, which replaces this one
        with open(os.path.join(d, "b.l4"), "wb") as f:
            f.write(b"two, changed\n")
        files["b.l4"] = b"two, changed\n"
        self.run_check(d, self.l4(UNSTABLE))
        self.assertEqual([x["modules_sha256"] for x in self.rows(d)], [self.digest(files)])
        self.assertNotEqual(self.digest(files), want)

    def test_both_rows_of_a_run_carry_the_same_digest(self):
        d = self.folder()
        self.run_check(d, self.l4(UNSTABLE), main=self.l4(MAIN98))
        w, m = self.rows(d)
        self.assertEqual(w["modules_sha256"], m["modules_sha256"])
        self.assertEqual(w["modules_sha256"], self.digest({"a.l4": b"-- not read by the shim\n"}))

    # ---- a crash or empty output is not clean --------------------------------------------------------------

    def test_a_writer_that_crashed_or_printed_nothing_is_not_clean_and_the_exit_status_is_unchanged(self):
        for mode in ("crash", "empty", "parse"):
            d = self.folder()
            plain = self.run_check(self.folder(encoding=None), self.l4(UNSTABLE, mode=mode))
            r = self.run_check(d, self.l4(UNSTABLE, mode=mode))
            self.assertEqual(r.returncode, plain.returncode, mode)
            self.assertEqual(r.returncode, 0, mode)  # the counts are all zero, so the run is not red: that is the trap
            self.assertEqual([x["clean"] for x in self.rows(d)], [False], mode)
        # a run that recognises its output stays clean
        d = self.folder()
        self.run_check(d, self.l4(UNSTABLE))
        self.assertEqual([x["clean"] for x in self.rows(d)], [True])

    def test_with_target_main_a_writer_that_printed_nothing_ends_the_run_before_any_row(self):
        d = self.folder()
        before = self.read(d)
        r = self.run_check(d, self.l4(UNSTABLE, mode="crash"), main=self.l4(MAIN98))
        self.assertEqual(r.returncode, 2)
        self.assertEqual(self.read(d), before)

    # ---- a row says which modules were checked: none is written if they changed during the run -----------------

    def test_a_module_edited_or_added_during_the_run_gets_no_row(self):
        for mode in ("edit", "add"):
            d = self.folder()
            plain = self.run_check(self.folder(encoding=None), self.l4(UNSTABLE, mode=mode))
            before = self.read(d)
            r = self.run_check(d, self.l4(UNSTABLE, mode=mode))
            self.assertEqual(self.read(d), before, mode)
            self.assertEqual(r.returncode, plain.returncode, mode)
            self.assertEqual(
                [l for l in r.stderr.splitlines() if l.startswith("checked_with:")],
                ["checked_with: no row written: the .l4 files changed while the checks ran (one was added, removed or edited), so no row can say which modules were checked"],
                mode,
            )
            self.assertEqual(self.lines(r), [], mode)
        # the same with the target main, where the main build's run is also in the window
        d = self.folder()
        before = self.read(d)
        self.run_check(d, self.l4(UNSTABLE, mode="edit"), main=self.l4(MAIN98))
        self.assertEqual(self.read(d), before)

    @unittest.skipIf(hasattr(os, "geteuid") and os.geteuid() == 0, "root reads a mode 000 file")
    def test_modules_that_could_not_be_read_before_the_run_get_no_row(self):
        d = self.folder()
        os.chmod(os.path.join(d, "a.l4"), 0o000)
        before = self.read(d)
        r = self.run_check(d, self.l4(UNSTABLE))  # unreadable at the end of the run too: the message names the module
        self.assertEqual(self.read(d), before)
        self.assertIn("checked_with: no row written: cannot read module a.l4: Permission denied", r.stderr)
        # unreadable before the run and readable after it: nothing to compare with, so no row
        d = self.folder()
        os.chmod(os.path.join(d, "a.l4"), 0o000)
        before = self.read(d)
        r = self.run_check(d, self.l4(UNSTABLE, mode="unlock"))
        self.assertEqual(self.read(d), before)
        self.assertIn("checked_with: no row written: the .l4 files could not be read before the run", r.stderr)

    # ---- a refusal says what was refused, by name and never by path --------------------------------------------

    @unittest.skipIf(hasattr(os, "geteuid") and os.geteuid() == 0, "root is not refused")
    def test_an_os_error_names_the_file_by_basename(self):
        d = self.folder()
        os.chmod(os.path.join(d, "encoding.json"), 0o000)
        r = self.run_check(d, self.l4(UNSTABLE))
        self.assertIn("checked_with: no row written: cannot read encoding.json: Permission denied", r.stderr)
        d = self.folder()
        os.chmod(d, 0o555)  # no new file can be made beside encoding.json
        try:
            r = self.run_check(d, self.l4(UNSTABLE))
        finally:
            os.chmod(d, 0o755)
        self.assertEqual(
            [l for l in r.stderr.splitlines() if l.startswith("checked_with:")],
            ["checked_with: no row written: cannot create a temporary file beside encoding.json: Permission denied"],
        )
        self.assertNotIn(self.tmp, r.stderr)

    # ---- a large output does not make the recogniser's pipe break ----------------------------------------------

    def test_a_large_output_gives_no_broken_pipe_even_where_sigpipe_is_ignored(self):
        d = self.folder()
        r = self.run_check(d, self.l4(UNSTABLE, mode="big"), main=self.l4(MAIN98, mode="big"), ignore_sigpipe=True)
        self.assertNotIn("Broken pipe", r.stderr)
        self.assertNotIn("write error", r.stderr)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual([(x["role"], x["clean"]) for x in self.rows(d)], [("writer", True), ("main-check", True)])
        d = self.folder()
        r = self.run_check(d, self.l4(UNSTABLE, mode="big"), ignore_sigpipe=True)
        self.assertNotIn("Broken pipe", r.stderr)
        self.assertEqual([x["clean"] for x in self.rows(d)], [True])

    # ---- nothing printed names where the encoding lives --------------------------------------------------------

    def test_no_checked_with_line_prints_a_path(self):
        cases = []
        d = self.folder()
        cases.append((d, self.run_check(d, self.l4(UNSTABLE), main=self.l4(MAIN98))))  # the summary line
        d = self.folder(encoding=None)
        cases.append((d, self.run_check(d, self.l4(UNSTABLE))))  # no encoding.json
        d = self.folder()
        cases.append((d, self.run_check(d, self.l4("dev"))))  # dev
        d = self.folder()
        cases.append((d, self.run_check(d, self.l4("/some/path/l4: not a build line"))))  # junk on stdout
        d = self.folder('{\n  "checked_with": {}\n}\n')
        cases.append((d, self.run_check(d, self.l4(UNSTABLE))))  # not a list
        d = self.folder("not json\n")
        cases.append((d, self.run_check(d, self.l4(UNSTABLE))))  # not json
        d = self.folder()
        os.chmod(os.path.join(d, "encoding.json"), 0o444)
        cases.append((d, self.run_check(d, self.l4(UNSTABLE))))  # not writable (or, as root, written)
        d = self.folder()
        os.link(os.path.join(d, "encoding.json"), os.path.join(self.tmp, "elsewhere.json"))
        cases.append((d, self.run_check(d, self.l4(UNSTABLE))))  # hard-linked
        d = self.folder()
        os.chmod(d, 0o555)  # no new file can be made beside encoding.json: an OSError that names a path
        try:
            cases.append((d, self.run_check(d, self.l4(UNSTABLE))))
        finally:
            os.chmod(d, 0o755)
        said = 0
        for d, r in cases:
            for line in (r.stdout + r.stderr).splitlines():
                if line.startswith("checked_with:"):
                    said += 1
                    self.assertNotIn(self.tmp, line)
                    self.assertNotIn(d, line)
                    self.assertNotIn(os.sep + "enc", line)
        self.assertGreaterEqual(said, len(cases) - 1)

    def test_the_summary_names_the_file_not_its_path(self):
        d = self.folder()
        r = self.run_check(d, self.l4(UNSTABLE))
        self.assertTrue(self.lines(r)[0].startswith("checked_with: recorded 1 row(s) in encoding.json: writer "), self.lines(r))

    # ---- an encoding.json that cannot be replaced safely is refused -------------------------------------------

    @unittest.skipIf(hasattr(os, "geteuid") and os.geteuid() == 0, "root can write a mode 0444 file")
    def test_a_file_that_is_not_writable_is_refused_loudly_and_left_unchanged(self):
        d = self.folder()
        os.chmod(os.path.join(d, "encoding.json"), 0o444)  # in a writable directory, where os.replace would still succeed
        before = self.read(d)
        r = self.run_check(d, self.l4(UNSTABLE))
        self.assertEqual(self.read(d), before)
        self.assertEqual(os.stat(os.path.join(d, "encoding.json")).st_mode & 0o777, 0o444)
        self.assertEqual(
            [l for l in r.stderr.splitlines() if l.startswith("checked_with:")],
            ["checked_with: no row written: encoding.json is not writable, so it was left unchanged"],
        )
        self.assertEqual(self.lines(r), [])
        self.assertEqual(r.returncode, 0)
        self.assertEqual(sorted(os.listdir(d)), ["a.l4", "encoding.json"])

    def test_a_hard_linked_file_is_refused_loudly_and_both_names_are_left_alone(self):
        d = self.folder()
        other = os.path.join(self.tmp, "other-name.json")
        os.link(os.path.join(d, "encoding.json"), other)
        before = self.read(d)
        r = self.run_check(d, self.l4(UNSTABLE))
        self.assertEqual(self.read(d), before)
        with open(other, "rb") as f:
            self.assertEqual(f.read().decode("utf-8"), before)
        self.assertEqual(os.stat(other).st_ino, os.stat(os.path.join(d, "encoding.json")).st_ino)  # still one file
        self.assertIn("checked_with: no row written: encoding.json has other hard links", r.stderr)
        self.assertEqual(self.lines(r), [])
        self.assertEqual(r.returncode, 0)

    def test_a_file_that_is_not_json_or_not_one_member_to_a_line_is_left_alone(self):
        for enc in ('{"id": "x", "scope": "y"}\n', "not json at all\n", '["a"]\n', "{}\n", '{\n  "id": "x",\n  "id": "y"\n}\n'):
            d = self.folder(enc)
            r = self.run_check(d, self.l4(UNSTABLE))
            self.assertEqual(self.read(d), enc, enc)
            self.assertIn("checked_with: no row written:", r.stderr, enc)
            self.assertEqual(self.lines(r), [], enc)
            self.assertEqual(r.returncode, 0)

    def test_without_python3_nothing_is_written_and_the_run_still_ends_normally(self):
        # a PATH that holds only the tools check.sh needs for an `unstable` run, and no python3
        bindir = os.path.join(self.tmp, "nopython")
        os.mkdir(bindir)
        for tool in ("dirname", "basename", "grep", "tr", "head", "date"):
            os.symlink(shutil.which(tool), os.path.join(bindir, tool))
        d = self.folder()
        before = self.read(d)
        env = {"PATH": bindir, "HOME": self.tmp, "TMPDIR": self.tmp, "L4": self.l4(UNSTABLE), "L4_TARGET": "unstable"}
        r = subprocess.run([shutil.which("bash"), CHECK, d], env=env, capture_output=True, text=True, timeout=120)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.read(d), before)
        self.assertIn("checked_with: no row written: python3 is needed", r.stderr)
        self.assertEqual(self.lines(r), [])

    def test_an_early_exit_writes_nothing(self):
        # target main with L4_MAIN naming an unstable build: check.sh exits 2 before it checks anything
        d = self.folder()
        before = self.read(d)
        r = self.run_check(d, self.l4(UNSTABLE), main=self.l4(UNSTABLE))
        self.assertEqual(r.returncode, 2)
        self.assertEqual(self.read(d), before)


if __name__ == "__main__":
    unittest.main()
