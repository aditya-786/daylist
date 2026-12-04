"""Read-only Gmail and Slack adapters. Search pages contain references, never acknowledgements."""
import datetime as dt
import hashlib
import json
import re
from urllib.parse import parse_qs, quote, urlsplit


class PageError(Exception):
    def __init__(self, message, invalid_cursor=False, recovery="stalled"):
        super().__init__(message)
        self.invalid_cursor = invalid_cursor
        self.recovery = recovery


def provider_error(value):
    text = str(value).lower()
    expired = (("cursor" in text or "page token" in text or "pagetoken" in text or "page_token" in text)
               and any(word in text for word in ("invalid", "expired", "stale", "not valid")))
    if expired:
        return PageError("The provider's page token expired.", invalid_cursor=True)
    if any(word in text for word in ("rate_limit", "ratelimit", "rate limit", "too many requests", "429",
                                     "usage limit", "usage_limit")):
        return PageError("The service has temporarily limited requests.", recovery="retry")
    if any(word in text for word in ("invalid_auth", "not_authed", "invalid_grant", "token_revoked", "missing_scope",
                                     "unauthorized", "authentication required", "permission denied", "reconnect")):
        return PageError("Check the account's access in Connections.", recovery="blocked")
    if any(word in text for word in ("timeout", "timed out", "connection reset", "offline", "network",
                                     "connection refused", "disconnected", "connection closed", "codex stopped",
                                     "temporarily unavailable", "service unavailable", "bad gateway",
                                     "502", "503", "504", "failed to connect", "error sending request")):
        return PageError("The service could not be reached.", recovery="retry")
    return PageError("A source read failed.")


def payload(response):
    if response.get("isError"):
        raise provider_error(response.get("content"))
    value = response.get("structuredContent")
    if not isinstance(value, dict):
        for part in response.get("content", []):
            try:
                candidate = json.loads(part.get("text", ""))
            except ValueError:
                continue
            if isinstance(candidate, dict):
                value = candidate
                break
    if not isinstance(value, dict):
        raise PageError("The connector returned an unreadable response.")
    if value.get("error") or value.get("ok") is False:
        raise provider_error(value)
    return value


def account_options(schema):
    field = schema.get("properties", {}).get("link_id")
    if field is None:
        return [{}]
    # The Codex connector publishes linked accounts in this schema field.
    ids = field.get("enum") or re.findall(r'"link_id"\s*:\s*"([^"]+)"', field.get("description", ""))
    if not ids:
        raise PageError("The connector did not identify its linked accounts. Check Connections.", recovery="blocked")
    return [{"link_id": link} for link in dict.fromkeys(ids)]


def linked_mailboxes(schema):
    """Read display metadata supplied with Google's account selector, without opening a mailbox."""
    field = schema.get("properties", {}).get("link_id") or {}
    description = field.get("description") or ""
    decoder = json.JSONDecoder()
    accounts = {}
    for start in re.finditer(r"\{", description):
        try:
            item, _ = decoder.raw_decode(description, start.start())
        except ValueError:
            continue
        link, email = item.get("link_id"), item.get("profile_email")
        if not isinstance(link, str) or not isinstance(email, str) or not re.fullmatch(r"[^\s@/?#]+@[^\s@/?#]+", email):
            continue
        account = {"email": email.lower()}
        words = set(re.findall(r"[a-z]+", str(item.get("link_name") or "").lower()))
        tags = words.intersection(("personal", "work"))
        if len(tags) == 1:
            account["suggestedWorkspace"] = tags.pop()
        accounts[link] = account
    return accounts


def slack_cursor(data, kind):
    info = data.get("pagination_info")
    if isinstance(info, str):
        match = re.search(r"\bcursor(?:\s+parameter)?\s*[:=]?\s*[\x60'\"]([^\x60'\"\s]+)[\x60'\"]", info, re.I)
        if match:
            return match.group(1)
        if re.search(r"\b(no more (?:pages|messages|results)|end of results|no next page)\b", info, re.I):
            return None
    meta = data.get("response_metadata")
    if isinstance(meta, dict) and "next_cursor" in meta:
        value = meta["next_cursor"]
        if isinstance(value, str) and (value or data.get("has_more") is not True):
            return value or None
    if data.get("has_more") is False and not info:
        return None
    raise PageError("Slack did not confirm whether its " + kind + " has another page.")


