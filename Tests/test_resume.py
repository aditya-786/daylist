import datetime as dt
import json
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parents[1] / "Sources/Daylist/Resources"))
import daylist_bridge as bridge
from scan_queue import PIECE_SIZE, ResumeScan, new_window
from source_paging import PageError, slack_search_page


NOW = 1794960000
ACTION = "Please send the signed estimate."
LINK = "https://example.slack.com/archives/C123/p1794800000123456"


def snapshot(value):
    return json.loads(json.dumps(value))


def message(key, text):
    return {"id": key, "thread_id": "t-" + key, "payload": {"mime_type": "text/plain",
            "headers": [{"name": "From", "value": "Sender"}], "body": {"content": text}}}


def search_page(links, token=None):
    pagination = ("For the next page of results use cursor " + chr(96) + token + chr(96)
                  if token else "End of results - No more pages available.")
    if not links:
        return {"results": "# Search Results for: \n\nNo results found.\n", "pagination_info": pagination}
    blocks = [f"### Result {i} of {len(links)}\nPermalink: [link]({link})\nText:\nExample"
              for i, link in enumerate(links, 1)]
    return {"results": f"# Search Results for: \n\n## Messages ({len(links)} results)\n" + "\n".join(blocks),
            "pagination_info": pagination}


class Connector:
    """Fixtures use the same envelopes, account selectors and opaque tokens as the connectors."""
    def __init__(self, source="gmail", accounts=("personal",)):
        self.source = source
        self.calls = []
        self.pages = {}
        self.bodies = {}
        self.replies = {}
        self.limit = 32
        self.start = 0
        self.accounts(accounts)

    def accounts(self, names):
        profile = "gmail.get_profile" if self.source == "gmail" else "slack.slack_read_user_profile"
        selectors = {"link_id": {"description": json.dumps([{"link_id": n} for n in names])}}
        self.catalog = {self.source: {profile: {"inputSchema": {"properties": selectors}}}}

    @property
    def remaining(self):
        return self.limit - (len(self.calls) - self.start)

    def fetch(self, source, name, args):
        assert source == self.source and self.remaining > 0
        self.calls.append((name, snapshot(args)))
        account = args["link_id"]
        if name == "gmail.get_profile":
            data = {"id": account, "email": account + "@example.org"}
        elif name == "slack.slack_read_user_profile":
            data = {"result": "User ID: U123\nReal Name: Example"}
        elif name == "gmail.search_email_ids":
            ids, token = self.pages[(account, args.get("next_page_token"))]
            data = {"message_ids": ids, "next_page_token": token}
        elif name == "gmail.batch_read_email":
            data = {"responses": [message(k, self.bodies[k]) for k in args["message_ids"] if k in self.bodies]}
        elif name == "gmail.batch_read_email_threads":
            data = {"responses": [{"id": t, "messages": [message(t[2:], self.bodies[t[2:]])]}
                                  for t in args["thread_ids"]]}
        elif name == "slack.slack_search_public_and_private":
            kind = "direct" if "channel_types" in args else "mentions" if "keywords" in args else "sent"
            bounds = (kind, int(args["after"]), int(args["before"]), args.get("cursor"))
            data = self.pages.get(bounds, self.pages.get((kind, args.get("cursor")), search_page([])))
        elif name == "slack.slack_read_thread":
            data = self.replies[(args["message_ts"], args.get("cursor"))]
        else:
            raise AssertionError(name)
        if isinstance(data, str):
            return {"isError": True, "content": [{"text": data}]}
        if source == "slack":
            return {"content": [{"type": "text", "text": json.dumps(data)}]}
        return {"structuredContent": data}


def inference(prompt, schema):
    records = json.loads(prompt.split("Input records:\n")[1])
    task = {"id": "", "actionKey": "send-estimate", "title": "Send the signed estimate",
            "detail": "", "evidence": ACTION, "priority": "normal", "due": None}
    return {"reviews": [{"ref": r["ref"], "reviewed": True, "tasks": [task] if ACTION in r["text"] else []}
                        for r in records]}


