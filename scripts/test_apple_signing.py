"""Exercise certificate renewal against a fake Apple account and real openssl."""
import base64
import contextlib
import dataclasses
import io
import json
import os
from datetime import timedelta
from pathlib import Path
import platform
import plistlib
import re
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tool"))
import apple_signing as signing  # noqa: E402

ROLES = {role.key: role for role in signing.ROLES}
NAMES = {"distribution": ROLES["distribution"].name, "installer": ROLES["installer"].name,
         "development": "Apple Development: Created via API (ABC123)", "developer_id": ROLES["developer_id"].name}


def openssl(*args, data=None):
    return subprocess.run([signing.openssl_path(), *args], input=data, capture_output=True, check=True).stdout


class Authority:
    """A throwaway certificate authority standing in for Apple's."""

    def __init__(self, directory):
        self.key, self.cert = Path(directory, "ca.key"), Path(directory, "ca.pem")
        openssl("req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", str(self.key),
                "-out", str(self.cert), "-subj", "/CN=Test CA", "-days", "3650")
        self.serial = 100

    def sign(self, csr, name, days=365):
        self.serial += 1
        pem = openssl("x509", "-req", "-in", "/dev/stdin", "-CA", str(self.cert), "-CAkey", str(self.key),
                      "-set_serial", str(self.serial), "-days", str(days), data=csr.encode()).decode()
        return dataclasses.replace(signing.Certificate.from_pem(pem), name=name)

    def identity(self, name, days=365):
        """Subjects are set in the request, so these really carry the name."""
        key = openssl("genrsa", "2048").decode()
        csr = openssl("req", "-new", "-key", "/dev/stdin", "-subj", f"/CN={name}", data=key.encode()).decode()
        return signing.Identity(self.sign(csr, name, days), key)

    def profile(self, spec, certificate, days=365, **changes):
        plist = {"Name": spec.name, "ExpirationDate": (signing.now() + timedelta(days=days)).replace(tzinfo=None),
                 "DeveloperCertificates": [certificate.der],
                 "Entitlements": {"application-identifier": f"{signing.TEAM}.{spec.bundle_id}"}, **changes}
        return openssl("smime", "-sign", "-nodetach", "-binary", "-outform", "DER", "-signer", str(self.cert),
                       "-inkey", str(self.key), data=plistlib.dumps(plist))


class FakeApple:
    def __init__(self, authority):
        self.authority = authority
        self.active, self.stored, self.calls = {}, {}, []
        self.create_error, self.lose_reply = None, False

    def add(self, certificate):
        self.active[f"C{len(self.active) + 1}"] = certificate

    def certificates(self):
        return dict(self.active)

    def create_certificate(self, role, csr):
        self.calls.append(f"create {role.key}")
        if self.create_error:
            raise signing.AppleError(self.create_error, 409)
        certificate = self.authority.sign(csr, NAMES[role.key])
        self.add(certificate)
        if self.lose_reply:
            raise signing.SigningError("Could not reach Apple: timed out")
        return certificate

    def bundle_resource(self, identifier):
        return f"B-{identifier}"

    def profiles(self, spec):
        return [{"id": spec.secret, "attributes": self.stored[spec.secret]}] if spec.secret in self.stored else []

    def delete_profile(self, profile_id):
        self.calls.append(f"delete {profile_id}")
        del self.stored[profile_id]

    def create_profile(self, spec, bundle_resource, certificate_id):
        assert bundle_resource == f"B-{spec.bundle_id}" and spec.secret not in self.stored
        self.calls.append(f"profile {spec.secret}")
        content = self.authority.profile(spec, self.active[certificate_id])
        self.stored[spec.secret] = {"name": spec.name, "profileState": "ACTIVE", "profileType": spec.api_type,
                                    "profileContent": base64.b64encode(content).decode()}
        return signing.Profile.read(content)


