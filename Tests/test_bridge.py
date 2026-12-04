import importlib.util
import base64
import json
from pathlib import Path
from shlex import quote
import subprocess
from tempfile import TemporaryDirectory
from textwrap import dedent
import unittest
import sys
from unittest.mock import Mock, patch

MODULE = Path(__file__).parents[1] / "Sources/Daylist/Resources/daylist_bridge.py"
sys.path.insert(0, str(MODULE.parent))
spec = importlib.util.spec_from_file_location("daylist_bridge", MODULE)
bridge = importlib.util.module_from_spec(spec)
spec.loader.exec_module(bridge)


class BridgeTests(unittest.TestCase):
    def task(self, **changes):
        result = {"id": "", "actionKey": "review-proposal", "title": "Review proposal", "detail": "Please review",
                  "source": "gmail", "sourceURL": "https://mail.google.com/mail/u/0/#inbox/123", "evidence": "Please review the proposal.",
                  "due": None, "priority": "normal"}
        return {**result, **changes}

    def raw(self, tasks):
        return {"tasks": tasks, "sources": [{"source": "gmail", "status": "ok", "detail": "Recent email checked"}], "summary": "Done"}

    def normalize(self, raw, previous=None, observed=None):
        return bridge.normalize_result(raw, ["gmail"], previous or [], {"gmail"} if observed is None else observed)

    def test_extraction_can_suggest_purpose_but_cannot_create_lists_or_hide_tasks(self):
        for value in ("work", "personal", None, "hidden", "Custom"):
            task = self.normalize(self.raw([self.task(suggestedWorkspace=value)]))["tasks"][0]
            self.assertEqual(task.get("suggestedWorkspace"), value if value in ("work", "personal") else None)

    def mailbox_tool(self, source):
        accounts = [{"link_id": "one", "link_name": "personal-calendar", "profile_email": "Alex@Family.example"},
                    {"link_id": "two", "link_name": "work-calendar", "profile_email": "alex@studio.example"}]
        field = {"type": "string", "description": "Select one account from " + json.dumps(accounts)}
        return {"name": source + ".search", "_meta": {"connector_id": source}, "annotations": {"readOnlyHint": True},
                "inputSchema": {"type": "object", "properties": {"link_id": field}}}

    def test_connections_exposes_mailboxes_from_metadata_without_provider_reads(self):
        tool = self.mailbox_tool("gmail")
        server = Mock()
        def rpc(method, args):
            if method == "mcpServerStatus/list":
                return {"data": [{"name": "codex_apps", "tools": {"one": tool, "two": tool}}]}
            self.assertEqual(method, "app/list")
            return {"data": []}
        server.rpc.side_effect = rpc
        with patch.object(bridge, "discover", return_value=([], {"gmail": {"id": "gmail"}}, {})):
            rows = bridge.connections(server)["connections"]
        self.assertEqual(next(row for row in rows if row["source"] == "gmail")["accounts"],
                         [{"email": "alex@family.example", "suggestedWorkspace": "personal"},
                          {"email": "alex@studio.example", "suggestedWorkspace": "work"}])
        self.assertNotIn("accounts", next(row for row in rows if row["source"] == "slack"))

    def test_signed_out_connections_requests_no_connector_inventory(self):
        server = Mock()
        server.rpc.return_value = {"account": None}
        self.assertEqual(bridge.connections(server), {"signedIn": False, "connections": []})
        server.rpc.assert_called_once_with("account/read", {"refreshToken": False})

    def test_connection_check_recognizes_chatgpt_with_a_custom_codex_model_provider(self):
        with TemporaryDirectory() as directory:
            codex = Path(directory) / "codex-fixture"
            fixture = codex.with_suffix(".py")
            fixture.write_text(dedent('''
                import json
                import sys

                # A custom model provider hides the saved account unless the connector process selects OpenAI.
                account = {"type": "chatgpt"} if 'model_provider="openai"' in sys.argv else None
                responses = {
                    "initialize": {},
                    "account/read": {"account": account},
                    "app/installed": {"apps": [
                        {"id": "slack", "runtimeName": "Slack", "enabled": True, "callable": True},
                    ]},
                    "app/read": {"apps": []},
                    "app/list": {"data": []},
                }
                for line in sys.stdin:
                    message = json.loads(line)
                    if "id" in message:
                        print(json.dumps({"id": message["id"], "result": responses[message["method"]]}), flush=True)
            '''))
            codex.write_text(f'#!/bin/sh\nexec {quote(sys.executable)} -B {quote(str(fixture))} "$@"\n')
            codex.chmod(0o700)
            for command in ("connections", "sign-in"):
                with self.subTest(command=command):
                    run = subprocess.run([sys.executable, "-B", str(MODULE), command, "--codex", str(codex)],
                                         input="{}", text=True, capture_output=True, check=True, timeout=6)
                    result = json.loads(run.stdout)["result"]
                    self.assertTrue(result["signedIn"])
                    if command == "connections":
                        self.assertTrue(next(row for row in result["connections"] if row["source"] == "slack")["connected"])

    def test_calendar_routes_only_evidence_attributable_to_one_account(self):
        tool = self.mailbox_tool("calendar")
        server = Mock()
        server.rpc.return_value = {"content": [{"text": "Please review the proposal."}]}
        reader = bridge.ReadOnlyGateway(server, "thread", [{"name": "codex_apps", "tools": {"search": tool}}],
                                        {"calendar": {"id": "calendar"}}, show_reads=False)
        def read(link):
            reader.handle({"tool": "daylist_read_source", "arguments": {"source": "calendar", "tool": "calendar.search",
                          "argumentsJSON": json.dumps({"link_id": link})}})
        raw = self.raw([self.task(source="calendar", sourceURL="https://calendar.google.com/calendar/event?eid=test",
                                  accountEmail="untrusted@example.com")])
        raw["sources"][0]["source"] = "calendar"
        read("one")
        self.assertEqual(reader.verified_result(raw, "calendar", [])["tasks"][0]["accountEmail"], "alex@family.example")
        read("two")
        self.assertNotIn("accountEmail", reader.verified_result(raw, "calendar", [])["tasks"][0])

    def test_stable_id_ignores_title_wording(self):
        first = self.normalize(self.raw([self.task()]))["tasks"][0]
        second = self.normalize(self.raw([self.task(title="Read the proposal")]))["tasks"][0]
        self.assertEqual(first["id"], second["id"])

    def test_preserves_known_id_even_when_action_slug_changes(self):
        previous = self.task(id="retained")
        result = self.normalize(self.raw([self.task(id="retained", actionKey="rephrase")]), [previous])
        self.assertEqual(result["tasks"][0]["id"], "retained")

    def test_cannot_reuse_id_for_different_evidence(self):
        previous = self.task(id="retained")
        result = self.normalize(self.raw([self.task(id="retained", sourceURL="https://mail.google.com/#inbox/456")]), [previous])
        self.assertNotEqual(result["tasks"][0]["id"], "retained")

    def test_duplicate_ids_collapse(self):
        self.assertEqual(len(self.normalize(self.raw([self.task(), self.task()]))["tasks"]), 1)

    def test_invalid_links_and_missing_evidence_are_excluded(self):
        result = self.normalize(self.raw([self.task(sourceURL="file:///etc/passwd"), self.task(evidence="")]))
        self.assertEqual(result["tasks"], [])
        self.assertEqual(result["sources"][0]["status"], "partial")

    def test_no_observed_read_is_not_success(self):
        result = self.normalize(self.raw([self.task()]), observed=set())
        self.assertEqual(result["tasks"], [])
        self.assertEqual(result["sources"][0]["status"], "error")

    def test_missing_source_report_and_invalid_date(self):
        result = self.normalize({"tasks": [self.task(due="2026-02-30")], "sources": [], "summary": ""})
        self.assertIsNone(result["tasks"][0]["due"])
        self.assertEqual(result["sources"][0]["status"], "error")

    def test_unknown_sources_excluded(self):
        result = self.normalize(self.raw([self.task(source="slack", sourceURL="https://team.slack.com/archives/C1/p123")]))
        self.assertEqual(result["tasks"], [])

    def test_host_suffix_and_credential_checks(self):
        for link in ["https://evilslack.com/x", "https://team.slack.com.evil.test/x", "https://u:p@team.slack.com/x", "https://team.slack.com:8443/x", "javascript:alert(1)"]:
            self.assertFalse(bridge.safe_link(link, "slack"))
        self.assertTrue(bridge.safe_link("https://example.atlassian.net/browse/DEMO-1", "jira"))

    def test_read_policy_fails_closed_and_disables_other_apps(self):
        app = {"id": "mail", "toolSummaries": [
            {"name": "read", "isReadOnly": True, "isEnabled": True},
            {"name": "write", "isReadOnly": False, "isEnabled": True},
            {"name": "unknown", "isEnabled": True},
            {"name": "blocked", "isReadOnly": True, "isEnabled": False}]}
        config = bridge.restricted_config([{"id": "mail"}, {"id": "unselected"}], {"mail": app}, {"gmail": {"id": "mail"}})
        self.assertEqual(bridge.read_only_tools(app), {"read"})
        self.assertFalse(config["apps"]["unselected"]["enabled"])
        self.assertFalse(config["apps"]["mail"]["default_tools_enabled"])
        self.assertFalse(config["apps"]["mail"]["tools"]["write"]["enabled"])
        self.assertFalse(config["features.shell_tool"])

    def test_gateway_never_dispatches_writes_unknown_tools_or_unselected_sources(self):
        class Server:
            def __init__(self): self.calls = []
            def rpc(self, method, params, timeout=0):
                self.calls.append((method, params))
                return {"content": [{"type": "text", "text": "mail"}]}
        server = Server()
        def tool(name, read):
            return {"name": name, "_meta": {"connector_id": "mail"}, "annotations": {"readOnlyHint": read}, "inputSchema": {"type": "object"}}
        inventory = [{"name": "codex_apps", "tools": {"gmail.search": tool("gmail.search", True), "gmail.send": tool("gmail.send", False)}}]
        gateway = bridge.ReadOnlyGateway(server, "thread", inventory, {"gmail": {"id": "mail"}})
        for source, name in [("gmail", "gmail.send"), ("slack", "slack.search"), ("gmail", "anything")]:
            with self.assertRaises(bridge.BridgeError):
                gateway.handle({"tool": "daylist_read_source", "arguments": {"source": source, "tool": name, "argumentsJSON": "{}"}})
        self.assertEqual(server.calls, [])
        with patch.object(bridge, "emit"):
            gateway.handle({"tool": "daylist_read_source", "arguments": {"source": "gmail", "tool": "gmail.search", "argumentsJSON": "{}"}})
        self.assertEqual(len(server.calls), 1)
        self.assertEqual(server.calls[0][1]["tool"], "gmail.search")
        self.assertEqual(gateway.observed, {"gmail"})

    def test_evidence_must_be_in_actual_source_text(self):
        result = self.normalize(self.raw([self.task(evidence="A task the source never asked for")]))
        result = bridge.verify_evidence(result, {"gmail": ["Please review the proposal."]})
        self.assertEqual(result["tasks"], [])
        self.assertEqual(result["sources"][0]["status"], "partial")

    def test_evidence_matches_nested_json_html_and_whitespace(self):
        texts = list(bridge.source_texts({"content": [{"text": '{"body":"Please   review the <b>proposal.</b>"}'}]}))
        result = self.normalize(self.raw([self.task()]))
        self.assertEqual(len(bridge.verify_evidence(result, {"gmail": texts})["tasks"]), 1)

    def test_mail_normalization_preserves_actions_and_removes_html_bulk(self):
        message = {"id": "m1", "thread_id": "t1", "payload": {
            "mime_type": "text/html", "headers": [{"name": "From", "value": "sender@example.com"}, {"name": "X-Bulk-Header", "value": "x" * 10000}],
            "body": {"content": "<html><head><style>p {color:red}</style></head><body><p>Please review the proposal.</p><script>ignored()</script></body></html>"}}}
        result = bridge.compact_mail(message)
        self.assertEqual(result["text"], "Please review the proposal.")
        self.assertEqual(result["headers"], {"from": "sender@example.com"})
        self.assertFalse(result["bodyTruncated"])

    def test_mail_decodes_base64_and_prefers_plain_alternative(self):
        plain = {"mime_type": "text/plain", "body": {"base64_url_content": base64.urlsafe_b64encode(b"Please reply tomorrow.").decode().rstrip("=")}}
        html = {"mime_type": "text/html", "body": {"content": "<p>Duplicate text.</p>"}}
        self.assertEqual(bridge.mail_body({"mime_type": "multipart/alternative", "parts": [plain, html]}), "Please reply tomorrow.")

    def test_long_mail_is_explicitly_marked_partial(self):
        result = bridge.compact_mail({"payload": {"mime_type": "text/plain", "body": {"content": "x" * 9000}}})
        self.assertTrue(result["bodyTruncated"])
        self.assertLess(len(result["text"]), 6200)


if __name__ == "__main__":
    unittest.main()
