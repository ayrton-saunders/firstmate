#!/usr/bin/env python3
"""Classify personal-fork PRs using trusted GitHub metadata, not PR text.

Usage: python3 .github/verify-focused-upstream.py --workflow
"""

import json
import os
import re
import sys
import urllib.error
import urllib.parse
import urllib.request

CANONICAL = "kunchenguid/firstmate"
FORK = "ayrton-saunders/firstmate"
SHA = re.compile(r"[0-9a-f]{40}\Z")
MAX_REPAIR_COMMITS = 20


class Refusal(ValueError):
    pass


class GitHubUnavailable(Refusal):
    pass


class GitHubNotFound(GitHubUnavailable):
    pass


def require(condition, reason):
    if not condition:
        raise Refusal(reason)


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def github_json(path):
    """Fixed GitHub API origin, no redirects or credential-bearing diagnostics."""
    require(path.startswith("/repos/") and "?" not in path and "#" not in path,
            "invalid GitHub API path")
    headers = {"Accept": "application/vnd.github+json",
               "X-GitHub-Api-Version": "2022-11-28"}
    token = os.environ.get("GITHUB_TOKEN")
    if token:
        headers["Authorization"] = "Bearer " + token
    request = urllib.request.Request("https://api.github.com" + path, headers=headers)
    try:
        with urllib.request.build_opener(NoRedirect).open(request, timeout=30) as response:
            return json.load(response)
    except urllib.error.HTTPError as error:
        if error.code == 404:
            raise GitHubNotFound("GitHub API object not found") from error
        raise GitHubUnavailable("fresh GitHub API read unavailable") from error
    except OSError as error:
        raise GitHubUnavailable("fresh GitHub API read unavailable") from error
    except ValueError as error:
        raise Refusal("invalid GitHub API response") from error


def advertised_commit(read_json, repository, ref):
    encoded = urllib.parse.quote(ref, safe="")
    value = read_json(f"/repos/{repository}/git/ref/heads/{encoded}")
    require(isinstance(value, dict) and value.get("ref") == "refs/heads/" + ref,
            "wrong live advertised ref")
    obj = value.get("object")
    require(isinstance(obj, dict) and obj.get("type") == "commit" and
            isinstance(obj.get("sha"), str) and SHA.fullmatch(obj["sha"]),
            "missing live advertised commit")
    return obj["sha"]


def fork_pr_snapshot(read_json, number, expected_head):
    require(type(number) is int and number > 0 and
            isinstance(expected_head, str) and SHA.fullmatch(expected_head),
            "invalid PR event")
    pr = read_json(f"/repos/{FORK}/pulls/{number}")
    require(isinstance(pr, dict) and type(pr.get("number")) is int and
            pr["number"] == number, "wrong live PR request")
    base, head = pr.get("base"), pr.get("head")
    require(isinstance(base, dict) and base.get("ref") == "main" and
            isinstance(base.get("sha"), str) and SHA.fullmatch(base["sha"]) and
            isinstance(head, dict) and head.get("sha") == expected_head,
            "invalid PR base or head no longer matches event")
    return pr


