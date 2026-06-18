# Finish mobile/ setup — verify build & run

1. Check environment prerequisites
   1. Confirm Xcode/CocoaPods/Watchman versions are compatible with installed Pods and Expo SDK 56
   2. Confirm an iOS Simulator (or device) is available, since `ios` build is the primary target
2. Point mobile at the local backend (matches desktop dev workflow)
   1. Start the SSH tunnel (`make tunnel` in `backend/`) and run the API locally (`make run`), serving on `localhost:8080`
   2. Set `mobile/.env` to `EXPO_PUBLIC_API_URL=http://localhost:8080` (currently set to the deployed prod URL — `.env.example` already has the local value)
3. Launch the app
   1. Run `npx expo start -c` (or `npm run ios` to build/run the prebuilt Xcode project) and capture output for errors
   2. If `npm run ios` fails, fall back to opening `ios/TwoZero.xcworkspace` build logs for the actual compiler/linker error
4. Verify functionality
   1. Confirm app boots to the tab layout, navigate to Notes and HNotes screens
   2. Confirm a real API call succeeds (e.g. notes list loads) against the local backend
5. Fix any errors found
   1. Triage and fix build/runtime errors discovered in steps 3–4, re-verify after each fix
