"""Resolve production approval notifications to the person who merged the deployed PR."""
import hashlib
import json
import os
import re
import shutil
import subprocess
from collections import defaultdict
from email.utils import parseaddr
from urllib.parse import parse_qs, unquote, urlsplit

from source_paging import PageError, linked_mailboxes, payload

RUN = re.compile(r"https://github\.com/([a-z0-9_-]+)/(?!\.{1,2}/)([a-z0-9_.-]+)/actions/runs/([1-9][0-9]*)(?=$|[\s/?#)>\].,])", re.I)
WAITING = re.compile(r"^([^:\r\n]{1,100}):[ \t]*([^:\r\n]{1,100}?) is waiting for your (?:review|approval)[.!]?[ \t]*$", re.I | re.M)


def run_urls(text):
    return {f"https://github.com/{owner.lower()}/{repo.lower()}/actions/runs/{number}" for owner, repo, number in RUN.findall(text)}


def run_ids(text):
    ids = {url.rsplit("/", 1)[1] for url in run_urls(text)}
    for group in re.findall(r"\bruns?\s*[#: ]*([1-9]\d*(?:(?:\s*,\s*|\s+and\s+)[1-9]\d*)*)", text, re.I):
        ids.update(re.findall(r"\d+", group))
    return ids


def production_notice(headers, body):
    if parseaddr(str(headers.get("from", "")))[1].lower() != "notifications@github.com":
        return None
    subject = re.fullmatch(r"Deployment review in ([\w-]+/[\w.-]+)", headers.get("subject", "").strip(), re.I)
    if not subject:
        return None
    for _, environment in WAITING.findall(body.replace("\r", "")):
        tokens = re.findall(r"[a-z0-9]+", environment.lower())
        if not any(t in ("prod", "production") and (i == 0 or tokens[i-1] not in ("pre", "non"))
                   for i, t in enumerate(tokens)):
            continue
        links = [u for u in run_urls(body) if u.split("/")[3:5] == subject[1].lower().split("/")]
        if len(links) == 1:
            return links[0], environment.strip()
    return None


def task_from_notice(unit, known):
    if unit["source"] != "gmail":
        return None
    header, split, body = unit["text"].partition("\n\n")
    headers = dict((k.strip().lower(), v.strip()) for k, _, v in (line.partition(":") for line in header.splitlines()))
    notice = production_notice(headers, body) if split else None
    if not notice:
        return None
    run, env = notice
    number = run.rsplit("/", 1)[1]
    # An email thread can contain reviews of several different workflow runs.
    # Preserve an older item's decisions only when it refers to this exact run.
    def same_run(task):
        saved = (task.get("productionReview") or {}).get("runURL") or task.get("deploymentRunURL")
        if saved:
            return saved == run
        evidence = task.get("evidence", "")
        if task.get("productionReview") is None and not (WAITING.search(evidence) and re.search(r"\bprod(?:uction)?\b", evidence, re.I)):
            return False
        return run_ids(task.get("detail", "") + " " + task.get("title", "")) == {number}
    old = next((t for t in known if same_run(t)), None)
    task_id = hashlib.sha256(("gmail\n" + unit["url"] + "\n" + run).encode()).hexdigest()[:24]
    evidence = next(m[0].strip() for m in WAITING.finditer(body.replace("\r", "")) if m[2].strip() == env)
    return {"id": old["id"] if old else task_id, "title": "Review the production deployment for " + run.split("/")[4],
            "detail": f"Review the {env} environment in GitHub Actions run {number}.", "source": "gmail",
            "sourceURL": unit["url"], "deploymentRunURL": run, "evidence": evidence, "due": None, "priority": "normal"}


def gh_read(path):
    executable = shutil.which("gh")
    if not executable:
        raise ValueError("GitHub CLI unavailable")
    try:
        result = subprocess.run([executable, "api", "--hostname", "github.com", "--method", "GET", path],
                                capture_output=True, check=True, timeout=18,
                                env={**os.environ, "GH_PROMPT_DISABLED": "1", "GIT_TERMINAL_PROMPT": "0"})
        return json.loads(result.stdout)
    except (OSError, subprocess.SubprocessError) as error:
        raise ValueError("GitHub CLI read unavailable") from error


def github_reader(gateway):
    viewer = payload(gateway.fetch("github", "github.get_user_login", {})).get("id")
    if type(viewer) is not int or viewer <= 0:
        raise ValueError("GitHub could not identify the connected account")
    try:
        local = gh_read("user").get("id") == viewer
    except (ValueError, AttributeError):
        local = False

    def read(path):
        if local:
            try:
                return gh_read(path)
            except ValueError:
                pass
        fetched = payload(gateway.fetch("github", "github.fetch", {"url": "https://api.github.com/" + path}))
        return json.loads(fetched["content"])
    return viewer, read