def slack_ref(permalink):
    try:
        parts = urlsplit(permalink)
        port = parts.port
    except ValueError as error:
        raise PageError("A Slack search result had an invalid message link.") from error
    host = parts.hostname or ""
    match = re.fullmatch(r"/archives/([CDG][A-Z0-9]+)/p(\d{11,})/?", parts.path)
    if (parts.scheme != "https" or not host.endswith(".slack.com") or parts.username
            or parts.password or port or not match):
        raise PageError("A Slack search result had no usable message link.")
    channel, digits = match.groups()
    ts = parse_qs(parts.query).get("thread_ts", [digits[:-6] + "." + digits[-6:]])[0]
    if not re.fullmatch(r"\d+\.\d{6}", ts):
        raise PageError("A Slack thread timestamp was unreadable.")
    return {"key": channel + ":" + ts,
            "url": "https://" + host + "/archives/" + channel + "/p" + ts.replace(".", "")}


def slack_search_page(data):
    cursor = slack_cursor(data, "search")
    results = data.get("results")
    if not isinstance(results, str):
        raise PageError("Slack did not return the expected message search results.")
    if re.fullmatch(r"(?:# Search Results for:[^\n]*\n\s*)?No results found\.\s*", results.strip(), re.I):
        return [], cursor
    section = re.search(r"^## Messages \((\d+) results?\)\s*$", results, re.M | re.I)
    if not section:
        raise PageError("Slack did not return a message count.")
    blocks = re.split(r"(?m)^### Result \d+ of \d+\s*$", results[section.end():])[1:]
    if len(blocks) != int(section.group(1)):
        raise PageError("Slack returned an incomplete search page.")
    refs = []
    for block in blocks:
        headers = re.split(r"(?m)^Text:\s*", block, maxsplit=1)[0]
        link = re.search(r"(?m)^Permalink:\s*(?:\[link\]\()?((?:https://)[^\s)]+)", headers)
        if not link:
            raise PageError("Slack did not provide a permalink for every match.")
        permalink = link.group(1)
        ref = slack_ref(permalink)
        # A new reply and its parent share a review URL but have different search hits.
        ref["matchID"] = urlsplit(permalink).path.rstrip("/")
        refs.append(ref)
    return refs, cursor


