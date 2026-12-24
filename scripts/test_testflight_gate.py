"""Gate tests for scripts/testflight.sh. Addresses here are placeholders."""

import json
import os
import subprocess
import tempfile
import unittest
from contextlib import redirect_stdout
from io import BytesIO, StringIO
from pathlib import Path
from unittest.mock import Mock, patch
from urllib.error import HTTPError

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "scripts" / "testflight.sh"
PROJECT = ROOT / "project.yml"

OWNER = "owner@example.invalid"
EXTRA = "extra@example.invalid"
OTHER = "other@example.invalid"
STRANGER = "stranger@example.invalid"
KEY_ID = "TESTKEYID12"
ISSUER = "00000000-0000-0000-0000-000000000000"
KEY_PATH = "/Users/example/.appstoreconnect/private_keys/AuthKey_TESTKEYID12.p8"


def beta_group(group_id, name, internal):
    return {"id": group_id, "attributes": {"name": name, "isInternalGroup": internal}}


def load_asc():
    text = SCRIPT.read_text()
    start = text.index("def allow_write")
    begin = text.rindex("<<'PY'\n", 0, start) + len("<<'PY'\n")
    end = text.index("\nPY\n", start)
    namespace = {"__name__": "testflight_asc"}
    exec(compile(text[begin:end], "scripts/testflight.sh", "exec"), namespace)
    return namespace


