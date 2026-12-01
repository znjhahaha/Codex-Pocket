# Pocket push gateway

The gateway accepts authenticated device registrations and opaque event IDs.
It never receives conversation text, project paths, model credentials or approval answers.

Existing Huawei clients keep using `{deviceId, token}`. iOS registers
`{deviceId, token, provider:"apns", environment:"sandbox"|"production"}`.
Development APNs uses sandbox; TestFlight and App Store use production. Token
rotation replaces the registration. A notification opens the app, which resolves
the event over its paired encrypted connection; it is never execution authority.
APNs includes the opaque pairing `deviceId` with `eventId`, so a phone paired
with several computers resolves the event on its originating computer. These
IDs contain no conversation content and do not replace connection authentication.

Configure `POCKET_PUSH_SECRET` and `POCKET_PUSH_STATE` as before. Configure either
or both providers:

- Huawei: `HUAWEI_APP_ID`, `HUAWEI_APP_SECRET`.
- Apple: `APNS_KEY_FILE` (mounted private `.p8` file), `APNS_KEY_ID`,
  `APNS_TEAM_ID`, `APNS_TOPIC` (the iPhone bundle identifier).

Keep the key file outside images, source control and client apps. APNs uses
HTTP/2, ES256 provider tokens and alert notifications. A 200 provider response
means submission, not delivery to the phone. An interrupted or rejected provider
request remains unconfirmed and the same event is not automatically replayed.

Run `npm test` here for legacy and APNs registration, request and recovery checks.
No test sends to a real push provider.