class AccountReader:
    def __init__(self, gateway, source, options, compact_mail):
        self.gateway, self.source, self.options = gateway, source, options
        self.compact_mail = compact_mail
        self.thread_pages = {}

    def read(self, name, **arguments):
        try:
            response = self.gateway.fetch(self.source, self.source + "." + name, {**arguments, **self.options})
        except RuntimeError as error:
            raise provider_error(error) from error
        return payload(response)

    def identify(self):
        if self.source == "gmail":
            result = self.read("get_profile")
            address = result.get("email") or result.get("emailAddress")
            if not address or "@" not in address:
                raise PageError("Gmail did not return the connected account's address.")
            self.email = address
            self.identity = {"email": address, "name": result.get("name", "")}
            identity_key = result.get("id") or address.casefold()
            kinds = ["mail"]
        else:
            result = self.read("slack_read_user_profile", response_format="detailed")
            profile = result.get("result", "")
            fields = dict(re.findall(r"(?m)^([\w ]+):[ \t]*([^\n]*)", profile))
            self.user = fields.get("User ID", "").strip()
            if not re.fullmatch(r"[UW][A-Z0-9]+", self.user):
                raise PageError("Slack did not identify the signed-in user.")
            self.identity = {k: fields[k] for k in ("User ID", "Username", "Real Name", "Display Name") if k in fields}
            identity_key = self.user + "/" + fields.get("Organization Name", "")
            kinds = ["mentions", "direct", "sent"]
        account = self.options.get("link_id", "") + "/" + identity_key
        account_key = hashlib.sha256(account.encode()).hexdigest()[:24]
        return [(account_key + "/" + kind, kind) for kind in kinds]

    def search(self, kind, position):
        start, end, cursor = position["start"], position["end"], position.get("cursor")
        if self.source == "gmail":
            params = {"query": "after:%d before:%d -in:spam -in:trash -in:drafts" % (start - 1, end),
                      "max_results": 20}
            if cursor:
                params["next_page_token"] = cursor
            data = self.read("search_email_ids", **params)
            ids = data.get("message_ids")
            token = data.get("next_page_token")
            if (not isinstance(ids, list) or not all(isinstance(i, str) and i for i in ids)
                    or (token is not None and not isinstance(token, str))
                    or (data.get("has_more") and not token)):
                raise PageError("Gmail did not return a usable search page.")
            return [{"key": i} for i in ids], token or None
        # The connector requires a filter or a keyword. The epoch bounds pin the
        # exact window, including when date modifiers use a different time zone.
        loose_date = dt.date.fromtimestamp(start - 2 * 86400).isoformat()
        args = {"filters": "after:" + loose_date, "after": str(start), "before": str(end),
                "content_types": "messages", "sort": "timestamp", "sort_dir": "desc",
                "limit": 12, "include_context": False, "include_bots": True, "response_format": "detailed"}
        if kind == "direct":
            args["channel_types"] = "im,mpim"
        elif kind == "mentions":
            args["keywords"] = ["<@" + self.user + ">"]
        elif kind == "sent":
            args["filters"] = "from:<@" + self.user + ">"
        if cursor:
            args["cursor"] = cursor
        return slack_search_page(self.read("slack_search_public_and_private", **args))

    def documents(self, refs, position):
        """Return full primary text, optional bounded context and a trusted link for each item read."""
        if self.source == "slack":
            item = refs[0]
            page = (item["key"], position["end"], item.get("replyCursor"))
            if page in self.thread_pages:
                return self.thread_pages[page]
            channel, parent = item["key"].split(":")
            args = {"channel_id": channel, "message_ts": parent, "latest": "%d.000000" % position["end"],
                    "limit": 40, "response_format": "detailed"}
            if item.get("replyCursor"):
                args["cursor"] = item["replyCursor"]
            data = self.read("slack_read_thread", **args)
            text = data.get("messages")
            if not isinstance(text, str) or not re.search(r"(?mi)^(=== (?:PARENT MESSAGE|REPL(?:Y|IES))\b|Message TS:\s*\d+\.\d+)", text):
                raise PageError("Slack did not return the thread text.")
            documents = {item["key"]: (text, "", item["url"], slack_cursor(data, "thread"))}
            self.thread_pages[page] = documents
            return documents

        ids = [item["key"] for item in refs]
        messages = self.read("batch_read_email", message_ids=ids).get("responses")
        if not isinstance(messages, list):
            raise PageError("Gmail did not return the requested messages.")
        primary = {m["id"]: self.compact_mail(m, limit=None) for m in messages
                   if isinstance(m, dict) and m.get("id") in ids and isinstance(m.get("payload"), dict)}
        threads = list(dict.fromkeys(m["thread_id"] for m in primary.values() if m.get("thread_id")))
        if not threads:
            return {}
        conversations = self.read("batch_read_email_threads", thread_ids=threads, max_messages=4).get("responses")
        if not isinstance(conversations, list):
            raise PageError("Gmail did not return thread context.")
        context = {t["id"]: t["messages"] for t in conversations if isinstance(t, dict)
                   and t.get("id") in threads and isinstance(t.get("messages"), list) and t["messages"]}
        documents = {}
        for key, message in primary.items():
            thread = message.get("thread_id")
            if thread not in context:
                continue  # Omitted IDs stay queued.
            header = "\n".join(k.title() + ": " + str(v) for k, v in message["headers"].items())
            text = header + "\n\n" + message["text"]
            if not message["text"] and message["snippet"]:
                # A nonempty snippet alone cannot establish that the readable body was reviewed.
                continue
            replies = []
            for reply in context[thread]:
                if reply.get("id") == key:
                    continue
                compact = self.compact_mail(reply, limit=1000)
                replies.append(str(compact.get("headers", {}).get("from", "")) + ": " + compact.get("text", "")[:900])
            url = "https://mail.google.com/mail/u/?authuser=" + quote(self.email, safe="") + "#all/" + quote(thread, safe="")
            documents[key] = (text, "\n".join(replies), url, None)
        return documents
