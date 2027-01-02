#!/usr/bin/env python3
"""A small stateful stand-in for `gh`, for tests of the GitHub issue tracking scripts.

Unlike a canned mock it returns GitHub's real response shapes (REST issues have "user", not "author"),
runs the caller's --jq filter with jq, fails the way gh does (JSON on stdout, message on stderr), and
applies writes, so tests can check the resulting labels and body.

State is the JSON file $GH_STATE: {"<repo>": {"labels": [...], "refs": [...], "pulls": [...], "issues":
{"<n>": {"title", "user", "state", "body", "labels", "editor", "edited_at", "timeline", "comments"}},
"contents": {"<path>": "<text>"}, "protected_refs": [...]}}
Deleting a ref listed in "protected_refs" (e.g. "heads/feature/x") fails with a 422 ruleset violation.
Every call is appended to $GH_CALLS. If $GH_FAIL is set, calls containing that text fail with HTTP 502.

Non-api commands supported: issue list, pr list, pr create, pr ready.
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


def now():
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def rest_issue(number, issue):
    result = {"number": int(number), "title": issue["title"], "body": issue.get("body"),
              "state": issue.get("state", "open"), "user": {"login": issue.get("user", "wcjordan")},
              "labels": [{"name": name} for name in issue["labels"]]}
    if issue.get("is_pr"):
        result["pull_request"] = {}
    if issue.get("closed_at"):
        result["closed_at"] = issue["closed_at"]
    if issue.get("state_reason"):
        result["state_reason"] = issue["state_reason"]
    if issue.get("html_url"):
        result["html_url"] = issue["html_url"]
    return result


def cli_issue(number, issue):
    """Shape returned by `gh issue list --json`."""
    user = issue.get("user", "wcjordan")
    if user.endswith("[bot]"):
        author = {"login": f"app/{user[:-len('[bot]')]}", "is_bot": True}
    else:
        author = {"login": user, "is_bot": False}
    return {"number": int(number), "title": issue["title"],
            "author": author,
            "labels": [{"name": name} for name in issue["labels"]],
            "url": f"https://github.com/wcjordan/<repo>/issues/{number}",
            "state": issue.get("state", "OPEN").upper()}


def cli_pr(pull):
    """Shape returned by `gh pr list --json`."""
    raw_state = pull.get("state", "OPEN")
    if raw_state.upper() == "OPEN":
        cli_state = "OPEN"
    elif pull.get("merged") or raw_state.upper() == "MERGED":
        cli_state = "MERGED"
    else:
        cli_state = "CLOSED"
    return {"number": pull.get("number", 0),
            "url": pull.get("url", f"https://github.com/wcjordan/repo/pull/{pull.get('number', 0)}"),
            "state": cli_state,
            "isDraft": pull.get("isDraft", False),
            "title": pull.get("title", ""),
            "headRefName": pull.get("head", ""),
            "baseRefName": pull.get("base", "")}


def save_state():
    with open(os.environ["GH_STATE"], "w") as f:
        json.dump(state, f)


def handle_non_api():
    """Handle non-`gh api` subcommands like `gh issue list`, `gh pr list`, etc."""
    subcmd = args[0]
    action = args[1] if len(args) > 1 else ""

    # Parse flags
    opts = {}
    it = iter(args[2:])
    pos = []
    for arg in it:
        if arg.startswith("--"):
            key = arg[2:]
            if key in ("repo", "base", "head", "state", "limit", "json", "body-file",
                       "title", "draft", "assignee", "label"):
                opts[key] = next(it)
            elif key in ("paginate",):
                pass
            else:
                # single-value flags we don't know: skip next
                try:
                    next(it)
                except StopIteration:
                    pass
        elif not arg.startswith("-"):
            pos.append(arg)

    repo_path = opts.get("repo", "")
    repo_name = repo_path.split("/")[-1] if "/" in repo_path else repo_path
    repo = state.setdefault(repo_name, {})

    if subcmd == "issue" and action == "list":
        issues = repo.get("issues", {})
        filter_state = opts.get("state", "open")
        result = []
        for n, i in issues.items():
            istate = i.get("state", "open")
            if filter_state not in ("all", istate):
                continue
            entry = cli_issue(n, i)
            # Fix url to use real repo name
            entry["url"] = f"https://github.com/wcjordan/{repo_name}/issues/{n}"
            result.append(entry)
        save_state()
        print(json.dumps(result))
        return

    if subcmd == "pr" and action == "list":
        pulls = repo.get("pulls", [])
        filter_state = opts.get("state", "open")
        filter_base = opts.get("base")
        filter_head = opts.get("head")
        result = []
        for p in pulls:
            pstate = p.get("state", "open")
            merged = p.get("merged", False)
            if merged:
                pstate_match = "merged"
            else:
                pstate_match = pstate
            if filter_state != "all" and pstate_match != filter_state.lower():
                continue
            if filter_base and p.get("base") != filter_base:
                continue
            if filter_head and p.get("head") != filter_head:
                continue
            result.append(cli_pr(p))
        save_state()
        print(json.dumps(result))
        return

    if subcmd == "pr" and action == "create":
        head = opts.get("head", "")
        base = opts.get("base", "")
        title = opts.get("title", "")
        body = ""
        body_file = opts.get("body-file")
        if body_file:
            with open(body_file) as f:
                body = f.read()
        pulls = repo.setdefault("pulls", [])
        num = max((p.get("number", 0) for p in pulls), default=0) + 1
        url = f"https://github.com/wcjordan/{repo_name}/pull/{num}"
        pulls.append({"number": num, "url": url, "state": "OPEN", "isDraft": False,
                      "head": head, "base": base, "title": title, "body": body})
        save_state()
        print(url)
        return

    if subcmd == "pr" and action == "ready":
        # `gh pr ready <number> --repo ...`
        number = int(pos[0]) if pos else None
        if number is None:
            sys.exit("fake gh: pr ready requires a PR number")
        for p in repo.get("pulls", []):
            if p.get("number") == number:
                p["isDraft"] = False
                break
        save_state()
        return

    if subcmd == "repo" and action == "clone":
        # `gh repo clone <owner/repo> [<dir>]`
        source = pos[0] if pos else ""
        dest = pos[1] if len(pos) > 1 else source.split("/")[-1]
        remote = os.environ.get("GH_CLONE_REMOTE", "")
        if not remote:
            sys.exit(f"fake gh: GH_CLONE_REMOTE not set for repo clone of {source}")
        result = subprocess.run(["git", "clone", remote, dest], capture_output=True)
        if result.returncode != 0:
            sys.exit(result.returncode)
        return

    if subcmd == "auth" and action == "setup-git":
        return

    sys.exit(f"fake gh: unsupported non-api command: {args}")


if args[0] != "api":
    handle_non_api()
    sys.exit(0)

method, path, jq, fields, headers = "GET", None, None, {}, {}
it = iter(args[1:])
for arg in it:
    if arg in ("--method", "-X"):
        method = next(it)
    elif arg in ("-f",):
        key, value = next(it).split("=", 1)
        if key in fields:
            existing = fields[key]
            fields[key] = (existing if isinstance(existing, list) else [existing]) + [value]
        else:
            fields[key] = value
    elif arg in ("-F",):
        key, value = next(it).split("=", 1)
        if value.startswith("@"):
            with open(value[1:]) as fh:
                value = fh.read()
        if key in fields:
            existing = fields[key]
            fields[key] = (existing if isinstance(existing, list) else [existing]) + [value]
        else:
            fields[key] = value
    elif arg == "--input":
        with open(next(it)) as f:
            fields = json.load(f)
    elif arg == "--jq":
        jq = next(it)
    elif arg in ("-H", "--header"):
        header_line = next(it)
        if ":" in header_line:
            k, v = header_line.split(":", 1)
            headers[k.strip().lower()] = v.strip()
    elif arg in ("--paginate",):
        pass
    elif arg.startswith("-"):
        sys.exit(f"fake gh: unsupported flag {arg}")
    else:
        path = arg


def respond():
    if path == "graphql":
        issue = state[fields["repo"]]["issues"][fields["number"]]
        editor = issue.get("editor")
        return {"data": {"repository": {"issue": {"lastEditedAt": issue.get("edited_at"),
                                                  "editor": {"login": editor} if editor else None}}}}
    url = urlsplit(path)
    query = {k: v[0] for k, v in parse_qs(url.query).items()}
    m = re.fullmatch(r"/?repos/(wcjordan)/([^/]+)(?:/(.*))?", url.path)
    if not m:
        sys.exit(f"fake gh: unrecognized path: {path}")
    _, name, rest = m.group(1), m.group(2), (m.group(3) or "")
    repo = state.setdefault(name, {})
    issues = repo.setdefault("issues", {})

    # Repo metadata (visibility)
    if rest == "" and method == "GET":
        return {"name": name, "private": repo.get("private", False),
                "full_name": f"wcjordan/{name}"}

    if rest == "labels":
        labels = repo.setdefault("labels", [])
        if method == "GET":
            return [{"name": label} for label in labels]
        if fields["name"] in labels:
            fail(422, "Validation Failed", errors=[{"resource": "Label", "code": "already_exists"}])
        labels.append(fields["name"])
        return {"name": fields["name"]}
    if rest == "issues" and method == "GET":
        filter_labels = set(query.get("labels", "").split(",")) if query.get("labels") else set()
        filter_state = query.get("state", "open")
        result = []
        for n, i in issues.items():
            istate = i.get("state", "open")
            if filter_state not in ("all", istate):
                continue
            ilabels = set(i.get("labels", []))
            if filter_labels and not filter_labels.issubset(ilabels):
                continue
            r = rest_issue(n, i)
            r["url"] = f"https://github.com/wcjordan/{name}/issues/{n}"
            if not r.get("html_url"):
                r["html_url"] = r["url"]
            result.append(r)
        return result
    if rest == "issues" and method == "POST":
        new_num = str(max((int(k) for k in issues), default=0) + 1)
        label_val = fields.get("labels", fields.get("labels[]", []))
        if isinstance(label_val, str):
            label_val = [label_val]
        drop = os.environ.get("GH_DROP_LABEL", "")
        label_val = [l for l in label_val if l != drop]
        new_issue = {
            "title": fields.get("title", ""),
            "body": fields.get("body", ""),
            "user": "jenkins-flipperkid[bot]",
            "state": "open",
            "labels": label_val,
            "comments": [],
        }
        if fields.get("assignees"):
            new_issue["assignees"] = fields["assignees"]
        issues[new_num] = new_issue
        r = rest_issue(new_num, new_issue)
        r["html_url"] = f"https://github.com/wcjordan/{name}/issues/{new_num}"
        return r
    if rest == "pulls":
        return [{"state": p["state"], "merged_at": now() if p.get("merged") else None, "head": {"ref": p["head"]}}
                for p in repo.get("pulls", []) if p["base"] == query["base"]]
    if match := re.fullmatch(r"git/matching-refs/(.*)", rest):
        return [{"ref": f"refs/{r}"} for r in repo.get("refs", []) if r.startswith(match.group(1))]
    if match := re.fullmatch(r"git/ref/(.*)", rest):
        ref_name = match.group(1)  # e.g. "heads/feature/foo-bar-1"
        if ref_name in repo.get("refs", []):
            return {"ref": f"refs/{ref_name}", "object": {"sha": f"sha-{ref_name[-8:]}"}}
        fail(404, "Not Found")
    if rest == "git/refs" and method == "POST":
        ref = fields.get("ref", "")  # "refs/heads/..."
        sha = fields.get("sha", "")
        if not ref.startswith("refs/"):
            fail(422, "Invalid ref name")
        ref_name = ref[len("refs/"):]
        refs = repo.setdefault("refs", [])
        if ref_name in refs:
            fail(422, "Reference already exists")
        refs.append(ref_name)
        return {"ref": ref, "object": {"sha": sha}}
    if match := re.fullmatch(r"git/refs/(.*)", rest):
        if method == "DELETE":
            ref_name = match.group(1)  # e.g. "heads/feature/foo-bar-1"
            refs = repo.get("refs", [])
            if ref_name not in refs:
                fail(422, "Reference does not exist")
            if ref_name in repo.get("protected_refs", []):
                fail(422, "Repository rule violations found\n\nCannot delete this ref")
            refs.remove(ref_name)
            return None
    if rest == "commits":
        return [{"commit": {"message": m}} for m in repo.get("commits", [])]

    if match := re.fullmatch(r"pulls/(\d+)", rest):
        number = match.group(1)
        pull = next((p for p in repo.get("pulls", []) if str(p.get("number", "")) == number), None)
        if pull is None:
            fail(404, "Not Found")
        if method == "PATCH":
            for k in ("title", "body", "draft"):
                if k in fields:
                    pull[k] = fields[k]
            if "draft" in fields:
                pull["isDraft"] = fields["draft"]
            return {"number": int(number), "url": pull.get("url", "")}
        fail(422, f"unhandled method {method} on pulls/{number}")

    if rest.startswith("contents/"):
        content_path = rest[len("contents/"):]
        ref = query.get("ref", "HEAD")
        contents = repo.get("contents", {})
        content = contents.get(f"{content_path}@{ref}") or contents.get(content_path)
        if content is None:
            fail(404, "Not Found")
        accept = headers.get("accept", "")
        if "raw" in accept:
            print(content, end="")
            return None
        import base64
        encoded = base64.b64encode(content.encode()).decode()
        return {"content": encoded, "encoding": "base64", "path": content_path}

    # PATCH /repos/{owner}/{repo}/issues/comments/{id} — must come before issues/{number}
    if match := re.fullmatch(r"issues/comments/(\d+)", rest):
        comment_id = int(match.group(1))
        for iss in issues.values():
            for c in iss.get("comments", []):
                if isinstance(c, dict) and c.get("id") == comment_id:
                    c["body"] = fields["body"]
                    return c
        fail(404, "comment not found")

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
        if fields.get("state") == "closed":
            issue["closed_at"] = now()
            if "state_reason" in fields:
                issue["state_reason"] = fields["state_reason"]
        return rest_issue(number, issue)
    if sub == "timeline":
        return timeline
    if sub == "labels" and method == "GET":
        return [{"name": label} for label in issue["labels"]]
    if sub == "labels":
        label_val = fields["labels[]"]
        labels_to_add = label_val if isinstance(label_val, list) else [label_val]
        for label in labels_to_add:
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
    if sub == "comments" and method == "GET":
        raw = issue.get("comments", [])
        result = []
        for idx, c in enumerate(raw):
            if isinstance(c, dict):
                result.append(c)
            else:
                result.append({"id": idx + 1, "body": c})
        return result
    if sub == "comments" and method == "POST":
        comments = issue.setdefault("comments", [])
        new_id = max((c["id"] if isinstance(c, dict) else i + 1
                      for i, c in enumerate(comments)), default=0) + 1
        commenter = os.environ.get("GH_COMMENTER", "jenkins-flipperkid[bot]")
        comment = {"id": new_id, "body": fields["body"],
                   "user": {"login": commenter}, "created_at": now()}
        comments.append(comment)
        return comment

    sys.exit(f"fake gh: unhandled: {method} {path}")


output = respond()
with open(os.environ["GH_STATE"], "w") as f:
    json.dump(state, f)
if output is None:
    sys.exit(0)
output = json.dumps(output)
if jq:
    sys.exit(subprocess.run(["jq", "-r", "-c", jq], input=output, text=True).returncode)
print(output)
