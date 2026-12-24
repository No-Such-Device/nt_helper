#!/usr/bin/env python3
"""Renew or check the Apple signing files that GitHub Actions uses.

  renew   Run on a Mac. Reuses or creates certificates and provisioning
          profiles, proves they work together, then replaces the GitHub secrets.
  check   Run in CI. Reads the same secrets and reports anything missing,
          mismatched, revoked or close to expiry.

Uses only the standard library, openssl, and (for renew) security, codesign,
productsign and gh. See docs/apple-signing.md.
"""
from __future__ import annotations

import argparse
import base64
import contextlib
import getpass
import hashlib
import json
import os
import platform
import plistlib
import re
import secrets
import shutil
import ssl
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path

REPO = "No-Such-Device/nt_helper"
CHECK_WORKFLOW = "apple-signing-check.yml"
TEAM = "KN424RZG26"
OWNER = f"Neal Sanche ({TEAM})"
API = "https://api.appstoreconnect.apple.com/v1"
ROOT_URL = "https://www.apple.com/appleca/AppleIncRootCertificate.cer"
ROOT_SHA256 = "b0b1730ecbc7ff4505142c49f1295e6eda6bcaed7e2c68c5be91b5a11001f024"
PORTAL = "https://developer.apple.com/account/resources/certificates/add"

# Renewal must reach further ahead than the warning, or a warned-about file
# would be reused instead of replaced.
RENEW_DAYS = 45
WARN_DAYS = 30

CERTIFICATES_SECRET = "APPLE_CERTIFICATES"
PASSWORD_SECRET = "APPLE_CERTIFICATES_PASSWORD"


class SigningError(Exception):
    """A problem to show to the person running the tool, without a traceback."""


@dataclass(frozen=True)
class Role:
    key: str
    name: str
    api_type: str | None
    portal_name: str

    def matches(self, common_name: str) -> bool:
        # Apple names development certificates after the member or API key.
        if self.key == "development":
            return common_name.startswith(self.name)
        return common_name == self.name


DISTRIBUTION = Role("distribution", f"Apple Distribution: {OWNER}", "DISTRIBUTION", "Apple Distribution")
ROLES = (
    DISTRIBUTION,
    Role("installer", f"3rd Party Mac Developer Installer: {OWNER}",
         "MAC_INSTALLER_DISTRIBUTION", "Mac Installer Distribution"),
    Role("development", "Apple Development: ", "DEVELOPMENT", "Apple Development"),
    Role("developer_id", f"Developer ID Application: {OWNER}", None, "Developer ID Application"),
)


@dataclass(frozen=True)
class ProfileSpec:
    secret: str
    name: str
    bundle_id: str
    api_type: str


PROFILES = (
    # ios/ExportOptions.plist and the Xcode project look this one up by name.
    ProfileSpec("APP_STORE_MOBILEPROVISION", "ntHelper App Store Connect Provisioning",
                "dev.nosuch.ntHelper", "IOS_APP_STORE"),
    ProfileSpec("MAC_APP_STORE_PROVISIONPROFILE", "nt_helper Mac App Store CI",
                "dev.nosuch.macos.ntHelper", "MAC_APP_STORE"),
    ProfileSpec("NT_FLASH_PROVISIONPROFILE", "nt-flash Mac App Store CI",
                "dev.nosuch.ntHelper.nt-flash", "MAC_APP_STORE"),
)


def now() -> datetime:
    return datetime.now(timezone.utc)


# --- openssl -----------------------------------------------------------------

def openssl_path() -> str:
    # The system LibreSSL reads and writes every bundle format macOS uses.
    if platform.system() == "Darwin":
        return "/usr/bin/openssl"
    found = shutil.which("openssl")
    if not found:
        raise SigningError("openssl is not installed")
    return found


def openssl(*args: str, data: bytes | None = None, password: str | None = None,
            check: bool = True) -> subprocess.CompletedProcess:
    env = dict(os.environ)
    if password is not None:
        env["NT_SIGNING_PASSWORD"] = password
    # Never inherit stdin: openssl may otherwise wait for, or trip over, the terminal.
    result = subprocess.run([openssl_path(), *args], input=data or b"", env=env,
                            capture_output=True, timeout=120)
    if check and result.returncode:
        raise SigningError(f"openssl {args[0]} failed: {result.stderr.decode(errors='replace').strip()}")
    return result


PASS_ENV = "env:NT_SIGNING_PASSWORD"


def parse_date(text: str) -> datetime:
    return datetime.strptime(" ".join(text.split()), "%b %d %H:%M:%S %Y %Z").replace(tzinfo=timezone.utc)


@dataclass(frozen=True)
class Certificate:
    pem: str
    name: str
    expires: datetime
    public_key: str

    @classmethod
    def from_pem(cls, pem: str) -> Certificate:
        text = openssl("x509", "-noout", "-subject", "-nameopt", "multiline", "-enddate",
                       data=pem.encode()).stdout.decode()
        name = re.search(r"commonName\s*=\s*(.+)", text)
        expires = re.search(r"notAfter=(.+)", text)
        if not name or not expires:
            raise SigningError("Could not read a certificate's name and expiry date")
        public = openssl("x509", "-noout", "-pubkey", data=pem.encode()).stdout.decode()
        return cls(pem, name.group(1).strip(), parse_date(expires.group(1)), "".join(public.split()))

    @classmethod
    def from_der(cls, der: bytes) -> Certificate:
        return cls.from_pem(ssl.DER_cert_to_PEM_cert(der))

    @property
    def der(self) -> bytes:
        return ssl.PEM_cert_to_DER_cert(self.pem)

    @property
    def sha1(self) -> str:
        return hashlib.sha1(self.der).hexdigest().upper()

    def days_left(self) -> int:
        return (self.expires - now()).days