def integration_route(number, expected_head, expected_base, read_json):
    """Accept a canonical fast-forward or one canonical merge plus linear repairs."""
    require(isinstance(expected_base, str) and SHA.fullmatch(expected_base),
            "invalid PR event base")

    def publication():
        pr = fork_pr_snapshot(read_json, number, expected_head)
        base, head = pr["base"].get("repo"), pr["head"].get("repo")
        require(pr.get("state") == "open" and isinstance(base, dict) and
                base.get("full_name") == FORK, "not an open PR into the fork")
        return (head.get("full_name") if isinstance(head, dict) else None,
                pr["base"]["sha"])

    def ancestor(older, newer, *, missing_is_negative=False):
        if older == newer:
            return True
        try:
            # Compare immutable objects within the base repository's fork network.
            comparison = read_json(f"/repos/{FORK}/compare/{older}...{newer}")
        except GitHubNotFound:
            if missing_is_negative:
                return False
            raise
        require(isinstance(comparison, dict), "invalid GitHub ancestry comparison")
        base = comparison.get("base_commit")
        merge_base = comparison.get("merge_base_commit")
        require(isinstance(base, dict) and base.get("sha") == older and
                isinstance(merge_base, dict) and isinstance(merge_base.get("sha"), str) and
                SHA.fullmatch(merge_base["sha"]), "invalid GitHub ancestry objects")
        status = ("ahead" if merge_base["sha"] == older else
                  "behind" if merge_base["sha"] == newer else "diverged")
        require(comparison.get("status") == status, "inconsistent GitHub ancestry comparison")
        return status == "ahead"

    def parents(sha):
        commit = read_json(f"/repos/{FORK}/git/commits/{sha}")
        require(isinstance(commit, dict) and commit.get("sha") == sha and
                isinstance(commit.get("parents"), list), "invalid GitHub commit")
        result = commit["parents"]
        require(all(isinstance(parent, dict) and isinstance(parent.get("sha"), str) and
                    SHA.fullmatch(parent["sha"]) for parent in result), "invalid GitHub commit parents")
        return [parent["sha"] for parent in result]

    head_repo, live_base = publication()
    if head_repo not in (FORK, CANONICAL) or expected_head in (expected_base, live_base):
        return None
    source = read_json(f"/repos/{CANONICAL}")
    require(isinstance(source, dict) and source.get("full_name") == CANONICAL and
            source.get("fork") is False, "wrong live canonical identity")
    default = source.get("default_branch")
    require(isinstance(default, str) and default and not any(c in default for c in "\r\n"),
            "missing live canonical default branch")
    tip = advertised_commit(read_json, CANONICAL, default)
    if ancestor(expected_head, tip, missing_is_negative=True):
        if not ancestor(expected_base, expected_head):
            return None
    elif head_repo == FORK:
        cursor = expected_head
        # The first merge encountered must be the integration; never skip a merge
        # to look for an eligible one further back. Bound the number of API reads.
        for _ in range(MAX_REPAIR_COMMITS + 1):
            if cursor == expected_base:
                return None
            ancestry = parents(cursor)
            if len(ancestry) != 1:
                break
            cursor = ancestry[0]
        else:
            return None
        if not (len(ancestry) == 2 and ancestry[0] == expected_base and
                ancestor(ancestry[1], tip, missing_is_negative=True) and
                not ancestor(ancestry[1], expected_base)):
            return None
    else:
        return None
    require(publication() == (head_repo, live_base), "PR moved during integration classification")
    return "canonical-integration"


def requires_no_mistakes(number, expected_head, read_json=github_json):
    """Classify the fork's PR diff, independently of claims or authorship."""
    def diff_snapshot():
        pr = fork_pr_snapshot(read_json, number, expected_head)
        count = pr.get("changed_files")
        require(type(count) is int and count >= 0, "invalid changed-file count")
        return count, pr["base"]["sha"]

    count, base = diff_snapshot()
    if count > 2:
        return True
    # A small diff fits on GitHub's first page. Require agreement with the
    # aggregate and recheck the publication around the unversioned files read.
    files = read_json(f"/repos/{FORK}/pulls/{number}/files")
    require(isinstance(files, list) and len(files) == count,
            "incomplete changed-file list")
    require(diff_snapshot() == (count, base),
            "PR diff moved during classification")
    seen = set()
    protected = ("bin/", ".agents/", ".github/")
    test_roots = ("tests/", ".claude/mods/firstmate-calm/tests/")
    lines = 0
    for file in files:
        require(isinstance(file, dict), "invalid changed-file entry")
        filename = file.get("filename")
        paths = [filename]
        if file.get("status") == "renamed" or "previous_filename" in file:
            paths.append(file.get("previous_filename"))
        require(all(isinstance(name, str) and name for name in paths) and
                filename not in seen, "invalid changed-file paths")
        seen.add(filename)
        if any(name.startswith(protected) for name in paths):
            return True
        if not all(name.startswith(test_roots) for name in paths):
            for key in ("additions", "deletions"):
                value = file.get(key)
                require(type(value) is int and value >= 0, "invalid changed-file line count")
                lines += value
    return lines > 60


def workflow_request(repository, number, expected_head, *, expected_base, read_json=github_json):
    if repository != FORK:
        return {"route": "native"}
    route = integration_route(number, expected_head, expected_base, read_json)
    if route is None:
        route = "native" if requires_no_mistakes(number, expected_head, read_json) else "below-threshold"
    return {"route": route}


def workflow_main(read_json=github_json):
    try:
        with open(os.environ["GITHUB_EVENT_PATH"], encoding="utf-8") as stream:
            event = json.load(stream)
        pr = event["pull_request"]
        number, head, base = pr["number"], pr["head"]["sha"], pr["base"]["sha"]
        require(type(number) is int and number > 0 and
                isinstance(head, str) and SHA.fullmatch(head) and
                isinstance(base, str) and SHA.fullmatch(base), "invalid PR event")
        result = workflow_request(os.environ["GITHUB_REPOSITORY"], number, head,
                                  read_json=read_json, expected_base=base)
        with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as stream:
            stream.write("route=" + result["route"] + "\n")
        print("PR compliance route: " + result["route"])
        return 0
    except (OSError, ValueError, KeyError, TypeError):
        print("PR compliance decision refused; native fallback prohibited.", file=sys.stderr)
        return 1


def main():
    if sys.argv[1:] == ["--workflow"]:
        return workflow_main()
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
