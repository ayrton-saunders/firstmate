#!/usr/bin/env python3
"""Offline workflow classification with GitHub API fixtures."""

import copy
import contextlib
import io
import importlib.util
import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

# Keep dynamically imported production code from writing into the source copy.
sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location(
    "focused", ROOT / ".github/verify-focused-upstream.py")
FOCUSED = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(FOCUSED)


class ThresholdTests(unittest.TestCase):
    BASE = "1" * 40
    HEAD = "2" * 40
    PR_PATH = "/repos/ayrton-saunders/firstmate/pulls/23"

    def file(self, path, additions=0, deletions=0, **extra):
        return {"filename": path, "status": "modified", "additions": additions,
                "deletions": deletions, **extra}

    def api(self, files, **extra):
        return {self.PR_PATH: {
            "number": 23, "base": {"sha": self.BASE, "ref": "main"},
            "head": {"sha": self.HEAD}, "changed_files": len(files), **extra,
        }, self.PR_PATH + "/files": files}

    def classify(self, read_json):
        return FOCUSED.requires_no_mistakes(23, self.HEAD,
                                            read_json=read_json)

    def test_threshold_boundaries(self):
        for files, required in (
                ([], False),
                ([self.file("README.md", 1)], False),
                ([self.file("README.md", 30), self.file("LICENSE", deletions=30)], False),
                ([self.file("README.md", 30), self.file("LICENSE", deletions=31)], True),
                ([self.file("tests/fixtures/input", 800),
                  self.file(".claude/mods/firstmate-calm/tests/calm.test.ts", 800)], False),
                ([self.file("README.md", 60), self.file("tests/check.test.sh", 800)], False),
                ([self.file("tests/a"), self.file("tests/b"), self.file("tests/c")], True),
                ([self.file("docs/bin/example", 60), self.file("binary")], False),
        ):
            with self.subTest(files=files):
                self.assertEqual(self.classify(self.api(files).__getitem__), required)

    def test_protected_paths_include_rename_sources(self):
        for path in ("bin/run.sh", ".agents/skills/example/SKILL.md",
                     ".github/workflows/ci.yml"):
            for change in (self.file(path, status="removed"),
                           self.file(path, status="renamed", previous_filename="tests/file"),
                           self.file("tests/file", status="renamed", previous_filename=path)):
                with self.subTest(change=change):
                    self.assertTrue(self.classify(self.api([change]).__getitem__))
        self.assertTrue(self.classify(self.api([
            self.file("tests/example", 61, status="renamed", previous_filename="docs/example"),
        ]).__getitem__))

    def test_diff_classification_ignores_author_editable_data(self):
        for body in ("", "this is exempt", "firstmate-focused-upstream"):
            for files, required in (([self.file("README.md", 1)], False),
                                    ([self.file("bin/a.sh")], True)):
                with self.subTest(body=body, files=files):
                    replies = self.api(files, body=body, title="Small docs", labels=[],
                                       additions=0, deletions=0)
                    self.assertEqual(self.classify(replies.__getitem__), required)

    def test_incomplete_or_invalid_api_data_cannot_exempt(self):
        path = self.PR_PATH + "/files"
        for replies in (
                self.api([], changed_files=1),
                self.api([], changed_files=True),
                self.api([self.file("README.md", True)]),
                self.api([self.file("README.md", deletions=-1)]),
                self.api([self.file("README.md"), self.file("README.md")]),
                self.api([self.file("tests/file", status="renamed")]),
                {**self.api([]), path: {"message": "unavailable"}},
        ):
            with self.subTest(replies=replies), self.assertRaises(FOCUSED.Refusal):
                self.classify(replies.__getitem__)

    def test_changed_file_count_cannot_exempt(self):
        replies = self.api([])

        def read(path):
            if path.endswith("/files"):
                replies[self.PR_PATH]["changed_files"] = 1
            return copy.deepcopy(replies[path])

        with self.assertRaises(FOCUSED.Refusal):
            self.classify(read)

    def test_changed_publication_cannot_exempt(self):
        for side in ("base", "head"):
            for change_during_read in (False, True):
                replies = self.api([self.file("README.md", 1)])
                if not change_during_read:
                    replies[self.PR_PATH][side]["sha"] = "3" * 40

                def read(path):
                    if path.endswith("/files"):
                        replies[self.PR_PATH][side]["sha"] = "3" * 40
                    return copy.deepcopy(replies[path])

                with self.subTest(side=side, during_read=change_during_read):
                    if side == "base" and not change_during_read:
                        self.assertFalse(self.classify(read))
                    else:
                        with self.assertRaises(FOCUSED.Refusal):
                            self.classify(read)