@dataclass(frozen=True)
class Identity:
    certificate: Certificate
    key: str


def public_key_of(key_pem: str) -> str:
    return "".join(openssl("pkey", "-pubout", data=key_pem.encode()).stdout.decode().split())


def read_bundle(data: bytes, password: str) -> list[Identity]:
    """Return every certificate in a .p12 that has its private key."""
    args = ["pkcs12", "-in", "/dev/stdin", "-passin", PASS_ENV, "-nodes"]
    result = openssl(*args, data=data, password=password, check=False)
    if result.returncode:
        # OpenSSL 3 needs its legacy provider for the cipher Keychain exports use.
        legacy = openssl(*args, "-legacy", data=data, password=password, check=False)
        if legacy.returncode:
            raise SigningError("Could not open the certificate bundle. Check its password.")
        result = legacy
    text = result.stdout.decode()
    certificates = [Certificate.from_pem(pem) for pem in re.findall(
        r"-----BEGIN CERTIFICATE-----.+?-----END CERTIFICATE-----\n?", text, re.S)]
    keys = {public_key_of(pem): pem for pem in re.findall(
        r"-----BEGIN (?:[A-Z]+ )?PRIVATE KEY-----.+?-----END (?:[A-Z]+ )?PRIVATE KEY-----\n?", text, re.S)}
    return [Identity(c, keys[c.public_key]) for c in certificates if c.public_key in keys]


def download(url: str) -> bytes:
    with urllib.request.urlopen(url, timeout=30) as response:
        return response.read()


def revocation_status(certificate: Certificate) -> str:
    """Ask Apple whether a certificate is 'good' or 'revoked'; otherwise 'unknown'."""
    text = openssl("x509", "-noout", "-text", data=certificate.pem.encode()).stdout.decode()
    issuer_url = re.search(r"CA Issuers - URI:(http://certs\.apple\.com/\S+)", text)
    ocsp_url = re.search(r"OCSP - URI:(http://ocsp\.apple\.com/\S+)", text)
    if not issuer_url or not ocsp_url:
        return "unknown"
    try:
        root = download(ROOT_URL)
        if hashlib.sha256(root).hexdigest() != ROOT_SHA256:
            return "unknown"
        issuer = ssl.DER_cert_to_PEM_cert(download(issuer_url.group(1)))
        with tempfile.TemporaryDirectory() as temp:
            paths = [Path(temp, name) for name in ("root.pem", "issuer.pem", "leaf.pem", "chain.pem")]
            root_file, issuer_file, leaf_file, chain_file = paths
            root_pem = ssl.DER_cert_to_PEM_cert(root)
            for path, text in zip(paths, (root_pem, issuer, certificate.pem, issuer + root_pem)):
                path.write_text(text)
            # The issuer arrives over plain HTTP, so trust it only through the pinned root.
            openssl("verify", "-CAfile", str(root_file), str(issuer_file))
            result = openssl("ocsp", "-issuer", str(issuer_file), "-cert", str(leaf_file),
                             "-CAfile", str(chain_file), "-url", ocsp_url.group(1), "-no_nonce", check=False)
    except (OSError, SigningError, subprocess.TimeoutExpired):
        return "unknown"
    output = (result.stdout + result.stderr).decode(errors="replace")
    status = re.search(r"leaf\.pem: (good|revoked)", output)
    return status.group(1) if status and "Response verify OK" in output else "unknown"


# --- provisioning profiles ---------------------------------------------------

@dataclass(frozen=True)
class Profile:
    content: bytes
    plist: dict

    @classmethod
    def read(cls, content: bytes) -> Profile:
        result = openssl("smime", "-verify", "-noverify", "-inform", "DER", data=content, check=False)
        if result.returncode:
            raise SigningError("Could not read a provisioning profile")
        return cls(content, plistlib.loads(result.stdout))

    @property
    def expires(self) -> datetime:
        return self.plist["ExpirationDate"].replace(tzinfo=timezone.utc)

    def problems(self, spec: ProfileSpec, distribution: Certificate | None, days: int) -> list[str]:
        found = []
        entitlements = self.plist.get("Entitlements", {})
        app_id = entitlements.get("application-identifier") or entitlements.get(
            "com.apple.application-identifier")
        if self.plist.get("Name") != spec.name and spec.api_type == "IOS_APP_STORE":
            found.append(f"is named '{self.plist.get('Name')}', but the build needs '{spec.name}'")
        if app_id != f"{TEAM}.{spec.bundle_id}":
            found.append(f"is for {app_id}, not {TEAM}.{spec.bundle_id}")
        if self.plist.get("ProvisionedDevices") or self.plist.get("ProvisionsAllDevices"):
            found.append("is not an App Store profile")
        if distribution and distribution.der not in self.plist.get("DeveloperCertificates", []):
            found.append("does not include the bundle's Apple Distribution certificate")
        left = (self.expires - now()).days
        if left < days:
            found.append(expiry_text(self.expires))
        return found


