"""OpenAI-compatible models and inference at the user's configured endpoint."""
import http.client
import json
import ssl
import time
from urllib.error import HTTPError, URLError
from urllib.parse import urlsplit
from urllib.request import HTTPRedirectHandler, ProxyHandler, Request, build_opener

from source_paging import PageError


class NoRedirects(HTTPRedirectHandler):
    # A redirect must not forward either source text or the endpoint's API key.
    def redirect_request(self, *args, **kwargs):
        return None


class CustomAIClient:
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
            raise PageError("Check the custom base URL, model, and API key in Settings → AI provider.",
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
        models = response.get("data") if isinstance(response, dict) else None
        if not isinstance(models, list):
            raise PageError("The endpoint returned an unreadable model list. Enter a model ID manually.",
                            recovery="blocked")
        identifiers = {item["id"].strip() for item in models if isinstance(item, dict)
                       and isinstance(item.get("id"), str) and item["id"].strip()}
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
            if not isinstance(error.__cause__, HTTPError) or error.__cause__.code not in (400, 422):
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
                raise PageError("The custom AI provider timed out.", recovery="retry")
            message = self.complete(request, timeout=min(90, remaining))
            calls = message.get("tool_calls") or []
            if not calls:
                return self.task_json(message.get("content"))
            if not gateway or not isinstance(calls, list) or len(calls) > 16:
                raise PageError("The custom model returned unexpected tool calls. Check the selected model.")
            allowed_fields = ("content", "tool_calls", "reasoning_content", "reasoning_details")
            messages.append({**{field: message[field] for field in allowed_fields if field in message},
                             "role": "assistant"})
            for call in calls:
                if not isinstance(call, dict) or not isinstance(call.get("id"), str) or not call["id"]:
                    raise PageError("The custom model returned a tool call without an ID.")
                response = self.run_read(gateway, call)
                messages.append({"role": "tool", "tool_call_id": call["id"],
                                 "content": json.dumps(response, ensure_ascii=False)})
        raise PageError("The custom model reached the source-tool limit. Try a model that supports tool calling.")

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
                detail = "The custom AI provider rejected access. Check the API key and its model permissions."
            elif status == 402:
                detail = "The custom AI provider declined the request. Check the account’s quota or billing."
            elif route == "models" and status in (404, 405, 501):
                detail = "The endpoint doesn’t provide a model list. Enter a model ID manually."
            elif 300 <= status < 400:
                detail = "The custom AI endpoint redirected the request. Enter its final base URL."
            elif status in (408, 429) or 500 <= status < 600:
                raise PageError(f"The custom AI provider is temporarily unavailable (HTTP {status}).",
                                recovery="retry") from error
            else:
                detail = f"The custom AI provider rejected the request (HTTP {status}). Check the base URL and model."
            raise PageError(detail, recovery="blocked") from error
        except URLError as error:
            if isinstance(error.reason, ssl.SSLCertVerificationError):
                raise PageError("Daylist couldn’t verify the custom AI endpoint’s TLS certificate.",
                                recovery="blocked") from error
            raise PageError("Daylist couldn’t reach the custom AI endpoint.", recovery="retry") from error
        except (OSError, http.client.HTTPException) as error:
            raise PageError("The custom AI endpoint stopped responding.", recovery="retry") from error
        if len(body) > max_bytes:
            raise PageError("The custom AI response was too large.")
        try:
            return json.loads(body)
        except ValueError as error:
            raise PageError("The custom AI endpoint returned an unreadable response.") from error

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
        raise PageError("The custom AI endpoint didn’t return a complete Chat Completions response.")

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
        raise PageError("The custom model didn’t return a JSON task list. Check the selected model.")
