# Chaw Camera

Chaw Camera adds an **Itachi crow effect** to your camera on Mac and iPhone. Start with the Mac preview to try it before setting up video calls.

## Try it on your Mac

Open Terminal in the `chaw-cam-effect` folder and run this if the app is already built.

```sh
open 'DerivedData/Build/Products/Debug/Chaw Camera.app'
```

If Terminal says the app is missing, build it with Xcode 26 on an Apple-silicon Mac running macOS 15 or later.

```sh
xcodebuild -project ChawCamera.xcodeproj -scheme ChawMac \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO build
```

Run the `open` command again after the build finishes. Allow camera access if macOS asks and turn off **Virtual camera** for the local preview.

### Try the effect

1. Keep the camera steady. Step out of view until the app says **Ready**.
2. In **Person** mode, step back in and close both eyes for **1.5 seconds**, then open them. The Sharingan appears in both eyes and blood runs from one eye. Keep your face in view during the eye effect.
3. The crows spread out from your body for **2.5 seconds**, then the full live camera returns. To stay out of view when it returns, step aside as the crows disperse. Use **Back to Live** to end the effect early.

Change the delay under **Triggers → Eye hold time**. To skip straight to the crows, click **Vanish** or press `V` on Mac. Press `R` on Mac to return to live video early.

To vanish an object, capture the background with the object removed. Choose **Object**, bring the object into view, click or tap it in the preview, then click **Vanish**.

If the background needs updating, choose **Recapture → Capture automatically** or **Capture after three seconds**.

## Use it in Zoom or Google Meet on Mac

To send the effect to other people, install Chaw Camera’s built-in virtual camera. This requires an Apple Developer team with the **System Extension** capability. A Personal Team can run the preview.

1. Open `ChawCamera.xcodeproj` in Xcode. Under **Signing & Capabilities**, select the same team for **ChawMac** and **CameraExtension**. The targets share an App Group.
2. Build **ChawMac** and move **Chaw Camera.app** to **Applications**. Open that copy and click **Enable camera extension**.
3. If prompted, approve **Chaw Camera** in **System Settings → General → Login Items & Extensions → Camera Extensions**.
4. Keep Chaw Camera open with **Virtual camera** on. Select **Chaw Camera** in Zoom or Meet’s camera menu.

[Apple camera extension guide](https://developer.apple.com/documentation/coremediaio/creating-a-camera-extension-with-core-media-i-o)

## Try it on iPhone

Open `ChawCamera.xcodeproj`, pick the **ChawiPhone** scheme, and use your Xcode signing team to run it on a physical iPhone with iOS 17 or later. You can try the effect in the local preview.

<details>
<summary>Set up live Zoom on iPhone</summary>

1. Download the [Zoom Meeting SDK for iOS](https://developers.zoom.us/docs/meeting-sdk/ios/get-started/). Copy `MobileRTC.xcframework`, `MobileRTCResources.bundle`, and `zoomcml.xcframework` from its `lib` folder into `App/iPhone/Vendor/`.
2. Install XcodeGen if needed with `brew install xcodegen`. Run `xcodegen generate --spec project.zoom.yml`, then open the project and run **ChawiPhone**. To return to the preview build, run `xcodegen generate`. [Zoom iOS integration guide](https://developers.zoom.us/docs/meeting-sdk/ios/integrate/)
3. In the same Zoom General app, enable Meeting SDK and user OAuth. Add the `user:read:token` scope and register `https://YOUR-AUTH-HOST/oauth/callback` as the redirect URL. [Zoom Users API](https://developers.zoom.us/docs/api/users/)
4. Run `node ZoomAuth/server.mjs` on Node.js 22 or later behind an HTTPS reverse proxy that forwards to `127.0.0.1:8787`. Set `CHAW_AUTH_ORIGIN` to the public HTTPS origin. Set `ZOOM_CLIENT_ID` and `ZOOM_CLIENT_SECRET` on the server.
5. In Chaw Camera, tap **Join Zoom**. Enter the HTTPS server address, sign in, then enter the meeting link or ID and your display name. After joining, tap **Start video**.

Test with a meeting hosted by your developer account first. External meetings require Zoom review and user authorization. [Zoom external meeting access](https://developers.zoom.us/docs/meeting-sdk/auth/zak/)

</details>

<details>
<summary>Developer notes and tests</summary>

Both apps share the `ChawEffects` package. To add an effect later, implement `CameraEffect` and register it in `EffectCatalog`.

```sh
swift test
node --test ZoomAuth/server.test.mjs
xcodebuild -project ChawCamera.xcodeproj -scheme ChawiPhone \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

To check a live call, join from a second device. During the animation, move an object outside the presenter’s silhouette and confirm it keeps moving in the other participant’s view. Check that the full live image returns after the crows leave.

</details>
