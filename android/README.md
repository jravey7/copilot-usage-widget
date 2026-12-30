# Copilot Usage for Android

A native Android companion to the Windows Copilot usage widget. It shows the current month's usage, projected pace and daily history, and includes a home-screen widget.

The chart matches the Windows widget's 7D, 30D, Month and Pace views. Tap a day to pin a daily readout with its model breakdown.

The Settings screen links directly to GitHub's Copilot subscription settings.

## Build

Use JDK 21 in Android Studio's Gradle settings (the app itself targets JVM 17), then use **Run**, or run:

```powershell
.\gradlew.bat assembleDebug
```

The APK is written to `app\build\outputs\apk\debug\app-debug.apk`.

## Use

1. Open the app and choose **Create token on GitHub**.
2. Generate a fine-grained personal token with read-only **Plan** account permission.
3. Paste it into the app, choose the Copilot plan allowance, and save.
4. Add **Copilot usage** to the Android home screen from the widget picker.

The token is encrypted with an Android Keystore key and is never included in the APK or sent anywhere except GitHub's API. The app refreshes when opened or when its home-screen widget is tapped. Android's WorkManager also refreshes the widget about every 15 minutes, when the operating system permits it.

The GitHub billing API may delay newly reported usage.
