import json
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import subprocess
import sys
import threading
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).parents[1] / "Sources/Daylist/Resources"))
import daylist_bridge as bridge
import custom_model
from custom_model import CustomAIClient, model_client
from source_paging import PageError


def completion(**message):
    return {"choices": [{"message": {"role": "assistant", **message}}]}


class CustomModelTests(unittest.TestCase):
    def endpoint(self, *replies, received_headers=None):
        received = []

        class Handler(BaseHTTPRequestHandler):
            def do_POST(self):
                payload = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))) or b"{}")
                received.append((self.path, self.headers.get("Authorization"), payload, self.command))
                if received_headers is not None:
                    received_headers.append({name.lower(): value for name, value in self.headers.items()})
                status, headers, body = replies[len(received) - 1] if len(received) <= len(replies) else (500, {}, {})
                data = json.dumps(body).encode()
                self.send_response(status)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(data)))
                for name, value in headers.items():
                    self.send_header(name, value)
                self.end_headers()
                self.wfile.write(data)

            do_GET = do_POST

            def log_message(self, *args):
                pass

        server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        return f"http://127.0.0.1:{server.server_port}", received

    def test_message_review_formats_the_request_and_accepts_fenced_json(self):
        url, requests = self.endpoint((200, {}, completion(content='```json\n{"reviews": []}\n```')))
        provider = CustomAIClient({"baseURL": url + "/v1", "apiKey": "mock-key", "model": "provider/model"})
        self.assertEqual(provider.infer("Review the messages", bridge.REVIEW_SCHEMA, bridge.BASE_INSTRUCTIONS),
                         {"reviews": []})
        path, authorization, request, method = requests[0]
        self.assertEqual(path, "/v1/chat/completions")
        self.assertEqual(method, "POST")
        self.assertEqual(authorization, "Bearer mock-key")
        self.assertEqual(request["model"], "provider/model")
        self.assertNotIn("tools", request)
        self.assertEqual(request["messages"][1], {"role": "user", "content": "Review the messages"})

    def test_catalogue_uses_an_authenticated_get_before_codex_or_model_selection(self):
        url, requests = self.endpoint((200, {}, {"data": [
            {"id": "zeta/model"}, {"id": "alpha/model"}, {"id": "alpha/model"}, {"id": ""}, {}
        ]}))
        config = {"baseURL": url + "/v1", "apiKey": "mock-catalogue-key"}
        helper = subprocess.run(
            [sys.executable, "-B", bridge.__file__, "provider-models", "--codex", "/no-such-codex"],
            input=json.dumps(config), capture_output=True, text=True, check=True, timeout=15,
        )
        self.assertEqual(json.loads(helper.stdout), {"type": "result", "result": ["alpha/model", "zeta/model"]})
        self.assertEqual(requests, [("/v1/models", "Bearer mock-catalogue-key", {}, "GET")])

    def test_catalogue_handles_unauthenticated_endpoints_and_disallows_redirects(self):
        url, requests = self.endpoint((200, {}, {"data": []}))
        self.assertEqual(CustomAIClient({"baseURL": url}).list_models(), [])
        self.assertEqual(requests, [("/models", None, {}, "GET")])

        for status, expected_message in [(302, "redirected"), (404, "manually")]:
            with self.subTest(status=status):
                url, requests = self.endpoint((status, {"Location": "/another-endpoint"}, {}))
                with self.assertRaisesRegex(PageError, expected_message):
                    CustomAIClient({"baseURL": url, "apiKey": "mock-key"}).list_models()
                self.assertEqual(requests, [("/models", "Bearer mock-key", {}, "GET")])

    def test_connection_checks_the_selected_model_before_starting_codex(self):
        limited = completion(content="")
        limited["choices"][0]["finish_reason"] = "length"
        url, requests = self.endpoint(
            (400, {}, {"error": {"message": "Use max_completion_tokens"}}),
            (200, {}, limited),
        )
        result = subprocess.run(
            [sys.executable, "-B", bridge.__file__, "provider-test", "--codex", "/no-such-codex"],
            input=json.dumps({"baseURL": url, "apiKey": "mock-key", "model": "chat-model"}),
            text=True, capture_output=True, check=True, timeout=5,
        )
        payload = {
            "model": "chat-model", "messages": [{"role": "user", "content": "Reply with OK."}], "stream": False,
        }
        self.assertEqual(requests, [
            ("/chat/completions", "Bearer mock-key", {**payload, "max_tokens": 16}, "POST"),
            ("/chat/completions", "Bearer mock-key", {**payload, "max_completion_tokens": 16}, "POST"),
        ])
        self.assertEqual(json.loads(result.stdout), {"type": "result", "result": {"ok": True}})

    def test_connection_reports_access_denial_without_retrying(self):
        url, requests = self.endpoint((403, {}, {"error": "mock-key"}))
        with self.assertRaisesRegex(PageError, "Check the API key and its model permissions.") as error:
            CustomAIClient({"baseURL": url, "apiKey": "mock-key", "model": "chat-model"}).test_connection()
        self.assertNotIn("mock-key", str(error.exception))
        self.assertEqual([request[0] for request in requests], ["/chat/completions"])

    def test_claude_uses_messages_and_replays_tool_results_in_one_user_turn(self):
        headers = []
        blocks = [
            {"type": "thinking", "thinking": "Check the source", "signature": "fixture"},
            {"type": "tool_use", "id": "toolu_one", "name": "daylist_source_tools", "input": {"source": "jira"}},
            {"type": "tool_use", "id": "toolu_two", "name": "daylist_read_source", "input": {"source": "jira"}},
        ]
        url, requests = self.endpoint(
            (200, {}, {"data": [{"id": "claude-z"}], "has_more": True, "last_id": "claude-z"}),
            (200, {}, {"data": [{"id": "claude-a"}], "has_more": False}),
            (200, {}, {"content": [{"type": "text", "text": "OK"}], "stop_reason": "end_turn"}),
            (200, {}, {"content": blocks, "stop_reason": "tool_use"}),
            (200, {}, {"content": [{"type": "text", "text": '{"tasks": []}'}], "stop_reason": "end_turn"}),
            received_headers=headers,
        )
        tools = [{"name": name, "description": "Read from the test source", "inputSchema": {"type": "object"}}
                 for name in ("daylist_source_tools", "daylist_read_source")]
        gateway = Mock(remaining=2, specs=tools)
        gateway.handle.side_effect = [{"tools": ["jira.get_issue"]}, {"issue": "APP-1"}]
        config = {"provider": "claude", "apiKey": "claude-key", "model": "claude-z", "workspaceID": "wrkspc_fixture"}
        with patch.object(custom_model, "CLAUDE_URL", url + "/v1"):
            provider = model_client({**config, "baseURL": "https://example.test"})
        self.assertEqual(provider.list_models(), ["claude-a", "claude-z"])
        self.assertIsNone(provider.test_connection())
        self.assertEqual(provider.infer("Review Jira", {}, "Check for tasks.", gateway), {"tasks": []})

        self.assertEqual([request[0] for request in requests],
                         ["/v1/models?limit=100", "/v1/models?limit=100&after_id=claude-z"] + ["/v1/messages"] * 3)
        self.assertTrue(all(header.get("x-api-key") == "claude-key" and "authorization" not in header
                            and header.get("anthropic-workspace-id") == "wrkspc_fixture"
                            and header.get("anthropic-version") == "2023-06-01" for header in headers))
        self.assertEqual(requests[2][2], {"model": "claude-z", "max_tokens": 16,
                                        "messages": [{"role": "user", "content": "Reply with OK."}]})
        first = requests[3][2]
        self.assertTrue(first["system"].startswith("Check for tasks."))
        self.assertEqual([item["input_schema"] for item in first["tools"]], [{"type": "object"}] * 2)
        assistant, tool_results = requests[4][2]["messages"][-2:]
        self.assertEqual(assistant, {"role": "assistant", "content": blocks})
        self.assertEqual(tool_results["role"], "user")
        self.assertEqual([(result["type"], result["tool_use_id"], json.loads(result["content"]))
                          for result in tool_results["content"]], [
            ("tool_result", "toolu_one", {"tools": ["jira.get_issue"]}),
            ("tool_result", "toolu_two", {"issue": "APP-1"}),
        ])

    def test_gemini_uses_the_compatible_api_and_preserves_tool_signatures(self):
        signature = {"google": {"thought_signature": "fixture"}}
        tool = {"type": "function", "id": "call_gemini", "extra_content": signature,
                "function": {"name": "daylist_read_source", "arguments": '{"source": "jira"}'}}
        url, requests = self.endpoint(
            (200, {}, {"data": [{"id": "gemini-fixture"}]}),
            (200, {}, completion(content="OK")),
            (200, {}, completion(content=None, tool_calls=[tool], extra_content=signature)),
            (200, {}, completion(content='{"tasks": []}')),
        )
        gateway = Mock(remaining=1, specs=[{"name": "daylist_read_source", "description": "Read source",
                                           "inputSchema": {"type": "object"}}])
        gateway.handle.return_value = {"issue": "APP-1"}
        with patch.object(custom_model, "GEMINI_URL", url + "/v1beta/openai"):
            provider = model_client({"provider": "gemini", "model": "gemini-fixture", "apiKey": "gemini-key"})
        self.assertEqual(provider.list_models(), ["gemini-fixture"])
        self.assertIsNone(provider.test_connection())
        self.assertEqual(provider.infer("Review Jira", {}, "Check for tasks.", gateway), {"tasks": []})
        self.assertEqual([request[0] for request in requests],
                         ["/v1beta/openai/models"] + ["/v1beta/openai/chat/completions"] * 3)
        self.assertEqual({request[1] for request in requests}, {"Bearer gemini-key"})
        assistant, tool_result = requests[-1][2]["messages"][-2:]
        self.assertEqual(assistant, {"role": "assistant", "content": None, "extra_content": signature, "tool_calls": [tool]})
        self.assertEqual(tool_result["tool_call_id"], "call_gemini")
        self.assertEqual(json.loads(tool_result["content"]), {"issue": "APP-1"})

    def test_scan_uses_custom_model_and_limits_calls_to_the_selected_read_only_source(self):
        issue_url = "https://example.atlassian.net/browse/APP-10"
        evidence = "Please review the updated quote."
        task = {"id": "", "actionKey": "review-quote", "title": "Review the quote", "source": "jira",
                "sourceURL": issue_url, "detail": "Check the latest quote", "evidence": evidence,
                "due": None, "priority": "normal"}
        result = {"tasks": [task], "sources": [{"source": "jira", "status": "ok", "detail": "Checked issues"}],
                  "summary": "Done"}

        def call(identifier, source, name):
            return {"id": identifier, "type": "function", "function": {"name": "daylist_read_source",
                    "arguments": json.dumps({"source": source, "tool": name, "argumentsJSON": "{}"})}}

        url, requests = self.endpoint(
            (200, {}, completion(content=None, tool_calls=[call("denied", "slack", "slack.post"),
                                                           call("allowed", "jira", "jira.get_issue")])),
            (200, {}, completion(content=json.dumps(result))),
        )
        app = {"id": "jira-app", "runtimeName": "Atlassian", "enabled": True, "callable": True}
        tool = {"name": "jira.get_issue", "description": "Read an issue", "inputSchema": {"type": "object"},
                "_meta": {"connector_id": "jira-app"}, "annotations": {"readOnlyHint": True}}
        server = Mock()
        answers = {
            "account/read": {"account": {"type": "chatgpt"}},
            "app/installed": {"apps": [app]},
            "app/read": {"apps": [{**app, "toolSummaries": [
                {"name": tool["name"], "isReadOnly": True, "isEnabled": True}
            ]}]},
            "config/read": {"config": {}},
            "mcpServerStatus/list": {"data": [{"name": "codex_apps", "tools": {"issue": tool}}]},
            "thread/start": {"thread": {"id": "reader"}},
            "mcpServer/tool/call": {"structuredContent": {"url": issue_url, "description": evidence}},
        }
        server.rpc.side_effect = lambda method, *args, **kwargs: answers[method]
        request = {"sources": ["jira"], "inference": {"baseURL": url, "model": "jira-model"}}
        with patch.object(bridge, "emit"), patch.object(bridge, "AppServer") as start_model:
            final = bridge.scan(server, request, "/tmp")
        start_model.assert_not_called()
        reads = [args[1] for args, _ in server.rpc.call_args_list if args[0] == "mcpServer/tool/call"]
        self.assertEqual(reads, [{"threadId": "reader", "server": "codex_apps", "tool": "jira.get_issue", "arguments": {}}])
        self.assertEqual([task["title"] for task in final["tasks"]], ["Review the quote"])
        self.assertEqual(len(requests), 2)
        self.assertIsNone(requests[0][1])
        tool_results = requests[1][2]["messages"][-2:]
        self.assertIn("error", json.loads(tool_results[0]["content"]))
        self.assertIn(evidence, tool_results[1]["content"])

    def test_redirects_do_not_forward_the_request_and_provider_errors_keep_their_recovery(self):
        for status, recovery in [(302, "blocked"), (401, "blocked"), (429, "retry")]:
            with self.subTest(status=status):
                url, requests = self.endpoint((status, {"Location": "/elsewhere"}, {"error": "mock-key"}))
                provider = CustomAIClient({"baseURL": url, "apiKey": "mock-key", "model": "model"})
                with self.assertRaises(PageError) as error:
                    provider.infer("Selected source excerpt", {}, "")
                self.assertEqual(error.exception.recovery, recovery)
                self.assertNotIn("mock-key", str(error.exception))
                self.assertEqual([request[0] for request in requests], ["/chat/completions"])
