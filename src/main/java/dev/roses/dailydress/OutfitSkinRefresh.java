package dev.roses.dailydress;

import net.fabricmc.fabric.api.networking.v1.ServerPlayNetworking;
import net.lionarius.skinrestorer.skin.SkinService;
import net.lionarius.skinrestorer.skin.SkinValue;
import net.minecraft.server.level.ServerPlayer;

public final class OutfitSkinRefresh {
    private static final ThreadLocal<ServerPlayer> SOFT_REFRESH = new ThreadLocal<>();

    private OutfitSkinRefresh() {}

    static void apply(ServerPlayer player, SkinValue skin) {
        if (!ServerPlayNetworking.canSend(player, SyncPackets.SkinRefreshPayload.TYPE)) {
            SkinService.applySkin(player, skin, true);
            return;
        }

        SOFT_REFRESH.set(player);
        try {
            if (SkinService.applySkin(player, skin, true)) {
                ServerPlayNetworking.send(player, SyncPackets.SkinRefreshPayload.INSTANCE);
            }
        } finally {
            SOFT_REFRESH.remove();
        }
    }

    public static boolean isSoftRefresh(ServerPlayer player) {
        return SOFT_REFRESH.get() == player;
    }
}
