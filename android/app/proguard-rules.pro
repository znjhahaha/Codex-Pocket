# Release identity is supplied by the owner via ignored local configuration or environment.

# Names are kept: the sources are public, reports from users stay readable without a mapping file,
# and nothing that finds a class or member by name can lose it to renaming. R8 still removes what
# is unused and optimises the rest.
-dontobfuscate
-keepattributes SourceFile,LineNumberTable,Signature,InnerClasses,EnclosingMethod,*Annotation*

# Called from native code (native/p2p) by name.
-keep class dev.codexpocket.wire.DataChannelTransport { *; }

# SSH: sshj picks ciphers, key types and its security provider by class name, and Bouncy Castle
# registers every algorithm it offers the same way.
-keep class net.schmizz.** { *; }
-keep class com.hierynomus.** { *; }
-keep class net.i2p.crypto.eddsa.** { *; }
-keep class org.bouncycastle.** { *; }
-dontwarn org.bouncycastle.**
-dontwarn net.schmizz.**
-dontwarn com.hierynomus.**
-dontwarn org.slf4j.**
-dontwarn org.ietf.jgss.**
-dontwarn javax.naming.**
-dontwarn sun.security.**
-dontwarn com.jcraft.jzlib.**

# Formula typesetting reads its symbol and font tables by class name.
-keep class ru.noties.jlatexmath.** { *; }
-keep class org.scilab.forge.jlatexmath.** { *; }

# Huawei push is reached by reflection (PushRegistration) and only in a build given an App ID.
-keep class com.huawei.hms.** { *; }
-dontwarn com.huawei.**

# Annotation processors named by Markwon's syntax highlighter; they do not exist at run time.
-dontwarn javax.annotation.processing.**
-dontwarn javax.lang.model.**
-dontwarn javax.tools.**