def ownership(run_url, viewer, read):
    match = RUN.fullmatch(run_url)
    if not match:
        return "unverified"
    owner, repo, number = match.groups()
    repo_name = (owner + "/" + repo).lower()
    base = "repos/" + repo_name
    run = read(base + "/actions/runs/" + number)
    sha = run.get("head_sha", "")
    if (str(run.get("id")) != number or (run.get("repository") or {}).get("full_name", "").lower() != repo_name
            or not isinstance(sha, str) or not re.fullmatch(r"[0-9a-f]{40}", sha)):
        return "unverified"
    associated = read(base + "/commits/" + sha + "/pulls?per_page=100")
    if not isinstance(associated, list) or len(associated) >= 100:
        return "unverified"
    numbers = {p["number"] for p in associated + (run.get("pull_requests") or [])
               if isinstance(p, dict) and type(p.get("number")) is int and p["number"] > 0
               and p.get("merge_commit_sha") in (None, sha)}
    if not numbers:
        # A push run sometimes omits its PR association. The commit subject can identify a
        # PR to look up. The same repository, SHA and merged_by checks still apply below.
        subject = str((run.get("head_commit") or {}).get("message") or "").partition("\n")[0]
        hint = re.match(r"Merge pull request #([1-9]\d*)\b", subject) or re.search(r"\(#([1-9]\d*)\)\s*$", subject)
        if hint:
            numbers.add(int(hint[1]))
    if len(numbers) > 6:
        return "unverified"
    mergers = set()
    for pr_number in numbers:
        pr = read(base + "/pulls/" + str(pr_number))
        if (pr.get("number") != pr_number or (pr.get("base", {}).get("repo") or {}).get("full_name", "").lower() != repo_name
                or pr.get("merged") is not True or not pr.get("merged_at") or pr.get("merge_commit_sha") != sha):
            continue
        merger = (pr.get("merged_by") or {}).get("id")
        if type(merger) is not int or merger <= 0:
            return "unverified"
        mergers.add(merger)
    if len(mergers) != 1:
        return "unverified"
    return "mine" if viewer in mergers else "other"


def gmail_location(url):
    parts = urlsplit(url)
    thread = parts.fragment.rsplit("/", 1)[-1]
    if parts.scheme != "https" or parts.netloc != "mail.google.com" or not re.fullmatch(r"[a-zA-Z0-9_-]{1,150}", thread):
        return None
    path = re.search(r"/u/([^/]+)", unquote(parts.path))
    address = (parse_qs(parts.query).get("authuser") or [path[1] if path else ""])[0].lower()
    return (address, thread) if "@" in address else None


def legacy_mail_runs(gateway, candidates, compact_mail):
    tool = gateway.catalog.get("gmail", {}).get("gmail.batch_read_email_threads")
    if not tool:
        return {}
    profiles = linked_mailboxes(tool["inputSchema"])
    by_mailbox = defaultdict(list)
    for candidate in candidates:
        location = gmail_location(candidate["sourceURL"]) if candidate["source"] == "gmail" else None
        if location:
            by_mailbox[location[0]].append((location[1], candidate))
    found = {}
    for email, items in by_mailbox.items():
        options = next(({"link_id": link} for link, a in profiles.items() if a["email"] == email), None)
        if options is None and "link_id" not in tool["inputSchema"].get("properties", {}):
            profile = payload(gateway.fetch("gmail", "gmail.get_profile", {}))
            if (profile.get("email") or profile.get("emailAddress") or "").lower() == email:
                options = {}
        if options is None:
            continue
        threads = list(dict.fromkeys(t for t, _ in items))
        data = payload(gateway.fetch("gmail", tool["name"], {**options, "thread_ids": threads, "max_messages": 20}))
        for thread in data.get("responses", []):
            messages = thread.get("messages") or []
            links = set()
            for message in messages:
                mail = compact_mail(message, limit=None)
                notice = production_notice(mail.get("headers", {}), mail.get("text", ""))
                if notice:
                    links.add(notice[0])
            for tid, candidate in items:
                if tid != thread.get("id"):
                    continue
                hints = run_ids(candidate["detail"] + " " + candidate["title"])
                matches = {url for url in links if url.rsplit("/", 1)[1] in hints} if hints else links
                if len(matches) == 1 and len(hints) <= 1 and (hints or len(messages) < 20):
                    found[candidate["key"]] = next(iter(matches))
    return found


def verify_candidates(gateway, candidates, compact_mail):
    viewer, read = github_reader(gateway)
    missing = [c for c in candidates if not c.get("runURL")]
    try:
        recovered = legacy_mail_runs(gateway, missing, compact_mail) if missing else {}
    except (PageError, ValueError, KeyError, RuntimeError):
        recovered = {}
    cache, decisions = {}, []
    for candidate in candidates:
        run = candidate.get("runURL") or recovered.get(candidate["key"])
        verdict = "unverified"
        if run and RUN.fullmatch(run):
            if run not in cache:
                try:
                    cache[run] = ownership(run, viewer, read)
                except (PageError, ValueError, KeyError, TypeError, AttributeError, RuntimeError):
                    cache[run] = "unverified"
            verdict = cache[run]
        decisions.append({"key": candidate["key"], "runURL": run, "ownership": verdict})
    return {"decisions": decisions}
