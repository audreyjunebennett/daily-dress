package dev.roses.dailydress.client;

import dev.roses.dailydress.SyncPackets;
import dev.roses.dailydress.mixin.LocalSkinCache;
import net.fabricmc.api.ClientModInitializer;
import net.fabricmc.fabric.api.client.command.v2.ClientCommandRegistrationCallback;
import net.fabricmc.fabric.api.client.networking.v1.ClientPlayNetworking;
import net.fabricmc.loader.api.FabricLoader;
import net.minecraft.network.chat.Component;

import static net.fabricmc.fabric.api.client.command.v2.ClientCommands.literal;

public final class DailyDressClient implements ClientModInitializer {
    @Override
    public void onInitializeClient() {
        new ClientWardrobeSync().register();
        ClientCommandRegistrationCallback.EVENT.register((dispatcher, registry) ->
                dispatcher.register(literal("daily-dress-uv").executes(command -> {
                    var source = command.getSource();
                    if (!FabricLoader.getInstance().isModLoaded("female_gender_mod")) {
                        source.sendError(Component.literal("The UV editor requires Female Gender Mod."));
                        return 0;
                    }
                    source.getClient().schedule(() -> UvWrapScreen.open(source.getClient()));
                    return 1;
                })));
        ClientPlayNetworking.registerGlobalReceiver(SyncPackets.SkinRefreshPayload.TYPE, (payload, context) -> {
            if (context.client().player instanceof LocalSkinCache cache) {
                cache.dailyDress$setPlayerInfo(null);
            }
        });
    }
}
