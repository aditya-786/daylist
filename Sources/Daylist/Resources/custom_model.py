"""Models and inference for external AI providers."""
import http.client
import json
import re
import ssl
import time
from urllib.error import HTTPError, URLError
from urllib.parse import urlencode, urlsplit
from urllib.request import HTTPRedirectHandler, ProxyHandler, Request, build_opener

from source_paging import PageError


class NoRedirects(HTTPRedirectHandler):
    # A redirect must not forward either source text or the endpoint's API key.
    def redirect_request(self, *args, **kwargs):
        return None


class CustomAIClient:
    assistant_fields = ("content", "tool_calls", "reasoning_content", "reasoning_details")
    supports_completion_token_limit = True

    def __init__(self, config):
        try:
            base = config["baseURL"].rstrip("/")
            model = config.get("model", "").strip()
            key = config.get("apiKey", "")
            url = urlsplit(base)
            host = url.hostname
            port = url.port
            loopback = host in ("localhost", "127.0.0.1", "::1")
            if (not host or url.username is not None or url.password is not None
                    or "?" in base or "#" in base or port == 0 or "\\" in base
                    or any(character.isspace() for character in base)
                    or not (url.scheme == "https" or (url.scheme == "http" and loopback))):
                raise ValueError
            if not isinstance(key, str) or len(key) > 8192 or any(not 33 <= ord(ch) <= 126 for ch in key):
                raise ValueError
        except (AttributeError, KeyError, ValueError, TypeError) as error:
            raise PageError("Check the provider settings and API key in Settings → AI provider.",
                            recovery="blocked") from error
        self.base_url = base.removesuffix("/chat/completions")
        self.model = model
        self.headers = {"Content-Type": "application/json", "Accept": "application/json", "User-Agent": "Daylist"}
        if key:
            self.headers["Authorization"] = "Bearer " + key
        handlers = [NoRedirects()]
        if loopback:
            handlers.append(ProxyHandler({}))
        self.opener = build_opener(*handlers)

    def list_models(self):
        response = self.request_json("models", timeout=20, max_bytes=16 * 1024 * 1024)
        return self.sorted_models(self.model_ids(response))

    @staticmethod
    def model_ids(response):
        models = response.get("data") if isinstance(response, dict) else None
        if not isinstance(models, list):
            raise PageError("The endpoint returned an unreadable model list. Enter a model ID manually.",
                            recovery="blocked")
        return {item["id"].strip() for item in models if isinstance(item, dict)
                and isinstance(item.get("id"), str) and item["id"].strip()}

    @staticmethod
    def sorted_models(identifiers):
        return sorted(identifiers, key=lambda identifier: (identifier.casefold(), identifier))

    def test_connection(self):
        if not self.model:
            raise PageError("Choose a model before testing the connection.", recovery="blocked")
        request = {
            "model": self.model,
            "messages": [{"role": "user", "content": "Reply with OK."}],
            "stream": False,
        }
        # A reasoning model may reach this small cap. A valid chat response still verifies access.
        try:
            self.complete({**request, "max_tokens": 16}, timeout=20, allow_truncated=True)
        except PageError as error:
            if (not self.supports_completion_token_limit or not isinstance(error.__cause__, HTTPError)
                    or error.__cause__.code not in (400, 422)):
                raise
            self.complete({**request, "max_completion_tokens": 16}, timeout=20, allow_truncated=True)

    def infer(self, prompt, schema, instructions, gateway=None):
        if not self.model:
            raise PageError("Choose a model in Settings → AI provider.", recovery="blocked")
        instructions += "\nReturn a JSON object matching this schema.\n" + json.dumps(schema)
        messages = [{"role": "system", "content": instructions}, {"role": "user", "content": prompt}]
        request = {"model": self.model, "messages": messages, "stream": False}
        if gateway:
            request["tools"] = [
                {"type": "function", "function": {"name": tool["name"], "description": tool["description"],
                                                 "parameters": tool["inputSchema"]}}
                for tool in gateway.specs
            ]
        deadline = time.monotonic() + 480
        rounds = min(40, 2 * gateway.remaining + 4) if gateway else 1
        for _ in range(rounds):
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise PageError("The AI provider timed out.", recovery="retry")
            message = self.complete(request, timeout=min(90, remaining))
            calls = message.get("tool_calls") or []
            if not calls:
                return self.task_json(message.get("content"))
            if not gateway or not isinstance(calls, list) or len(calls) > 16:
                raise PageError("The model returned unexpected tool calls. Check the selected model.")
            messages.append({**{field: message[field] for field in self.assistant_fields if field in message},
                             "role": "assistant"})
            for call in calls:
                if not isinstance(call, dict) or not isinstance(call.get("id"), str) or not call["id"]:
                    raise PageError("The model returned a tool call without an ID.")
                response = self.run_read(gateway, call)
                messages.append({"role": "tool", "tool_call_id": call["id"],
                                 "content": json.dumps(response, ensure_ascii=False)})
        raise PageError("The model reached the source-tool limit. Try a model that supports tool calling.")

    def request_json(self, route, *, payload=None, timeout, max_bytes=2 * 1024 * 1024):
        body = json.dumps(payload, ensure_ascii=False).encode() if payload is not None else None
        request = Request(self.base_url + "/" + route, data=body, headers=self.headers)
        try:
            with self.opener.open(request, timeout=timeout) as response:
                body = response.read(max_bytes + 1)
        except HTTPError as error:
            status = error.code
            error.close()
            if status in (401, 403):
                detail = "The AI provider rejected access. Check the API key and its model permissions."
            elif status == 402:
                detail = "The AI provider declined the request. Check the account’s quota or billing."
            elif route.partition("?")[0] == "models" and status in (404, 405, 501):
                detail = "The endpoint doesn’t provide a model list. Enter a model ID manually."
            elif 300 <= status < 400:
                detail = "The AI endpoint redirected the request. Check the configured endpoint."
            elif status in (408, 429) or 500 <= status < 600:
                raise PageError(f"The AI provider is temporarily unavailable (HTTP {status}).",
                                recovery="retry") from error
            else:
                detail = f"The AI provider rejected the request (HTTP {status}). Check the provider settings and model."
            raise PageError(detail, recovery="blocked") from error
        except URLError as error:
            if isinstance(error.reason, ssl.SSLCertVerificationError):
                raise PageError("Daylist couldn’t verify the AI endpoint’s TLS certificate.",
                                recovery="blocked") from error
            raise PageError("Daylist couldn’t reach the AI endpoint.", recovery="retry") from error
        except (OSError, http.client.HTTPException) as error:
            raise PageError("The AI endpoint stopped responding.", recovery="retry") from error
        if len(body) > max_bytes:
            raise PageError("The AI response was too large.")
        try:
            return json.loads(body)
        except ValueError as error:
            raise PageError("The AI endpoint returned an unreadable response.") from error

    def complete(self, payload, timeout, *, allow_truncated=False):
        response = self.request_json("chat/completions", payload=payload, timeout=timeout)
        try:
            choice = response["choices"][0]
            message = choice["message"]
            finish = choice.get("finish_reason")
            if isinstance(message, dict) and finish != "content_filter" and (allow_truncated or finish != "length"):
                return message
        except (KeyError, TypeError, IndexError):
            pass
        raise PageError("The AI endpoint didn’t return a complete Chat Completions response.")

    @staticmethod
    def run_read(gateway, call):
        try:
            function = call["function"]
            name = function["name"]
            if call.get("type") != "function" or name not in ("daylist_source_tools", "daylist_read_source"):
                raise ValueError
            arguments = json.loads(function["arguments"])
            if not isinstance(arguments, dict):
                raise ValueError
            return gateway.handle({"tool": name, "arguments": arguments})
        except (KeyError, ValueError, TypeError, RuntimeError, PageError):
            return {"error": "The read failed or was not permitted. Use only verified reads on the selected source."}

    @staticmethod
    def task_json(content):
        if isinstance(content, str):
            text = content.strip()
            if text.startswith("```") and text.endswith("```"):
                text = text.partition("\n")[2][:-3].strip()
            try:
                value = json.loads(text)
                if isinstance(value, dict):
                    return value
            except ValueError:
                pass
        raise PageError("The model didn’t return a JSON task list. Check the selected model.")