class TestFlightGateTests(unittest.TestCase):
    def setUp(self):
        for name in (
            "ASC_OWNER_EMAIL",
            "ASC_EXTRA_TESTER_EMAILS",
            "ASC_KEY_ID",
            "ASC_ISSUER_ID",
            "ASC_KEY_PATH",
        ):
            os.environ.pop(name, None)
        os.environ["ASC_OWNER_EMAIL"] = OWNER
        os.environ["ASC_EXTRA_TESTER_EMAILS"] = EXTRA
        os.environ["ASC_KEY_ID"] = KEY_ID
        os.environ["ASC_ISSUER_ID"] = ISSUER
        os.environ["ASC_KEY_PATH"] = KEY_PATH
        self.ns = load_asc()
        self.owner, self.extras = self.ns["allowed_tester_emails"]()
        gate = self.ns["allow_write"].gate
        gate.clear()
        gate.update(
            {
                "app_id": "app-1",
                "group_id": "group-1",
                "build_id": "build-1",
                "allowed_emails": [self.owner.casefold(), *[item.casefold() for item in self.extras]],
                "identities": {
                    self.owner.casefold(): {"first": "Owner", "last": "Example"},
                    self.extras[0].casefold(): {"first": "Extra", "last": "Example"},
                },
                "tester_ids": ["tester-owner", "tester-extra"],
            }
        )

    def allow(self, method, path, purpose, body):
        result = self.ns["allow_write"](method, path, purpose, body)
        self.assertNotIn("@", result)
        self.assertNotIn(KEY_ID, result)
        self.assertNotIn(ISSUER, result)
        return result

    def refused(self, method, path, purpose, body):
        with self.assertRaises(SystemExit) as caught:
            self.ns["allow_write"](method, path, purpose, body)
        message = str(caught.exception)
        self.assertNotIn("@", message)
        self.assertNotIn(KEY_ID, message)
        self.assertNotIn(ISSUER, message)
        self.assertIn("refused", message)
        return message

    def _tester_body(self, email, first, last, group="group-1"):
        return {
            "data": {
                "type": "betaTesters",
                "attributes": {"email": email, "firstName": first, "lastName": last},
                "relationships": {
                    "betaGroups": {"data": [{"type": "betaGroups", "id": group}]}
                },
            }
        }

    def test_owner_and_extra_creates_are_allowed(self):
        owner = self.allow(
            "POST",
            "/v1/betaTesters",
            "beta-tester",
            self._tester_body(OWNER, "Owner", "Example"),
        )
        extra = self.allow(
            "POST",
            "/v1/betaTesters",
            "beta-tester",
            self._tester_body("Extra@Example.invalid", "Extra", "Example"),
        )
        self.assertEqual(owner, "beta-tester group=group-1")
        self.assertEqual(extra, "beta-tester group=group-1")

    def test_stranger_and_mismatched_tester_are_refused(self):
        self.refused(
            "POST",
            "/v1/betaTesters",
            "beta-tester",
            self._tester_body(STRANGER, "Strange", "Person"),
        )
        self.refused(
            "POST",
            "/v1/betaTesters",
            "beta-tester",
            self._tester_body(OWNER, "Extra", "Example"),
        )
        body = self._tester_body(OWNER, "Owner", "Example")
        body["data"]["attributes"]["role"] = "ADMIN"
        self.refused("POST", "/v1/betaTesters", "beta-tester", body)
        body = self._tester_body(OWNER, "Owner", "Example")
        body["data"]["relationships"]["betaGroups"]["data"].append(
            {"type": "betaGroups", "id": "group-2"}
        )
        self.refused("POST", "/v1/betaTesters", "beta-tester", body)

    def test_membership_allows_one_configured_tester(self):
        path = "/v1/betaGroups/group-1/relationships/betaTesters"
        owner = self.allow(
            "POST",
            path,
            "tester-membership",
            {"data": [{"type": "betaTesters", "id": "tester-owner"}]},
        )
        extra = self.allow(
            "POST",
            path,
            "tester-membership",
            {"data": [{"type": "betaTesters", "id": "tester-extra"}]},
        )
        self.assertIn("count=1", owner)
        self.assertIn("count=1", extra)
        self.refused(
            "POST",
            path,
            "tester-membership",
            {"data": [{"type": "betaTesters", "id": "tester-stranger"}]},
        )
        self.refused(
            "POST",
            path,
            "tester-membership",
            {
                "data": [
                    {"type": "betaTesters", "id": "tester-owner"},
                    {"type": "betaTesters", "id": "tester-extra"},
                ]
            },
        )
        self.refused("POST", path, "tester-membership", {"data": []})
        reverse = self.allow(
            "POST",
            "/v1/betaTesters/tester-owner/relationships/betaGroups",
            "tester-membership",
            {"data": [{"type": "betaGroups", "id": "group-1"}]},
        )
        self.assertIn("count=1", reverse)
        self.refused(
            "POST",
            "/v1/betaTesters/tester-stranger/relationships/betaGroups",
            "tester-membership",
            {"data": [{"type": "betaGroups", "id": "group-1"}]},
        )
        self.refused(
            "POST",
            "/v1/betaTesters/tester-owner/relationships/betaGroups",
            "tester-membership",
            {"data": [{"type": "betaGroups", "id": "group-2"}]},
        )

    def test_other_account_writes_are_refused(self):
        self.refused(
            "POST",
            "/v1/certificates",
            "certificate",
            {"data": {"type": "certificates"}},
        )
        self.refused(
            "POST",
            "/v1/betaGroups",
            "beta-group-owner",
            {
                "data": {
                    "type": "betaGroups",
                    "attributes": {"name": "External", "isInternalGroup": False},
                    "relationships": {"app": {"data": {"type": "apps", "id": "app-1"}}},
                }
            },
        )
        created = self.allow(
            "POST",
            "/v1/betaGroups",
            "beta-group-owner",
            {
                "data": {
                    "type": "betaGroups",
                    "attributes": {"name": "Owner", "isInternalGroup": True},
                    "relationships": {"app": {"data": {"type": "apps", "id": "app-1"}}},
                }
            },
        )
        self.assertEqual(created, "beta-group-owner name=Owner")
        assigned = self.allow(
            "POST",
            "/v1/betaGroups/group-1/relationships/builds",
            "build-assignment",
            {"data": [{"type": "builds", "id": "build-1"}]},
        )
        self.assertIn("build=build-1", assigned)
        self.refused(
            "POST",
            "/v1/betaGroups/group-1/relationships/builds",
            "build-assignment",
            {"data": [{"type": "builds", "id": "build-2"}]},
        )

    def test_existing_distribution_requires_both_groups_before_any_write(self):
        owner = beta_group("group-1", "Owner", True)
        external = beta_group("group-2", "Friends & Family", False)
        for groups, missing in (
            ([external], "internal group named Owner"),
            ([owner, owner, external], "internal group named Owner"),
            ([owner], "external group named Friends & Family"),
            ([owner, external, external], "external group named Friends & Family"),
            (
                [owner, beta_group("group-2", "Friends & Family", True)],
                "external group named Friends & Family",
            ),
        ):
            with self.subTest(groups=groups), patch.dict(
                self.ns, get_all=Mock(return_value=groups), request=Mock()
            ):
                with self.assertRaisesRegex(SystemExit, missing):
                    self.ns["distribute_existing"]("app-1", {"id": "build-1"})
                self.ns["request"].assert_not_called()
                self.refused(
                    "PATCH", "/v1/builds/build-1", "build-compliance",
                    {"data": {
                        "type": "builds", "id": "build-1",
                        "attributes": {"usesNonExemptEncryption": False},
                    }},
                )

    def test_existing_distribution_assigns_both_groups_and_submits_only_if_required(self):
        groups = [
            beta_group("group-1", "Owner", True),
            beta_group("group-2", "Friends & Family", False),
        ]
        build = {
            "id": "build-1",
            "attributes": {"processingState": "VALID", "usesNonExemptEncryption": False},
        }
        paths = [
            "/v1/betaGroups/group-1/relationships/builds",
            "/v1/betaGroups/group-2/relationships/builds",
        ]
        review_path = "/v1/betaAppReviewSubmissions"
        for state, submit, pending in (
            ("READY_FOR_BETA_SUBMISSION", True, False),
            ("READY_FOR_BETA_SUBMISSION", True, True),
            ("IN_BETA_TESTING", False, False),
        ):
            with self.subTest(state=state, pending=pending):
                writes = []

                def request(method, path, purpose=None, body=None):
                    if method == "GET":
                        if path == "/v1/apps/app-1/betaGroups?limit=200":
                            return {"data": groups}
                        if path == "/v1/builds/build-1?include=betaAppReviewSubmission,buildBetaDetail":
                            if review_path in writes and not pending:
                                return {"included": [{
                                    "type": "betaAppReviewSubmissions",
                                    "attributes": {"betaReviewState": "WAITING_FOR_REVIEW"},
                                }]}
                            return {"included": [{
                                "type": "buildBetaDetails",
                                "attributes": {"externalBuildState": state},
                            }]}
                        relationship, _, _ = path.partition("?")
                        self.assertIn(relationship, paths)
                        return {"data": [{"id": "build-1"}] if relationship in writes else []}
                    self.allow(method, path, purpose, body)
                    writes.append(path)
                    if path == review_path and pending:
                        return {"pending_review": True}
                    return {}

                with patch.dict(
                    self.ns,
                    request=request,
                    release_document=Mock(return_value=("tech.escape.hanzi", "0.0.1", "123")),
                    find_app=Mock(return_value=[{"id": "app-1"}]),
                    find_build=Mock(return_value=[build]),
                ):
                    self.ns["cmd_distribute"]()
                    expected = paths + ([review_path] if submit else [])
                    self.assertEqual(writes, expected)
                    self.ns["cmd_distribute"]()
                    if pending:
                        expected.append(review_path)
                    self.assertEqual(writes, expected)
                    with redirect_stdout(StringIO()) as output:
                        self.ns["cmd_status"](False)
                    review = state if pending else ("WAITING_FOR_REVIEW" if submit else "NOT_REQUIRED")
                    expected_status = [
                        "status: bundle tech.escape.hanzi version 0.0.1 build 123 processingState VALID",
                        "status: Owner assigned: yes",
                        "status: Friends & Family assigned: yes",
                        f"status: beta review state: {review}",
                    ]
                    if pending:
                        expected_status.append("status: TestFlight beta review submission pending")
                    self.assertEqual(output.getvalue().splitlines(), expected_status)

    def test_existing_distribution_gate_restricts_targets_and_payloads(self):
        gate = self.ns["allow_write"].gate
        gate["existing_group_ids"] = {"group-1", "group-2"}
        self.refused(
            "POST", "/v1/betaTesters", "beta-tester", self._tester_body(OWNER, "Owner", "Example")
        )
        self.refused(
            "POST", "/v1/betaGroups/group-3/relationships/builds", "build-assignment",
            {"data": [{"type": "builds", "id": "build-1"}]},
        )
        self.refused(
            "POST", "/v1/betaAppReviewSubmissions", "beta-review",
            self.ns["beta_review_body"]("build-2"),
        )
        self.refused(
            "POST", "/v1/appStoreVersionSubmissions", "beta-review",
            self.ns["beta_review_body"]("build-1"),
        )

    def test_existing_distribution_defers_only_when_another_build_is_in_review(self):
        groups = [
            beta_group("group-1", "Owner", True),
            beta_group("group-2", "Friends & Family", False),
        ]
        build = {"id": "build-1", "attributes": {"usesNonExemptEncryption": False}}
        review_path = "/v1/betaAppReviewSubmissions"
        another_build = "ENTITY_UNPROCESSABLE.ANOTHER_BUILD_IN_REVIEW"
        for code in (another_build, "ENTITY_UNPROCESSABLE.OTHER"):
            with self.subTest(code=code):
                error = HTTPError(
                    "https://api.appstoreconnect.apple.com" + review_path,
                    422, "Unprocessable Entity", {},
                    BytesIO(json.dumps({"errors": [{"code": code, "detail": another_build}]}).encode()),
                )
                with patch.dict(
                    self.ns,
                    get_all=Mock(side_effect=[groups, [{"id": "build-1"}], []]),
                    beta_review_state=Mock(return_value="READY_FOR_BETA_SUBMISSION"),
                    signed_token=Mock(return_value="placeholder-token"),
                    log_mutation=Mock(),
                ), patch(
                    "urllib.request.urlopen", side_effect=[BytesIO(), error]
                ) as urlopen, redirect_stdout(StringIO()) as output:
                    if code == another_build:
                        self.ns["distribute_existing"]("app-1", build)
                    else:
                        with self.assertRaisesRegex(SystemExit, r"HTTP 422\): ENTITY_UNPROCESSABLE\.OTHER"):
                            self.ns["distribute_existing"]("app-1", build)

                self.assertEqual([call.args[0].selector for call in urlopen.call_args_list], [
                    "/v1/betaGroups/group-2/relationships/builds",
                    review_path,
                ])
                expected = [
                    "distribute: build usesNonExemptEncryption False",
                    "distribute: build present in Owner",
                    "distribute: build assigned to Friends & Family",
                ]
                if code == another_build:
                    expected.append("distribute: TestFlight beta review submission pending another build's review")
                self.assertEqual(output.getvalue().splitlines(), expected)

    def test_address_list_and_status_lines(self):
        self.assertEqual(self.extras, [EXTRA])
        os.environ["ASC_EXTRA_TESTER_EMAILS"] = f"{EXTRA}, {OTHER}"
        _owner, extras = self.ns["allowed_tester_emails"]()
        self.assertEqual(extras, [EXTRA, OTHER])
        for raw in ("", "   ", f"{EXTRA},", f"{EXTRA}, {OWNER}", "not-an-email", f"{EXTRA} {OTHER}"):
            os.environ["ASC_EXTRA_TESTER_EMAILS"] = raw
            with self.assertRaises(SystemExit) as caught:
                self.ns["allowed_tester_emails"]()
            self.assertNotIn("@", str(caught.exception))
        lines = self.ns["tester_status_lines"](True, 1, 1)
        self.assertEqual(
            lines,
            [
                "status: owner tester: yes",
                "status: extra testers: 1/1 in group",
            ],
        )
        self.assertEqual(
            self.ns["internal_testing_line"](True),
            "status: internal testing: yes",
        )
        missing = "\n".join(self.ns["tester_status_lines"](False, 0, 1))
        self.assertIn("status: owner tester: no", missing)
        self.assertIn("status: extra testers: 0/1 in group", missing)
        self.assertNotIn("@", missing)

    def test_redact_removes_placeholders(self):
        raw = f"path {KEY_PATH} id {KEY_ID} issuer {ISSUER} owner {OWNER} extra {EXTRA}"
        cleaned = self.ns["redact"](raw)
        for secret in (KEY_PATH, KEY_ID, ISSUER, OWNER, EXTRA):
            self.assertNotIn(secret, cleaned)
        self.assertIn("[redacted]", cleaned)

    def test_app_store_profile_write_is_exact(self):
        os.environ["HANZI_TEAM_ID"] = "RV5QWCVRL2"
        gate = self.ns["allow_write"].gate
        gate["bundle_resource_id"] = "bundle-resource"
        gate["certificate_id"] = "cert-1"
        body = {
            "data": {
                "type": "profiles",
                "attributes": {
                    "name": "tech.escape.hanzi App Store",
                    "profileType": "IOS_APP_STORE",
                },
                "relationships": {
                    "bundleId": {"data": {"type": "bundleIds", "id": "bundle-resource"}},
                    "certificates": {"data": [{"type": "certificates", "id": "cert-1"}]},
                },
            }
        }
        allowed = self.allow("POST", "/v1/profiles", "app-store-profile", body)
        self.assertEqual(allowed, "app-store-profile bundle=tech.escape.hanzi team=RV5QWCVRL2")
        self.assertNotIn("@", allowed)
        os.environ["HANZI_TEAM_ID"] = "OTHERTEAMID"
        self.refused("POST", "/v1/profiles", "app-store-profile", body)
        os.environ["HANZI_TEAM_ID"] = "RV5QWCVRL2"
        development = {
            "data": {
                "type": "profiles",
                "attributes": {
                    "name": "tech.escape.hanzi App Store",
                    "profileType": "IOS_APP_DEVELOPMENT",
                },
                "relationships": body["data"]["relationships"],
            }
        }
        self.refused("POST", "/v1/profiles", "app-store-profile", development)
        with_devices = {
            "data": {
                "type": "profiles",
                "attributes": body["data"]["attributes"],
                "relationships": {
                    **body["data"]["relationships"],
                    "devices": {"data": [{"type": "devices", "id": "device-1"}]},
                },
            }
        }
        self.refused("POST", "/v1/profiles", "app-store-profile", with_devices)
        gate["build_id"] = "build-1"
        compliance = self.allow(
            "PATCH",
            "/v1/builds/build-1",
            "build-compliance",
            {
                "data": {
                    "type": "builds",
                    "id": "build-1",
                    "attributes": {"usesNonExemptEncryption": False},
                }
            },
        )
        self.assertEqual(compliance, "build-compliance build=build-1")
        self.refused(
            "PATCH",
            "/v1/builds/build-2",
            "build-compliance",
            {
                "data": {
                    "type": "builds",
                    "id": "build-2",
                    "attributes": {"usesNonExemptEncryption": False},
                }
            },
        )
        self.refused(
            "PATCH",
            "/v1/builds/build-1",
            "build-compliance",
            {
                "data": {
                    "type": "builds",
                    "id": "build-1",
                    "attributes": {"usesNonExemptEncryption": True},
                }
            },
        )

    def run_functions(self, snippet, project=None, home=None, env=None, commits=0, gh="exit 1"):
        """Load the real script without its last line, which runs a command, then run a snippet.

        `gh` is the body of a stand-in for the GitHub command, so no test contacts GitHub."""
        functions, main = SCRIPT.read_text().rsplit('\nmain "$@"', 1)
        self.assertEqual(main.strip(), "")
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder) / "repo"
            (root / "scripts").mkdir(parents=True)
            (root / "project.yml").write_text(project if project is not None else PROJECT.read_text())
            git = ["git", "-C", str(root), "-c", "user.name=t", "-c", "user.email=t@example.invalid"]
            if commits:
                subprocess.run([*git, "init", "-q"], check=True)
            for number in range(commits):
                commit = ["-c", "commit.gpgsign=false", "commit", "-q", "--no-verify", "--allow-empty", "-m", str(number)]
                subprocess.run([*git, *commit], check=True)
            script = root / "scripts" / "testflight.sh"
            script.write_text(functions + "\n" + snippet + "\n")
            stub = Path(folder) / "bin" / "gh"
            stub.parent.mkdir()
            stub.write_text(f"#!/bin/sh\n{gh}\n")
            stub.chmod(0o755)
            path = f"{stub.parent}:{os.environ['PATH']}"
            clean = {"PATH": path, "HOME": str(home or folder), **(env or {})}
            return subprocess.run(["bash", str(script)], env=clean, capture_output=True, text=True, check=False)

    def test_version_and_build_number_come_from_this_repository(self):
        project = PROJECT.read_text()
        current = self.run_functions("project_version")
        self.assertRegex(current.stdout, r"^\d+\.\d+\.\d+\n$", current.stderr)
        renumbered = project.replace(f'VERSION: "{current.stdout.strip()}"', 'VERSION: "9.8.7"')
        self.assertNotEqual(renumbered, project)
        result = self.run_functions("resolve_version", project=renumbered, commits=3)
        self.assertEqual(result.stdout, "archive: version 9.8.7 build 203\n", result.stderr)
        result = self.run_functions("resolve_version", env={"VERSION": "1.2.3", "BUILD_NUMBER": "42"})
        self.assertEqual(result.stdout, "archive: version 1.2.3 build 42\n", result.stderr)
        result = self.run_functions("resolve_version", project="name: Hanzi\n")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("VERSION exactly once", result.stderr)

    def test_private_variables_come_from_the_private_repository(self):
        show = 'asc_require_key; asc_require_testers; echo "$ASC_KEY_ID|$ASC_ISSUER_ID|$ASC_OWNER_EMAIL|$ASC_EXTRA_TESTER_EMAILS|${ASC_REVIEW_PHONE:-unset}"'
        call = "api repos/iCarossio/zideck-private/contents/release.env -H Accept: application/vnd.github.raw"
        values = f"# comment\nASC_KEY_ID={KEY_ID}\nASC_ISSUER_ID={ISSUER}\nASC_OWNER_EMAIL={OWNER}\nASC_EXTRA_TESTER_EMAILS={EXTRA}\nASC_REVIEW_PHONE=+000"
        gh = f'[ "$*" = "{call}" ] || exit 9\ncat <<\'END\'\n{values}\nEND'
        with tempfile.TemporaryDirectory() as home:
            folder = Path(home) / ".appstoreconnect"
            (folder / "private_keys").mkdir(parents=True)
            (folder / "private_keys" / f"AuthKey_{KEY_ID}.p8").write_text("placeholder")
            (folder / "hanzi.env").write_text(f"ASC_KEY_ID=OLDKEY\nASC_OWNER_EMAIL={STRANGER}\n")
            fetched = self.run_functions(show, home=home, gh=gh)
            self.assertEqual(fetched.stdout, f"{KEY_ID}|{ISSUER}|{OWNER}|{EXTRA}|unset\n", fetched.stderr)
            self.assertEqual(fetched.stderr, "")
            shell_wins = self.run_functions(show, home=home, gh=gh, env={"ASC_OWNER_EMAIL": OTHER})
            self.assertEqual(shell_wins.stdout, f"{KEY_ID}|{ISSUER}|{OTHER}|{EXTRA}|unset\n", shell_wins.stderr)

    def test_private_variables_fall_back_to_the_home_folder(self):
        show = 'asc_require_key; asc_require_testers; echo "$ASC_KEY_ID|$ASC_ISSUER_ID|$ASC_OWNER_EMAIL|$ASC_EXTRA_TESTER_EMAILS|${ASC_REVIEW_PHONE:-unset}"'
        with tempfile.TemporaryDirectory() as home:
            folder = Path(home) / ".appstoreconnect"
            (folder / "private_keys").mkdir(parents=True)
            (folder / "private_keys" / f"AuthKey_{KEY_ID}.p8").write_text("placeholder")
            (folder / "hanzi.env").write_text(
                f'# comment\nASC_KEY_ID={KEY_ID}\nexport ASC_ISSUER_ID="{ISSUER}"  \n'
                f"ASC_OWNER_EMAIL='{OWNER}'\nASC_REVIEW_PHONE=+000\nPATH=/nowhere\n"
            )
            missing = self.run_functions(show, home=home)
            self.assertNotEqual(missing.returncode, 0)
            self.assertIn("ASC_EXTRA_TESTER_EMAILS is required", missing.stderr)
            (folder / "hanzi-testers.env").write_text(f"ASC_EXTRA_TESTER_EMAILS={EXTRA}, {OTHER}")
            loaded = self.run_functions(show, home=home)
            self.assertEqual(loaded.stdout, f"{KEY_ID}|{ISSUER}|{OWNER}|{EXTRA}, {OTHER}|unset\n", loaded.stderr)
            self.assertIn("no access to iCarossio/zideck-private", loaded.stderr)
            shell_wins = self.run_functions(show, home=home, env={"ASC_OWNER_EMAIL": STRANGER})
            self.assertEqual(shell_wins.stdout, f"{KEY_ID}|{ISSUER}|{STRANGER}|{EXTRA}, {OTHER}|unset\n", shell_wins.stderr)
        absent = self.run_functions("asc_require_key")
        self.assertNotEqual(absent.returncode, 0)
        self.assertIn("ASC_KEY_ID and ASC_ISSUER_ID are required", absent.stderr)

    def test_release_script_contract(self):
        text = SCRIPT.read_text()
        parts = text.split("<<'PY'\n")[1:]
        self.assertGreaterEqual(len(parts), 4)
        for part in parts:
            compile(part.split("\nPY\n", 1)[0], "scripts/testflight.sh", "exec")
        dry = text[text.index("\narchive_dry_run() {") : text.index("\narchive_automatic() {")]
        auto = text[text.index("\narchive_automatic() {") : text.index("\narchive_manual() {")]
        manual = text[text.index("\narchive_manual() {") : text.index("\narchive_signed() {")]
        export_manual = text[
            text.index("\nexport_signed_archive_manual() {") : text.index("\narchive_dry_run() {")
        ]
        self.assertIn("CODE_SIGNING_ALLOWED=NO", dry)
        self.assertNotIn("authenticationKey", dry)
        self.assertNotIn("-allowProvisioningUpdates", dry)
        self.assertNotIn("CODE_SIGNING_ALLOWED=NO", auto)
        self.assertNotIn("CODE_SIGN_IDENTITY=", auto)
        self.assertIn("CODE_SIGN_STYLE=Automatic", auto)
        self.assertIn("-allowProvisioningUpdates", auto)
        self.assertIn("-authenticationKeyPath", auto)
        self.assertIn("-authenticationKeyID", auto)
        self.assertIn("-authenticationKeyIssuerID", auto)
        self.assertNotIn("CODE_SIGNING_ALLOWED=NO", manual)
        self.assertIn("asc_python profile", manual)
        self.assertNotIn("PROVISIONING_PROFILE_SPECIFIER=", manual)
        self.assertNotIn("CODE_SIGN_STYLE=Manual", manual)
        self.assertNotIn("-allowProvisioningUpdates", manual)
        self.assertNotIn("-allowProvisioningUpdates", export_manual)
        self.assertIn('if method != "GET" and "/v1/certificates" in path:', text)
        self.assertNotIn('request(\n        "POST",\n        "/v1/certificates"', text)
        self.assertIn("/v1/certificates?", text)
        self.assertNotIn("set -x", text)
        self.assertIn('authority.startswith("Apple Distribution")', text)
        yml = PROJECT.read_text()
        self.assertIn("CODE_SIGN_STYLE: Manual", yml)
        self.assertIn('CODE_SIGN_IDENTITY: "Apple Distribution"', yml)
        self.assertIn('PROVISIONING_PROFILE_SPECIFIER: "tech.escape.hanzi App Store"', yml)
        self.assertLess(
            yml.index("CODE_SIGN_STYLE: Automatic"),
            yml.index("CODE_SIGN_STYLE: Manual"),
        )


if __name__ == "__main__":
    unittest.main()
