
# WorkManager (used by Glance widgets) creates its Room database by reflection (`<Database>_Impl` + no-arg
# constructor). Keep them so the release build doesn't crash at startup (Android 1.2, Dec 2026).
-keep class * extends androidx.room.RoomDatabase { <init>(); }