def expiry_text(expires: datetime) -> str:
    left = (expires - now()).days
    date = expires.strftime("%Y-%m-%d")
    return f"expired on {date}" if left < 0 else f"expires on {date} ({left} days left)"


# --- check -------------------------------------------------------------------

def check_secrets(values: dict[str, str], days: int, revocation=revocation_status) -> tuple[list[str], list[str]]:
    """Return (problems, healthy lines) for the signing secrets."""
    problems, healthy = [], []
    names = [CERTIFICATES_SECRET, PASSWORD_SECRET] + [spec.secret for spec in PROFILES]
    missing = [name for name in names if not values.get(name)]
    problems += [f"Secret `{name}` is missing or empty" for name in missing]

    distribution = None
    if CERTIFICATES_SECRET not in missing and PASSWORD_SECRET not in missing:
        try:
            identities = read_bundle(base64.b64decode(values[CERTIFICATES_SECRET]), values[PASSWORD_SECRET])
        except (SigningError, ValueError) as error:
            problems.append(f"`{CERTIFICATES_SECRET}`: {error}")
        else:
            for role in ROLES:
                matching = [i.certificate for i in identities if role.matches(i.certificate.name)]
                if not matching:
                    problems.append(f"`{CERTIFICATES_SECRET}` has no {role.portal_name} certificate with its private key")
                    continue
                best = max(matching, key=lambda c: c.expires)
                if role is DISTRIBUTION:
                    distribution = best
                status = revocation(best)
                if status == "revoked":
                    problems.append(f"{role.portal_name} certificate has been revoked")
                elif best.days_left() < days:
                    problems.append(f"{role.portal_name} certificate {expiry_text(best.expires)}")
                else:
                    note = "" if status == "good" else "; Apple's revocation service did not answer"
                    healthy.append(f"{role.portal_name} certificate {expiry_text(best.expires)}{note}")

    for spec in PROFILES:
        if spec.secret in missing:
            continue
        try:
            profile = Profile.read(base64.b64decode(values[spec.secret]))
            found = profile.problems(spec, distribution, days)
        except (SigningError, ValueError, KeyError) as error:
            found = [str(error)]
        if found:
            problems += [f"`{spec.secret}` {problem}" for problem in found]
        else:
            healthy.append(f"`{spec.secret}` {expiry_text(profile.expires)}")
    return problems, healthy


def run_check(args: argparse.Namespace) -> int:
    names = [CERTIFICATES_SECRET, PASSWORD_SECRET] + [spec.secret for spec in PROFILES]
    problems, healthy = check_secrets({name: os.environ.get(name, "") for name in names}, args.days)
    lines = []
    if problems:
        lines += ["Apple releases will fail, now or soon, until this is fixed:", ""]
        lines += [f"- {problem}" for problem in problems]
        lines += ["", "To fix it, run this on the release Mac:", "", "```bash",
                  "python3 tool/apple_signing.py renew", "```", "",
                  f"Details: https://github.com/{REPO}/blob/main/docs/apple-signing.md"]
    if healthy:
        lines += ([""] if lines else []) + ["Healthy:", ""] + [f"- {line}" for line in healthy]
    report = "\n".join(lines) + "\n"
    print(report)
    if args.report:
        args.report.write_text(report)
    return 10 if problems else 0


# --- App Store Connect -------------------------------------------------------

class AppleError(SigningError):
    def __init__(self, message: str, status: int):
        super().__init__(message)
        self.status = status


def base64url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def raw_signature(der: bytes) -> bytes:
    """Convert openssl's DER ECDSA signature to the fixed 64 bytes JWT uses."""
    def integer(at: int) -> tuple[bytes, int]:
        if der[at] != 0x02:
            raise SigningError("Unexpected signature format")
        end = at + 2 + der[at + 1]
        return der[at + 2:end].lstrip(b"\0").rjust(32, b"\0"), end
    if len(der) < 8 or der[0] != 0x30 or der[1] & 0x80:
        raise SigningError("The API key must be a P-256 .p8 key")
    r, after = integer(2)
    s, _ = integer(after)
    if len(r) != 32 or len(s) != 32:
        raise SigningError("The API key must be a P-256 .p8 key")
    return r + s


