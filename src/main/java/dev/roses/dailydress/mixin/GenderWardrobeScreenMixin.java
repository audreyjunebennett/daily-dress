package dev.roses.dailydress.mixin;

import com.wildfire.common.entities.avatars.AbstractAvatarConfigHolder;
import dev.roses.dailydress.client.UvWrapScreen;
import net.minecraft.client.gui.components.Button;
import net.minecraft.client.gui.screens.Screen;
import net.minecraft.network.chat.Component;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.Pseudo;
import org.spongepowered.asm.mixin.Unique;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfo;

import java.util.UUID;

@Pseudo
@Mixin(targets = "com.wildfire.client.gui.screen.WardrobeBrowserScreen", remap = false)
abstract class GenderWardrobeScreenMixin extends Screen {
    @Unique
    private UUID dailyDress$wardrobeOwner;

    protected GenderWardrobeScreenMixin(Component title) {
        super(title);
    }

    @Inject(method = "<init>", at = @At("RETURN"))
    private void dailyDress$rememberOwner(Screen parent, AbstractAvatarConfigHolder holder, CallbackInfo info) {
        dailyDress$wardrobeOwner = holder.uuid;
    }

    @Inject(method = "init", at = @At("TAIL"))
    private void dailyDress$addUvEditorButton(CallbackInfo info) {
        if (minecraft.player == null || !minecraft.player.getUUID().equals(dailyDress$wardrobeOwner)) return;

        // The wardrobe artwork ends 55 pixels below the screen center.
        addRenderableWidget(Button.builder(Component.translatable("daily_dress.open_uv_editor"),
                        button -> UvWrapScreen.open(minecraft, this))
                .bounds(width / 2 - 72, height / 2 + 60, 144, 20)
                .build());
    }
}
