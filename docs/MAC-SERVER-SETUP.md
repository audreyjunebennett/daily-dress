# Daily Dress on a Mac Fabric server

Use the `codex/daily-dress-studio` branch for this handoff. Build in a separate checkout and confirm the server's Minecraft and Fabric versions before changing the live instance.

1. With a Java 25 JDK installed, run these from the checkout:

   ```sh
   export JAVA_HOME="$(/usr/libexec/java_home -v 25)"
   sh ./gradlew -Dorg.gradle.java.home="$JAVA_HOME" build
   ```

   The command overrides the Windows-only Gradle JDK path in the repo. The installable Daily Dress JAR is in `build/libs/`. Use the normal JAR, excluding sources and developer JARs.

2. Stage the JAR on a disposable Minecraft 26.4 Fabric server with Java 25, Fabric API, and compatible Fabric Skin Restorer. The versions pinned in `gradle.properties` are the starting point. Use the same Daily Dress build on the client for testing.
3. Verify the staging server starts and accepts a client with the starter outbox. Use `/dailydress on` and `/dailydress wear ` with Tab completion. Check that sleeping rotates regular outfits and that a missed night can pick the approved pajamas.
4. For the live server, arrange a maintenance window and verified backup before replacing any existing Daily Dress JAR. Keep the existing world and `config/daily-dress` state. Restart and check logs and a client join.

The starter wardrobe goes into Lynn's **client** profile. The server receives it over the authenticated connection and stores it under that player's UUID. The Styler and the browseable PNG folder can stay on her computer.