class AppleAPI:
    def __init__(self, key_file: Path, key_id: str, issuer: str):
        self.key_file, self.key_id, self.issuer = key_file, key_id, issuer

    def token(self) -> str:
        issued = int(time.time())
        header = {"alg": "ES256", "kid": self.key_id, "typ": "JWT"}
        claims = {"iss": self.issuer, "iat": issued, "exp": issued + 600, "aud": "appstoreconnect-v1"}
        body = ".".join(base64url(json.dumps(part).encode()) for part in (header, claims))
        signature = openssl("dgst", "-sha256", "-sign", str(self.key_file), data=body.encode()).stdout
        return f"{body}.{base64url(raw_signature(signature))}"

    def request(self, method: str, path: str, payload: dict | None = None) -> dict:
        for attempt in range(4):
            request = urllib.request.Request(
                API + path, method=method,
                data=None if payload is None else json.dumps(payload).encode(),
                headers={"Authorization": f"Bearer {self.token()}", "Content-Type": "application/json"})
            try:
                with urllib.request.urlopen(request, timeout=60) as response:
                    body = response.read()
                    return json.loads(body) if body else {}
            except urllib.error.HTTPError as error:
                with error:
                    message = self.explain(method, path, error)
                # Repeating a POST could create a second certificate.
                if method != "POST" and attempt < 3 and (error.code == 429 or error.code >= 500):
                    time.sleep(2 ** attempt)
                    continue
                raise AppleError(message, error.code) from None
            except urllib.error.URLError as error:
                raise SigningError(f"Could not reach Apple: {error.reason}") from None
        raise AssertionError("unreachable")

    @staticmethod
    def explain(method: str, path: str, error: urllib.error.HTTPError) -> str:
        try:
            details = "; ".join(e.get("detail") or e.get("title", "") for e in json.loads(error.read())["errors"])
        except (ValueError, KeyError, TypeError):
            details = "no details given"
        message = f"Apple refused {method} {path.split('?')[0]} (HTTP {error.code}): {details}"
        if error.code in (401, 403):
            message += ("\nUse a Team key with the Admin role, with the matching key ID and issuer ID. "
                        "Individual keys cannot manage certificates. Also check App Store Connect "
                        "for an agreement waiting to be accepted.")
        return message

    def pages(self, path: str) -> list[dict]:
        items = []
        while path:
            page = self.request("GET", path)
            items += page["data"]
            following = page.get("links", {}).get("next")
            if following and not following.startswith(API + "/"):
                raise SigningError("Unexpected Apple pagination URL")
            path = following[len(API):] if following else ""
        return items

    def certificates(self) -> dict[str, Certificate]:
        """Active certificates by API id."""
        return {item["id"]: Certificate.from_der(base64.b64decode(item["attributes"]["certificateContent"]))
                for item in self.pages("/certificates?limit=200")
                if item["attributes"].get("certificateContent")}

    def create_certificate(self, role: Role, csr: str) -> Certificate:
        created = self.request("POST", "/certificates", {"data": {
            "type": "certificates",
            "attributes": {"certificateType": role.api_type, "csrContent": csr}}})
        return Certificate.from_der(base64.b64decode(created["data"]["attributes"]["certificateContent"]))

    def bundle_resource(self, identifier: str) -> str:
        # Apple's filter also returns longer identifiers with the same prefix.
        query = urllib.parse.urlencode({"filter[identifier]": identifier, "limit": 200})
        found = [item["id"] for item in self.pages(f"/bundleIds?{query}")
                 if item["attributes"]["identifier"] == identifier]
        if len(found) != 1:
            raise SigningError(f"Expected one App ID {identifier} in the Apple account, found {len(found)}")
        return found[0]

    def profiles(self, spec: ProfileSpec) -> list[dict]:
        query = urllib.parse.urlencode({"filter[name]": spec.name, "limit": 200})
        found = [item for item in self.pages(f"/profiles?{query}") if item["attributes"]["name"] == spec.name]
        for item in found:
            owner = self.request("GET", f"/profiles/{item['id']}/bundleId")["data"]["attributes"]["identifier"]
            if owner != spec.bundle_id:
                raise SigningError(f"The profile '{spec.name}' belongs to {owner}, not {spec.bundle_id}. "
                                   "Rename or delete it in the Apple Developer portal, then run this again.")
        return found

    def delete_profile(self, profile_id: str) -> None:
        self.request("DELETE", f"/profiles/{profile_id}")

    def create_profile(self, spec: ProfileSpec, bundle_resource: str, certificate_id: str) -> Profile:
        created = self.request("POST", "/profiles", {"data": {
            "type": "profiles",
            "attributes": {"name": spec.name, "profileType": spec.api_type},
            "relationships": {
                "bundleId": {"data": {"type": "bundleIds", "id": bundle_resource}},
                "certificates": {"data": [{"type": "certificates", "id": certificate_id}]}}}})
        return Profile.read(base64.b64decode(created["data"]["attributes"]["profileContent"]))


# --- this Mac ----------------------------------------------------------------

def run(command: list[str], data: bytes | None = None) -> str:
    result = subprocess.run(command, input=data or b"", capture_output=True, timeout=300)
    if result.returncode:
        raise SigningError(f"{Path(command[0]).name} failed: {result.stderr.decode(errors='replace').strip()}")
    return result.stdout.decode(errors="replace")


def security(*args: str) -> str:
    """Run a security command from stdin, so passwords never appear in `ps`."""
    if any('"' in arg or "\n" in arg or "\\" in arg for arg in args):
        raise SigningError("A path or value contains a character this tool cannot quote")
    line = " ".join(f'"{arg}"' for arg in args) + "\n"
    return run(["/usr/bin/security", "-i"], line.encode())


