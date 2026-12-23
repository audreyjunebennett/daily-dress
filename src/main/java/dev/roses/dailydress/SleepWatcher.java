package dev.roses.dailydress;

import net.fabricmc.fabric.api.event.lifecycle.v1.ServerTickEvents;
import net.minecraft.server.level.ServerLevel;
import net.minecraft.server.level.ServerPlayer;
import net.minecraft.world.level.Level;

import java.util.HashSet;
import java.util.Set;
import java.util.UUID;

public final class SleepWatcher {
    private static final long DAY = 24_000;
    private static final long NIGHT_START = 12_000;

    private final WardrobeService wardrobe;
    private final Set<UUID> awakeDuringNight = new HashSet<>();
    private final Set<UUID> sleepersBeforeTick = new HashSet<>();
    private long before;
    private Long lastTickEnd;

    public SleepWatcher(WardrobeService wardrobe) {
        this.wardrobe = wardrobe;
    }

    public void register() {
        ServerTickEvents.START_LEVEL_TICK.register(this::startWorldTick);
        ServerTickEvents.END_LEVEL_TICK.register(this::endWorldTick);
    }

    private void startWorldTick(ServerLevel level) {
        if (!Level.OVERWORLD.equals(level.dimension())) return;
        before = level.getOverworldClockTime();
        if (lastTickEnd != null && before != lastTickEnd && before != lastTickEnd + 1) {
            awakeDuringNight.clear();
        }
        sleepersBeforeTick.clear();
        // Vanilla wakes sleepers during the tick that skips the night.
        for (ServerPlayer player : level.players()) {
            if (player.isSleeping() && player.getSleepTimer() >= 99) {
                sleepersBeforeTick.add(player.getUUID());
            }
        }
    }

    private void endWorldTick(ServerLevel level) {
        if (!Level.OVERWORLD.equals(level.dimension())) return;
        long after = level.getOverworldClockTime();
        Long previous = lastTickEnd;
        lastTickEnd = after;
        boolean naturalTick = previous != null && after == previous + 1;
        boolean dawn = naturalTick && Math.floorMod(after, DAY) == 0;
        long phaseBefore = Math.floorMod(before, DAY);
        boolean sleepSkip = phaseBefore >= NIGHT_START && Math.floorMod(after, DAY) < 2_000
                && Math.floorDiv(after, DAY) > Math.floorDiv(before, DAY)
                && !sleepersBeforeTick.isEmpty()
                && level.players().stream().noneMatch(ServerPlayer::isSleeping);

        awakeDuringNight.removeIf(id -> level.getPlayerByUUID(id) == null);
        if (dawn || sleepSkip) {
            for (ServerPlayer player : level.players()) {
                UUID id = player.getUUID();
                if (sleepersBeforeTick.contains(id)) wardrobe.dressAfterSleep(player);
                else if (awakeDuringNight.contains(id)) wardrobe.missedNight(player);
            }
            awakeDuringNight.clear();
        } else if (naturalTick && Math.floorMod(after, DAY) >= NIGHT_START) {
            for (ServerPlayer player : level.players()) {
                if (!player.isSleeping()) awakeDuringNight.add(player.getUUID());
            }
        } else if (previous == null || after != previous || Math.floorMod(after, DAY) < NIGHT_START) {
            awakeDuringNight.clear();
        }
    }
}
