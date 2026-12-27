package dev.roses.dailydress.mixin;

import dev.roses.dailydress.OutfitSkinRefresh;
import net.minecraft.server.level.ServerPlayer;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.Pseudo;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfo;

@Pseudo
@Mixin(targets = "net.lionarius.skinrestorer.util.PlayerUtils", remap = false)
abstract class SkinRestorerRefreshMixin {
    // Player info and other clients have already been refreshed at this point.
    @Inject(method = "refreshPlayer", at = @At(value = "INVOKE",
            target = "Lnet/minecraft/server/level/ServerPlayer;isDeadOrDying()Z"),
            cancellable = true, require = 0)
    private static void dailyDress$skipLocalRespawn(ServerPlayer player, CallbackInfo ci) {
        if (OutfitSkinRefresh.isSoftRefresh(player)) {
            ci.cancel();
        }
    }
}
