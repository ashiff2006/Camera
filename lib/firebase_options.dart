import 'package:firebase_core/firebase_core.dart' show FirebaseOptions;
import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, kIsWeb, TargetPlatform;

/// Same Firebase project as the Owner app (hotel-management-dba0c).
class DefaultFirebaseOptions {
  static FirebaseOptions get currentPlatform {
    if (kIsWeb) {
      return web;
    }
    if (defaultTargetPlatform == TargetPlatform.android) {
      return android;
    }
    throw UnsupportedError(
      'The camera app is not configured for ${defaultTargetPlatform.name}.',
    );
  }

  static const FirebaseOptions android = FirebaseOptions(
    apiKey: 'AIzaSyAGPUkslmr5LznZiDL6VskNZ9i836oO2y4',
    appId: '1:567759637698:android:977f03271d50a80d30bf5b',
    messagingSenderId: '567759637698',
    projectId: 'hotel-management-dba0c',
    storageBucket: 'hotel-management-dba0c.firebasestorage.app',
  );

  static FirebaseOptions get web => FirebaseOptions(
        apiKey: const String.fromEnvironment(
          'FIREBASE_WEB_API_KEY',
          defaultValue: 'AIzaSyAGPUkslmr5LznZiDL6VskNZ9i836oO2y4',
        ),
        appId: const String.fromEnvironment(
          'FIREBASE_WEB_APP_ID',
          defaultValue: '1:567759637698:web:aura-care-camera',
        ),
        messagingSenderId: '567759637698',
        projectId: const String.fromEnvironment(
          'FIREBASE_WEB_PROJECT_ID',
          defaultValue: 'hotel-management-dba0c',
        ),
        authDomain: 'hotel-management-dba0c.firebaseapp.com',
        storageBucket: 'hotel-management-dba0c.firebasestorage.app',
      );
}
