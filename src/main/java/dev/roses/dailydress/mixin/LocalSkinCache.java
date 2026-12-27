package dev.roses.dailydress.mixin;

import net.minecraft.client.multiplayer.PlayerInfo;
import net.minecraft.client.player.AbstractClientPlayer;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.gen.Accessor;

@Mixin(AbstractClientPlayer.class)
public interface LocalSkinCache {
    @Accessor("playerInfo")
    void dailyDress$setPlayerInfo(PlayerInfo playerInfo);
}
