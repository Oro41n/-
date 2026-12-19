# Tangible Anchor iPhone ARKit client

This is the native iPhone prototype. Open these files in a new Xcode iOS App project named `TangibleAnchorAR`.

Capabilities used
- ARKit world tracking
- RealityKit world anchor
- Horizontal and vertical plane detection
- Optional scene mesh reconstruction

The model is anchored in world space at 3 meters in front of the device. Replace the generated box with a USDZ model exported from the project CAD pipeline.

A Windows machine cannot compile or sign an iOS ARKit application. Compilation requires Xcode on macOS.
