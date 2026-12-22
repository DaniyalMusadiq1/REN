# REN PHP API for Hostinger shared hosting

This is a PHP 8.1+ and MySQL port of the API scaffold. It provides device registration, bearer token authentication, one-time pairing codes, device authorization/revocation, gateway heartbeat, incoming SMS storage, remote SMS request queue, and gateway polling/status routes. It does not make cellular SMS work by itself: the Android app must implement gateway SMS_RECEIVED ingestion and poll `/v1/gateway/sms/next`, then call Android SmsManager and report status. Remote inbox polling is at `/v1/sms/messages?gatewayId=...`. WebSockets are not required; clients must poll over HTTPS.

## Hostinger setup

1. Make a MySQL database and user in hPanel. Import `schema.mysql.sql` using phpMyAdmin.
2. Upload the contents of this directory into `/public_html/rnn/api/` (keep `index.php`, `.htaccess`, and schema file together).
3. Configure the five `REN_DB_*` and `REN_BASE_PATH` values as server environment variables if supported. PHP `getenv()` must return them. Do not put a live password in a public directory or commit it to GitHub.
4. Enable HTTPS. Check `https://rnn.clarinzarcm.com/api/health`.
5. Remove any default placeholder page only after verifying deployment backups and the API route.

## Important security limits

Registration and token authentication are implemented, and tokens are stored hashed. Message bodies are currently stored in MySQL as plaintext despite the column name `message_ciphertext`; do not use with real/private messages until end-to-end encryption is implemented. Pairing currently authorizes SMS immediately when a valid one-time code is claimed. Add consent confirmation, rate limiting, OTP/email verification, password reset, audit coverage and abuse protections before public production use. Do not claim production readiness yet.