class IntegrationTests(unittest.TestCase):
    O, U, TIP, M, R1, R2, SIDE, ROOT, EXTRA = (f"{n:040x}" for n in range(1, 10))
    FORK_API = "/repos/ayrton-saunders/firstmate"
    CANONICAL_API = "/repos/kunchenguid/firstmate"
    PR = FORK_API + "/pulls/23"

    def setUp(self):
        self.commits = {
            self.O: [self.ROOT], self.U: [self.ROOT], self.TIP: [self.U],
            self.M: [self.O, self.U], self.R1: [self.M], self.R2: [self.R1],
            self.SIDE: [self.O], self.EXTRA: [self.R2, self.SIDE],
        }
        self.comparisons = {
            (self.U, self.TIP): self.U, (self.U, self.O): self.ROOT,
            (self.M, self.TIP): self.U, (self.R1, self.TIP): self.U,
            (self.R2, self.TIP): self.U, (self.SIDE, self.TIP): self.ROOT,
            (self.EXTRA, self.TIP): self.U, (self.ROOT, self.TIP): self.ROOT,
        }
        self.source = {"full_name": "kunchenguid/firstmate", "fork": False,
                       "default_branch": "main"}
        self.pr = {
            "number": 23, "state": "open", "changed_files": 1,
            "base": {"ref": "main", "sha": self.O,
                     "repo": {"full_name": "ayrton-saunders/firstmate"}},
            "head": {"repo": {"full_name": "ayrton-saunders/firstmate"}},
            "body": "This claims to be an upstream integration, but is not evidence.",
        }
        self.files = [{"filename": "bin/changed.sh", "status": "modified",
                       "additions": 1, "deletions": 0}]

    def read_json(self, path):
        if path == self.PR:
            return copy.deepcopy(self.pr)
        if path == self.PR + "/files":
            return self.files
        if path == self.CANONICAL_API:
            return self.source
        if path == self.CANONICAL_API + "/git/ref/heads/main":
            return {"ref": "refs/heads/main", "object": {"type": "commit", "sha": self.TIP}}
        if path.startswith(self.FORK_API + "/compare/"):
            older, newer = path.rsplit("/", 1)[1].split("...")
            base = self.comparisons[older, newer]
            if base is None:
                raise FOCUSED.GitHubNotFound("absent fixture object")
            return {"base_commit": {"sha": older}, "merge_base_commit": {"sha": base},
                    "status": "ahead" if base == older else "behind" if base == newer else "diverged"}
        if path.startswith(self.FORK_API + "/git/commits/"):
            sha = path.rsplit("/", 1)[1]
            return {"sha": sha, "parents": [{"sha": p} for p in self.commits[sha]]}
        self.fail(f"Unexpected API read: {path}")

    def classify(self, head, *, base=None, repo="ayrton-saunders/firstmate", reader=None):
        self.pr["head"]["sha"] = head
        env = {"GITHUB_REPOSITORY": repo}
        with tempfile.TemporaryDirectory() as tmp:
            event, output = Path(tmp) / "event.json", Path(tmp) / "output"
            event.write_text(json.dumps({"pull_request": {
                "number": 23, "head": {"sha": head}, "base": {"sha": base or self.O},
            }}), encoding="utf-8")
            env.update(GITHUB_EVENT_PATH=str(event), GITHUB_OUTPUT=str(output))
            with patch.dict(os.environ, env), contextlib.redirect_stdout(io.StringIO()), \
                 contextlib.redirect_stderr(io.StringIO()):
                status = FOCUSED.workflow_main(reader or self.read_json)
            if status:
                self.assertFalse(output.exists())
                return "refused"
            return output.read_text(encoding="utf-8").strip().removeprefix("route=")

    def test_merge_without_or_with_repairs_passes(self):
        for head in (self.M, self.R1, self.R2):
            with self.subTest(head=head):
                self.assertEqual(self.classify(head), "canonical-integration")

    def test_canonical_fast_forward_still_passes(self):
        self.comparisons[self.ROOT, self.U] = self.ROOT
        self.pr["base"]["sha"] = self.ROOT
        self.pr["head"]["repo"]["full_name"] = "kunchenguid/firstmate"
        self.assertEqual(self.classify(self.U, base=self.ROOT), "canonical-integration")

    def test_repair_before_merge_requires_native(self):
        self.commits[self.M] = [self.SIDE, self.U]
        self.assertEqual(self.classify(self.R2), "native")

    def test_noncanonical_second_parent_requires_native(self):
        self.commits[self.M] = [self.O, self.SIDE]
        self.comparisons[self.M, self.TIP] = self.ROOT
        self.assertEqual(self.classify(self.M), "native")
        self.comparisons[self.SIDE, self.TIP] = None
        self.assertEqual(self.classify(self.M), "native")

    def test_extra_merge_requires_native(self):
        self.assertEqual(self.classify(self.EXTRA), "native")

    def test_already_contained_second_parent_requires_native(self):
        self.commits[self.M] = [self.O, self.ROOT]
        self.comparisons[self.ROOT, self.O] = self.ROOT
        self.assertEqual(self.classify(self.M), "native")

    def test_personal_feature_uses_ordinary_threshold(self):
        self.assertEqual(self.classify(self.SIDE), "native")
        self.files[0]["filename"] = "README.md"
        self.assertEqual(self.classify(self.SIDE), "below-threshold")

    def test_unrelated_head_repository_cannot_take_integration_route(self):
        self.pr["head"]["repo"]["full_name"] = "contributor/firstmate"
        self.assertEqual(self.classify(self.M), "native")

    def test_other_repositories_stay_native_without_fork_api_reads(self):
        self.assertEqual(self.classify(self.R2, repo="kunchenguid/firstmate",
                                       reader=lambda path: self.fail(path)), "native")

    def test_walk_is_bounded(self):
        parent = self.M
        for i in range(1, 22):
            head = f"{100 + i:040x}"
            self.commits[head] = [parent]
            self.comparisons[head, self.TIP] = self.U
            parent = head
            if i in (20, 21):
                with self.subTest(repairs=i):
                    expected = "canonical-integration" if i == 20 else "native"
                    self.assertEqual(self.classify(head), expected)

    def test_pr_movement_cannot_exempt_integration(self):
        for side in ("head", "base"):
            self.pr["base"]["sha"] = self.O

            def read(path):
                if path == f"{self.FORK_API}/git/commits/{self.M}":
                    self.pr[side]["sha"] = self.EXTRA
                return self.read_json(path)

            with self.subTest(side=side):
                self.assertEqual(self.classify(self.R2, reader=read), "refused")

    def test_api_failure_cannot_exempt_integration(self):
        def read(path):
            if path == f"{self.FORK_API}/git/commits/{self.R1}":
                raise FOCUSED.GitHubUnavailable("fixture failure")
            return self.read_json(path)

        self.assertEqual(self.classify(self.R2, reader=read), "refused")


if __name__ == "__main__":
    unittest.main()
