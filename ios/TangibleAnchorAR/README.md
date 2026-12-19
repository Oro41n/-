# Tangible Anchor · iPhone ARKit viewer

Open Nearby on the website in Safari, then choose iPhone AR. Confirm the HTTPS origin on first use. Only trust your own server. The iPhone must trust the server certificate and be able to reach the host. The application uses a nonpersistent web session and does not need a user account.

The tangibleanchor://watch URL accepts a server origin and optional published site ID. The native camera stays in ARSCNView. A transparent WKWebView at /watch.html?mode=arkit receives camera matrices and location from the device. The matching website build must implement receiveAnchorFrame. No placement gestures or authoring UI are enabled.

ARKit gravity and heading alignment initializes a local world. The first usable geographic fix registers the origin. Further location readings select nearby content. Relative camera motion comes from ARKit. Ground height is estimated at 1.6 m below the initial camera. This does not guarantee surveyed alignment or persistence between sessions.

Build with XcodeGen using project.yml. The GitHub Actions workflow builds an unsigned IPA. Sign it for a provisioned iPhone before installation.
