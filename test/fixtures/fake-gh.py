#!/usr/bin/env python3
"""A small stateful stand-in for `gh api`, for tests of the GitHub issue tracking scripts.

Unlike a canned mock it returns GitHub's real response shapes (REST issues have "user", not "author"),
runs the caller's --jq filter with jq, fails the way gh does (JSON on stdout, message on stderr), and
applies writes, so tests can check the resulting labels and body.

State is the JSON file $GH_STATE: {"<repo>": {"labels": [...], "refs": [...], "pulls": [...], "issues":
{"<n>": {"title", "user", "state", "body", "labels", "editor", "edited_at", "timeline", "comments"}}}}
Every call is appended to $GH_CALLS. If $GH_FAIL is set, calls containing that text fail with HTTP 502.
"""
import json
import os
import re
import subprocess
import sys
from datetime import datetime, timezone
from urllib.parse import parse_qs, unquote, urlsplit

args = sys.argv[1:]
with open(os.environ["GH_CALLS"], "a") as f:
    f.write(" ".join(args).replace("\n", " ") + "\n")
with open(os.environ["GH_STATE"]) as f:
    state = json.load(f)


def fail(status, message, **body):
    print(json.dumps({"message": message, **body, "status": str(status)}), end="")
    print(f"gh: {message} (HTTP {status})", file=sys.stderr)
    sys.exit(1)


if os.environ.get("GH_FAIL") and os.environ["GH_FAIL"] in " ".join(args):
    fail(502, "Bad Gateway")
if args[0] != "api":
    sys.exit(f"fake gh: only `gh api` is supported: {args}")

method, path, jq, fields = "GET", None, None, {}
it = iter(args[1:])
for arg in it:
    if arg in ("--method", "-X"):
        method = next(it)
    elif arg in ("-f", "-F"):
        key, value = next(it).split("=", 1)
        fields[key] = value
    elif arg == "--input":
        with open(next(it)) as f:
            fields = json.load(f)
    elif arg == "--jq":
        jq = next(it)
    elif arg in ("--paginate",):
        pass
    elif arg.startswith("-"):
        sys.exit(f"fake gh: unsupported flag {arg}")
    else:
        path = arg


def now():
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def rest_issue(number, issue):
    result = {"number": int(number), "title": issue["title"], "body": issue.get("body"),
              "state": issue.get("state", "open"), "user": {"login": issue.get("user", "wcjordan")},
              "labels": [{"name": name} for name in issue["labels"]]}
    if issue.get("is_pr"):
        result["pull_request"] = {}
    return result


def respond():
    if path == "graphql":
        issue = state[fields["repo"]]["issues"][fields["number"]]
        editor = issue.get("editor")
        return {"data": {"repository": {"issue": {"lastEditedAt": issue.get("edited_at"),
                                                  "editor": {"login": editor} if editor else None}}}}
    url = urlsplit(path)
    query = {k: v[0] for k, v in parse_qs(url.query).items()}
    _, name, rest = re.fullmatch(r"/?repos/(wcjordan)/([^/]+)/(.*)", url.path).groups()
    repo = state.setdefault(name, {})
    issues = repo.setdefault("issues", {})

    if rest == "labels":
        labels = repo.setdefault("labels", [])
        if method == "GET":
            return [{"name": label} for label in labels]
        if fields["name"] in labels:
            fail(422, "Validation Failed", errors=[{"resource": "Label", "code": "already_exists"}])
        labels.append(fields["name"])
        return {"name": fields["name"]}
    if rest == "issues":
        return [rest_issue(n, i) for n, i in issues.items()
                if query["labels"] in i["labels"] and query["state"] in ("all", i.get("state", "open"))]
    if rest == "pulls":
        return [{"state": p["state"], "merged_at": now() if p.get("merged") else None, "head": {"ref": p["head"]}}
                for p in repo.get("pulls", []) if p["base"] == query["base"]]
    if match := re.fullmatch(r"git/matching-refs/(.*)", rest):
        return [{"ref": f"refs/{r}"} for r in repo.get("refs", []) if r.startswith(match.group(1))]
    if rest == "commits":
        return [{"commit": {"message": m}} for m in repo.get("commits", [])]

    number, _, sub = re.fullmatch(r"issues/(\d+)(/(.*))?", rest).groups()
    sub = rest.partition(f"issues/{number}")[2].lstrip("/")
    issue = issues.get(number) or fail(404, "Not Found")
    timeline = issue.setdefault("timeline", [])
    if sub == "" and method == "GET":
        return rest_issue(number, issue)
    if sub == "" and method == "PATCH":
        issue.update(fields)
        if "body" in fields:
            issue.update(editor="jenkins-flipperkid", edited_at=now())
        return rest_issue(number, issue)
    if sub == "timeline":
        return timeline
    if sub == "labels" and method == "GET":
        return [{"name": label} for label in issue["labels"]]
    if sub == "labels":
        label = fields["labels[]"]
        if label not in issue["labels"]:
            issue["labels"].append(label)
            timeline.append({"event": "labeled", "created_at": now(), "label": {"name": label}})
        return []
    if sub.startswith("labels/") and method == "DELETE":
        label = unquote(sub.partition("/")[2])
        if label not in issue["labels"]:
            fail(404, "Label does not exist")
        issue["labels"].remove(label)
        return []
    if sub == "comments" and method == "POST":
        issue.setdefault("comments", []).append(fields["body"])
        return {}
    sys.exit(f"fake gh: unhandled: {method} {path}")


output = json.dumps(respond())
with open(os.environ["GH_STATE"], "w") as f:
    json.dump(state, f)
if jq:
    sys.exit(subprocess.run(["jq", "-r", "-c", jq], input=output, text=True).returncode)
print(output)
