# WebRTC (LiveKit meetings) is called from native code through JNI; R8 must
# not rename or remove it in release builds.
-keep class org.webrtc.** { *; }
-dontwarn org.webrtc.**
-keep class com.cloudwebrtc.webrtc.** { *; }
