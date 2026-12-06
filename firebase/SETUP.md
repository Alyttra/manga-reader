# Mio Manga: one-time Firebase setup (free, about 15 minutes)

Firebase's free **Spark** plan needs no card. Never click "Upgrade" or "Blaze".

1. Go to https://console.firebase.google.com, **Create a project**, name it `Mio Manga`. Google Analytics: off.
2. **Build › Authentication › Get started › Sign-in method**
   - Turn on **Email/Password** (only the first switch). Save.
   - Turn on **Google**, pick your email as support email, Save. Open Google again, expand
     **Web SDK configuration** and copy the **Web client ID**.
3. **Build › Firestore Database › Create database**: Standard edition, the location nearest you,
   **production mode**. Then open the **Rules** tab, replace everything with the contents of
   [`firestore.rules`](firestore.rules) and click **Publish**.
4. **Project settings** (gear icon) › **General**
   - Copy the **Project ID** and the **Web API key**.
   - **Add app › Android**: package name `io.github.alyttra.mangareader`, debug signing
     certificate SHA-1 `78:F8:8B:C6:1B:C3:B8:3C:B6:19:F0:4F:47:6E:0A:27:A9:98:10:50`.
     Register; you can skip the download and SDK steps.
   - **Add app › Apple (iOS)**: bundle ID `io.github.alyttra.mangareader`. Register, download
     `GoogleService-Info.plist` and copy its `CLIENT_ID` value. Skip the remaining steps.
5. Send the four values (Project ID, Web API key, Web client ID, iOS CLIENT_ID). They go in
   `app/firebase.json`. None of them are secret: the rules from step 3 are what keep data private.
