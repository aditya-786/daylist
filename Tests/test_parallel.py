import json
import sys
import tempfile
import threading
import unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).parents[1] / "Sources/Daylist/Resources"))
import daylist_bridge as bridge


class ParallelScanTests(unittest.TestCase):
    def test_fast_source_streams_while_others_work_and_failed_source_keeps_its_checkpoint(self):
        sources = ["slack", "gmail", "jira", "calendar", "github"]
        started = threading.Barrier(len(sources))
        slack_saved = threading.Event()
        events = []

        def record(kind, **fields):
            if kind == "batch":
                batch = fields["result"]
                events.append((batch["sources"][0]["source"], len(batch["tasks"])))
                if batch["tasks"] and batch["tasks"][0]["source"] == "slack":
                    slack_saved.set()

        def work(source, budget, publish):
            started.wait(timeout=5)
            if source != "slack" and not slack_saved.wait(5):
                raise AssertionError("The Slack batch was held until the slow sources finished")
            report = {"source": source, "status": "ok", "detail": "Reviewed"}
            position = {"cursor": "committed"}
            batch = {"tasks": [{"id": source + "-task", "source": source}], "sources": [report], "summary": "Reviewed"}
            if source in ("slack", "gmail"):
                batch["checkpoints"] = {source: position}
            publish(batch)
            if source == "gmail":
                position["cursor"] = "not-yet-committed"
                raise bridge.BridgeError("Interrupted after a saved batch")

        with patch.object(bridge, "emit", side_effect=record):
            final = bridge.refresh_sources(sources, [], {}, work)
        self.assertEqual(events[0], ("slack", 1))
        self.assertEqual({t["source"] for t in final["tasks"]}, set(sources))
        self.assertEqual(final["checkpoints"], {"slack": {"cursor": "committed"}, "gmail": {"cursor": "committed"}})
        reports = {r["source"]: r for r in final["sources"]}
        self.assertEqual(reports["gmail"]["status"], "error")
        self.assertTrue(reports["gmail"]["canResume"])
        self.assertTrue(all(reports[s]["status"] == "ok" for s in sources if s != "gmail"))

    def test_reserved_reads_and_unused_capacity_share_the_existing_global_limit(self):
        sources = ["slack", "gmail", "jira", "calendar", "github"]
        budget = bridge.ScanBudget(sources)
        self.assertEqual([budget.available(s) for s in sources], [10, 10, 4, 4, 4])
        for _ in range(10):
            budget.take("slack")
        with self.assertRaises(bridge.BridgeError):
            budget.take("slack")
        for s in ("jira", "calendar", "github"):
            budget.take(s)
            budget.release(s)
        def take(source):
            try:
                budget.take(source)
                return 1
            except bridge.BridgeError:
                return 0
        with ThreadPoolExecutor(max_workers=10) as pool:
            successes = list(pool.map(take, ["slack", "gmail"] * 32))
        self.assertEqual(10 + 3 + sum(successes), 32)
        self.assertEqual(budget.available("slack"), 0)
        self.assertEqual(budget.available("gmail"), 0)
        self.assertEqual(bridge.ScanBudget(["gmail"]).available("gmail"), 32)


# A local protocol peer holds both turn/start acknowledgements until both requests
# arrive, then delivers the callbacks and responses out of order on the same pipe.
PEER = """
import sys, json
def send(m):
    print(json.dumps(m), flush=True)
def result(i, value):
    send({"id": i, "result": value})
threads = 0
turns = {}
waiting = {}
blocked = 0
for line in sys.stdin:
    m = json.loads(line)
    method, i, p = m.get("method"), m.get("id"), m.get("params", {})
    if method == "initialize":
        result(i, {})
    elif method == "account/read":
        result(i, {"account": None})
    elif method == "account/login/start":
        send({"method": "account/login/completed", "params": {"loginId": "another-flow", "success": False}})
        send({"method": "account/login/completed", "params": {"loginId": "daylist-flow", "success": True}})
        result(i, {"type": "chatgpt", "loginId": "daylist-flow", "authUrl": "https://auth.openai.com/oauth/authorize"})
    elif method == "thread/start":
        threads += 1
        result(i, {"thread": {"id": "thread-" + str(threads)}})
    elif method == "app/installed":
        result(i, {"apps": []})
    elif method == "turn/start":
        source = p["input"][0]["text"]
        turns[source] = (i, p["threadId"])
        if len(turns) == 2:
            for s, (rid, tid) in reversed(list(turns.items())):
                turn = "turn-" + s
                wait_id = "callback-" + s
                waiting[wait_id] = (s, tid, turn)
                send({"id": wait_id, "method": "item/tool/call", "params": {
                      "threadId": tid, "turnId": turn, "tool": "daylist_read_source", "arguments": {"source": s}}})
                result(rid, {"turn": {"id": turn}})
    elif method is None and i in waiting:
        s, tid, turn = waiting.pop(i)
        callback = m["result"]
        payload = json.loads(callback["contentItems"][0]["text"]) if callback["success"] else {}
        send({"method": "item/completed", "params": {"threadId": tid, "turnId": turn,
              "item": {"type": "agentMessage", "text": json.dumps(payload)}}})
        send({"method": "turn/completed", "params": {"threadId": tid, "turn": {"id": turn, "status": "completed"}}})
    elif method == "block":
        blocked += 1
        if blocked == 2:
            break
"""


class TransportTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        cli = Path(self.directory.name) / "fake-codex"
        cli.write_text("#!" + sys.executable + "\n" + PEER)
        cli.chmod(0o700)
        self.server = bridge.AppServer(str(cli), self.directory.name)
        self.addCleanup(self.server.close)

    def test_browser_login_receives_its_own_completion_even_before_acknowledgement(self):
        with patch.object(bridge, "emit") as event:
            self.assertEqual(bridge.sign_in(self.server), {"signedIn": True})
            event.assert_any_call("authorization", url="https://auth.openai.com/oauth/authorize")

    def test_interleaved_turns_route_tools_and_results_to_their_owner(self):
        class Gateway:
            specs = []
            def __init__(self, source):
                self.source = source
            def handle(self, request):
                if request["arguments"]["source"] != self.source:
                    raise bridge.BridgeError("Unexpected source")
                return {"reviewed": self.source}
        with ThreadPoolExecutor(max_workers=2) as pool:
            futures = {s: pool.submit(bridge.model_turn, self.server, {}, self.directory.name, s, {}, Gateway(s))
                       for s in ("jira", "github")}
            try:
                self.assertEqual({s: f.result(timeout=6) for s, f in futures.items()},
                                 {"jira": {"reviewed": "jira"}, "github": {"reviewed": "github"}})
            finally:
                self.server.close()

    def test_transport_exit_wakes_all_waiting_connectors(self):
        with ThreadPoolExecutor(max_workers=2) as pool:
            futures = [pool.submit(self.server.rpc, "block", {}) for _ in range(2)]
            for future in futures:
                with self.assertRaises(bridge.BridgeError):
                    future.result(timeout=6)
        with self.assertRaises(bridge.BridgeError):
            self.server.rpc("block", {})
