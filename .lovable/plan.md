# Add SMS OTP to visitor registration

## What will change
- Add an OTP step after mobile-number entry and before visitor lookup. Existing registration, returning-visitor, success/pass, and webhook payload behavior stays intact.
- Send and verify codes through the Twilio project connection from server-side functions only. Create a server-verified, same-number browser session and require it for lookup and visit submission.
- Add clear wrong/expired/send-failure states, number change, and a resend countdown. Add cross-device server limits using a private database record if approved in the open question; otherwise rely on Twilio Verify protections plus the screen cooldown.

## Technical details
- Use Twilio Verify's HTTP API through the linked Lovable connector; keep connector credentials out of browser code.
- Keep verification sessions server-verifiable and scoped to the mobile number. Store any approved send/failed-attempt counters in a service-role-only table with RLS enabled and explicit grants.
- Preserve the current visitor lookup, registration form, n8n request fields, and Visitor Pass.

## Validation
- Check first-time, returning, wrong/expired code, resend, change-number, and session reuse paths; use a test-only API stub where real SMS is unavailable.
- Live SMS remains pending until a real SMS is received and verified on an approved Indian test number. If Twilio or its Verify Service SID is unavailable, state exactly what must be added in Lovable.