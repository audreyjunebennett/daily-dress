package dev.roses.dailydress.client;

import dev.roses.dailydress.SyncPackets;
import dev.roses.dailydress.mixin.LocalSkinCache;
import net.fabricmc.api.ClientModInitializer;
import net.fabricmc.fabric.api.client.networking.v1.ClientPlayNetworking;

public final class DailyDressClient implements ClientModInitializer {
    @Override
    public void onInitializeClient() {
        new ClientWardrobeSync().register();
        ClientPlayNetworking.registerGlobalReceiver(SyncPackets.SkinRefreshPayload.TYPE, (payload, context) -> {
            if (context.client().player instanceof LocalSkinCache cache) {
                cache.dailyDress$setPlayerInfo(null);
            }
        });
    }
}
