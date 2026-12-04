import unittest
from types import SimpleNamespace
from unittest.mock import Mock, patch

from test_resume import ACTION, LINK, NOW, Connector, bridge, review, search_page, snapshot
from scan_queue import INDEX_OVERLAP_SECONDS, ResumeScan


def check(gateway, state, start, end, recent_only=True, reviewer=review):
    window = {"since": start, "through": end, "recentOnly": recent_only}
    gateway.start = len(gateway.calls)
    return ResumeScan(gateway, snapshot(state), 7, end, lambda _: None, bridge.compact_mail, window).run(reviewer)


class MessageMonitorTests(unittest.TestCase):
    def test_new_mail_precedes_historical_pages_and_no_interval_is_lost(self):
        mail = Connector()
        mail.pages["personal", None] = (["older"], "historic-token")
        mail.bodies["older"] = "FYI"
        past = NOW - 7200
        history = ResumeScan(mail, {}, 7, past, lambda _: None, bridge.compact_mail).run(review, rounds=1)
        original = next(iter(history["checkpoints"]["gmail"]["streams"].values()))
        mail.pages["personal", None] = (["after-refresh"], None)
        mail.bodies["after-refresh"] = ACTION
        recent = check(mail, history["checkpoints"], NOW, NOW + 300)
        self.assertEqual(len(recent["tasks"]), 1)
        self.assertTrue(recent["sources"][0]["hasNewMessages"])
        self.assertEqual(recent["sources"][0]["status"], "ok")
        queries = [a for n, a in mail.calls[mail.start:] if n.endswith("search_email_ids")]
        self.assertEqual(len(queries), 1)
        self.assertIn(f"after:{NOW - 1} before:{NOW + 300}", queries[0]["query"])
        positions = recent["checkpoints"]["gmail"]["streams"].values()
        self.assertIn(original, positions)
        self.assertTrue(any(p["start"] == past and p["end"] == NOW and not p["exhausted"] for p in positions))

    def test_overlap_skips_old_hits_but_reviews_a_new_reply_to_the_same_thread(self):
        slack = Connector("slack")
        parent = "1794800000.123456"
        slack.pages["direct", None] = search_page([LINK])
        slack.replies[parent, None] = {"messages": "=== PARENT MESSAGE ===\nFYI", "response_metadata": {"next_cursor": ""}}
        first = check(slack, {}, NOW - 300, NOW)
        self.assertTrue(first["sources"][0]["hasNewMessages"])
        quiet = check(slack, first["checkpoints"], NOW, NOW + 300, reviewer=Mock(side_effect=AssertionError("Empty review")))
        self.assertFalse(quiet["sources"][0]["hasNewMessages"])
        self.assertFalse(any(n.endswith("slack_read_thread") for n, _ in slack.calls[slack.start:]))
        self.assertEqual({int(a["after"]) for n, a in slack.calls[slack.start:] if "search_" in n}, {NOW - INDEX_OVERLAP_SECONDS})
        reply = LINK.replace("123456", "999999") + "?thread_ts=" + parent
        slack.pages["direct", None] = search_page([LINK, reply])
        slack.replies[parent, None]["messages"] += "\n=== REPLY ===\n" + ACTION
        updated = check(slack, quiet["checkpoints"], NOW + 300, NOW + 600)
        self.assertEqual([t["sourceURL"] for t in updated["tasks"]], [LINK])
        self.assertTrue(updated["sources"][0]["hasNewMessages"])

    def test_failed_recent_page_is_retried_after_the_next_window_opens(self):
        mail = Connector()
        mail.pages["personal", None] = (["old-hit"], "next")
        mail.bodies["old-hit"] = "FYI"
        def scan_one():
            window = {"since": NOW - 300, "through": NOW, "recentOnly": True}
            return ResumeScan(mail, {}, 7, NOW, lambda _: None, bridge.compact_mail, window).run(review, rounds=1)
        first = scan_one()
        mail.pages["personal", None] = ([], None)
        mail.pages["personal", "next"] = (["queued"], None)
        mail.bodies["queued"] = ACTION
        second = check(mail, first["checkpoints"], NOW, NOW + 300)
        self.assertEqual(second["sources"][0]["status"], "ok")
        self.assertFalse(second["sources"][0]["hasNewMessages"])  # The action came from a saved page.
        self.assertEqual(len(second["tasks"]), 1)
        self.assertTrue(any(a.get("next_page_token") == "next" for _, a in mail.calls[mail.start:]))

    def test_quiet_check_starts_no_model_and_only_reads_selected_recent_searches(self):
        gmail, slack = Connector(), Connector("slack")
        gmail.pages["personal", None] = ([], None)
        apps = {s: {"id": s} for s in ("gmail", "slack")}
        metadata = {s: {"toolSummaries": [{"name": "read", "isReadOnly": True, "isEnabled": True}]} for s in apps}
        server = SimpleNamespace(rpc=lambda method, params: {"thread": {"id": "fixture"}}, children=[], codex="unused")
        window = {"since": NOW - 300, "through": NOW, "recentOnly": True}
        def gateway(server, thread, inventory, selected, **kwargs):
            return gmail if "gmail" in selected else slack
        with patch.object(bridge, "discover", return_value=(list(apps.values()), apps, metadata)), \
                patch.object(bridge, "ReadOnlyGateway", side_effect=gateway), patch.object(bridge, "emit"), \
                patch.object(bridge, "AppServer") as model, patch.object(bridge, "model_turn") as turn:
            result = bridge.scan(server, {"sources": list(apps), "messageWindows": {s: window for s in apps}}, ".")
        self.assertTrue(all(r["status"] == "ok" and r["hasNewMessages"] is False for r in result["sources"]))
        self.assertEqual([n for n, _ in gmail.calls], ["gmail.get_profile", "gmail.search_email_ids"])
        self.assertEqual(len(slack.calls), 4)  # Profile and the DM, mention and sent searches.
        self.assertEqual(result["tasks"], [])
        model.assert_not_called()
        turn.assert_not_called()
