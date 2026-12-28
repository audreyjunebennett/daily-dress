package dev.roses.dailydress.mixin;

import com.wildfire.common.config.UVs;
import com.wildfire.common.entities.EntityConfigHolder;
import dev.roses.dailydress.client.UvProfiles;
import net.minecraft.client.renderer.entity.state.HumanoidRenderState;
import net.minecraft.world.entity.LivingEntity;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.Pseudo;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Redirect;

@Pseudo
@Mixin(targets = "com.wildfire.client.render.GenderRenderState", remap = false)
abstract class GenderRenderStateMixin {
    @Redirect(method = "<init>", at = @At(value = "INVOKE",
            target = "Lcom/wildfire/common/entities/EntityConfigHolder;uvs()Lcom/wildfire/common/config/UVs;"))
    private UVs dailyDress$selectWrap(EntityConfigHolder<?> holder, EntityConfigHolder<?> source,
                                    LivingEntity entity, HumanoidRenderState state, float delta) {
        return UvProfiles.forRender(holder, entity);
    }
}
