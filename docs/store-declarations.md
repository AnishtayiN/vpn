# Store declarations (Play Console / App Store)

## Google Play

- **Foreground service `specialUse`**: the VPN tunnel must keep running
  while the user uses other apps; the service shows a persistent
  notification with disconnect. Declare subtype justification: "VPN tunnel
  (VpnService) must stay alive to route device traffic; user-visible
  notification with stop action."
- **`QUERY_ALL_PACKAGES`**: used only for the per-app split-tunneling
  picker so the user can choose which installed apps bypass/use the VPN.
  The package list never leaves the device. If Play rejects the broad
  permission, fall back to `<queries>` + a manual package-name entry.
- **VPN declaration**: core functionality is a VPN (`VpnService`); data
  collected is limited to licence/session metadata (see SECURITY.md).

## Apple / iOS privacy

`overlays/ios/Runner/PrivacyInfo.xcprivacy` declares: DeviceID + UserID
(linked, app functionality, no tracking) and required-reason APIs
UserDefaults (CA92.1), FileTimestamp (C617.1), SystemBootTime (35F9.1).
Audit 2026-12-27: no `statfs`/DiskSpace use in the Swift/Rust overlays, so
no DiskSpace reason is declared; re-audit when adding native code or
static libs, and complete the manifest for any new required-reason API.
