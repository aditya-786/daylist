import datetime
import json
import sys
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).parents[1] / "Sources/Daylist/Resources"))
import daylist_bridge as bridge
import production_reviews as reviews


REPO = "studio/example"
RUN = "https://github.com/studio/example/actions/runs/1234"
SHA = "a" * 40
VIEWER = 7


def notice(number="1234", env="prod"):
    return (f"From: GitHub <notifications@github.com>\nSubject: Deployment review in {REPO}\n\n"
            f"Review pending deployments: https://github.com/{REPO}/actions/runs/{number}\n\nProd: {env} is waiting for your review")


class ProductionReviewsTests(unittest.TestCase):
    def fixtures(self):
        run = {"id": 1234, "repository": {"full_name": REPO}, "head_sha": SHA, "pull_requests": [],
               "actor": {"id": VIEWER}, "triggering_actor": {"id": VIEWER}}
        pr = {"number": 12, "merged": True, "merged_at": "2026-11-18T10:00:00Z", "merge_commit_sha": SHA,
              "base": {"repo": {"full_name": REPO}}, "user": {"id": VIEWER}, "merged_by": {"id": 13}}
        return {f"repos/{REPO}/actions/runs/1234": run, f"repos/{REPO}/commits/{SHA}/pulls?per_page=100": [{"number": 12}],
                f"repos/{REPO}/pulls/12": pr}

    def test_only_actual_merger_of_exact_deployed_commit_qualifies(self):
        records = self.fixtures()
        pr = records[f"repos/{REPO}/pulls/12"]
        self.assertEqual(reviews.ownership(RUN, VIEWER, records.__getitem__), "other")
        pr["merged_by"] = {"id": VIEWER}
        pr["user"] = {"id": 13}
        self.assertEqual(reviews.ownership(RUN, VIEWER, records.__getitem__), "mine")
        for field, changed in [("merged", False), ("merged_at", None), ("merge_commit_sha", "b" * 40),
                               ("merged_by", None), ("number", 54), ("base", {"repo": {"full_name": "other/repo"}})]:
            with self.subTest(field=field), patch.dict(pr, {field: changed}):
                self.assertEqual(reviews.ownership(RUN, VIEWER, records.__getitem__), "unverified")
        records[f"repos/{REPO}/commits/{SHA}/pulls?per_page=100"] = []
        self.assertEqual(reviews.ownership(RUN, VIEWER, records.__getitem__), "unverified")
        records[f"repos/{REPO}/actions/runs/1234"]["head_commit"] = {"message": "Update service (#12)"}
        self.assertEqual(reviews.ownership(RUN, VIEWER, records.__getitem__), "mine")
        pr["merge_commit_sha"] = "f" * 40
        self.assertEqual(reviews.ownership(RUN, VIEWER, records.__getitem__), "unverified")

    def test_notifications_in_one_thread_have_stable_per_run_ids_and_keep_old_decisions(self):
        def unit(text):
            return {"source": "gmail", "url": "https://mail.google.com/mail/u/?authuser=me%40example.org#all/t",
                    "text": text, "context": "", "identity": {"email": "me@example.org"}}
        units = [unit(notice()), unit(notice("5678"))]
        prior = [{"id": "legacy", "source": "gmail", "sourceURL": units[0]["url"], "title": "Review production deployment",
                  "detail": "GitHub Actions run 1234 is waiting for review.", "evidence": "Prod: prod is waiting for your review",
                  "state": "done"}]
        infer = Mock(side_effect=AssertionError("Structured deployment notifications need no model"))
        accepted, tasks = bridge.review_batch(units, prior, datetime.datetime.now(), infer)
        self.assertEqual(accepted, {0, 1})
        self.assertEqual({t["deploymentRunURL"] for t in tasks}, {RUN, RUN.replace("1234", "5678")})
        self.assertEqual(tasks[0]["id"], "legacy")
        self.assertNotEqual(tasks[1]["id"], "legacy")
        self.assertEqual(bridge.review_batch(units, prior, datetime.datetime.now(), infer)[1], tasks)
        for env in ("stage", "pre-prod", "non-production", "app_store"):
            self.assertIsNone(reviews.task_from_notice(unit(notice(env=env)), []))
        self.assertIsNone(reviews.task_from_notice(unit(notice().replace("notifications@github.com", "someone@example.org")), []))

    def test_recover_legacy_run_from_correct_mailbox_and_exact_notification(self):
        gateway = Mock()
        accounts = [{"link_id": "work", "profile_email": "me@work.example"}, {"link_id": "home", "profile_email": "me@gmail.com"}]
        tool = {"name": "gmail.batch_read_email_threads", "inputSchema": {"properties": {"link_id": {"description": json.dumps(accounts)}}}}
        gateway.catalog = {"gmail": {tool["name"]: tool}}
        def mail(number):
            header, body = notice(number).split("\n\n", 1)
            return {"headers": dict(line.lower().split(": ", 1) for line in header.splitlines()), "text": body}
        gateway.fetch.return_value = {"structuredContent": {"responses": [{"id": "abc", "messages": [mail("1234"), mail("5678")]}]}}
        base = {"source": "gmail", "sourceURL": "https://mail.google.com/mail/u/?authuser=me%40work.example#all/abc",
                "title": "Review production deployment", "detail": ""}
        candidates = [{**base, "key": "known", "detail": "Review run 1234."}, {**base, "key": "ambiguous"},
                      {**base, "key": "two", "detail": "Review runs 1234 and 5678."}]
        self.assertEqual(reviews.legacy_mail_runs(gateway, candidates, lambda value, limit: value), {"known": RUN})
        self.assertEqual(gateway.fetch.call_args.args[2]["link_id"], "work")
        self.assertEqual(gateway.fetch.call_args.args[2]["thread_ids"], ["abc"])

    def test_cli_for_a_different_account_is_never_used_for_repository_reads(self):
        gateway = Mock()
        gateway.fetch.side_effect = [{"structuredContent": {"id": VIEWER}}, {"structuredContent": {"content": "{\"id\": 1}"}}]
        with patch.object(reviews, "gh_read", return_value={"id": 99}) as cli:
            viewer, read = reviews.github_reader(gateway)
            self.assertEqual(viewer, VIEWER)
            self.assertEqual(read("repos/studio/example/pulls/1"), {"id": 1})
            cli.assert_called_once_with("user")

    def test_unavailable_run_and_duplicate_requests_are_bounded_and_fail_closed(self):
        candidates = [{"key": name, "runURL": RUN, "source": "slack"} for name in ("one", "two")]
        with patch.object(reviews, "github_reader", return_value=(VIEWER, Mock())), patch.object(reviews, "ownership", side_effect=ValueError()) as lookup:
            results = reviews.verify_candidates(Mock(), candidates, Mock())["decisions"]
            self.assertEqual([d["ownership"] for d in results], ["unverified", "unverified"])
            self.assertEqual(lookup.call_count, 1)