CLAUDE_URL = "https://api.anthropic.com/v1"
GEMINI_URL = "https://generativelanguage.googleapis.com/v1beta/openai"


class GeminiAIClient(CustomAIClient):
    assistant_fields = CustomAIClient.assistant_fields + ("extra_content",)

    def __init__(self, config):
        super().__init__({**config, "baseURL": GEMINI_URL})


class ClaudeAIClient(CustomAIClient):
    assistant_fields = ("claude_content",)
    supports_completion_token_limit = False

    def __init__(self, config):
        super().__init__({**config, "baseURL": CLAUDE_URL})
        self.headers.pop("Authorization", None)
        self.headers["x-api-key"] = config["apiKey"]
        self.headers["anthropic-version"] = "2023-06-01"
        workspace = config.get("workspaceID")
        if workspace is not None:
            if not isinstance(workspace, str) or not re.fullmatch(r"[A-Za-z0-9_-]{1,128}", workspace):
                raise PageError("Enter a valid Claude workspace ID.", recovery="blocked")
            self.headers["anthropic-workspace-id"] = workspace

    def list_models(self):
        params = {"limit": 100}
        ids, cursors = set(), set()
        deadline = time.monotonic() + 20
        for _ in range(8):
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise PageError("The Claude model list timed out.", recovery="retry")
            response = self.request_json("models?" + urlencode(params), timeout=remaining)
            ids.update(self.model_ids(response))
            if not response.get("has_more"):
                return self.sorted_models(ids)
            cursor = response.get("last_id")
            if not isinstance(cursor, str) or not cursor or cursor in cursors:
                break
            cursors.add(cursor)
            params["after_id"] = cursor
        raise PageError("Claude returned an incomplete model list. Enter a model ID manually.", recovery="blocked")

    def complete(self, payload, timeout, *, allow_truncated=False):
        response = self.request_json("messages", payload=self.messages_request(payload), timeout=timeout)
        blocks = response.get("content") if isinstance(response, dict) else None
        if not isinstance(blocks, list) or any(not isinstance(block, dict) for block in blocks):
            raise PageError("Claude didn’t return a valid Messages response.")
        stop = response.get("stop_reason")
        if stop == "refusal" or (stop == "max_tokens" and not allow_truncated):
            raise PageError("Claude didn’t return a complete Messages response.")
        text = "".join(block["text"] for block in blocks
                       if block.get("type") == "text" and isinstance(block.get("text"), str))
        calls = [
            {"id": block.get("id"), "type": "function", "function": {
                "name": block.get("name"), "arguments": json.dumps(block.get("input"))
            }}
            for block in blocks if block.get("type") == "tool_use"
        ]
        # Replay Claude's complete assistant message, including any signed thinking blocks.
        return {"content": text, "tool_calls": calls, "claude_content": blocks}

    @staticmethod
    def messages_request(payload):
        messages = []
        request = {"model": payload["model"], "max_tokens": payload.get("max_tokens", 8192), "messages": messages}
        for message in payload["messages"]:
            role = message["role"]
            if role == "system":
                request["system"] = message["content"]
            elif role == "tool":
                result = {"type": "tool_result", "tool_use_id": message["tool_call_id"], "content": message["content"]}
                # A single Claude user message must contain all results for the preceding assistant turn.
                if messages[-1]["role"] == "user":
                    messages[-1]["content"].append(result)
                else:
                    messages.append({"role": "user", "content": [result]})
            else:
                messages.append({"role": role, "content": message.get("claude_content", message.get("content"))})
        if "tools" in payload:
            request["tools"] = [{
                "name": tool["function"]["name"], "description": tool["function"]["description"],
                "input_schema": tool["function"]["parameters"],
            } for tool in payload["tools"]]
        return request


def model_client(config):
    provider = config.get("provider", "custom")
    if provider == "custom":
        return CustomAIClient(config)
    if provider not in ("claude", "gemini"):
        raise PageError("Choose a supported AI provider in Settings.", recovery="blocked")
    if not config.get("apiKey"):
        raise PageError(f"Enter a {provider.title()} API key.", recovery="blocked")
    return ClaudeAIClient(config) if provider == "claude" else GeminiAIClient(config)
