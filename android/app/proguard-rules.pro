# OkHttp detects these optional desktop TLS providers and uses Android TLS
# when they are absent. SLF4J also supports its built-in no-op fallback.
-dontwarn org.bouncycastle.jsse.**
-dontwarn org.conscrypt.**
-dontwarn org.openjsse.**
-dontwarn org.slf4j.impl.StaticLoggerBinder

# The native Node library exports a JNI entry using this class/method name.
-keep class com.petrox.petrox_app.NativeNode { *; }

# SignalR's Java hub messages are serialized by Gson using their field names.
-keep class com.microsoft.signalr.** { *; }