class Mac:
    """Keychain and signing operations. Only trial_sign touches the search list, briefly."""

    SERVICE = "nt_helper Apple signing bundle"

    def saved_password(self) -> str | None:
        result = subprocess.run(["/usr/bin/security", "find-generic-password", "-s", self.SERVICE,
                                 "-a", TEAM, "-w"], capture_output=True, timeout=120)
        if result.returncode == 0:
            return result.stdout.decode().strip()
        if result.returncode == 44:  # errSecItemNotFound
            return None
        raise SigningError(f"Could not read '{self.SERVICE}' from your login keychain (security error "
                           f"{result.returncode}). Unlock the keychain, run this in Terminal, and allow access "
                           "if macOS asks.")

    def save_password(self, password: str) -> None:
        security("add-generic-password", "-U", "-s", self.SERVICE, "-a", TEAM, "-w", password)
        if self.saved_password() != password:
            raise SigningError("Could not save the bundle password in your login keychain")

    @staticmethod
    def search_list() -> list[str]:
        return re.findall(r'"(.+?)"', security("list-keychains", "-d", "user"))

    @contextlib.contextmanager
    def _searchable(self, keychain: str):
        """codesign finds identities only in keychains on the search list."""
        name = Path(keychain).name
        security("list-keychains", "-d", "user", "-s", keychain, *self.search_list())
        try:
            yield
        finally:
            # Remove only this entry: a release job may have changed the list meanwhile.
            security("list-keychains", "-d", "user", "-s",
                     *(path for path in self.search_list() if Path(path).name != name))

    def _with_keychain(self, action):
        with tempfile.TemporaryDirectory(prefix="nt-signing-") as temp:
            keychain = str(Path(temp, f"nt-signing-{secrets.token_hex(8)}.keychain"))
            password = secrets.token_hex(16)
            security("create-keychain", "-p", password, keychain)
            try:
                security("set-keychain-settings", keychain)
                security("unlock-keychain", "-p", password, keychain)
                return action(Path(temp), keychain, password)
            finally:
                security("delete-keychain", keychain)

    def pack(self, identities: list[Identity], password: str) -> bytes:
        """Build one .p12 holding several identities, which openssl cannot do."""
        def build(temp: Path, keychain: str, keychain_password: str) -> bytes:
            source, single, combined = temp / "source.pem", temp / "single.p12", temp / "combined.p12"
            for identity in identities:
                source.write_text(identity.key + identity.certificate.pem)
                openssl("pkcs12", "-export", "-in", str(source), "-name", identity.certificate.name,
                        "-keypbe", "PBE-SHA1-3DES", "-certpbe", "PBE-SHA1-3DES", "-passout", PASS_ENV,
                        "-out", str(single), password=password)
                security("import", str(single), "-k", keychain, "-f", "pkcs12", "-P", password, "-A")
            security("set-key-partition-list", "-S", "apple-tool:,apple:", "-s", "-k", keychain_password, keychain)
            security("export", "-k", keychain, "-t", "identities", "-f", "pkcs12", "-P", password,
                     "-o", str(combined))
            return combined.read_bytes()
        bundle = self._with_keychain(build)
        packed = {i.certificate.sha1 for i in read_bundle(bundle, password)}
        if packed != {i.certificate.sha1 for i in identities}:
            raise SigningError("The certificate bundle does not contain exactly the expected certificates")
        return bundle

    def trial_sign(self, bundle: bytes, password: str) -> None:
        """Import the bundle the way CI does and sign something with each certificate."""
        def sign(temp: Path, keychain: str, keychain_password: str) -> None:
            source = temp / "bundle.p12"
            source.write_bytes(bundle)
            security("import", str(source), "-k", keychain, "-f", "pkcs12", "-P", password,
                     "-T", "/usr/bin/codesign", "-T", "/usr/bin/productsign", "-T", "/usr/bin/security")
            security("set-key-partition-list", "-S", "apple-tool:,apple:", "-s", "-k", keychain_password, keychain)
            for role in ROLES:
                certificate = next(i.certificate for i in read_bundle(bundle, password)
                                   if role.matches(i.certificate.name))
                try:
                    with self._searchable(keychain):
                        if role.key == "installer":
                            self._trial_package(temp, keychain, certificate)
                        else:
                            self._trial_program(temp / f"trial-{role.key}", keychain, certificate)
                except SigningError as error:
                    raise SigningError(f"{error}\n\nGitHub was not changed. Details:\n"
                                       f"{self._describe(temp, keychain, certificate)}") from None
                print(f"  Signed with {certificate.name}")
        self._with_keychain(sign)

    @staticmethod
    def _describe(temp: Path, keychain: str, certificate: Certificate) -> str:
        """Public facts that explain why macOS would not use a certificate."""
        leaf = temp / "leaf.pem"
        leaf.write_text(certificate.pem)
        text = openssl("x509", "-noout", "-issuer", "-dates", data=certificate.pem.encode()).stdout.decode()
        verdict = subprocess.run(["/usr/bin/security", "verify-cert", "-c", str(leaf), "-p", "codeSign", "-L"],
                                 stdin=subprocess.DEVNULL, capture_output=True, timeout=120)
        matching = subprocess.run(["/usr/bin/security", "find-identity", "-p", "codesigning", keychain],
                                  stdin=subprocess.DEVNULL, capture_output=True, timeout=120).stdout.decode()
        lines = [f"now={now():%b %d %H:%M:%S %Y} GMT", *text.splitlines(),
                 "macOS: " + " ".join((verdict.stdout + verdict.stderr).decode(errors="replace").split()),
                 *matching.splitlines()]
        return "\n".join(f"  {line.strip()}" for line in lines if line.strip())

    @staticmethod
    def _trial_program(program: Path, keychain: str, certificate: Certificate) -> None:
        shutil.copyfile("/usr/bin/true", program)
        run(["/usr/bin/codesign", "--force", "--options", "runtime", "--timestamp=none",
             "--sign", certificate.name, "--keychain", keychain, str(program)])
        run(["/usr/bin/codesign", "--verify", "--strict", str(program)])
        signed = subprocess.run(["/usr/bin/codesign", "-dvv", str(program)],
                                capture_output=True, timeout=120).stderr.decode()
        if f"Authority={certificate.name}" not in signed:
            raise SigningError(f"Trial signing did not use {certificate.name}")

    @staticmethod
    def _trial_package(temp: Path, keychain: str, certificate: Certificate) -> None:
        root = temp / "root"
        root.mkdir()
        (root / "trial.txt").write_text("trial\n")
        plain, signed = temp / "plain.pkg", temp / "signed.pkg"
        run(["/usr/bin/pkgbuild", "--quiet", "--root", str(root), "--identifier", "dev.nosuch.trial",
             "--version", "1", "--install-location", "/tmp", str(plain)])
        run(["/usr/bin/productsign", "--sign", certificate.name, "--keychain", keychain, str(plain), str(signed)])
        if certificate.name not in run(["/usr/sbin/pkgutil", "--check-signature", str(signed)]):
            raise SigningError(f"Trial package was not signed by {certificate.name}")


