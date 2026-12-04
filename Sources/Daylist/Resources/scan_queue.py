"""Durable search windows and acknowledged work for Gmail and Slack."""
import datetime as dt
import hashlib
from collections import defaultdict

from source_paging import AccountReader, PageError, account_options


PIECE_SIZE = 10000
OVERLAP = 350
VERSION = 1
INCOMING_SLACK = {"mentions", "direct"}
SLACK_REVIEW_VERSION = 1
INDEX_OVERLAP_SECONDS = 90


def new_window(start, end, served=0):
    return dict(start=start, end=end, served=served, cursor=None, exhausted=False, pending=[], reviewed=[])


def drained(position):
    return position["exhausted"] and not position["pending"]


class ResumeScan:
    def __init__(self, gateway, checkpoints, days, now, publish, compact_mail, message_window=None):
        self.gateway, self.days, self.now = gateway, days, now
        self.message_window = message_window
        self.recent_only = bool(message_window and message_window["recentOnly"])
        self.publish, self.compact_mail = publish, compact_mail
        self.state = {}
        self.lanes = []
        self.errors = defaultdict(list)
        self.recovery = defaultdict(set)
        self.advanced = set()
        self.paged = set()
        self.observed = set()
        self.setup_failed = set()
        self.tried = set()
        self.tasks = {}
        self.sequence = 0
        self.start = int((dt.datetime.fromtimestamp(now).replace(hour=0, minute=0, second=0, microsecond=0)
                          - dt.timedelta(days=days)).timestamp())
        for source in gateway.catalog:
            saved = checkpoints.get(source)
            if saved is not None and saved.get("version") != VERSION:
                self.issue(source, PageError("This saved position needs a newer version of Daylist.", recovery="blocked"))
                self.setup_failed.add(source)
                continue
            if saved is None or saved["days"] != days:
                saved = {"version": VERSION, "days": days, "streams": {}}
            self.state[source] = saved
            self.sequence = max([self.sequence] + [p["served"] for p in saved["streams"].values()])

    def issue(self, source, error):
        text = str(error)
        self.recovery[source].add(error.recovery if isinstance(error, PageError) else "stalled")
        if text not in self.errors[source]:
            self.errors[source].append(text)

    @staticmethod
    def archive(streams, key, pos):
        if drained(pos) or (pos["start"] >= pos["end"] and not pos["pending"]):
            return
        archive = key + "/backlog/" + str(pos["start"])
        if archive in streams:
            archive += "-" + str(pos["end"])
        streams[archive] = pos

    def open_message_window(self, streams, key):
        old = streams.get(key)
        if old and old["end"] >= self.now:
            return old  # Continuation of a previously persisted pass.
        since = min(self.now, self.message_window["since"])
        previous_end = old["end"] if old else self.start
        if old:
            self.archive(streams, key, old)
        if previous_end < since:
            # A full scan may still have an older frozen page. Preserve the gap
            # between that page's cutoff and when monitoring was enabled.
            self.archive(streams, key, new_window(previous_end, since))
        start = max(previous_end, since) if old else since
        overlap_hits = []
        if old and old["end"] == start:
            start = max(old["start"], start - INDEX_OVERLAP_SECONDS)
            overlap_hits = old.get("seenHits", [])
            if not old.get("recentWindow") and key.endswith("/mail"):
                overlap_hits = old["reviewed"] + [r["key"] for r in old["pending"]]
        pos = new_window(start, self.now, old["served"] if old else 0)
        pos["recentWindow"] = True
        if overlap_hits:
            pos["overlapHits"] = overlap_hits
        streams[key] = pos
        return pos

    def prepare(self):
        for source, state in self.state.items():
            profile = "gmail.get_profile" if source == "gmail" else "slack.slack_read_user_profile"
            tool = self.gateway.catalog[source].get(profile)
            try:
                if not tool:
                    raise PageError("The read-only account profile is unavailable. Check Connections.", recovery="blocked")
                accounts = account_options(tool["inputSchema"])
            except PageError as error:
                self.issue(source, error)
                self.setup_failed.add(source)
                continue
            for account in accounts:
                reader = AccountReader(self.gateway, source, account, self.compact_mail)
                try:
                    kinds = reader.identify()
                except PageError as error:
                    self.issue(source, error)
                    self.setup_failed.add(source)
                    continue
                for key, kind in kinds:
                    streams = state["streams"]
                    existing = key in streams
                    position = (self.open_message_window(streams, key) if self.message_window else
                                streams.setdefault(key, new_window(self.start, self.now)))
                    new_day = dt.date.fromtimestamp(position["end"]) < dt.date.fromtimestamp(self.now)
                    incoming = reader.source == "slack" and kind in INCOMING_SLACK
                    recheck = (incoming and existing and position.get("slackReviewVersion", 0) < SLACK_REVIEW_VERSION
                               and self.now >= position["end"])
                    # Preserve frozen cursors while making arrivals since the last cutoff searchable now.
                    if not self.message_window and (recheck or (position["end"] < self.now and not drained(position) and (incoming or new_day))):
                        started = position.get("cursor") or position["pending"] or position["reviewed"]
                        if started and not drained(position):
                            self.archive(streams, key, position)
                        if recheck or started:
                            start = position["end"] if started or drained(position) else position["start"]
                            if recheck:
                                # Repair recent reviews made by releases that could acknowledge an
                                # explicit assignment with an empty task list. Preserve older work.
                                start = min(start, max(self.start, self.now - 86400))
                            position = new_window(start, self.now, position["served"])
                            streams[key] = position
                        else:
                            position["end"] = self.now
                    if incoming and (not existing or self.now >= position["end"]):
                        position["slackReviewVersion"] = SLACK_REVIEW_VERSION
                    for old_key, old in streams.items():
                        if (old_key.startswith(key + "/backlog/") and not drained(old)
                                and (not self.recent_only or old.get("recentWindow"))):
                            self.lanes.append((reader, old_key, kind, old))
                    self.lanes.append((reader, key, kind, position))

    def reports(self):
        reports = []
        for source in self.gateway.catalog:
            windows = [pos for reader, _, _, pos in self.lanes if reader.source == source]
            queued = sum(len(p["pending"]) for p in windows)
            checked = sum(len(p["reviewed"]) for p in windows)
            more_pages = any(not p["exhausted"] for p in windows)
            newer = any(p["end"] < self.now for r, key, _, p in self.lanes
                        if r.source == source and "/backlog/" not in key)
            errors = self.errors[source]
            complete = bool(windows) and not (queued or more_pages or newer or source in self.setup_failed)
            unit = "messages" if source == "gmail" else "thread reviews"
            parts = [f"{checked} {unit} finished in the current searches."] if windows else []
            if complete:
                through = dt.datetime.fromtimestamp(self.now).astimezone()
                parts.append("Caught up through " + through.strftime("%b %d, %H:%M") + " for these searches.")
            else:
                if queued:
                    parts.append(f"{queued} queued.")
                if more_pages:
                    parts.append("More search pages remain.")
                if newer:
                    parts.append("Newer activity follows this window.")
                parts.extend(errors[:2])
            failed = not windows or (errors and source not in self.observed)
            report = {"source": source, "status": "ok" if complete else ("error" if failed else "partial"),
                      "canResume": not complete and bool(windows), "detail": " ".join(parts)}
            if self.message_window:
                fronts = [p for reader, key, _, p in self.lanes if reader.source == source and "/backlog/" not in key
                          and p["end"] == self.now and p.get("recentWindow")]
                if fronts and source not in self.setup_failed:
                    if any(p["reviewed"] or p["pending"] for p in fronts):
                        report["hasNewMessages"] = True
                    elif all(p["exhausted"] for p in fronts):
                        report["hasNewMessages"] = False
            if not complete:
                if "retry" in self.recovery[source]:
                    report["continuation"] = "retry"
                elif source in self.advanced or (not errors and source in self.paged):
                    report["continuation"] = "more"
                elif "blocked" in self.recovery[source]:
                    report["continuation"] = "blocked"
                else:
                    report["continuation"] = "stalled"
            reports.append(report)
        return reports

    def update(self, tasks=()):
        for task in tasks:
            self.tasks[task["id"]] = task
        for reader, lane, _, pos in self.lanes:
            if "/backlog/" in lane and drained(pos):
                self.state[reader.source]["streams"].pop(lane, None)
        # The host saves these exact tasks and positions in one atomic state file.
        self.publish({"tasks": list(tasks), "checkpoints": self.state, "sources": self.reports(),
                      "summary": "Saved scan progress."})

    def list_page(self, reader, kind, pos):
        before = pos.get("cursor")
        try:
            refs, next_token = reader.search(kind, pos)
            if next_token:
                fingerprint = hashlib.sha256(next_token.encode()).hexdigest()[:24]
                if before == next_token or fingerprint in pos.get("cursorTrail", []):
                    raise PageError("The provider repeated a search page. The remaining position is saved.")
        except PageError as error:
            if error.invalid_cursor and before:
                pos["cursor"] = None  # Replay the same window; pending and reviewed IDs survive.
                pos.pop("cursorTrail", None)
                self.update()
            raise
        known = set(pos["reviewed"]) | {item["key"] for item in pos["pending"]}
        overlap_hits = set(pos.get("overlapHits", []))
        hits = set(pos.get("seenHits", []))
        for ref in refs:
            hit = ref.pop("matchID", ref["key"])
            if pos.get("recentWindow"):
                hits.add(hit)
                if hit in overlap_hits:
                    continue
            if ref["key"] not in known:
                known.add(ref["key"])
                pos["pending"].append(ref)
                self.advanced.add(reader.source)
        if hits:
            pos["seenHits"] = sorted(hits)
        if next_token:
            pos.setdefault("cursorTrail", []).append(fingerprint)
            self.paged.add(reader.source)
        else:
            pos.pop("cursorTrail", None)
            self.advanced.add(reader.source)
        pos["cursor"] = next_token
        pos["exhausted"] = not next_token
        self.observed.add(reader.source)
        self.update()

    @staticmethod
    def rotate(pos, ref):
        pos["pending"].remove(ref)
        pos["pending"].append(ref)

    def collect(self, reader, lane, kind, pos, quota):
        if drained(pos):
            if "/backlog/" in lane or self.now <= pos["end"]:
                return [], False
            pos.pop("recentWindow", None)
            pos.pop("seenHits", None)
            pos.pop("overlapHits", None)
            pos.update(new_window(pos["end"], self.now, pos["served"]))
        def candidates():
            return sorted((r for r in pos["pending"] if (lane, r["key"]) not in self.tried),
                          key=lambda r: bool(r.get("retry")))
        made_progress = False
        if not pos["exhausted"] and not any(not ref.get("retry") for ref in candidates()):
            self.list_page(reader, kind, pos)
            made_progress = True
        selected = candidates()[:quota]
        # A deleted message can fail a whole Gmail batch. Retry failed IDs individually.
        groups = []
        if reader.source == "gmail":
            fresh = [ref for ref in selected if not ref.get("retry")]
            if fresh:
                groups.append(fresh)
            groups.extend([ref] for ref in selected if ref.get("retry"))
        else:
            groups = [[ref] for ref in selected]
        units = []
        for group in groups:
            needed = 2 if reader.source == "gmail" else 1
            if not group or self.gateway.remaining < needed:
                break
            made_progress = True
            try:
                docs = reader.documents(group, pos)
                if docs:
                    self.observed.add(reader.source)
            except PageError as error:
                self.issue(reader.source, error)
                docs = {}
                if error.invalid_cursor and reader.source == "slack":
                    for ref in group:
                        ref.pop("replyCursor", None)
                        ref.pop("replyCursorTrail", None)
                        ref.pop("digest", None)
                        ref.pop("offset", None)
            for ref in group:
                key = ref["key"]
                if key not in docs:
                    ref["retry"] = True
                    self.tried.add((lane, key))
                    self.rotate(pos, ref)
                    self.issue(reader.source, "An unread item is queued for retry.")
                    continue
                text, context, url, reply_cursor = docs[key]
                if reply_cursor and (reply_cursor == ref.get("replyCursor") or
                                     hashlib.sha256(reply_cursor.encode()).hexdigest()[:24] in ref.get("replyCursorTrail", [])):
                    self.issue(reader.source, "Slack repeated a page of replies. Its position is saved.")
                    ref.pop("digest", None)
                    ref.pop("offset", None)
                    ref["retry"] = True
                    self.tried.add((lane, key))
                    self.rotate(pos, ref)
                    continue
                digest = hashlib.sha256(text.encode()).hexdigest()
                offset = ref.get("offset", 0) if digest == ref.get("digest") else 0
                end = min(len(text), offset + PIECE_SIZE)
                excerpt = text[max(0, offset - OVERLAP):end]
                if offset:
                    context = "Opening lines for context:\n" + text[:800] + "\n" + context
                units.append({"lane": lane, "position": pos, "item": ref, "source": reader.source,
                              "identity": reader.identity, "text": excerpt, "context": context, "url": url,
                              "digest": digest, "end": end, "length": len(text), "replyCursor": reply_cursor})
        return units, made_progress

    def first_slack_reads(self, lanes):
        incoming = [entry for entry in lanes if entry[0].source == "slack" and entry[2] in INCOMING_SLACK]
        front = [entry for entry in incoming if "/backlog/" not in entry[1]
                 and (not drained(entry[3]) or entry[3]["end"] < self.now)]
        # Each fresh search can use one call to list and one to read its newest thread.
        # Leave room for existing work when several workspaces or sources are connected.
        remaining = self.gateway.remaining
        slots = max(min(2, remaining // 2), remaining // 4)
        first = front[:slots]
        # A previous refresh may have listed a mention on its very last call. Give the
        # newest such queue a read even when this refresh's search window is empty.
        waiting = [entry for entry in incoming if "/backlog/" in entry[1]
                   and any(not ref.get("retry") for ref in entry[3]["pending"])]
        if waiting and self.gateway.remaining > 2 * len(first):
            first.append(max(waiting, key=lambda entry: entry[3]["end"]))
        return first

    def run(self, review, rounds=3):
        self.prepare()
        self.update()  # Freeze the bounds even if the first query is interrupted.
        for turn in range(rounds):
            units, moved = [], False
            lanes = sorted(self.lanes, key=lambda entry: entry[3]["served"])
            first = self.first_slack_reads(lanes) if turn == 0 else []
            if turn == 0 and self.message_window:
                fronts = [e for e in lanes if "/backlog/" not in e[1] and e[3].get("recentWindow") and not drained(e[3])]
                first = fronts + [e for e in first if e not in fronts]
            priority = {entry[1] for entry in first}
            for reader, lane, kind, pos in first + [entry for entry in lanes if entry[1] not in priority]:
                if self.gateway.remaining <= 0 or len(units) >= 16:
                    break
                if drained(pos) and ("/backlog/" in lane or pos["end"] >= self.now):
                    continue
                self.sequence += 1
                pos["served"] = self.sequence
                try:
                    quota = 1 if lane in priority else (4 if reader.source == "gmail" else 2)
                    found, changed = self.collect(reader, lane, kind, pos, quota)
                    units.extend(found)
                    moved |= changed
                except PageError as error:
                    self.issue(reader.source, error)
            if units:
                accepted, tasks = review(units, list(self.tasks.values()))
                for index, unit in enumerate(units):
                    ref, pos = unit["item"], unit["position"]
                    if index in accepted:
                        self.advanced.add(unit["source"])
                    if index not in accepted:
                        ref["retry"] = True
                        self.tried.add((unit["lane"], ref["key"]))
                        self.rotate(pos, ref)
                        self.issue(unit["source"], "An unconfirmed review is queued for retry.")
                    elif unit["end"] < unit["length"]:
                        ref.pop("retry", None)
                        ref.update(offset=unit["end"], digest=unit["digest"])
                        self.rotate(pos, ref)
                    elif unit["replyCursor"]:
                        ref.pop("retry", None)
                        ref["replyCursor"] = unit["replyCursor"]
                        ref.setdefault("replyCursorTrail", []).append(hashlib.sha256(unit["replyCursor"].encode()).hexdigest()[:24])
                        ref.pop("offset", None)
                        ref.pop("digest", None)
                        self.rotate(pos, ref)
                    else:
                        pos["pending"].remove(ref)
                        pos["reviewed"].append(ref["key"])
                self.update(tasks)
            elif not moved:
                break
        self.update()
        return {"tasks": list(self.tasks.values()), "checkpoints": self.state, "sources": self.reports()}
