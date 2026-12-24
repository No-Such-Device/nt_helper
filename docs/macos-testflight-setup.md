# macOS TestFlight Setup Guide

This guide explains how to set up the GitHub Actions workflow to deploy the macOS app to TestFlight.

## Prerequisites

- Apple Developer account with App Store Connect access
- Access to the GitHub repository secrets

## Step 1: Certificates, Profiles and Signing Secrets

`tool/apple_signing.py` creates the certificates and provisioning profiles and
updates the GitHub secrets. Follow [Apple signing](apple-signing.md) after the
App IDs in Step 2 exist.

## Step 2: Create App ID

1. Go to [Identifiers](https://developer.apple.com/account/resources/identifiers/list)
2. Click "+" → "App IDs" → "App"
3. Platform: **macOS**
4. Description: `nt_helper macOS`
5. Bundle ID: `dev.nosuch.macos.ntHelper` (Explicit)
6. Capabilities: Enable only what you need:
   - No special capabilities needed for camera (uses standard AVFoundation)
7. Click "Continue" and "Register"

## Step 3: Create App in App Store Connect

Before uploading, you need to create the app in App Store Connect:

1. Go to [App Store Connect](https://appstoreconnect.apple.com/apps)
2. Click "+" → "New App"
3. Platforms: **macOS**
4. Name: `nt_helper` (or your preferred display name)
5. Primary Language: English (or your preference)
6. Bundle ID: Select `dev.nosuch.macos.ntHelper`
7. SKU: `nt_helper_macos` (any unique identifier)
8. User Access: Full Access (or your preference)

## Step 4: Verify Existing Secrets

These secrets should already exist from iOS deployment:

| Secret | Used For |
|--------|----------|
| `APPLE_CERTIFICATES` | Combined .p12 with distribution + installer certs |
| `APPLE_CERTIFICATES_PASSWORD` | Password for the .p12 file |
| `MACOS_APPLE_ID` | Your Apple ID email |
| `APP_SPECIFIC_PASSWORD` | App-specific password for upload |

## Files Created/Modified

The workflow update created these files:

| File | Purpose |
|------|---------|
| `macos/Runner/AppStore.entitlements` | Sandboxed entitlements for App Store |
| `macos/ExportOptions.plist` | Export options for App Store builds |
| `.github/workflows/tag-build.yml` | Added `macos_testflight` job |

## Running the Build

### Automatic (on tag push)
The macOS TestFlight build runs automatically when the verified version tag is
pushed. Prepare the version on a release branch with `./version`, merge its PR
after CI passes, then verify merged `main` before creating and pushing the exact
tag. Follow [the release procedure](../AGENTS.md#release); the script does not
create tags or bypass branch protection.

### Manual (workflow dispatch)
1. Go to Actions → "Multi-Platform Build"
2. Click "Run workflow"
3. Enter `macos_testflight` in the platforms field (or leave as `all`)

## Troubleshooting

### "No signing identity found"
- Run the "Apple signing check" workflow to see which certificate is missing, expired or revoked
- Renew it with `python3 tool/apple_signing.py renew`; see [Apple signing](apple-signing.md)

### "Provisioning profile doesn't match"
- Ensure the bundle ID in the profile matches `dev.nosuch.macos.ntHelper`
- Run `python3 tool/apple_signing.py renew`, which rebuilds profiles that do not match the certificate

### "App not found in App Store Connect"
- Create the app in App Store Connect before the first upload
- Ensure the bundle ID matches exactly

### Sandbox Issues
The App Store build uses `macos/Runner/AppStore.entitlements` with sandboxing enabled. If you encounter sandbox-related crashes:
1. Test locally with sandbox enabled
2. Ensure all file access uses standard APIs
3. Camera access should work via the `com.apple.security.device.camera` entitlement

## Certificate Identity Names

The workflow uses these exact certificate identity names:
- App signing: `Apple Distribution: Neal Sanche (KN424RZG26)`
- Package signing: `3rd Party Mac Developer Installer: Neal Sanche (KN424RZG26)`

If your certificates have different names, update the workflow accordingly.