class GitHub:
    def __init__(self, repo: str):
        self.repo = repo

    def _gh(self, *args: str, data: bytes | None = None) -> str:
        found = shutil.which("gh")
        if not found:
            raise SigningError("The GitHub CLI (gh) is not installed")
        return run([found, *args], data)

    def secret_dates(self) -> dict[str, str]:
        pages = self._gh("api", f"repos/{self.repo}/actions/secrets?per_page=100", "--jq",
                         ".secrets[] | [.name, .updated_at] | @tsv")
        return dict(line.split("\t") for line in pages.splitlines() if "\t" in line)

    def preflight(self) -> None:
        permission = self._gh("api", f"repos/{self.repo}", "--jq", ".permissions.push").strip()
        if permission != "true":
            raise SigningError(f"The active gh account cannot change secrets in {self.repo}. "
                               "Switch accounts with: gh auth switch")
        self.secret_dates()

    def upload(self, values: dict[str, str]) -> None:
        before = self.secret_dates()
        # GitHub's timestamps have one-second resolution.
        time.sleep(1)
        done = []
        for name, value in values.items():
            try:
                self._gh("secret", "set", name, "--repo", self.repo, data=value.encode())
            except SigningError as error:
                raise SigningError(f"GitHub upload stopped at {name}: {error}\nAlready replaced: "
                                   f"{', '.join(done) or 'none'}. Run the same command again to finish.") from None
            done.append(name)
        after = self.secret_dates()
        stale = [name for name in values if name not in after or after[name] == before.get(name)]
        if stale:
            raise SigningError(f"GitHub did not confirm new values for: {', '.join(stale)}")

    def start_check(self) -> None:
        self._gh("workflow", "run", CHECK_WORKFLOW, "--repo", self.repo)


# --- renew -------------------------------------------------------------------

class Store:
    """The encrypted bundle and settings kept between runs, outside the repo."""

    def __init__(self, directory: Path, mac: Mac):
        self.directory, self.mac = directory, mac
        self.bundle_file = directory / "identities.p12"
        self.config_file = directory / "config.json"

    def prepare(self) -> None:
        self.directory.mkdir(parents=True, exist_ok=True)
        self.directory.chmod(0o700)

    def write(self, path: Path, data: bytes) -> None:
        temporary = path.with_name(path.name + ".new")
        descriptor = os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(descriptor, "wb") as output:
            output.write(data)
        os.replace(temporary, path)

    def config(self) -> dict:
        return json.loads(self.config_file.read_text()) if self.config_file.exists() else {}

    def password(self, create: bool) -> str | None:
        password = self.mac.saved_password()
        if password is None:
            if self.bundle_file.exists() or list(self.directory.glob("pending-*.key")):
                raise SigningError(f"The password for {self.bundle_file} is missing from your login keychain "
                                   f"(item '{Mac.SERVICE}'). Restore it, or move {self.directory} aside and "
                                   "start again with --import.")
            if create:
                password = secrets.token_hex(24)
                self.mac.save_password(password)
        return password

    def pending_files(self, role: Role) -> tuple[Path, Path]:
        return self.directory / f"pending-{role.key}.key", self.directory / f"pending-{role.key}.csr"

    def pending_key(self, role: Role, password: str) -> str | None:
        key_file, _ = self.pending_files(role)
        if not key_file.exists():
            return None
        return openssl("rsa", "-in", str(key_file), "-passin", PASS_ENV, password=password).stdout.decode()

    def new_pending_key(self, role: Role, password: str) -> str:
        """Save the key before Apple sees it, so a crash cannot orphan a certificate."""
        key_file, csr_file = self.pending_files(role)
        encrypted = openssl("genrsa", "-aes256", "-passout", PASS_ENV, "2048", password=password).stdout
        self.write(key_file, encrypted)
        key = self.pending_key(role, password)
        self.write(csr_file, openssl("req", "-new", "-sha256", "-key", "/dev/stdin", "-subj",
                                     f"/CN=nt_helper {role.portal_name}/C=CA", data=key.encode()).stdout)
        return key

    def save_bundle(self, bundle: bytes) -> None:
        if self.bundle_file.exists():
            self.write(self.directory / "identities.previous.p12", self.bundle_file.read_bytes())
        self.write(self.bundle_file, bundle)
        for role in ROLES:
            for path in self.pending_files(role):
                path.unlink(missing_ok=True)


