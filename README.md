# Camere (QR pairing test build)

Same Firebase project as the Owner app: `hotel-management-dba0c`.
No Cloud Functions needed (works on the free Spark plan).

## Android app identity
The camera app uses the Android application ID `com.example.camera_device`;
the Owner app uses `com.example.aura_care`. Keep these IDs different so Android
can install both apps on the same phone. Sharing a Firebase project does not
require sharing an Android application ID.

## Setup (once)
1. Install Flutter and make sure `flutter doctor` is happy.
2. In this folder run:
   `powershell -ExecutionPolicy Bypass -File .\setup.ps1`
   (creates the Android project, adds permissions, sets minSdk 24, runs pub get)
3. Connect the camera phone and run `flutter run`.

## Firebase prerequisites
- Authentication > Sign-in method > **Anonymous: enabled**
- The client-side-pairing `firestore.rules` is deployed
- Old `devices/*` documents deleted (they have no `cameraUid`)

## How it works
1. App signs in anonymously and creates `devices/{uuid}` with `cameraUid`.
2. Unpaired: opens directly into the QR scanner.
3. Scan the Owner's QR (`aura-pair:v1:<token>`). The app checks the token,
   then a single atomic batch marks it used and writes `ownerId`.
   Firestore rules verify the token (unused, under 120 s, same owner).
4. Paired: shows "Paired with Owner" and sends a heartbeat every 15 s.
   Unpair from the Owner app and the scanner comes back.

## Not included (later milestones)
Person detection, WebRTC streaming, push alerts, recording.