class FakeMac:
    """Replaces only the keychain; bundles are kept in memory by password."""

    def __init__(self):
        self.password, self.bundles, self.trials, self.fail_trial = None, {}, 0, False

    def saved_password(self):
        return self.password

    def save_password(self, password):
        self.password = password

    def pack(self, identities, password):
        data = f"bundle-{len(self.bundles)}".encode()
        self.bundles[data] = (list(identities), password)
        return data

    def trial_sign(self, bundle, password):
        self.trials += 1
        if self.fail_trial:
            raise signing.SigningError("trial failed")

    def read(self, data, password):
        identities, expected = self.bundles[data]
        if password != expected:
            raise signing.SigningError("Could not open the certificate bundle. Check its password.")
        return identities


class FakeGitHub:
    repo = "owner/repo"

    def __init__(self):
        self.uploads = []

    def preflight(self):
        pass

    def upload(self, values):
        self.uploads.append(values)


class Case(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.shared = tempfile.TemporaryDirectory()
        cls.addClassCleanup(cls.shared.cleanup)
        cls.authority = Authority(cls.shared.name)
        cls.ready = {key: cls.authority.identity(name) for key, name in NAMES.items()}


class RenewTests(Case):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.mac, self.github, self.apple = FakeMac(), FakeGitHub(), FakeApple(self.authority)
        self.store = signing.Store(Path(temp.name, "store"), self.mac)
        self.store.prepare()
        self.revoked = set()
        patcher = mock.patch.object(signing, "read_bundle", self.mac.read)
        patcher.start()
        self.addCleanup(patcher.stop)

    def renew(self, imported=(), dry_run=False, answer=True):
        self.output = io.StringIO()
        with contextlib.redirect_stdout(self.output):
            return signing.renew(self.apple, self.store, self.mac, self.github, list(imported), dry_run,
                                 lambda: answer, self.status)

    def status(self, certificate):
        return "revoked" if certificate.sha1 in self.revoked else "good"

    def first_run(self):
        self.apple.add(self.ready["distribution"].certificate)
        return self.renew([self.ready["distribution"], self.ready["developer_id"]])

    def uploaded_names(self, values):
        identities = self.mac.read(base64.b64decode(values["APPLE_CERTIFICATES"]),
                                   values["APPLE_CERTIFICATES_PASSWORD"])
        return [i.certificate.name for i in identities]

    def test_first_run_keeps_imported_certificates_and_creates_the_rest(self):
        values = self.first_run()
        self.assertEqual(self.uploaded_names(values), list(NAMES.values()))
        self.assertEqual(set(values), {"APPLE_CERTIFICATES", "APPLE_CERTIFICATES_PASSWORD",
                                       *(spec.secret for spec in signing.PROFILES)})
        self.assertEqual(self.apple.calls, ["create installer", "create development",
                                            *(f"profile {spec.secret}" for spec in signing.PROFILES)])
        self.assertEqual(self.github.uploads, [values])
        self.assertEqual(self.mac.trials, 1)
        self.assertEqual(list(self.store.directory.glob("pending-*")), [])

    def test_second_run_changes_nothing_at_apple(self):
        self.first_run()
        self.apple.calls.clear()
        self.assertIsNotNone(self.renew())
        self.assertEqual(self.apple.calls, [])

    def test_revoked_distribution_replaces_it_and_every_profile(self):
        self.first_run()
        self.apple.calls.clear()
        old = self.ready["distribution"].certificate
        self.apple.active = {k: c for k, c in self.apple.active.items() if c.sha1 != old.sha1}
        values = self.renew()
        self.assertEqual(self.apple.calls, ["create distribution"] + [
            call for spec in signing.PROFILES for call in (f"delete {spec.secret}", f"profile {spec.secret}")])
        self.assertEqual(self.uploaded_names(values), list(NAMES.values()))

    def test_certificate_near_expiry_is_replaced_before_the_warning_starts(self):
        self.assertGreater(signing.RENEW_DAYS, signing.WARN_DAYS)
        aging = self.authority.identity(NAMES["distribution"], days=signing.WARN_DAYS + 5)
        self.apple.add(aging.certificate)
        self.renew([aging, self.ready["developer_id"]])
        self.assertIn("create distribution", self.apple.calls)

    def test_revoked_developer_id_is_never_reused(self):
        self.revoked.add(self.ready["developer_id"].certificate.sha1)
        with self.assertRaisesRegex(signing.SigningError, "No usable Developer ID"):
            self.first_run()
        self.assertEqual(self.apple.calls, [])

    def test_missing_developer_id_stops_before_any_change(self):
        with self.assertRaisesRegex(signing.SigningError, "--import FILE.p12"):
            self.renew()
        self.assertEqual((self.apple.calls, self.github.uploads), ([], []))

    def test_dry_run_and_declined_confirmation_change_nothing(self):
        self.apple.add(self.ready["distribution"].certificate)
        imported = [self.ready["distribution"], self.ready["developer_id"]]
        self.assertIsNone(self.renew(imported, dry_run=True))
        self.assertIsNone(self.mac.password)
        self.assertIsNone(self.renew(imported, answer=False))
        self.assertEqual((self.apple.calls, self.github.uploads), ([], []))

    def test_lost_reply_adopts_the_certificate_apple_created(self):
        self.apple.lose_reply = True
        values = self.first_run()
        self.assertEqual(self.uploaded_names(values), list(NAMES.values()))
        self.assertEqual(self.apple.calls.count("create installer"), 1)

    def test_refused_creation_can_be_finished_by_hand(self):
        self.apple.create_error = "You already have a current certificate"
        with self.assertRaisesRegex(signing.SigningError, "pending-installer.csr") as raised:
            self.first_run()
        self.assertIn("already have a current", str(raised.exception))
        self.assertEqual(self.github.uploads, [])
        csr = self.store.pending_files(ROLES["installer"])[1].read_text()
        self.apple.add(self.authority.sign(csr, NAMES["installer"]))
        self.apple.create_error = None
        self.apple.calls.clear()
        values = self.renew([self.ready["distribution"], self.ready["developer_id"]])
        self.assertNotIn("create installer", self.apple.calls)
        self.assertEqual(self.uploaded_names(values), list(NAMES.values()))

    def test_failed_trial_leaves_github_and_profiles_alone_but_keeps_the_new_keys(self):
        self.mac.fail_trial = True
        with self.assertRaisesRegex(signing.SigningError, "trial failed"):
            self.first_run()
        self.assertEqual(self.github.uploads, [])
        self.assertFalse(self.apple.stored)
        self.mac.fail_trial = False
        self.apple.calls.clear()
        self.renew()
        self.assertFalse([call for call in self.apple.calls if call.startswith("create")])

    def test_stored_files_are_private_and_keys_are_encrypted(self):
        self.store.password(create=True)
        self.store.new_pending_key(ROLES["installer"], self.mac.password)
        key_file, _ = self.store.pending_files(ROLES["installer"])
        self.assertIn("ENCRYPTED", key_file.read_text())
        self.assertEqual(self.store.directory.stat().st_mode & 0o777, 0o700)
        for path in self.store.directory.iterdir():
            self.assertEqual(path.stat().st_mode & 0o777, 0o600, path.name)

    def test_lost_keychain_password_is_reported_not_replaced(self):
        self.first_run()
        self.mac.password = None
        with self.assertRaisesRegex(signing.SigningError, "missing from your login keychain"):
            self.renew()

    def test_output_never_contains_the_password_or_a_key(self):
        self.first_run()
        self.assertNotIn(self.mac.password, self.output.getvalue())
        self.assertNotIn("PRIVATE KEY", self.output.getvalue())


class CheckTests(Case):
    def values(self, identities=None, **profile_changes):
        identities = identities or self.ready
        self.identities = list(identities.values())
        values = {"APPLE_CERTIFICATES": base64.b64encode(b"p12").decode(), "APPLE_CERTIFICATES_PASSWORD": "pw"}
        for spec in signing.PROFILES:
            changes = profile_changes.get(spec.secret, {})
            certificate = changes.pop("certificate", self.ready["distribution"].certificate)
            values[spec.secret] = base64.b64encode(
                self.authority.profile(spec, certificate, **changes)).decode()
        return values

    def check(self, values, status="good"):
        with mock.patch.object(signing, "read_bundle", lambda data, password: self.identities):
            return signing.check_secrets(values, signing.WARN_DAYS, lambda certificate: status)

    def test_healthy_files_have_no_problems(self):
        problems, healthy = self.check(self.values())
        self.assertEqual(problems, [])
        self.assertEqual(len(healthy), len(signing.ROLES) + len(signing.PROFILES))

    def test_missing_certificate_is_the_failure_that_broke_3_2_2(self):
        problems, _ = self.check(self.values({k: v for k, v in self.ready.items() if k != "distribution"}))
        self.assertEqual(problems, ["`APPLE_CERTIFICATES` has no Apple Distribution certificate with its private key"])

    def test_revoked_certificates_are_reported(self):
        problems, _ = self.check(self.values(), status="revoked")
        self.assertEqual(len(problems), len(signing.ROLES))

    def test_unanswered_revocation_check_is_a_note_not_a_problem(self):
        problems, healthy = self.check(self.values(), status="unknown")
        self.assertEqual(problems, [])
        self.assertIn("did not answer", healthy[0])

    def test_expiring_certificate_and_profile_are_reported(self):
        aging = dict(self.ready, installer=self.authority.identity(NAMES["installer"], days=12))
        problems, _ = self.check(self.values(aging, NT_FLASH_PROVISIONPROFILE={"days": 5}))
        self.assertEqual(len(problems), 2)
        self.assertIn("Mac Installer Distribution certificate expires on", problems[0])
        self.assertIn("`NT_FLASH_PROVISIONPROFILE` expires on", problems[1])

    def test_profile_made_for_another_certificate_is_reported(self):
        other = self.authority.identity(NAMES["distribution"]).certificate
        problems, _ = self.check(self.values(APP_STORE_MOBILEPROVISION={"certificate": other}))
        self.assertEqual(problems, ["`APP_STORE_MOBILEPROVISION` does not include the bundle's Apple Distribution certificate"])

    def test_wrong_app_name_and_kind_of_profile_are_reported(self):
        problems, _ = self.check(self.values(APP_STORE_MOBILEPROVISION={
            "Name": "Other", "ProvisionedDevices": ["device"],
            "Entitlements": {"application-identifier": f"{signing.TEAM}.other"}}))
        self.assertEqual(len(problems), 3)

    def test_unreadable_and_missing_secrets_are_reported_without_a_crash(self):
        values = self.values()
        values["APP_STORE_MOBILEPROVISION"] = base64.b64encode(b"junk").decode()
        values["NT_FLASH_PROVISIONPROFILE"] = ""
        problems, _ = self.check(values)
        self.assertEqual(problems, ["Secret `NT_FLASH_PROVISIONPROFILE` is missing or empty",
                                    "`APP_STORE_MOBILEPROVISION` Could not read a provisioning profile"])

    def test_command_reports_problems_with_its_own_exit_code(self):
        with tempfile.TemporaryDirectory() as temp, mock.patch.dict(os.environ, {}, clear=False):
            for name in ("APPLE_CERTIFICATES", "APPLE_CERTIFICATES_PASSWORD",
                         *(spec.secret for spec in signing.PROFILES)):
                os.environ.pop(name, None)
            report = Path(temp, "report.md")
            with contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(signing.main(["check", "--report", str(report)]), 10)
            self.assertIn("apple_signing.py renew", report.read_text())


class BundleTests(Case):
    def p12(self, identity, *options):
        with tempfile.TemporaryDirectory() as temp:
            source = Path(temp, "source.pem")
            source.write_text(identity.key + identity.certificate.pem)
            return openssl("pkcs12", "-export", "-in", str(source), "-passout", "pass:pw", *options)

    def test_reads_a_bundle_and_rejects_a_wrong_password(self):
        identity = self.ready["installer"]
        data = self.p12(identity, "-keypbe", "PBE-SHA1-3DES", "-certpbe", "PBE-SHA1-3DES")
        found = signing.read_bundle(data, "pw")
        self.assertEqual([i.certificate.sha1 for i in found], [identity.certificate.sha1])
        self.assertEqual(found[0].certificate.name, NAMES["installer"])
        with self.assertRaisesRegex(signing.SigningError, "Check its password"):
            signing.read_bundle(data, "wrong")

    def test_certificate_without_its_key_is_not_an_identity(self):
        data = self.p12(self.ready["installer"], "-nokeys")
        self.assertEqual(signing.read_bundle(data, "pw"), [])

    @unittest.skipUnless(platform.system() == "Darwin", "uses the macOS keychain tools")
    def test_keychain_packs_every_identity_without_touching_the_search_list(self):
        def search_list():
            return subprocess.check_output(["/usr/bin/security", "list-keychains", "-d", "user"])
        before = search_list()
        bundle = signing.Mac().pack(list(self.ready.values()), "pw-123")
        self.assertEqual(search_list(), before)
        self.assertEqual({i.certificate.name for i in signing.read_bundle(bundle, "pw-123")}, set(NAMES.values()))


    def test_search_list_change_removes_only_its_own_entry(self):
        mac, current = signing.Mac(), ["/login.keychain-db"]

        def security(*args):
            if "-s" in args:
                current[:] = args[args.index("-s") + 1:]
            return "".join(f'    "{path}"\n' for path in current)
        with mock.patch.object(signing, "security", security), self.assertRaises(KeyboardInterrupt):
            with mac._searchable("/tmp/trial.keychain"):
                self.assertEqual(current, ["/tmp/trial.keychain", "/login.keychain-db"])
                current.insert(0, "/ci/release-job.keychain")
                raise KeyboardInterrupt
        self.assertEqual(current, ["/ci/release-job.keychain", "/login.keychain-db"])

    @unittest.skipUnless(platform.system() == "Darwin", "uses the macOS keychain tools")
    def test_unusable_certificate_is_explained_without_secrets(self):
        mac = signing.Mac()
        before = mac.search_list()
        bundle = mac.pack(list(self.ready.values()), "pw-123")
        # Found on the search list, then refused because Apple did not issue it.
        with self.assertRaisesRegex(signing.SigningError, "errSecInternalComponent") as raised:
            mac.trial_sign(bundle, "pw-123")
        self.assertEqual(mac.search_list(), before)
        message = str(raised.exception)
        for expected in ("GitHub was not changed", "Test CA", "notBefore=", "CSSMERR_TP_NOT_TRUSTED"):
            self.assertIn(expected, message)
        self.assertNotIn("pw-123", message)

    def test_unreadable_keychain_password_is_not_mistaken_for_a_missing_one(self):
        for code, stdout in ((0, b"secret\n"), (44, b"")):
            done = subprocess.CompletedProcess([], code, stdout, b"")
            with mock.patch.object(signing.subprocess, "run", return_value=done):
                self.assertEqual(signing.Mac().saved_password(), stdout.decode().strip() or None)
        denied = subprocess.CompletedProcess([], 36, b"", b"")
        with mock.patch.object(signing.subprocess, "run", return_value=denied):
            with self.assertRaisesRegex(signing.SigningError, "security error 36"):
                signing.Mac().saved_password()


class AppleAPITests(Case):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.key = Path(temp.name, "AuthKey_ABC123.p8")
        self.key.write_bytes(openssl("genpkey", "-algorithm", "EC", "-pkeyopt", "ec_paramgen_curve:prime256v1"))
        self.api = signing.AppleAPI(self.key, "ABC123", "issuer")

    def test_token_signature_is_valid(self):
        def integer(raw):
            raw = raw.lstrip(b"\0")
            raw = b"\0" + raw if raw[0] & 0x80 else raw
            return b"\x02" + bytes([len(raw)]) + raw
        public, signature_file = self.key.with_name("public.pem"), self.key.with_name("signature")
        public.write_bytes(openssl("pkey", "-in", str(self.key), "-pubout"))
        for _ in range(20):  # Short r or s values occur at random and need padding.
            header, claims, signature = self.api.token().split(".")
            raw = base64.urlsafe_b64decode(signature + "==")
            self.assertEqual(len(raw), 64)
            body = integer(raw[:32]) + integer(raw[32:])
            signature_file.write_bytes(b"\x30" + bytes([len(body)]) + body)
            verified = openssl("dgst", "-sha256", "-verify", str(public), "-signature", str(signature_file),
                               data=f"{header}.{claims}".encode())
            self.assertIn(b"Verified OK", verified)
        self.assertEqual(json.loads(base64.urlsafe_b64decode(header + "=="))["kid"], "ABC123")

    def test_bundle_lookup_ignores_longer_identifiers(self):
        self.api.pages = lambda path: [{"id": "1", "attributes": {"identifier": "dev.nosuch.ntHelper.nt-flash"}},
                                       {"id": "2", "attributes": {"identifier": "dev.nosuch.ntHelper"}}]
        self.assertEqual(self.api.bundle_resource("dev.nosuch.ntHelper"), "2")

    def test_profile_owned_by_another_app_is_not_replaced(self):
        spec = signing.PROFILES[0]
        self.api.pages = lambda path: [{"id": "1", "attributes": {"name": spec.name}}]
        self.api.request = lambda method, path: {"data": {"attributes": {"identifier": "someone.else"}}}
        with self.assertRaisesRegex(signing.SigningError, "belongs to someone.else"):
            self.api.profiles(spec)

    def failing(self, code):
        body = json.dumps({"errors": [{"detail": "Forbidden thing"}]}).encode()
        return mock.patch.object(signing.urllib.request, "urlopen", side_effect=lambda *a, **k: (_ for _ in ()).throw(
            signing.urllib.error.HTTPError("https://example.invalid", code, "", {}, io.BytesIO(body))))

    def test_a_failed_create_is_never_repeated(self):
        with self.failing(500) as opened, mock.patch.object(signing.time, "sleep"):
            with self.assertRaises(signing.AppleError):
                self.api.request("POST", "/certificates", {})
            self.assertEqual(opened.call_count, 1)
            with self.assertRaises(signing.AppleError):
                self.api.request("GET", "/certificates")
            self.assertEqual(opened.call_count, 5)

    def test_permission_errors_explain_which_key_is_needed(self):
        with self.failing(403), self.assertRaisesRegex(signing.AppleError, "Team key with the Admin role") as raised:
            self.api.request("GET", "/certificates")
        self.assertIn("Forbidden thing", str(raised.exception))


class RepositoryTests(unittest.TestCase):
    """The tool, the workflows and the Xcode export must agree on names."""

    def setUp(self):
        workflows = ROOT / ".github/workflows"
        self.release = (workflows / "tag-build.yml").read_text()
        self.checker = (workflows / "apple-signing-check.yml").read_text()

    def test_secret_names_match_both_workflows(self):
        for name in ("APPLE_CERTIFICATES", "APPLE_CERTIFICATES_PASSWORD",
                     *(spec.secret for spec in signing.PROFILES)):
            self.assertIn("secrets." + name + " }}", self.release)
            self.assertIn(f"{name}: ${{{{ secrets.{name} }}}}", self.checker)

    def test_release_signs_only_with_known_names_from_its_own_keychain(self):
        lines = [line for line in self.release.splitlines() if re.search(r'--sign "', line)]
        self.assertEqual(len(lines), 6)
        for line in lines:
            self.assertIn(re.search(r'--sign "([^"]+)"', line).group(1), {role.name for role in signing.ROLES})
            self.assertIn('--keychain "$KEYCHAIN_PATH"', line)

    def test_ios_export_uses_the_profile_name_the_tool_creates(self):
        export = plistlib.loads((ROOT / "ios/ExportOptions.plist").read_bytes())
        ios = signing.PROFILES[0]
        self.assertEqual(export["provisioningProfiles"], {ios.bundle_id: ios.name})


if __name__ == "__main__":
    unittest.main()