def choose_identity(role: Role, available: list[Identity], active: dict[str, Certificate],
                    revocation=revocation_status) -> Identity | None:
    """Pick the longest-lived identity that is still good enough to ship with."""
    active_hashes = {certificate.sha1 for certificate in active.values()}
    for identity in sorted(available, key=lambda i: i.certificate.expires, reverse=True):
        certificate = identity.certificate
        if not role.matches(certificate.name) or certificate.days_left() < RENEW_DAYS:
            continue
        if role.api_type and certificate.sha1 not in active_hashes:
            continue
        if revocation(certificate) == "revoked":
            continue
        return identity
    return None


def adopt_pending(role: Role, key: str | None, active: dict[str, Certificate]) -> Identity | None:
    if key is None:
        return None
    public = public_key_of(key)
    for certificate in active.values():
        if certificate.public_key == public and role.matches(certificate.name):
            return Identity(certificate, key)
    return None


def create_identity(role: Role, store: Store, password: str, api: AppleAPI) -> Identity:
    key = store.pending_key(role, password) or store.new_pending_key(role, password)
    csr_file = store.pending_files(role)[1]
    try:
        certificate = api.create_certificate(role, csr_file.read_text())
    except SigningError as error:
        # The request may have succeeded even though the reply was lost.
        adopted = adopt_pending(role, key, api.certificates())
        if adopted:
            return adopted
        raise SigningError(
            f"{error}\n\nNo {role.portal_name} certificate was created, and GitHub was not changed.\n"
            "If Apple says you have too many, revoke one you no longer use and run this again.\n"
            f"Otherwise create it by hand: open {PORTAL}, choose '{role.portal_name}' and upload\n"
            f"  {csr_file}\n"
            "You do not need to download the result. Run this again and it will be picked up.") from None
    if certificate.public_key != public_key_of(key) or not role.matches(certificate.name):
        raise SigningError(f"Apple returned an unexpected certificate, '{certificate.name}', "
                           f"for {role.portal_name}")
    return Identity(certificate, key)


def current_profile(spec: ProfileSpec, existing: list[dict], distribution: Certificate) -> Profile | None:
    for item in existing:
        attributes = item["attributes"]
        if (attributes.get("profileState") != "ACTIVE" or attributes.get("profileType") != spec.api_type
                or not attributes.get("profileContent")):
            continue
        profile = Profile.read(base64.b64decode(attributes["profileContent"]))
        if not profile.problems(spec, distribution, RENEW_DAYS):
            return profile
    return None


def renew(api: AppleAPI, store: Store, mac: Mac, github: GitHub, imported: list[Identity],
          dry_run: bool, confirm, revocation=revocation_status) -> dict[str, str] | None:
    github.preflight()
    active = api.certificates()
    password = store.password(create=not dry_run)
    available = list(imported)
    if password and store.bundle_file.exists():
        available += read_bundle(store.bundle_file.read_bytes(), password)

    chosen: dict[str, Identity] = {}
    to_create = []
    print("\nCertificates")
    for role in ROLES:
        identity = choose_identity(role, available, active, revocation)
        if identity is None and role.api_type and password:
            identity = adopt_pending(role, store.pending_key(role, password), active)
        if identity:
            chosen[role.key] = identity
            print(f"  Keep    {identity.certificate.name}: {expiry_text(identity.certificate.expires)}")
        elif role.api_type:
            to_create.append(role)
            print(f"  Create  {role.portal_name}")
        else:
            raise SigningError(
                f"No usable {role.portal_name} certificate. Apple only lets the Account Holder create one, so "
                "this tool cannot. In Keychain Access, open My Certificates, export "
                f"'{role.name}' as a .p12, then run this again with --import FILE.p12")

    bundle_resources = {spec.secret: api.bundle_resource(spec.bundle_id) for spec in PROFILES}
    existing = {spec.secret: api.profiles(spec) for spec in PROFILES}
    profiles: dict[str, Profile] = {}
    print("\nProvisioning profiles")
    for spec in PROFILES:
        distribution = chosen.get(DISTRIBUTION.key)
        profile = current_profile(spec, existing[spec.secret], distribution.certificate) if distribution else None
        if profile:
            profiles[spec.secret] = profile
        action = "Keep   " if profile else "Replace" if existing[spec.secret] else "Create "
        print(f"  {action} {spec.name} ({spec.bundle_id})")

    names = [CERTIFICATES_SECRET, PASSWORD_SECRET] + [spec.secret for spec in PROFILES]
    print(f"\nGitHub secrets to replace in {github.repo}\n  " + "\n  ".join(names))
    print("\nNo existing certificate will be revoked.")
    if dry_run:
        print("\nDry run: nothing was changed.")
        return None
    if not confirm():
        print("Stopped. Nothing was changed.")
        return None

    for role in to_create:
        print(f"\nCreating {role.portal_name} certificate...")
        chosen[role.key] = create_identity(role, store, password, api)
    identities = [chosen[role.key] for role in ROLES]
    print("\nBuilding and testing the certificate bundle...")
    bundle = mac.pack(identities, password)
    store.save_bundle(bundle)
    mac.trial_sign(bundle, password)

    distribution = chosen[DISTRIBUTION.key].certificate
    if len(profiles) < len(PROFILES):
        print("\nCreating provisioning profiles...")
        resource = next((i for i, c in api.certificates().items() if c.sha1 == distribution.sha1), None)
        if resource is None:
            raise SigningError("Apple does not list the Apple Distribution certificate yet. Run this again shortly.")
        for spec in PROFILES:
            if spec.secret in profiles:
                continue
            for item in existing[spec.secret]:
                api.delete_profile(item["id"])
            profiles[spec.secret] = api.create_profile(spec, bundle_resources[spec.secret], resource)
            print(f"  Created {spec.name}")

    values = {spec.secret: base64.b64encode(profiles[spec.secret].content).decode() for spec in PROFILES}
    values[CERTIFICATES_SECRET] = base64.b64encode(bundle).decode()
    values[PASSWORD_SECRET] = password
    problems, _ = check_secrets(values, WARN_DAYS, revocation)
    if problems:
        raise SigningError("The new files did not pass the final check, so GitHub was not changed:\n  "
                           + "\n  ".join(problems))
    print("\nEverything matches. Updating GitHub...")
    github.upload(values)
    return values


