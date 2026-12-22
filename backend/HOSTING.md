# Hosting the REN API on a subdomain

The screenshot shows a hosting-panel subdomain mapped to `/public_html/rnn` and currently marked as not pointing. This folder must run the Node service; copying the Flutter APK here does not make an Android app install or run in a browser.

## Required hosting features

- Node.js app hosting with a persistent process and WebSocket upgrade support.
- PostgreSQL database and a private database connection string.
- HTTPS certificate for the subdomain.
- DNS A/AAAA or CNAME record matching the hosting provider's instructions.

## Deployment outline

1. In the hosting panel, configure the subdomain's DNS using the exact target provided by the host. Wait for DNS and HTTPS provisioning.
2. Create a Node.js application rooted at this `backend` directory, with startup command `npm start` and Node 18 or newer.
3. Set `PORT` as required by the panel, `DATABASE_URL` as a private environment variable, and `PGSSL=true` if the provider requires TLS to PostgreSQL.
4. Create PostgreSQL and apply `migrations/001_init.sql` after enabling `pgcrypto`.
5. Install dependencies with `npm install`, then start/restart the app from the hosting panel.
6. Confirm `https://YOUR_SUBDOMAIN/health` returns `{"ok":true}` and that `/v1/events` WebSocket upgrades are allowed.

Do not publish this backend publicly yet. Its sample authorization checks do not validate identity or device ownership. It needs real authentication, authorization, rate limiting, and encrypted message handling before public deployment. DNS targets and Node setup steps depend on the hosting provider; the screenshot alone does not provide them.
