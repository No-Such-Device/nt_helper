# Apple signing

Releases need four certificates and three provisioning profiles. Most of them
last one year. `tool/apple_signing.py` renews them and updates the GitHub
secrets; a weekly workflow warns before they run out.

## Every year

When the "Apple signing files need renewal" issue appears, run this on the
release Mac:

```bash
python3 tool/apple_signing.py renew
```

It shows what it will keep, create and replace, then asks before changing
anything. Add `--dry-run` to see the plan only. When it finishes, it starts the
"Apple signing check" workflow, which closes the issue if GitHub's copies are
healthy.

Running it again is safe. It keeps anything with at least 45 days left.

## First run on a Mac

1. **API key.** In App Store Connect, open Users and Access > Integrations >
   App Store Connect API > **Team Keys** and create a key with the **Admin**
   role. Individual keys cannot manage certificates. Move the downloaded
   `AuthKey_KEYID.p8` to `~/.appstoreconnect/private_keys/` and keep a backup;
   Apple lets you download it only once. Copy the issuer ID shown above the
   list.
2. **Existing certificates.** In Keychain Access > My Certificates, select
   `Developer ID Application: Neal Sanche (KN424RZG26)` and any current
   `Apple Distribution` certificate, then export them together as a `.p12`.
3. **GitHub.** Make sure `gh auth status` shows an account that can change this
   repository's secrets.
4. Run it. The issuer ID is remembered for next time.

```bash
python3 tool/apple_signing.py renew --issuer ISSUER_ID --import FILE.p12
```

Delete the exported `.p12` afterwards.

## What it manages

| Secret | Contents |
| --- | --- |
| `APPLE_CERTIFICATES` | Apple Distribution, Mac Installer Distribution, Apple Development and Developer ID Application certificates with their private keys |
| `APPLE_CERTIFICATES_PASSWORD` | Password for that bundle |
| `APP_STORE_MOBILEPROVISION` | iOS App Store profile for `dev.nosuch.ntHelper` |
| `MAC_APP_STORE_PROVISIONPROFILE` | Mac App Store profile for `dev.nosuch.macos.ntHelper` |
| `NT_FLASH_PROVISIONPROFILE` | Mac App Store profile for `dev.nosuch.ntHelper.nt-flash` |

GitHub is updated only after the tool has imported the new bundle into a
temporary keychain, signed a file with every certificate, and confirmed that
each profile matches its app and certificate.

It never revokes a certificate. It replaces provisioning profiles only when they
have the names it uses.

## Developer ID

This certificate signs the Mac download. Only the Apple account holder can
create one, so the tool reuses the existing certificate, which is valid until
February 2030. To replace it, create one in the Apple Developer portal or Xcode,
export it from Keychain Access, and run `renew --import FILE.p12`.

## Files on the Mac

The tool keeps its own encrypted bundle in
`~/Library/Application Support/nt_helper-apple-signing/`. The password is in the
login keychain as "nt_helper Apple signing bundle". It does not add certificates
to the login keychain: the release runner searches that keychain too, and two
certificates with the same name can make signing fail. For the same reason, the
release workflow signs only from its own temporary keychain. During the signing
test the tool adds its temporary keychain to the search list, then removes it.

To move to another Mac, copy that folder and the keychain item, or start again
with the first-run steps.

## If something goes wrong

- **It stops partway.** Run the same command again. Private keys are saved before
  Apple is asked for a certificate, so finished work is picked up.
- **Apple says there are too many certificates.** Revoke one you no longer use in
  the Apple Developer portal. Revoking a distribution certificate also breaks
  any profile made with it.
- **Apple refuses to create a certificate through the API.** The error names a
  `.csr` file. Upload it in the portal, then run the command again. There is no
  need to download the result.
- **Apple refuses access.** Check that it is a Team key with the Admin role, and
  look for an unsigned agreement in App Store Connect.
