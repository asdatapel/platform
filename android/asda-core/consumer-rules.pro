# Keep AsdaCore serialization models intact when R8/ProGuard is enabled.
-keepattributes *Annotation*
-keep class com.asdatapel.core.** { *; }
