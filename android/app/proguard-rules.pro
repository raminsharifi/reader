# Keep kotlinx.serialization serializers
-keepattributes *Annotation*, InnerClasses
-dontnote kotlinx.serialization.AnnotationsKt

-keepclassmembers class kotlinx.serialization.json.** {
    *** Companion;
}
-keepclasseswithmembers class kotlinx.serialization.json.** {
    kotlinx.serialization.KSerializer serializer(...);
}
-keep,includedescriptorclasses class com.phonon.reader.model.**$$serializer { *; }
-keepclassmembers class com.phonon.reader.model.** {
    *** Companion;
}
-keepclasseswithmembers class com.phonon.reader.model.** {
    kotlinx.serialization.KSerializer serializer(...);
}