def find_key(path: Path | None) -> Path:
    if path:
        if not path.is_file():
            raise SigningError(f"No API key at {path}")
        return path
    folder = Path.home() / ".appstoreconnect" / "private_keys"
    found = sorted(folder.glob("AuthKey_*.p8"))
    if len(found) != 1:
        raise SigningError(f"Found {len(found)} API keys in {folder}. Pass the right one with --key AuthKey_XXXX.p8")
    return found[0]


def run_renew(args: argparse.Namespace) -> int:
    if platform.system() != "Darwin":
        raise SigningError("renew must run on a Mac")
    mac = Mac()
    store = Store(Path.home() / "Library" / "Application Support" / "nt_helper-apple-signing", mac)
    store.prepare()
    config = store.config()
    key_file = find_key(args.key)
    named = re.fullmatch(r"AuthKey_([A-Z0-9]+)\.p8", key_file.name)
    key_id = args.key_id or (named.group(1) if named else None)
    issuer = args.issuer or config.get("issuer")
    if not key_id:
        raise SigningError("Pass the key ID with --key-id, or keep Apple's file name (AuthKey_KEYID.p8)")
    if not issuer:
        raise SigningError("Pass the issuer ID with --issuer. It is shown above the Team Keys list in "
                           "App Store Connect > Users and Access > Integrations.")
    imported = []
    if args.import_file:
        imported = read_bundle(args.import_file.read_bytes(), getpass.getpass(f"Password for {args.import_file.name}: "))
        if not imported:
            raise SigningError(f"{args.import_file} has no certificate with its private key")

    github = GitHub(args.repo)
    api = AppleAPI(key_file, key_id, issuer)
    def confirm() -> bool:
        return args.yes or input("\nContinue? [y/N] ").strip().lower() in ("y", "yes")
    if renew(api, store, mac, github, imported, args.dry_run, confirm) is None:
        return 0
    store.write(store.config_file, json.dumps({"issuer": issuer}).encode())
    print("\nDone. GitHub has new signing files.")
    try:
        github.start_check()
        print(f"Started a check of what GitHub now holds: https://github.com/{args.repo}/actions/workflows/{CHECK_WORKFLOW}")
    except SigningError as error:
        print(f"The secrets are updated, but the follow-up check did not start: {error}")
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    renewing = commands.add_parser("renew", help="renew certificates and profiles, then update GitHub")
    renewing.add_argument("--key", type=Path, help="App Store Connect Team key (.p8); default: the only key in ~/.appstoreconnect/private_keys")
    renewing.add_argument("--key-id", help="default: taken from the AuthKey_KEYID.p8 file name")
    renewing.add_argument("--issuer", help="issuer ID; remembered after the first successful run")
    renewing.add_argument("--import", dest="import_file", type=Path, metavar="FILE.p12",
                          help="add certificates exported from Keychain Access (needed on the first run)")
    renewing.add_argument("--repo", default=REPO)
    renewing.add_argument("--dry-run", action="store_true", help="show the plan and change nothing")
    renewing.add_argument("--yes", action="store_true", help="do not ask before making changes")
    renewing.set_defaults(run=run_renew)
    checking = commands.add_parser("check", help="check the signing secrets given in the environment")
    checking.add_argument("--days", type=int, default=WARN_DAYS, help="warn this many days before expiry")
    checking.add_argument("--report", type=Path, help="also write the Markdown report here")
    checking.set_defaults(run=run_check)
    args = parser.parse_args(argv)
    try:
        return args.run(args)
    except SigningError as error:
        print(f"\nError: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
