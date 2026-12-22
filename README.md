# REN Remote SIM

Flutter Android starter for a remote SIM gateway product. The repository contains the Flutter client, an Android permission bridge, and an initial Node/PostgreSQL backend scaffold.

## Current status

The Flutter app now has email/password device registration, pairing code entry, remote inbox polling and outgoing request submission. Android includes an incoming SMS broadcast receiver that combines multipart messages, identifies the subscription ID where Android provides it, hashes a deduplication ID, and attempts backend sync with bounded retries. While the gateway app is open, it polls queued outgoing requests and submits them through SmsManager. It does not provide durable offline retries, background queue processing after the app is closed, user-selected SIM routing for queued requests, or delivery receipts. Calling is not implemented.

The PHP/MySQL API is deployed at `https://rnn.clarinzarcm.com/api/` and its health endpoint has been verified with the database connection. SMS message contents are not encrypted at rest. Do not use this build for sensitive SMS. Real-device two-phone carrier testing remains required. See `backend/php/README.md`.

## Build Android debug APK

Install Flutter, Android Studio/Android SDK and accept Android SDK licenses. From this folder:

```powershell
flutter pub get
flutter build apk --debug
```

APK: `build\app\outputs\flutter-apk\app-debug.apk`.

Install on an attached Android device with `flutter install` or `adb install -r build\app\outputs\flutter-apk\app-debug.apk`. Validate SMS permissions and carrier behavior on physical devices. Google Play restricts SMS permissions to eligible core use cases; distribution approval is not guaranteed.

## Backend scaffold

Requires Node.js and PostgreSQL. Create a database, apply `backend/migrations/001_init.sql` after enabling `pgcrypto`, copy `backend/.env.example` to `.env`, then run `npm install` and `npm start` in `backend`. Use HTTPS in deployment. The current sample pairing route assumes an authorization header but does not validate it, so keep this scaffold local until authentication and authorization are implemented.

## Release signing

Create a private Android keystore and configure a release signing config through local Gradle properties or environment variables. Never commit the keystore or passwords. The generated release configuration currently uses Flutter's default debug signing until a private release key is configured.
# REN