def review(units, previous):
    return bridge.review_batch(units, previous, dt.datetime.fromtimestamp(NOW), inference)


class ResumeTests(unittest.TestCase):
    def run_scan(self, connector, stored=None, now=NOW, days=7, rounds=1, reviewer=review, publish=None):
        connector.start = len(connector.calls)
        scanner = ResumeScan(connector, snapshot(stored or {}), days, now, publish or (lambda _: None), bridge.compact_mail)
        return scanner.run(reviewer, rounds=rounds)

    def positions(self, result, source="gmail"):
        return list(result["checkpoints"][source]["streams"].values())

    def test_tasks_carry_their_own_verified_mailbox_across_accounts(self):
        connector = Connector(accounts=("personal", "work"))
        for account in ("personal", "work"):
            connector.pages[account, None] = ([account], None)
            connector.bodies[account] = ACTION
        tasks = self.run_scan(connector, rounds=3)["tasks"]
        self.assertEqual({t["accountEmail"] for t in tasks}, {"personal@example.org", "work@example.org"})
        for task in tasks:
            self.assertIn(task["accountEmail"].replace("@", "%40"), task["sourceURL"])

    def test_continuations_cross_the_read_limit_and_publish_before_catching_up(self):
        g = Connector()
        pages = 15
        for i in range(pages):
            key = "mail-" + str(i)
            g.pages["personal", str(i) if i else None] = ([key], str(i + 1) if i + 1 < pages else None)
            g.bodies[key] = ACTION if i in (0, pages - 1) else "FYI"
        reports, tasks, commits = [], [], []
        positions = {}
        for _ in range(pages):
            result = self.run_scan(g, positions, rounds=3, publish=lambda b: commits.append(snapshot(b)))
            report = result["sources"][0]
            reports.append(report)
            tasks.extend(result["tasks"])
            positions = result["checkpoints"]
            if report["status"] == "ok":
                break
            self.assertEqual(report["continuation"], "more")
        self.assertEqual(reports[-1]["status"], "ok")
        self.assertGreater(len(reports), 3)
        self.assertGreater(len(g.calls), 32)
        self.assertEqual(len({t["id"] for t in tasks}), 2)
        self.assertEqual(next(b for b in commits if b["tasks"])["sources"][0]["status"], "partial")
        self.assertEqual({a["query"] for n, a in g.calls if n == "gmail.search_email_ids"},
                         {"after:%d before:%d -in:spam -in:trash -in:drafts" % (self.positions(result)[0]["start"] - 1, NOW)})

    def test_cyclic_pages_back_off_without_losing_the_cursor(self):
        g = Connector()
        for current, following in ((None, "A"), ("A", "B"), ("B", "A")):
            g.pages["personal", current] = ([], following)
        first = self.run_scan(g, rounds=3)
        self.assertEqual(self.positions(first)[0]["cursor"], "B")
        self.assertEqual(first["sources"][0]["continuation"], "stalled")
        second = self.run_scan(g, first["checkpoints"], rounds=3)
        self.assertEqual(second["sources"][0]["continuation"], "stalled")
        g.pages["personal", "B"] = (["fixed"], None)
        g.bodies["fixed"] = ACTION
        final = self.run_scan(g, second["checkpoints"])
        self.assertEqual(final["sources"][0]["status"], "ok")
        self.assertEqual(len(final["tasks"]), 1)

    def test_rate_limit_retries_and_revoked_access_asks_for_reconnection(self):
        s = Connector("slack")
        s.pages["direct", None] = "429 too many requests"
        result = self.run_scan(s)
        self.assertEqual(result["sources"][0]["continuation"], "retry")
        self.assertFalse(all(p["exhausted"] for p in self.positions(result, "slack")))
        s.pages["direct", None] = "invalid_auth"
        result = self.run_scan(s, result["checkpoints"])
        self.assertEqual(result["sources"][0]["continuation"], "blocked")
        s.pages["direct", None] = search_page([])
        result = self.run_scan(s, result["checkpoints"])
        self.assertEqual(result["sources"][0]["status"], "ok")

    def test_second_page_for_each_account_and_contiguous_catchup(self):
        g = Connector(accounts=("personal", "work"))
        for account in ("personal", "work"):
            g.pages[account, None] = ([account + "1"], account + "-next")
            g.pages[account, account + "-next"] = ([account + "2"], None)
            g.bodies.update({account + "1": "Hello", account + "2": ACTION})
        first = self.run_scan(g)
        self.assertEqual(first["tasks"], [])
        self.assertTrue(first["sources"][0]["canResume"])
        queries = [args for name, args in g.calls if name == "gmail.search_email_ids"]
        second = self.run_scan(g, first["checkpoints"], now=NOW + 20)
        resumed = [args for name, args in g.calls[g.start:] if name == "gmail.search_email_ids"]
        self.assertEqual([(p["query"], p["link_id"]) for p in queries], [(p["query"], p["link_id"]) for p in resumed])
        self.assertEqual([p["next_page_token"] for p in resumed], ["personal-next", "work-next"])
        self.assertEqual(len({t["id"] for t in second["tasks"]}), 2)
        self.assertEqual(second["sources"][0]["status"], "partial")  # New activity after the frozen cutoff.
        for account in ("personal", "work"):
            g.pages[account, None] = ([], None)
        later = NOW + 14 * 86400
        caught_up = self.run_scan(g, second["checkpoints"], now=later)
        self.assertEqual(caught_up["sources"][0]["status"], "ok")
        self.assertTrue(all((p["start"], p["end"]) == (NOW, later) for p in self.positions(caught_up)))

    def test_interrupted_review_replays_pending_before_next_page(self):
        g = Connector()
        g.pages["personal", None] = (["unread"], "next")
        g.bodies["unread"] = ACTION
        disk = []
        def interrupt(units, previous):
            raise RuntimeError("interrupted")
        with self.assertRaisesRegex(RuntimeError, "interrupted"):
            self.run_scan(g, reviewer=interrupt, publish=lambda b: disk.append(snapshot(b)))
        stored = disk[-1]
        self.assertEqual(self.positions(stored)[0]["pending"], [{"key": "unread"}])
        self.assertEqual(stored["tasks"], [])
        commits = []
        result = self.run_scan(g, stored["checkpoints"], publish=lambda b: commits.append(snapshot(b)))
        self.assertFalse(any(n == "gmail.search_email_ids" for n, _ in g.calls[g.start:]))
        committed = next(b for b in commits if b["tasks"])
        self.assertEqual(self.positions(committed)[0]["reviewed"], ["unread"])
        self.assertEqual(len(result["tasks"]), 1)
        self.assertNotIn(ACTION, json.dumps(result["checkpoints"]))

    def test_expired_token_replays_fixed_window_without_rereview(self):
        g = Connector()
        g.pages["personal", None] = (["first"], "expired")
        g.bodies.update(first="Read this", second=ACTION)
        first = self.run_scan(g)
        searches = []
        fetch = g.fetch
        def expire(source, name, args):
            if name == "gmail.search_email_ids":
                searches.append(args.copy())
                if args.get("next_page_token") == "expired":
                    return {"isError": True, "content": [{"text": "Invalid page token"}]}
            return fetch(source, name, args)
        g.fetch = expire
        g.pages["personal", None] = (["first"], "fresh")
        g.pages["personal", "fresh"] = (["second"], None)
        reset = self.run_scan(g, first["checkpoints"])
        self.assertIsNone(self.positions(reset)[0]["cursor"])
        result = self.run_scan(g, reset["checkpoints"], rounds=3)
        self.assertEqual([q.get("next_page_token") for q in searches], ["expired", None, "fresh"])
        self.assertEqual(len({q["query"] for q in searches}), 1)
        self.assertEqual([a["message_ids"] for n, a in g.calls if n == "gmail.batch_read_email"], [["first"], ["second"]])
        self.assertEqual(result["sources"][0]["status"], "ok")
        self.assertEqual(len(result["tasks"]), 1)

    def test_long_mail_middle_and_changed_body_resume(self):
        g = Connector()
        g.pages["personal", None] = (["long"], None)
        g.bodies["long"] = "x" * (PIECE_SIZE + 300) + ACTION + "z" * PIECE_SIZE
        first = self.run_scan(g)
        self.assertEqual(first["tasks"], [])
        ref = self.positions(first)[0]["pending"][0]
        self.assertEqual(ref["offset"], PIECE_SIZE)
        self.assertEqual(len(ref["digest"]), 64)
        second = self.run_scan(g, first["checkpoints"])
        self.assertEqual(len(second["tasks"]), 1)
        self.assertEqual(self.positions(second)[0]["reviewed"], [])
        third = self.run_scan(g, second["checkpoints"])
        self.assertEqual(third["sources"][0]["status"], "ok")
        g.bodies["long"] = ACTION
        changed = self.run_scan(g, first["checkpoints"])
        self.assertEqual(len(changed["tasks"]), 1)
        self.assertEqual(changed["sources"][0]["status"], "ok")

    def test_slack_search_and_thread_reply_cursors_are_independent(self):
        s = Connector("slack")
        reply_link = LINK.replace("123456", "999999") + "?thread_ts=1794800000.123456&cid=C123"
        s.pages["mentions", None] = search_page([reply_link], "search-next")
        s.pages["mentions", "search-next"] = search_page([LINK])
        parent = "1794800000.123456"
        s.replies[parent, None] = {"messages": "=== PARENT MESSAGE ===\nFYI",
            "pagination_info": "There are more messages in this thread. To view the next page, use cursor: " + chr(96) + "reply-next" + chr(96)}
        s.replies[parent, "reply-next"] = {"messages": "=== REPLY ===\n" + ACTION,
                                         "pagination_info": "There are no more messages in this thread."}
        first = self.run_scan(s)
        self.assertEqual(first["tasks"], [])
        pending = next(p for p in self.positions(first, "slack") if p["pending"])
        self.assertEqual(pending["cursor"], "search-next")
        self.assertEqual(pending["pending"][0]["replyCursor"], "reply-next")
        second = self.run_scan(s, first["checkpoints"], rounds=2)
        self.assertEqual([t["sourceURL"] for t in second["tasks"]], [LINK])
        self.assertEqual(second["sources"][0]["status"], "ok")
        reads = [a for n, a in s.calls if n == "slack.slack_read_thread"]
        self.assertEqual([a.get("cursor") for a in reads], [None, "reply-next"])
        self.assertEqual({a["latest"] for a in reads}, {str(NOW) + ".000000"})

    def test_missing_body_or_model_confirmation_never_acknowledges_item(self):
        g = Connector()
        g.pages["personal", None] = (["missing", "unconfirmed", "valid"], None)
        g.bodies.update(unconfirmed="Unrelated message", valid=ACTION)
        def imperfect(units, previous):
            def infer(prompt, schema):
                result = inference(prompt, schema)
                result["reviews"][0]["tasks"] = result["reviews"][1]["tasks"]  # Quote is absent in this record.
                return result
            return bridge.review_batch(units, previous, dt.datetime.fromtimestamp(NOW), infer)
        first = self.run_scan(g, reviewer=imperfect)
        self.assertEqual(self.positions(first)[0]["reviewed"], ["valid"])
        self.assertEqual({r["key"] for r in self.positions(first)[0]["pending"]}, {"missing", "unconfirmed"})
        self.assertEqual(len(first["tasks"]), 1)
        g.bodies["missing"] = "No action"
        result = self.run_scan(g, first["checkpoints"])
        self.assertEqual(result["sources"][0]["status"], "ok")

    def test_new_day_checks_new_mail_alongside_unfinished_old_search(self):
        g = Connector()
        g.pages["personal", None] = (["older"], "old-next")
        g.bodies["older"] = "An update"
        first = self.run_scan(g)
        g.pages["personal", "old-next"] = (["inaccessible"], None)
        g.pages["personal", None] = (["today"], None)
        g.bodies["today"] = ACTION
        second = self.run_scan(g, first["checkpoints"], now=NOW + 9 * 86400)
        self.assertEqual(len(second["tasks"]), 1)
        old, new = sorted(self.positions(second), key=lambda p: p["start"])
        self.assertEqual(old["end"], new["start"])
        self.assertEqual(old["pending"], [{"key": "inaccessible", "retry": True}])
        self.assertTrue(second["sources"][0]["canResume"])
        g.bodies["inaccessible"] = "Available now"
        finished = self.run_scan(g, second["checkpoints"], now=NOW + 9 * 86400)
        self.assertEqual(len(self.positions(finished)), 1)
        self.assertEqual(finished["sources"][0]["status"], "ok")

    def test_changed_lookback_or_account_never_uses_previous_cursor(self):
        g = Connector()
        g.pages["personal", None] = (["one"], "only-personal")
        g.bodies["one"] = "FYI"
        first = self.run_scan(g)
        g.accounts(("work",))
        g.pages["work", None] = ([], None)
        switched = self.run_scan(g, first["checkpoints"])
        self.assertEqual(len(self.positions(switched)), 2)
        self.assertFalse(any(a.get("next_page_token") for _, a in g.calls[g.start:]))
        g.accounts(("personal",))
        reset = self.run_scan(g, first["checkpoints"], days=14)
        self.assertFalse(any(a.get("next_page_token") for _, a in g.calls[g.start:]))
        self.assertLess(self.positions(reset)[0]["start"], self.positions(first)[0]["start"])

    def test_unrecognized_response_cannot_complete_a_search(self):
        s = Connector("slack")
        s.pages["mentions", None] = {"results": "an unknown representation", "pagination_info": "unrecognized"}
        result = self.run_scan(s)
        self.assertEqual(result["sources"][0]["status"], "partial")
        self.assertTrue(any(not p["exhausted"] for p in self.positions(result, "slack")))
        with self.assertRaises(PageError):
            slack_search_page({"results": "## Messages (1 result)\n", "pagination_info": "End of results"})

    def test_workspace_and_gmail_conversation_identity(self):
        self.assertFalse(bridge.same_conversation("slack", LINK, LINK.replace("example.", "other.")))
        self.assertTrue(bridge.same_conversation("gmail", "https://mail.google.com/#inbox/t1",
                         "https://mail.google.com/mail/u/?authuser=work%40example.org#all/t1"))
        self.assertFalse(bridge.same_conversation("gmail", "https://mail.google.com/mail/u/work%40example.org/#inbox/t1",
                         "https://mail.google.com/mail/u/?authuser=personal%40example.org#all/t1"))

    def test_failed_batch_does_not_hide_later_pages_or_good_siblings(self):
        g = Connector()
        g.pages["personal", None] = (["deleted", "accessible"], "page2")
        g.pages["personal", "page2"] = (["later"], None)
        g.bodies.update(accessible=ACTION, later=ACTION)
        fetch = g.fetch
        def fail_if_deleted(source, name, args):
            if "deleted" in args.get("message_ids", []):
                return {"isError": True, "content": [{"text": "Message not found"}]}
            return fetch(source, name, args)
        g.fetch = fail_if_deleted
        first = self.run_scan(g)
        second = self.run_scan(g, first["checkpoints"])
        self.assertEqual(len(second["tasks"]), 2)
        self.assertEqual(self.positions(second)[0]["pending"], [{"key": "deleted", "retry": True}])

    def test_expired_slack_reply_cursor_replays_thread_without_dropping_it(self):
        s = Connector("slack")
        s.pages["direct", None] = search_page([LINK])
        parent = "1794800000.123456"
        s.replies[parent, None] = {"messages": "=== PARENT MESSAGE ===\nHello",
                                   "response_metadata": {"next_cursor": "old"}}
        first = self.run_scan(s)
        s.replies[parent, "old"] = "invalid_cursor"
        reset = self.run_scan(s, first["checkpoints"])
        pos = next(p for p in self.positions(reset, "slack") if p["pending"])
        self.assertNotIn("replyCursor", pos["pending"][0])
        self.assertEqual(pos["reviewed"], [])
        s.replies[parent, None] = {"messages": "=== PARENT MESSAGE ===\nHello", "response_metadata": {"next_cursor": "new"}}
        s.replies[parent, "new"] = {"messages": "=== REPLY ===\n" + ACTION, "response_metadata": {"next_cursor": ""}}
        recovered = self.run_scan(s, reset["checkpoints"], rounds=2)
        self.assertEqual(len(recovered["tasks"]), 1)
        self.assertEqual(recovered["sources"][0]["status"], "ok")

    def test_unreadable_source_is_never_reported_as_checked(self):
        s = Connector("slack")
        for kind in ("mentions", "direct", "sent"):
            s.pages[kind, None] = "rate_limited"
        failed = self.run_scan(s)
        self.assertEqual(failed["sources"][0]["status"], "error")
        self.assertTrue(failed["sources"][0]["canResume"])
        self.assertTrue(all(not p["exhausted"] for p in self.positions(failed, "slack")))

    def test_plain_and_html_parts_in_mixed_mail_are_both_reviewable(self):
        mixed = {"mime_type": "multipart/mixed", "parts": [
            {"mime_type": "text/plain", "body": {"content": "Hello"}},
            {"mime_type": "text/html", "body": {"content": "<p>" + ACTION + "</p>"}},
            {"filename": "private.txt", "mime_type": "text/plain", "body": {"content": "Attachment"}}]}
        self.assertEqual(bridge.mail_body(mixed), "Hello\n" + ACTION)

    def test_same_day_new_dm_is_reviewed_while_old_pages_and_items_still_wait(self):
        s = Connector("slack")
        earlier = NOW - 1800
        seeded = self.run_scan(s, now=earlier, rounds=0)["checkpoints"]
        streams = seeded["slack"]["streams"]
        direct = next(key for key in streams if key.endswith("/direct"))
        old = streams[direct]
        old.update(cursor="next-old-page", served=90, reviewed=["D456:1000000000.000001"],
                   pending=[{"key": "D456:1000000000.000002", "url": LINK}])
        fresh_ts = f"{NOW - 20}.123456"
        link = "https://example.slack.com/archives/D123/p" + fresh_ts.replace(".", "")
        s.pages["direct", earlier, NOW, None] = search_page([link])
        s.replies[fresh_ts, None] = {"messages": "Message TS: " + fresh_ts + "\n" + ACTION,
                                     "response_metadata": {"next_cursor": ""}}
        s.replies["1000000000.000002", None] = {"messages": "=== PARENT MESSAGE ===\nEarlier message",
                                               "response_metadata": {"next_cursor": ""}}
        s.limit = 8
        result = self.run_scan(s, seeded)
        self.assertEqual([t["sourceURL"] for t in result["tasks"]], [link])
        saved = result["checkpoints"]["slack"]["streams"]
        self.assertEqual(saved[direct]["reviewed"], ["D123:" + fresh_ts])
        archive = saved[direct + "/backlog/" + str(old["start"])]
        self.assertEqual(archive["cursor"], "next-old-page")
        self.assertEqual(archive["end"], earlier)
        self.assertIn("D456:1000000000.000002", archive["reviewed"])
        self.assertLessEqual(len(s.calls) - s.start, s.limit)

    def test_previous_last_call_queued_a_mention_and_new_refresh_reviews_it_first(self):
        s = Connector("slack")
        earlier = NOW - 60
        seeded = self.run_scan(s, now=earlier, rounds=0)["checkpoints"]
        streams = seeded["slack"]["streams"]
        mentions = next(key for key in streams if key.endswith("/mentions"))
        parent = "1794800000.123456"
        queued = {"key": "C123:" + parent, "url": LINK}
        # The prior run discovered this mention just before it exhausted its call budget.
        streams[mentions].update(start=earlier-60, pending=[queued], exhausted=True, served=200)
        direct = next(key for key in streams if key.endswith("/direct"))
        for i in range(4):
            start = earlier - (i+2)*3600
            pos = new_window(start, start+3600)
            old_ts = f"{start}.000001"
            pos.update(pending=[{"key": "C123:" + old_ts, "url": LINK}], exhausted=True)
            streams[direct + "/backlog/" + str(start)] = pos
            s.replies[old_ts, None] = {"messages": "=== PARENT MESSAGE ===\nOlder",
                                       "response_metadata": {"next_cursor": ""}}
        s.replies[parent, None] = {"messages": "=== THREAD PARENT MESSAGE ===\nMessage TS: " + parent + "\n" + ACTION,
                                   "response_metadata": {"next_cursor": ""}}
        s.limit = 6
        result = self.run_scan(s, seeded)
        reads = [a for n, a in s.calls[s.start:] if n == "slack.slack_read_thread"]
        self.assertEqual(reads[0]["message_ts"], parent)
        self.assertEqual([t["sourceURL"] for t in result["tasks"]], [LINK])
        self.assertNotIn(mentions + "/backlog/" + str(earlier-60), result["checkpoints"]["slack"]["streams"])

    def test_new_mention_and_dm_share_only_identical_thread_page_reviews(self):
        s = Connector("slack")
        for kind in ("direct", "mentions"):
            s.pages[kind, None] = search_page([LINK])
        s.replies["1794800000.123456", None] = {"messages": "=== PARENT MESSAGE ===\n" + ACTION,
                                               "response_metadata": {"next_cursor": ""}}
        reviewed = []
        def observer(units, previous):
            def infer(prompt, schema):
                reviewed.extend(json.loads(prompt.split("Input records:\n")[1]))
                return inference(prompt, schema)
            return bridge.review_batch(units, previous, dt.datetime.fromtimestamp(NOW), infer)
        result = self.run_scan(s, reviewer=observer)
        self.assertEqual(len(reviewed), 1)
        self.assertEqual(len([n for n, _ in s.calls if n == "slack.slack_read_thread"]), 1)
        self.assertEqual(len(result["tasks"]), 1)
        self.assertEqual(sum(len(p["reviewed"]) for p in self.positions(result, "slack")), 2)
        self.assertEqual(result["sources"][0]["status"], "ok")

    def test_later_reply_to_previously_reviewed_parent_is_reviewed_again(self):
        s = Connector("slack")
        s.pages["direct", None] = search_page([LINK])
        parent = "1794800000.123456"
        s.replies[parent, None] = {"messages": "=== PARENT MESSAGE ===\nFYI",
                                   "response_metadata": {"next_cursor": ""}}
        first = self.run_scan(s)
        self.assertFalse(first["tasks"])
        reply_link = LINK.replace("123456", "555555") + "?thread_ts=" + parent
        s.pages["direct", NOW, NOW+60, None] = search_page([reply_link])
        s.replies[parent, None]["messages"] += "\n=== REPLY ===\n" + ACTION
        later = self.run_scan(s, first["checkpoints"], now=NOW+60)
        self.assertEqual([t["sourceURL"] for t in later["tasks"]], [LINK])

    def test_explicit_ticket_request_survives_empty_review_and_preserves_user_decision(self):
        s = Connector("slack")
        parent = "1794800000.123456"
        s.pages["mentions", None] = search_page([LINK])
        request = "Please pick OPS-418 with urgent priority, we need to release this today."
        text = ("=== THREAD PARENT MESSAGE ===\nFrom: Alex Sender (U999)\nMessage TS: " + parent
                + "\n<@U123|Alex Example> " + request + "\n\nNo thread messsages\n")
        s.replies[parent, None] = {"messages": text, "response_metadata": {"next_cursor": ""}}
        existing = []
        def omit(units, previous):
            def empty(prompt, schema):
                return {"reviews": [{"ref": "0", "reviewed": True, "tasks": []}]}
            return bridge.review_batch(units, existing, dt.datetime.fromtimestamp(NOW), empty)
        found = self.run_scan(s, reviewer=omit)["tasks"]
        self.assertEqual(len(found), 1)
        task = found[0]
        self.assertEqual((task["title"], task["sourceURL"], task["evidence"]), ("Pick up OPS-418", LINK, request))
        self.assertEqual(task["priority"], "high")
        self.assertEqual(task["due"], dt.datetime.fromtimestamp(int(parent.split(".")[0])).date().isoformat())
        existing.append({**task, "state": "dismissed"})
        self.assertEqual(self.run_scan(s, reviewer=omit)["tasks"], [])

    def test_assignment_check_respects_recipient_context_and_incomplete_threads(self):
        header = "=== THREAD PARENT MESSAGE ===\nFrom: Alex Sender (U999)\nMessage TS: 1794800000.123456\n"
        def assignment(line, channel="C123", **changes):
            text = header + line
            unit = {"text": text, "length": len(text), "source": "slack", "replyCursor": None,
                    "item": {"key": channel + ":1794800000.123456"}, "identity": {"User ID": "U123"}, **changes}
            return bridge.explicit_slack_assignment(unit)
        self.assertIsNone(assignment("<@U456> Please take OPS-42", channel="D123"))
        self.assertIsNone(assignment("Please take OPS-42"))  # Public channel without an addressee.
        self.assertIsNone(assignment("> <@U123> Please take OPS-42"))
        self.assertIsNone(assignment("<@U123> Please take OPS-42 if it reopens."))
        self.assertIsNone(assignment("<@U123> Please take OPS-42. Never mind, already resolved."))
        self.assertIsNone(assignment("<@U123> Please take OPS-42\nMessage TS: 1794800100.123456\nDone"))
        self.assertIsNone(assignment("<@U123> Please take OPS-42", replyCursor="more-replies"))
        self.assertIsNone(assignment("<@U123> Please take OPS-42", length=40000))
        dm = assignment("Could you review BUG-73? It is not urgent.", channel="D123")
        self.assertEqual((dm["title"], dm["priority"], dm["due"]), ("Review BUG-73", "normal", None))

    def test_upgrade_revisits_recent_incoming_messages_once_and_preserves_the_old_cursor(self):
        s = Connector("slack")
        before = NOW-1800
        stored = self.run_scan(s, now=before, rounds=0)["checkpoints"]
        streams = stored["slack"]["streams"]
        for pos in streams.values():
            pos.pop("slackReviewVersion", None)
        direct = next(k for k in streams if k.endswith("/direct"))
        streams[direct].update(cursor="historic-page", reviewed=["D123:1794700000.123456"])
        s.pages["direct", "historic-page"] = search_page([], "older-page")
        parent = "1794800000.123456"
        s.pages["direct", NOW-86400, NOW, None] = search_page([LINK])
        s.replies[parent, None] = {"messages": "=== PARENT MESSAGE ===\n" + ACTION,
                                   "response_metadata": {"next_cursor": ""}}
        recovered = self.run_scan(s, stored)
        self.assertEqual(len(recovered["tasks"]), 1)
        queries = [a for n, a in s.calls[s.start:] if n.endswith("search_public_and_private")]
        self.assertTrue(any(a.get("channel_types") and int(a["after"]) == NOW-86400 for a in queries))
        archived = next(k for k in recovered["checkpoints"]["slack"]["streams"] if k.startswith(direct + "/backlog/"))
        self.assertEqual(recovered["checkpoints"]["slack"]["streams"][archived]["end"], before)
        self.assertTrue(any(a.get("cursor") == "historic-page" for a in queries))
        self.run_scan(s, recovered["checkpoints"], now=NOW+60)
        later = [a for n, a in s.calls[s.start:] if n.endswith("search_public_and_private") and a.get("channel_types") and not a.get("cursor")]
        self.assertEqual([int(a["after"]) for a in later], [NOW])
