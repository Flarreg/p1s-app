# JNA and the UniFFI bindings are reached by reflection from native code.
-keep class com.sun.jna.** { *; }
-keep class * implements com.sun.jna.** { *; }
-dontwarn java.awt.**
-keep class uniffi.** { *; }
# The CAD kernel's JNA structures are filled by field name, and the CAD
# document is read and written with kotlinx.serialization.
-keep class com.printdeck.android.model.cad.** { *; }
